-- =====================================================================
-- Ledgerbook Multi-Branch · 005 Posting engine
-- The only way money reaches the ledger. Each function checks the
-- caller's branch role itself (they run with elevated rights).
-- =====================================================================

-- Write one ledger line (internal).
create or replace function _jl(p_entry uuid, p_branch uuid, p_acc uuid, p_dr bigint, p_cr bigint, p_memo text)
returns void language plpgsql as $$
begin
  if p_acc is null then raise exception 'Posting is missing an account (%).', p_memo; end if;
  if p_dr - p_cr > 0 then
    insert into journal_lines (entry_id, branch_id, account_id, debit_fils, memo) values (p_entry, p_branch, p_acc, p_dr - p_cr, p_memo);
  elsif p_cr - p_dr > 0 then
    insert into journal_lines (entry_id, branch_id, account_id, credit_fils, memo) values (p_entry, p_branch, p_acc, p_cr - p_dr, p_memo);
  end if;
end $$;

-- Spread a line's net amount across the months of the membership, by days.
create or replace function _schedule_line(p_line document_lines, p_branch uuid) returns void
language plpgsql as $$
declare m date; total_days integer; d integer; amt bigint; done bigint := 0; acc uuid; last_m date;
begin
  select income_account_id into acc from membership_types where id = p_line.membership_type_id;
  total_days := p_line.membership_end - p_line.membership_start + 1;
  last_m := date_trunc('month', p_line.membership_end)::date;
  m := date_trunc('month', p_line.membership_start)::date;
  while m <= last_m loop
    d := least((m + interval '1 month - 1 day')::date, p_line.membership_end) - greatest(m, p_line.membership_start) + 1;
    if m = last_m then amt := p_line.net_fils - done;
    else amt := round(p_line.net_fils::numeric * d / total_days)::bigint; end if;
    insert into revenue_schedule (line_id, branch_id, account_id, month, amount_fils) values (p_line.id, p_branch, acc, m, amt);
    done := done + amt;
    m := (m + interval '1 month')::date;
  end loop;
end $$;

-- Credit the income side of sales lines (income now, or deferred if spread).
create or replace function _post_sales_lines(p_entry uuid, d documents, p_sign integer) returns void
language plpgsql as $$
declare l document_lines; spread boolean;
begin
  for l in select * from document_lines where document_id = d.id order by line_no loop
    spread := p_sign = 1 and line_is_spread(l);
    if spread then
      perform _jl(p_entry, d.branch_id, sys_account('deferred_income'), 0, l.net_fils, l.description);
      perform _schedule_line(l, d.branch_id);
    elsif p_sign = 1 then
      perform _jl(p_entry, d.branch_id, coalesce(l.account_id, (select income_account_id from membership_types where id = l.membership_type_id)), 0, l.net_fils, l.description);
    else
      perform _jl(p_entry, d.branch_id, coalesce(l.account_id, (select income_account_id from membership_types where id = l.membership_type_id)), l.net_fils, 0, l.description);
    end if;
  end loop;
  if p_sign = 1 then perform _jl(p_entry, d.branch_id, sys_account('vat_output'), 0, d.vat_fils, 'Output VAT ' || d.number);
  else perform _jl(p_entry, d.branch_id, sys_account('vat_output'), d.vat_fils, 0, 'Output VAT ' || d.number); end if;
end $$;

create or replace function _post_purchase_lines(p_entry uuid, d documents, p_sign integer) returns void
language plpgsql as $$
declare l document_lines;
begin
  for l in select * from document_lines where document_id = d.id order by line_no loop
    if p_sign = 1 then perform _jl(p_entry, d.branch_id, l.account_id, l.net_fils, 0, l.description);
    else perform _jl(p_entry, d.branch_id, l.account_id, 0, l.net_fils, l.description); end if;
  end loop;
  if p_sign = 1 then perform _jl(p_entry, d.branch_id, sys_account('vat_input'), d.vat_fils, 0, 'Input VAT ' || d.number);
  else perform _jl(p_entry, d.branch_id, sys_account('vat_input'), 0, d.vat_fils, 'Input VAT ' || d.number); end if;
end $$;

