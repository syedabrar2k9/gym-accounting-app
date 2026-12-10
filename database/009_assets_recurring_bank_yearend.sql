-- =====================================================================
-- Ledgerbook Multi-Branch · 009 Fixed assets, recurring entries,
-- bank reconciliation, year-end close
-- Every record belongs to one branch. Branch managers work on their
-- branch; the Owner (and Finance) work on all and see them combined.
-- Postings go through security definer functions, like 005.
-- =====================================================================

-- ---------- accounts used by these features ----------
insert into accounts (code, name, type, system_key) values
  ('1590','Accumulated depreciation','asset','accum_depreciation'),
  ('5195','Depreciation','expense','depreciation'),
  ('4910','Gain or loss on sale of assets','income','disposal_gain')
on conflict (code) do nothing;

-- Closing entries are posted by the year-end function only, dated on the
-- year-end itself, so they are allowed through the period lock.
create or replace function check_lock_date() returns trigger language plpgsql as $$
declare d date; e date; closing boolean;
begin
  select entry_date, is_closing into e, closing from journal_entries where id = new.entry_id;
  if closing then return new; end if;
  select greatest(s.lock_date, b.lock_date) into d
    from company_settings s, branches b where b.id = new.branch_id;
  if d is not null and e <= d then
    raise exception 'Period is locked up to %. Entry dated % cannot be posted.', d, e;
  end if;
  return new;
end $$;

-- =====================================================================
-- 1. Fixed assets and depreciation
-- =====================================================================
create type dep_method as enum ('straight_line','reducing_balance');

create table fixed_assets (
  id                 uuid primary key default gen_random_uuid(),
  branch_id          uuid not null references branches(id),
  code               text,
  name               text not null,
  category           text not null default '',
  asset_account_id   uuid not null references accounts(id),   -- e.g. 1500 Equipment and Furniture
  accum_account_id   uuid not null references accounts(id),   -- 1590
  expense_account_id uuid not null references accounts(id),   -- 5195
  purchase_date      date not null,
  dep_start          date not null,                           -- first month depreciated
  cost_fils          bigint not null check (cost_fils > 0),
  salvage_fils       bigint not null default 0 check (salvage_fils >= 0),
  life_months        integer not null check (life_months > 0),
  method             dep_method not null default 'straight_line',
  purchase_entry_id  uuid references journal_entries(id),     -- set when bought through this screen
  status             text not null default 'active' check (status in ('active','disposed')),
  disposed_date      date,
  disposal_proceeds_fils bigint,
  disposal_entry_id  uuid references journal_entries(id),
  notes              text not null default '',
  created_by         uuid references profiles(id) default auth.uid(),
  created_at         timestamptz not null default now(),
  check (salvage_fils < cost_fils)
);
create index on fixed_assets (branch_id);

create table asset_depreciation (
  asset_id    uuid not null references fixed_assets(id) on delete cascade,
  period      date not null,                 -- first day of the month
  amount_fils bigint not null check (amount_fils > 0),
  entry_id    uuid not null references journal_entries(id),
  primary key (asset_id, period)
);

-- Depreciation taken so far.
create or replace function asset_accumulated(p_asset uuid) returns bigint
language sql stable as $$ select coalesce(sum(amount_fils),0)::bigint from asset_depreciation where asset_id = p_asset $$;

-- Charge for one month: straight line = (cost - salvage) / life;
-- reducing balance = book value x 2 / life (double declining), never below salvage.
create or replace function asset_month_charge(a fixed_assets, p_month date) returns bigint
language plpgsql stable as $$
declare done bigint := asset_accumulated(a.id); left_ bigint := a.cost_fils - a.salvage_fils - done; amt bigint; months_used int;
begin
  if a.status <> 'active' or left_ <= 0 or p_month < date_trunc('month', a.dep_start)::date then return 0; end if;
  months_used := (select count(*) from asset_depreciation where asset_id = a.id);
  if a.method = 'straight_line' then
    if months_used >= a.life_months - 1 then amt := left_;      -- last month takes the rounding
    else amt := round((a.cost_fils - a.salvage_fils)::numeric / a.life_months)::bigint; end if;
  else
    if months_used >= a.life_months - 1 then amt := left_;
    else amt := round((a.cost_fils - done)::numeric * 2 / a.life_months)::bigint; end if;
  end if;
  return least(greatest(amt, 0), left_);
