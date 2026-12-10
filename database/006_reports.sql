-- =====================================================================
-- Ledgerbook Multi-Branch · 006 Reports
-- All report functions run with the caller's rights, so a branch login
-- only ever sums its own branch. p_branches = null means every branch
-- the caller can see (the Owner's "All branches").
-- In combined reports (more than one branch) the two inter-branch
-- accounts are netted into one line, which should be zero.
-- =====================================================================

create or replace function _branch_filter(p_branches uuid[]) returns uuid[]
language sql stable as $$
  select coalesce(p_branches, array(select my_branch_ids()))
$$;

create or replace function _is_combined(p_branches uuid[]) returns boolean
language sql stable as $$ select coalesce(array_length(_branch_filter(p_branches), 1), 0) > 1 $$;

-- Ledger lines in scope, with inter-branch accounts merged when combined.
create or replace function report_lines(p_branches uuid[], p_from date, p_to date, p_skip_closing boolean default false)
returns table (account_id uuid, code text, name text, type account_type, debit bigint, credit bigint)
language sql stable as $$
  with scope as (
    select l.*, a.system_key from journal_lines l
      join journal_entries e on e.id = l.entry_id
      join accounts a on a.id = l.account_id
     where l.branch_id = any(_branch_filter(p_branches))
       and (p_from is null or e.entry_date >= p_from)
       and (p_to is null or e.entry_date <= p_to)
       and not (p_skip_closing and e.is_closing))
  select case when _is_combined(p_branches) and s.system_key in ('due_from_branches','due_to_branches')
              then sys_account('due_from_branches') else s.account_id end,
         min(a.code), min(case when _is_combined(p_branches) and s.system_key in ('due_from_branches','due_to_branches')
                               then 'Inter-branch balances (net)' else a.name end),
         min(a.type)::account_type, sum(s.debit_fils)::bigint, sum(s.credit_fils)::bigint
    from scope s join accounts a on a.id = case when _is_combined(p_branches) and s.system_key in ('due_from_branches','due_to_branches')
                                               then sys_account('due_from_branches') else s.account_id end
   group by 1
$$;

create or replace function trial_balance(p_branches uuid[] default null, p_as_of date default current_date)
returns table (code text, name text, type account_type, debit_fils bigint, credit_fils bigint)
language sql stable as $$
  select code, name, type,
         greatest(debit - credit, 0), greatest(credit - debit, 0)
    from report_lines(p_branches, null, p_as_of)
   where debit <> credit
   order by code
$$;

create or replace function profit_and_loss(p_branches uuid[] default null, p_from date default date_trunc('year', current_date)::date, p_to date default current_date)
returns table (section text, code text, name text, amount_fils bigint)
language sql stable as $$
  select case type when 'income' then 'Income' else 'Expenses' end, code, name,
         case type when 'income' then credit - debit else debit - credit end
    from report_lines(p_branches, p_from, p_to, true)
   where type in ('income','expense') and debit <> credit
  union all
  select 'Net profit', null, 'Net profit',
         coalesce(sum(case type when 'income' then credit - debit else -(debit - credit) end), 0)::bigint
    from report_lines(p_branches, p_from, p_to, true) where type in ('income','expense')
  order by 1 desc, 2
$$;

create or replace function balance_sheet(p_branches uuid[] default null, p_as_of date default current_date)
returns table (section text, code text, name text, amount_fils bigint)
language sql stable as $$
  select initcap(type::text), code, name,
         case when type = 'asset' then debit - credit else credit - debit end
    from report_lines(p_branches, null, p_as_of)
   where type in ('asset','liability','equity') and debit <> credit
  union all
  select 'Equity', '3999', 'Profit to date (not yet closed)',
         coalesce(sum(credit - debit), 0)::bigint
    from report_lines(p_branches, null, p_as_of) where type in ('income','expense')
  order by 1, 2
$$;

-- Branch comparison, month by month.
create or replace function branch_comparison(p_from date, p_to date)
returns table (branch_code text, branch_name text, month date, income_fils bigint, expense_fils bigint, profit_fils bigint)
language sql stable as $$
  select b.code, b.name, date_trunc('month', e.entry_date)::date,
         sum(case when a.type = 'income'  then l.credit_fils - l.debit_fils else 0 end)::bigint,
         sum(case when a.type = 'expense' then l.debit_fils - l.credit_fils else 0 end)::bigint,
         sum(case when a.type = 'income' then l.credit_fils - l.debit_fils
                  when a.type = 'expense' then -(l.debit_fils - l.credit_fils) else 0 end)::bigint
    from journal_lines l join journal_entries e on e.id = l.entry_id
    join accounts a on a.id = l.account_id join branches b on b.id = l.branch_id
   where e.entry_date between p_from and p_to and not e.is_closing and a.type in ('income','expense')
   group by 1, 2, 3 order by 3, 1
$$;

-- Invoices with paid / part-paid / unpaid status.
create or replace view invoice_status with (security_invoker = true) as
select d.id, d.branch_id, d.number, d.doc_date, d.due_date, d.customer_id, d.party_name, d.total_fils,
       d.total_fils - doc_outstanding(d.id) as paid_fils, doc_outstanding(d.id) as outstanding_fils,
       case when doc_outstanding(d.id) <= 0 then 'paid'
            when doc_outstanding(d.id) < d.total_fils then 'part_paid'
            when d.due_date < current_date then 'overdue' else 'unpaid' end as pay_status,
       q.number as quotation_number
  from documents d left join documents q on q.id = d.quotation_id
 where d.doc_type = 'invoice' and d.status = 'posted';

-- Memberships ending soon (default from settings: 14 days).
create or replace function expiring_memberships(p_days integer default null)
returns table (branch_code text, member text, phone text, membership text, end_date date, days_left integer)
language sql stable as $$
  select b.code, c.name, c.phone, t.name, m.end_date, m.end_date - current_date
    from memberships m join customers c on c.id = m.customer_id
    join membership_types t on t.id = m.membership_type_id join branches b on b.id = m.branch_id
   where m.status in ('active','frozen')
     and m.end_date between current_date and current_date + coalesce(p_days, (select expiring_days_ahead from company_settings))
   order by m.end_date
$$;

-- Expected cash for the daily close (balance of the cash account at end of day).
create or replace function cash_expected(p_branch uuid, p_account uuid, p_date date) returns bigint
language sql stable as $$
  select coalesce(sum(l.debit_fils - l.credit_fils), 0)::bigint
    from journal_lines l join journal_entries e on e.id = l.entry_id
   where l.branch_id = p_branch and l.account_id = p_account and e.entry_date <= p_date
$$;

-- Branch dashboard for one month.
create or replace function branch_dashboard(p_branch uuid, p_month date default current_date)
returns table (revenue_fils bigint, expense_fils bigint, profit_fils bigint, active_members bigint,
               renewals bigint, expiring_14d bigint, pt_revenue_fils bigint)
language sql stable as $$
  with m as (select date_trunc('month', p_month)::date m1, (date_trunc('month', p_month) + interval '1 month - 1 day')::date m2)
  select
    (select coalesce(sum(case when a.type='income' then l.credit_fils - l.debit_fils end),0) from journal_lines l
       join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id, m
      where l.branch_id = p_branch and e.entry_date between m.m1 and m.m2 and not e.is_closing)::bigint,
    (select coalesce(sum(case when a.type='expense' then l.debit_fils - l.credit_fils end),0) from journal_lines l
       join journal_entries e on e.id = l.entry_id join accounts a on a.id = l.account_id, m
      where l.branch_id = p_branch and e.entry_date between m.m1 and m.m2 and not e.is_closing)::bigint,
    null::bigint,
    (select count(distinct customer_id) from memberships, m where branch_id = p_branch and status = 'active' and m.m2 between start_date and end_date),
    (select count(*) from memberships ms, m where ms.branch_id = p_branch and ms.start_date between m.m1 and m.m2
        and exists (select 1 from memberships p where p.customer_id = ms.customer_id and p.id <> ms.id and p.end_date < ms.start_date)),
    (select count(*) from memberships where branch_id = p_branch and status = 'active'
        and end_date between current_date and current_date + 14),
    (select coalesce(sum(l.net_fils),0) from document_lines l join documents d on d.id = l.document_id, m
      where d.branch_id = p_branch and d.status = 'posted' and d.doc_type in ('invoice','receipt')
        and l.trainer_id is not null and d.doc_date between m.m1 and m.m2)::bigint
$$;

create or replace view branch_dashboard_v with (security_invoker = true) as
select b.id branch_id, b.code, b.name, d.*, d.revenue_fils - d.expense_fils as net_profit_fils
  from branches b cross join lateral branch_dashboard(b.id) d;