-- Outstanding balance of an invoice or bill.
create or replace function doc_outstanding(p_doc uuid) returns bigint
language sql stable as $$
  select d.total_fils
       - coalesce((select sum(a.amount_fils) from allocations a join documents p on p.id = a.payment_doc_id
                    where a.target_doc_id = d.id and p.status = 'posted'), 0)
       - coalesce((select sum(n.total_fils) from documents n
                    where n.against_doc_id = d.id and n.status = 'posted' and n.doc_type in ('credit_note','debit_note')), 0)
  from documents d where d.id = p_doc
$$;

-- =====================================================================
-- post_document: validate, number, write the ledger, mark posted
-- =====================================================================
create or replace function post_document(p_doc uuid) returns text
language plpgsql security definer set search_path = public as $$
declare
  d documents; e uuid; a record; l document_lines; s company_settings; mgr boolean; alloc_total bigint;
begin
  select * into d from documents where id = p_doc for update;
  if not found then raise exception 'Document not found.'; end if;
  if not can_write_branch(d.branch_id) then raise exception 'You do not have access to this branch.'; end if;
  if d.status not in ('draft','pending_approval') then raise exception 'Document is already %.', d.status; end if;
  if d.doc_type in ('journal','branch_transfer') and not is_branch_manager(d.branch_id) then
    raise exception 'Only a branch manager or the owner can post journals and branch transfers.';
  end if;
  select * into s from company_settings;
  mgr := is_branch_manager(d.branch_id);

  -- approval rules
  if not mgr and d.discount_bp > s.front_desk_discount_limit_bp and not exists
     (select 1 from approval_requests where document_id = d.id and kind = 'discount' and status = 'approved') then
    update documents set status = 'pending_approval' where id = d.id;
    insert into approval_requests (document_id, kind, reason) values (d.id, 'discount', 'Discount above front desk limit');
    return 'pending_approval';
  end if;
  if not mgr and s.refund_needs_approval and d.doc_type = 'credit_note' and not exists
     (select 1 from approval_requests where document_id = d.id and kind = 'refund' and status = 'approved') then
    update documents set status = 'pending_approval' where id = d.id;
    insert into approval_requests (document_id, kind, reason) values (d.id, 'refund', 'Refund / credit note');
    return 'pending_approval';
  end if;

  -- quotations: numbered, no ledger effect
  if d.doc_type = 'quotation' then
    update documents set number = coalesce(number, next_doc_number(d.branch_id, 'quotation')), status = 'posted' where id = d.id;
    return 'posted';
  end if;

  perform sum_document(d.id);
  select * into d from documents where id = p_doc;
  if d.total_fils <= 0 and d.doc_type <> 'journal' then raise exception 'Document total must be more than zero.'; end if;
  if d.doc_type in ('receipt','payment','branch_transfer') then
    if not exists (select 1 from accounts where id = d.cash_account_id and is_cash and (branch_id is null or branch_id = d.branch_id)) then
      raise exception 'Choose a cash or bank account of this branch.';
    end if;
  end if;

  -- allocations must match party, be posted, and not over-pay
  for a in select al.*, t.doc_type t_type, t.status t_status, t.customer_id t_cust, t.vendor_id t_vend, t.branch_id t_branch
             from allocations al join documents t on t.id = al.target_doc_id where al.payment_doc_id = d.id loop
    if d.doc_type = 'receipt' and (a.t_type <> 'invoice' or a.t_cust is distinct from d.customer_id) then
      raise exception 'A receipt can only pay invoices of the same customer.'; end if;
    if d.doc_type = 'payment' and (a.t_type <> 'bill' or a.t_vend is distinct from d.vendor_id) then
      raise exception 'A payment can only pay bills of the same vendor.'; end if;
    if a.t_status <> 'posted' then raise exception 'Only posted invoices or bills can be paid.'; end if;
    if a.amount_fils > doc_outstanding(a.target_doc_id) then raise exception 'Payment is more than the amount still due.'; end if;
  end loop;
  select coalesce(sum(amount_fils),0) into alloc_total from allocations where payment_doc_id = d.id;

  update documents set number = coalesce(number, next_doc_number(d.branch_id, d.doc_type)) where id = d.id
  returning * into d;

  insert into journal_entries (entry_date, source_doc_id, memo)
  values (d.doc_date, d.id, initcap(replace(d.doc_type::text, '_', ' ')) || ' ' || d.number) returning id into e;

  case d.doc_type
  when 'invoice' then
    perform _jl(e, d.branch_id, sys_account('receivable'), d.total_fils, 0, d.party_name);
    perform _post_sales_lines(e, d, 1);
  when 'receipt' then
    perform _jl(e, d.branch_id, d.cash_account_id, d.total_fils, 0, 'Received from ' || d.party_name);
    perform _jl(e, d.branch_id, sys_account('receivable'), 0, alloc_total, 'Against invoices');
    if exists (select 1 from document_lines where document_id = d.id) then perform _post_sales_lines(e, d, 1); end if;
  when 'credit_note' then
    perform _jl(e, d.branch_id, sys_account('receivable'), 0, d.total_fils, d.party_name);
    perform _post_sales_lines(e, d, -1);
  when 'bill' then
    perform _jl(e, d.branch_id, sys_account('payable'), 0, d.total_fils, d.party_name);
    perform _post_purchase_lines(e, d, 1);
  when 'payment' then
    perform _jl(e, d.branch_id, d.cash_account_id, 0, d.total_fils, 'Paid to ' || d.party_name);
    perform _jl(e, d.branch_id, sys_account('payable'), alloc_total, 0, 'Against bills');
    if exists (select 1 from document_lines where document_id = d.id) then perform _post_purchase_lines(e, d, 1); end if;
  when 'debit_note' then
    perform _jl(e, d.branch_id, sys_account('payable'), d.total_fils, 0, d.party_name);
    perform _post_purchase_lines(e, d, -1);
  when 'journal' then
    for l in select * from document_lines where document_id = d.id order by line_no loop
      if l.line_branch_id is not null and l.line_branch_id <> d.branch_id and not is_company_wide() then
        raise exception 'Only the owner or finance can post a journal across branches.'; end if;
      perform _jl(e, coalesce(l.line_branch_id, d.branch_id), l.account_id, l.debit_fils, l.credit_fils, l.description);
    end loop;
  when 'branch_transfer' then
    if not exists (select 1 from accounts where id = d.counter_account_id and (branch_id is null or branch_id = d.counter_branch_id)) then
      raise exception 'Choose an account of the receiving branch.'; end if;
    perform _jl(e, d.branch_id,         sys_account('due_from_branches'), d.total_fils, 0, 'To ' || (select name from branches where id = d.counter_branch_id));
    perform _jl(e, d.branch_id,         d.cash_account_id,               0, d.total_fils, d.notes);
    perform _jl(e, d.counter_branch_id, d.counter_account_id,            d.total_fils, 0, d.notes);
    perform _jl(e, d.counter_branch_id, sys_account('due_to_branches'),   0, d.total_fils, 'From ' || (select name from branches where id = d.branch_id));
  else
    raise exception 'Cannot post %.', d.doc_type;
  end case;

  -- memberships sold on this document
  if d.doc_type in ('invoice','receipt') and d.customer_id is not null then
    insert into memberships (customer_id, branch_id, membership_type_id, source_line_id, start_date, end_date, sessions_total)
    select d.customer_id, d.branch_id, l2.membership_type_id, l2.id, l2.membership_start, l2.membership_end, t.sessions
      from document_lines l2 join membership_types t on t.id = l2.membership_type_id
     where l2.document_id = d.id and l2.membership_start is not null
    on conflict (source_line_id) do nothing;
  end if;

  update documents set status = 'posted', posted_entry_id = e, approved_by = case when mgr then auth.uid() end where id = d.id;
  if d.quotation_id is not null then update documents set status = 'converted' where id = d.quotation_id; end if;
  return d.number;