end $$;

-- Register an asset. If p_paid_from is given, the purchase is posted now
-- (Dr asset, Cr that cash/bank account); otherwise it is assumed the cost is
-- already in the books (a vendor bill to 1500, or opening balances).
create or replace function register_asset(p_branch uuid, p_name text, p_category text, p_purchase_date date, p_cost bigint,
  p_life_months integer, p_salvage bigint default 0, p_method dep_method default 'straight_line',
  p_asset_account uuid default null, p_paid_from uuid default null, p_code text default null, p_notes text default '')
returns uuid language plpgsql security definer set search_path = public as $$
declare a uuid; e uuid; acc uuid := coalesce(p_asset_account, (select id from accounts where code = '1500'));
begin
  if not is_branch_manager(p_branch) then raise exception 'Only a branch manager or the owner can add fixed assets.'; end if;
  if not exists (select 1 from accounts where id = acc and type = 'asset' and not is_cash) then raise exception 'Choose an asset account for the cost.'; end if;
  insert into fixed_assets (branch_id, code, name, category, asset_account_id, accum_account_id, expense_account_id,
                            purchase_date, dep_start, cost_fils, salvage_fils, life_months, method, notes)
  values (p_branch, nullif(p_code,''), p_name, coalesce(p_category,''), acc, sys_account('accum_depreciation'), sys_account('depreciation'),
          p_purchase_date, date_trunc('month', p_purchase_date)::date, p_cost, coalesce(p_salvage,0), p_life_months, p_method, coalesce(p_notes,''))
  returning id into a;
  if p_paid_from is not null then
    if not exists (select 1 from accounts where id = p_paid_from and is_cash and branch_id = p_branch) then
      raise exception 'Choose a cash or bank account of this branch.'; end if;
    insert into journal_entries (entry_date, memo) values (p_purchase_date, 'Asset bought: ' || p_name) returning id into e;
    perform _jl(e, p_branch, acc, p_cost, 0, p_name);
    perform _jl(e, p_branch, p_paid_from, 0, p_cost, 'Paid for ' || p_name);
    update fixed_assets set purchase_entry_id = e where id = a;
  end if;
  return a;
end $$;

-- Post depreciation for every month up to p_upto that is not yet posted.
-- One entry per branch per month. Returns the number of entries posted.
create or replace function run_depreciation(p_upto date, p_branch uuid default null) returns integer
language plpgsql security definer set search_path = public as $$
declare m date; last_m date := date_trunc('month', p_upto)::date; b uuid; e uuid; a fixed_assets; amt bigint; n integer := 0;
begin
  if p_branch is not null and not is_branch_manager(p_branch) then raise exception 'Only a branch manager or the owner can run depreciation.'; end if;
  select min(date_trunc('month', dep_start))::date into m from fixed_assets
   where status = 'active' and (p_branch is null or branch_id = p_branch) and is_branch_manager(branch_id);
  if m is null then return 0; end if;
  while m <= last_m loop
    for b in select distinct branch_id from fixed_assets where status = 'active' and (p_branch is null or branch_id = p_branch) and is_branch_manager(branch_id) order by 1 loop
      e := null;
      for a in select * from fixed_assets fa where fa.branch_id = b and fa.status = 'active'
                 and not exists (select 1 from asset_depreciation d where d.asset_id = fa.id and d.period = m) order by created_at loop
        amt := asset_month_charge(a, m);
        if amt > 0 then
          if e is null then
            insert into journal_entries (entry_date, memo) values ((m + interval '1 month - 1 day')::date, 'Depreciation ' || to_char(m, 'Mon YYYY')) returning id into e;
            n := n + 1;
          end if;
          perform _jl(e, b, a.expense_account_id, amt, 0, a.name);
          perform _jl(e, b, a.accum_account_id, 0, amt, a.name);
          insert into asset_depreciation (asset_id, period, amount_fils, entry_id) values (a.id, m, amt, e);
        end if;
      end loop;
    end loop;
    m := (m + interval '1 month')::date;
  end loop;
  return n;