end $$;

-- =====================================================================
-- void_document: reversal entry, never a delete
-- =====================================================================
create or replace function void_document(p_doc uuid, p_reason text default '') returns void
language plpgsql security definer set search_path = public as $$
declare d documents; e uuid;
begin
  select * into d from documents where id = p_doc for update;
  if not is_branch_manager(d.branch_id) then raise exception 'Only a branch manager or the owner can void.'; end if;
  if d.status <> 'posted' then raise exception 'Only posted documents can be voided.'; end if;
  if exists (select 1 from allocations a join documents p on p.id = a.payment_doc_id
              where a.target_doc_id = d.id and p.status = 'posted') then
    raise exception 'Payments are linked to this document. Void them first.'; end if;
  if exists (select 1 from revenue_schedule r join document_lines l on l.id = r.line_id
              where l.document_id = d.id and r.entry_id is not null) then
    raise exception 'Part of this income is already recognised. Issue a credit note instead.'; end if;
  if d.posted_entry_id is not null then
    insert into journal_entries (entry_date, source_doc_id, memo, reversal_of)
    values (current_date, d.id, 'Void ' || d.number || coalesce(': ' || nullif(p_reason, ''), ''), d.posted_entry_id) returning id into e;
    insert into journal_lines (entry_id, branch_id, account_id, debit_fils, credit_fils, memo)
    select e, branch_id, account_id, credit_fils, debit_fils, 'Reversal: ' || memo from journal_lines where entry_id = d.posted_entry_id;
    delete from revenue_schedule where line_id in (select id from document_lines where document_id = d.id) and entry_id is null;
    update memberships set status = 'cancelled' where source_line_id in (select id from document_lines where document_id = d.id);
  end if;
  update documents set status = 'void', notes = notes || case when p_reason <> '' then E'\nVoid: ' || p_reason else '' end where id = d.id;