end $$;

-- Sell or scrap an asset: remove cost and depreciation, book any proceeds,
-- and the difference goes to gain/loss on sale.
create or replace function dispose_asset(p_asset uuid, p_date date, p_proceeds bigint default 0, p_cash_account uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare a fixed_assets; e uuid; acc bigint; gain bigint;
begin
  select * into a from fixed_assets where id = p_asset for update;
  if not found then raise exception 'Asset not found.'; end if;
  if not is_branch_manager(a.branch_id) then raise exception 'Only a branch manager or the owner can dispose of assets.'; end if;
  if a.status <> 'active' then raise exception 'This asset is already disposed.'; end if;
  if coalesce(p_proceeds,0) > 0 and not exists (select 1 from accounts where id = p_cash_account and is_cash and branch_id = a.branch_id) then
    raise exception 'Choose the cash or bank account that received the money.'; end if;
  acc := asset_accumulated(a.id);
  gain := coalesce(p_proceeds,0) - (a.cost_fils - acc);
  insert into journal_entries (entry_date, memo) values (p_date, 'Asset disposed: ' || a.name) returning id into e;
  perform _jl(e, a.branch_id, a.accum_account_id, acc, 0, 'Depreciation to date');
  if coalesce(p_proceeds,0) > 0 then perform _jl(e, a.branch_id, p_cash_account, p_proceeds, 0, 'Sale proceeds'); end if;
  perform _jl(e, a.branch_id, a.asset_account_id, 0, a.cost_fils, 'Cost removed');
  if gain > 0 then perform _jl(e, a.branch_id, sys_account('disposal_gain'), 0, gain, 'Gain on sale');
  elsif gain < 0 then perform _jl(e, a.branch_id, sys_account('disposal_gain'), -gain, 0, 'Loss on sale'); end if;
  update fixed_assets set status = 'disposed', disposed_date = p_date, disposal_proceeds_fils = coalesce(p_proceeds,0), disposal_entry_id = e where id = a.id;
end $$;

create or replace view asset_register with (security_invoker = true) as
  select a.*, b.code branch_code, b.name branch_name,
         asset_accumulated(a.id) accumulated_fils,
         case when a.status = 'active' then a.cost_fils - asset_accumulated(a.id) else 0 end book_value_fils,
         (select max(period) from asset_depreciation d where d.asset_id = a.id) last_period
    from fixed_assets a join branches b on b.id = a.branch_id;

-- =====================================================================
-- 2. Recurring entries (rent bill, internet paid by card, salary accrual …)
-- =====================================================================
create table recurring_templates (
  id              uuid primary key default gen_random_uuid(),
  branch_id       uuid not null references branches(id),
  name            text not null,
  doc_type        doc_type not null check (doc_type in ('bill','payment','journal','invoice')),
  frequency       text not null default 'monthly' check (frequency in ('weekly','monthly','quarterly','yearly')),
  next_date       date not null,
  end_date        date,
  active          boolean not null default true,
  vendor_id       uuid references vendors(id),
  customer_id     uuid references customers(id),
  party_name      text not null default '',
  cash_account_id uuid references accounts(id),
  payment_method  text,
  vat_applicable  boolean not null default true,
  vat_inclusive   boolean not null default false,
  due_days        integer not null default 0,
  notes           text not null default '',
  lines           jsonb not null default '[]',  -- [{account_id, description, amount_fils, vat_code, debit_fils, credit_fils}]
  last_doc_id     uuid references documents(id),
  times_posted    integer not null default 0,
  created_by      uuid references profiles(id) default auth.uid(),
  created_at      timestamptz not null default now()
);
create index on recurring_templates (branch_id, next_date);

create or replace function _next_date(p_date date, p_freq text) returns date language sql immutable as $$
  select case p_freq when 'weekly' then p_date + 7
                     when 'monthly' then (p_date + interval '1 month')::date
                     when 'quarterly' then (p_date + interval '3 months')::date
                     else (p_date + interval '1 year')::date end
$$;

-- Create and post the document for the template's next date, then move the date on.
create or replace function post_recurring(p_template uuid) returns text
language plpgsql security definer set search_path = public as $$
declare t recurring_templates; d uuid; l jsonb; n int := 1; num text;
begin
  select * into t from recurring_templates where id = p_template for update;
  if not found then raise exception 'Recurring entry not found.'; end if;
  if not is_branch_manager(t.branch_id) then raise exception 'Only a branch manager or the owner can post recurring entries.'; end if;
  if not t.active then raise exception 'This recurring entry is paused.'; end if;
  if t.end_date is not null and t.next_date > t.end_date then raise exception 'This recurring entry has ended.'; end if;
  insert into documents (branch_id, doc_type, doc_date, due_date, vendor_id, customer_id, party_name, cash_account_id, payment_method,
                         vat_applicable, vat_inclusive, notes)
  values (t.branch_id, t.doc_type, t.next_date, case when t.doc_type in ('bill','invoice') then t.next_date + t.due_days end,
          t.vendor_id, t.customer_id, t.party_name, t.cash_account_id, t.payment_method,
          t.doc_type <> 'journal' and t.vat_applicable, t.vat_inclusive, trim(t.name || ' ' || to_char(t.next_date, 'Mon YYYY') || case when t.notes <> '' then ' · ' || t.notes else '' end))
  returning id into d;
  for l in select * from jsonb_array_elements(t.lines) loop
    insert into document_lines (document_id, line_no, description, unit_price_fils, vat_code, account_id, debit_fils, credit_fils)
    values (d, n, coalesce(l->>'description',''), coalesce((l->>'amount_fils')::bigint,0), coalesce(l->>'vat_code','S')::vat_code,
            (l->>'account_id')::uuid, coalesce((l->>'debit_fils')::bigint,0), coalesce((l->>'credit_fils')::bigint,0));
    n := n + 1;
  end loop;
  num := post_document(d);
  update recurring_templates set next_date = _next_date(next_date, frequency), last_doc_id = d, times_posted = times_posted + 1,
         active = case when end_date is not null and _next_date(next_date, frequency) > end_date then false else active end
   where id = t.id;
  return num;
end $$;

-- Post everything due up to a date (catches up several periods if needed).
create or replace function post_due_recurring(p_upto date default current_date, p_branch uuid default null) returns integer
language plpgsql security definer set search_path = public as $$
declare t uuid; n integer := 0; guard integer := 0;
begin
  loop
    select id into t from recurring_templates
     where active and next_date <= p_upto and (end_date is null or next_date <= end_date)
       and (p_branch is null or branch_id = p_branch) and is_branch_manager(branch_id)
     order by next_date limit 1;
    exit when t is null;
    perform post_recurring(t); n := n + 1; guard := guard + 1;
    if guard > 500 then exit; end if;
    t := null;
  end loop;
  return n;
end $$;

-- Skip one occurrence without posting.
create or replace function skip_recurring(p_template uuid) returns date
language plpgsql security definer set search_path = public as $$
declare t recurring_templates;
begin
  select * into t from recurring_templates where id = p_template for update;
  if not is_branch_manager(t.branch_id) then raise exception 'Only a branch manager or the owner can change recurring entries.'; end if;
  update recurring_templates set next_date = _next_date(next_date, frequency) where id = t.id;
  return _next_date(t.next_date, t.frequency);
end $$;

-- =====================================================================
-- 3. Bank reconciliation
-- Tick the book entries that appear on the bank statement. The cleared
-- balance must equal the statement balance before it can be completed.
-- =====================================================================
create table bank_reconciliations (
  id                     uuid primary key default gen_random_uuid(),
  branch_id              uuid not null references branches(id),
  account_id             uuid not null references accounts(id),
  statement_date         date not null,
  statement_balance_fils bigint not null,
  status                 text not null default 'open' check (status in ('open','completed')),
  notes                  text not null default '',
  created_by             uuid references profiles(id) default auth.uid(),
  created_at             timestamptz not null default now(),
  completed_by           uuid references profiles(id),
  completed_at           timestamptz
);
create unique index one_open_recon_per_account on bank_reconciliations (account_id) where status = 'open';

create table bank_cleared (
  journal_line_id bigint primary key references journal_lines(id),
  recon_id        uuid not null references bank_reconciliations(id) on delete cascade
);

create or replace function _recon_check() returns trigger language plpgsql as $$
declare r bank_reconciliations; l journal_lines; e date;
begin
  select * into r from bank_reconciliations where id = coalesce(new.recon_id, old.recon_id);
  if r.status <> 'open' then raise exception 'This reconciliation is completed and cannot change.'; end if;
  if tg_op = 'INSERT' then
    select * into l from journal_lines where id = new.journal_line_id;
    select entry_date into e from journal_entries where id = l.entry_id;
    if l.account_id <> r.account_id or l.branch_id <> r.branch_id then raise exception 'That entry is not on this bank account.'; end if;
    if e > r.statement_date then raise exception 'That entry is dated after the statement date.'; end if;
  end if;
  return coalesce(new, old);
end $$;
create trigger trg_recon_check before insert or delete on bank_cleared for each row execute function _recon_check();

create or replace function start_reconciliation(p_account uuid, p_statement_date date, p_statement_balance bigint) returns uuid
language plpgsql security definer set search_path = public as $$
declare a accounts; r uuid;
begin
  select * into a from accounts where id = p_account;
  if not a.is_cash or a.branch_id is null then raise exception 'Choose a bank, cash or card account of a branch.'; end if;
  if not is_branch_manager(a.branch_id) then raise exception 'Only a branch manager or the owner can reconcile.'; end if;
  if exists (select 1 from bank_reconciliations where account_id = p_account and status = 'open') then
    raise exception 'A reconciliation is already open for this account. Finish or delete it first.'; end if;
  if exists (select 1 from bank_reconciliations where account_id = p_account and status = 'completed' and statement_date >= p_statement_date) then
    raise exception 'This account is already reconciled up to that date.'; end if;
  insert into bank_reconciliations (branch_id, account_id, statement_date, statement_balance_fils)
  values (a.branch_id, p_account, p_statement_date, p_statement_balance) returning id into r;
  return r;
end $$;

-- Tick or untick one book entry.
create or replace function recon_toggle(p_recon uuid, p_line bigint, p_cleared boolean) returns void
language plpgsql security definer set search_path = public as $$
declare r bank_reconciliations;
begin
  select * into r from bank_reconciliations where id = p_recon;
  if not is_branch_manager(r.branch_id) then raise exception 'Only a branch manager or the owner can reconcile.'; end if;
  if p_cleared then insert into bank_cleared values (p_line, p_recon) on conflict do nothing;
  else delete from bank_cleared where journal_line_id = p_line and recon_id = p_recon; end if;
end $$;

create or replace function recon_summary(p_recon uuid)
returns table (book_balance_fils bigint, cleared_balance_fils bigint, statement_balance_fils bigint, difference_fils bigint,
               uncleared_in_fils bigint, uncleared_out_fils bigint)
language sql stable as $$
  with r as (select * from bank_reconciliations where id = p_recon),
  lines as (
    select l.id, l.debit_fils - l.credit_fils amt, exists (select 1 from bank_cleared c join bank_reconciliations x on x.id = c.recon_id
                                                            where c.journal_line_id = l.id and (x.status = 'completed' or x.id = p_recon)) cleared
      from journal_lines l join journal_entries e on e.id = l.entry_id, r
     where l.account_id = r.account_id and l.branch_id = r.branch_id and e.entry_date <= r.statement_date)
  select coalesce(sum(amt),0)::bigint, coalesce(sum(amt) filter (where cleared),0)::bigint, (select statement_balance_fils from r),
         ((select statement_balance_fils from r) - coalesce(sum(amt) filter (where cleared),0))::bigint,
         coalesce(sum(amt) filter (where not cleared and amt > 0),0)::bigint, coalesce(-sum(amt) filter (where not cleared and amt < 0),0)::bigint
    from lines
$$;

create or replace function complete_reconciliation(p_recon uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r bank_reconciliations; diff bigint;
begin
  select * into r from bank_reconciliations where id = p_recon for update;
  if not is_branch_manager(r.branch_id) then raise exception 'Only a branch manager or the owner can reconcile.'; end if;
  if r.status <> 'open' then raise exception 'Already completed.'; end if;
  select difference_fils into diff from recon_summary(p_recon);
  if diff <> 0 then raise exception 'Not reconciled yet: difference of % fils. Tick more entries, or post bank charges or interest first.', diff; end if;
  update bank_reconciliations set status = 'completed', completed_by = auth.uid(), completed_at = now() where id = p_recon;
end $$;

create or replace function delete_reconciliation(p_recon uuid) returns void
language plpgsql security definer set search_path = public as $$
declare r bank_reconciliations;
begin
  select * into r from bank_reconciliations where id = p_recon;
  if r.status = 'open' then
    if not is_branch_manager(r.branch_id) then raise exception 'Only a branch manager or the owner can delete this.'; end if;
  else
    if not is_owner() then raise exception 'Only the owner can undo a completed reconciliation.'; end if;
    if exists (select 1 from bank_reconciliations where account_id = r.account_id and statement_date > r.statement_date) then
      raise exception 'Undo the later reconciliations of this account first.'; end if;
    update bank_reconciliations set status = 'open' where id = r.id;   -- lets the cascade delete through the check
  end if;
  delete from bank_reconciliations where id = r.id;
end $$;

-- =====================================================================
-- 4. Year-end close
-- Moves each branch's profit for the year into Retained earnings with a
-- closing entry (is_closing = true) dated on the year-end, then locks the
-- year. Only the Owner. Reopening posts the reverse and unlocks it.
-- =====================================================================
create table year_closings (
  id            uuid primary key default gen_random_uuid(),
  branch_id     uuid not null references branches(id),
  year_end      date not null,
  profit_fils   bigint not null,
  entry_id      uuid references journal_entries(id),
  status        text not null default 'closed' check (status in ('closed','reopened')),
  closed_by     uuid references profiles(id) default auth.uid(),
  closed_at     timestamptz not null default now(),
  reopen_entry_id uuid references journal_entries(id),
  reopened_by   uuid references profiles(id),
  reopened_at   timestamptz
);
create unique index one_close_per_year on year_closings (branch_id, year_end) where status = 'closed';

create or replace function close_year(p_year_end date, p_branches uuid[] default null) returns integer
language plpgsql security definer set search_path = public as $$
declare b uuid; e uuid; profit bigint; n integer := 0; r record;
begin
  if not is_owner() then raise exception 'Only the owner can close the year.'; end if;
  for b in select id from branches where (p_branches is null or id = any(p_branches)) order by code loop
    if exists (select 1 from year_closings where branch_id = b and status = 'closed' and year_end >= p_year_end) then
      raise exception 'Branch % is already closed up to that date.', (select code from branches where id = b); end if;
    if exists (select 1 from documents where branch_id = b and status in ('draft','pending_approval') and doc_type <> 'quotation' and doc_date <= p_year_end) then
      raise exception 'Branch % has drafts or documents waiting for approval dated in this year. Post or delete them first.', (select code from branches where id = b); end if;
    insert into journal_entries (entry_date, memo, is_closing) values (p_year_end, 'Year-end close ' || to_char(p_year_end, 'DD Mon YYYY'), true) returning id into e;
    profit := 0;
    for r in select l.account_id, sum(l.credit_fils - l.debit_fils)::bigint bal
               from journal_lines l join journal_entries je on je.id = l.entry_id join accounts a on a.id = l.account_id
              where l.branch_id = b and je.entry_date <= p_year_end and a.type in ('income','expense')
              group by l.account_id having sum(l.credit_fils - l.debit_fils) <> 0 loop
      perform _jl(e, b, r.account_id, greatest(r.bal,0), greatest(-r.bal,0), 'Close to retained earnings');
      profit := profit + r.bal;
    end loop;
    perform _jl(e, b, sys_account('retained_earnings'), greatest(-profit,0), greatest(profit,0), 'Profit for the year');
    insert into year_closings (branch_id, year_end, profit_fils, entry_id) values (b, p_year_end, profit, e);
    update branches set lock_date = greatest(lock_date, p_year_end) where id = b;
    n := n + 1;
  end loop;
  if p_branches is null then update company_settings set lock_date = greatest(lock_date, p_year_end), updated_at = now(); end if;
  return n;
end $$;

-- Reopen the latest closed year of one branch.
create or replace function reopen_year(p_closing uuid, p_reason text default '') returns void
language plpgsql security definer set search_path = public as $$
declare c year_closings; e uuid; prev date;
begin
  if not is_owner() then raise exception 'Only the owner can reopen a year.'; end if;
  select * into c from year_closings where id = p_closing for update;
  if c.status <> 'closed' then raise exception 'This year is not closed.'; end if;
  if exists (select 1 from year_closings where branch_id = c.branch_id and status = 'closed' and year_end > c.year_end) then
    raise exception 'Reopen the later years first.'; end if;
  insert into journal_entries (entry_date, memo, is_closing, reversal_of)
  values (c.year_end, 'Year reopened ' || to_char(c.year_end, 'DD Mon YYYY') || coalesce(': ' || nullif(p_reason,''), ''), true, c.entry_id) returning id into e;
  insert into journal_lines (entry_id, branch_id, account_id, debit_fils, credit_fils, memo)
  select e, branch_id, account_id, credit_fils, debit_fils, 'Reopen: ' || memo from journal_lines where entry_id = c.entry_id;
  update year_closings set status = 'reopened', reopen_entry_id = e, reopened_by = auth.uid(), reopened_at = now() where id = c.id;
  select max(year_end) into prev from year_closings where branch_id = c.branch_id and status = 'closed';
  update branches set lock_date = prev where id = c.branch_id and lock_date >= c.year_end;
  -- the company-wide lock can only cover years that every branch has closed
  update company_settings set lock_date = (select case when bool_or(m is null) then null else min(m) end from (select (select max(y.year_end) from year_closings y where y.branch_id = br.id and y.status = 'closed') m
                                                                 from branches br where br.active) x), updated_at = now()
   where lock_date >= c.year_end;
end $$;

-- =====================================================================
-- Security, audit, grants for the new tables
-- =====================================================================
alter table fixed_assets enable row level security;
alter table asset_depreciation enable row level security;
alter table recurring_templates enable row level security;
alter table bank_reconciliations enable row level security;
alter table bank_cleared enable row level security;
alter table year_closings enable row level security;

create policy fa_read  on fixed_assets for select to authenticated using (can_read_branch(branch_id));
create policy fa_upd   on fixed_assets for update to authenticated using (is_branch_manager(branch_id)) with check (is_branch_manager(branch_id));
create policy ad_read  on asset_depreciation for select to authenticated
  using (exists (select 1 from fixed_assets a where a.id = asset_id and can_read_branch(a.branch_id)));
create policy rt_read  on recurring_templates for select to authenticated using (can_read_branch(branch_id));
create policy rt_write on recurring_templates for all to authenticated using (is_branch_manager(branch_id)) with check (is_branch_manager(branch_id));
create policy br_read  on bank_reconciliations for select to authenticated using (can_read_branch(branch_id));
create policy bc_read  on bank_cleared for select to authenticated
  using (exists (select 1 from bank_reconciliations r where r.id = recon_id and can_read_branch(r.branch_id)));
create policy yc_read  on year_closings for select to authenticated using (can_read_branch(branch_id));

do $$ declare t text; begin
  foreach t in array array['fixed_assets','recurring_templates','bank_reconciliations','year_closings'] loop
    execute format('create trigger trg_audit after insert or update or delete on %I for each row execute function audit_row()', t);
  end loop;
end $$;