end $$;

-- =====================================================================
-- Quotation -> invoice (copies customer, lines and VAT setting)
-- =====================================================================
create or replace function convert_quotation(p_quote uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare q documents; inv uuid;
begin
  select * into q from documents where id = p_quote and doc_type = 'quotation';
  if not found then raise exception 'Quotation not found.'; end if;
  if not can_write_branch(q.branch_id) then raise exception 'You do not have access to this branch.'; end if;
  if q.status = 'converted' then raise exception 'This quotation is already converted.'; end if;
  insert into documents (branch_id, doc_type, customer_id, party_name, party_trn, quotation_id, vat_applicable, vat_inclusive,
                         place_of_supply, discount_bp, notes)
  values (q.branch_id, 'invoice', q.customer_id, q.party_name, q.party_trn, q.id, q.vat_applicable, q.vat_inclusive,
          q.place_of_supply, q.discount_bp, q.notes) returning id into inv;
  insert into document_lines (document_id, line_no, description, qty, unit_price_fils, discount_fils, vat_code, vat_rate_bp,
                              account_id, membership_type_id, membership_start, membership_end, trainer_id)
  select inv, line_no, description, qty, unit_price_fils, discount_fils, vat_code, vat_rate_bp,
         account_id, membership_type_id, membership_start, membership_end, trainer_id
    from document_lines where document_id = q.id;
  return inv;
end $$;

-- =====================================================================
-- Monthly: recognise spread income up to a month (all readable branches)
-- =====================================================================
create or replace function post_spread_income(p_month date) returns integer
language plpgsql security definer set search_path = public as $$
declare b uuid; e uuid; n integer := 0; m date := date_trunc('month', p_month)::date;
begin
  for b in select distinct branch_id from revenue_schedule where entry_id is null and month <= m loop
    if not is_branch_manager(b) then continue; end if;
    insert into journal_entries (entry_date, memo) values ((m + interval '1 month - 1 day')::date, 'Membership income recognised to ' || to_char(m, 'Mon YYYY'))
    returning id into e;
    perform _jl(e, b, sys_account('deferred_income'), sum(amount_fils)::bigint, 0, 'Deferred membership fees')
      from revenue_schedule where branch_id = b and entry_id is null and month <= m;
    perform _jl(e, b, account_id, 0, sum(amount_fils)::bigint, 'Recognised')
      from revenue_schedule where branch_id = b and entry_id is null and month <= m group by account_id;
    update revenue_schedule set entry_id = e where branch_id = b and entry_id is null and month <= m;
    n := n + 1;
  end loop;
  return n;
end $$;

-- =====================================================================
-- Trainer commissions: build (draft), approve, post
-- =====================================================================
create or replace function build_commission_run(p_branch uuid, p_month date) returns uuid
language plpgsql security definer set search_path = public as $$
declare run uuid; m1 date := date_trunc('month', p_month)::date; m2 date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
begin
  if not is_branch_manager(p_branch) then raise exception 'Only a branch manager or the owner can run commissions.'; end if;
  if exists (select 1 from commission_runs where branch_id = p_branch and period = m1 and status = 'posted') then
    raise exception 'Commissions for this month are already posted.'; end if;
  delete from commission_runs where branch_id = p_branch and period = m1;
  insert into commission_runs (branch_id, period) values (p_branch, m1) returning id into run;

  with plan as (
    select tb.trainer_id, tb.plan_id, p.base from trainer_branches tb join commission_plans p on p.id = tb.plan_id
     where tb.branch_id = p_branch and tb.active),
  received as (          -- direct PT receipts + receipts paying PT invoices (net of VAT)
    select l.trainer_id, sum(l.net_fils) amt from document_lines l join documents d on d.id = l.document_id
     where d.branch_id = p_branch and d.doc_type = 'receipt' and d.status = 'posted' and d.doc_date between m1 and m2 and l.trainer_id is not null
     group by 1
    union all
    select l.trainer_id, sum(round(a.amount_fils::numeric * l.net_fils / nullif(i.total_fils, 0)))::bigint
      from allocations a join documents r on r.id = a.payment_doc_id join documents i on i.id = a.target_doc_id
      join document_lines l on l.document_id = i.id
     where r.branch_id = p_branch and r.status = 'posted' and r.doc_date between m1 and m2 and l.trainer_id is not null
     group by 1),
  clawback as (
    select l.trainer_id, sum(l.net_fils) amt from document_lines l join documents d on d.id = l.document_id
     where d.branch_id = p_branch and d.doc_type = 'credit_note' and d.status = 'posted' and d.doc_date between m1 and m2 and l.trainer_id is not null
     group by 1),
  delivered as (
    select trainer_id, sum(value_fils) amt from pt_sessions where branch_id = p_branch and session_date between m1 and m2 group by 1)
  insert into commission_run_lines (run_id, trainer_id, plan_id, revenue_fils, clawback_fils, commission_fils)
  select run, p.trainer_id, p.plan_id,
         case when p.base = 'delivered' then coalesce(dl.amt, 0) else coalesce((select sum(amt) from received r where r.trainer_id = p.trainer_id), 0) end,
         case when p.base = 'delivered' then 0 else coalesce(c.amt, 0) end, 0
    from plan p left join clawback c on c.trainer_id = p.trainer_id left join delivered dl on dl.trainer_id = p.trainer_id;

  update commission_run_lines set commission_fils = calc_commission(plan_id, revenue_fils - clawback_fils) where run_id = run;
  return run;
end $$;

create or replace function approve_and_post_commission_run(p_run uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r commission_runs; e uuid; total bigint;
begin
  select * into r from commission_runs where id = p_run for update;
  if not is_branch_manager(r.branch_id) then raise exception 'Only a branch manager or the owner can approve commissions.'; end if;
  if r.status = 'posted' then raise exception 'Already posted.'; end if;
  select coalesce(sum(commission_fils), 0) into total from commission_run_lines where run_id = p_run;
  if total > 0 then
    insert into journal_entries (entry_date, memo) values ((r.period + interval '1 month - 1 day')::date, 'Trainer commissions ' || to_char(r.period, 'Mon YYYY'))
    returning id into e;
    perform _jl(e, r.branch_id, sys_account('commission_expense'), total, 0, 'Trainer commissions');
    perform _jl(e, r.branch_id, sys_account('commission_payable'), 0, total, 'Trainer commissions');
  end if;
  update commission_runs set status = 'posted', entry_id = e, approved_by = auth.uid() where id = p_run;
end $$;

-- Approve or reject a pending request, then post if approved.
create or replace function decide_approval(p_request uuid, p_approve boolean) returns void
language plpgsql security definer set search_path = public as $$
declare q approval_requests; b uuid;
begin
  select * into q from approval_requests where id = p_request for update;
  if not found then raise exception 'Approval request not found.'; end if;
  select branch_id into b from documents where id = q.document_id;
  if not is_branch_manager(b) then raise exception 'Only a branch manager or the owner can decide.'; end if;
  update approval_requests set status = case when p_approve then 'approved' else 'rejected' end,
         decided_by = auth.uid(), decided_at = now() where id = p_request;
  if p_approve then perform post_document(q.document_id);
  else update documents set status = 'draft' where id = q.document_id; end if;
end $$;

revoke all on function _jl, _schedule_line, _post_sales_lines, _post_purchase_lines from public;
