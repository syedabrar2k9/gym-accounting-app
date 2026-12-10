-- =====================================================================
-- Ledgerbook Multi-Branch · 004 Security: who sees which branch
-- Row-level security means a Sharjah login cannot read Dubai rows,
-- even outside the app. Owner and Finance see every branch.
-- =====================================================================

create or replace function is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from company_roles where user_id = auth.uid() and role = 'owner')
$$;

create or replace function is_company_wide() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from company_roles where user_id = auth.uid())
$$;

create or replace function branch_role(p_branch uuid) returns app_role
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select role from company_roles where user_id = auth.uid()),
    (select role from branch_roles where user_id = auth.uid() and branch_id = p_branch))
$$;

create or replace function can_read_branch(p_branch uuid) returns boolean
language sql stable as $$ select coalesce(branch_role(p_branch) is not null, false) $$;

create or replace function can_write_branch(p_branch uuid) returns boolean
language sql stable as $$
  select coalesce(branch_role(p_branch) in ('owner','finance','branch_manager','front_desk'), false)
$$;

create or replace function is_branch_manager(p_branch uuid) returns boolean
language sql stable as $$
  select coalesce(branch_role(p_branch) in ('owner','finance','branch_manager'), false)
$$;

create or replace function my_branch_ids() returns setof uuid
language sql stable security definer set search_path = public as $$
  select id from branches where is_company_wide()
  union select branch_id from branch_roles where user_id = auth.uid()
$$;

-- ---------- audit trail ----------
create table audit_log (
  id         bigserial primary key,
  at         timestamptz not null default now(),
  user_id    uuid default auth.uid(),
  branch_id  uuid,
  table_name text not null,
  row_id     text,
  action     text not null,
  old_data   jsonb,
  new_data   jsonb
);
create index on audit_log (branch_id, at);

create or replace function audit_row() returns trigger
language plpgsql security definer set search_path = public as $$
declare r jsonb := to_jsonb(coalesce(new, old));
begin
  insert into audit_log (branch_id, table_name, row_id, action, old_data, new_data)
  values (nullif(coalesce(r->>'branch_id', ''), '')::uuid, tg_table_name, coalesce(r->>'id', r->>'user_id'),
          tg_op, case when tg_op <> 'INSERT' then to_jsonb(old) end,
                 case when tg_op <> 'DELETE' then to_jsonb(new) end);
  return null;
end $$;

do $$ declare t text; begin
  foreach t in array array['company_settings','branches','company_roles','branch_roles','accounts',
    'customers','vendors','documents','document_lines','allocations','membership_types','memberships',
    'membership_freezes','trainers','trainer_branches','commission_plans','commission_brackets',
    'commission_runs','cash_closes','approval_requests'] loop
    execute format('create trigger trg_audit after insert or update or delete on %I
                    for each row execute function audit_row()', t);
  end loop;
end $$;

-- ---------- row-level security ----------
do $$ declare t text; begin
  foreach t in array array['company_settings','branches','profiles','company_roles','branch_roles',
    'accounts','customers','vendors','doc_sequences','documents','document_lines','allocations',
    'journal_entries','journal_lines','membership_types','memberships','membership_freezes',
    'trainers','commission_plans','commission_brackets','trainer_branches','pt_sessions',
    'commission_runs','commission_run_lines','revenue_schedule','cash_closes','approval_requests','audit_log'] loop
    execute format('alter table %I enable row level security', t);
  end loop;
end $$;

-- settings: everyone signed in reads; owner changes
create policy settings_read  on company_settings for select to authenticated using (true);
create policy settings_write on company_settings for update to authenticated using (is_owner());

-- branches
create policy branches_read  on branches for select to authenticated using (can_read_branch(id));
create policy branches_write on branches for all    to authenticated using (is_owner()) with check (is_owner());

-- logins and roles: owner manages; people see themselves
create policy profiles_read  on profiles for select to authenticated using (id = auth.uid() or is_company_wide()
  or exists (select 1 from branch_roles br where br.user_id = profiles.id and is_branch_manager(br.branch_id)));
create policy profiles_write on profiles for all to authenticated using (is_owner() or id = auth.uid())
  with check (is_owner() or id = auth.uid());
create policy croles_read  on company_roles for select to authenticated using (user_id = auth.uid() or is_owner());
create policy croles_write on company_roles for all    to authenticated using (is_owner()) with check (is_owner());
create policy broles_read  on branch_roles for select to authenticated using (user_id = auth.uid() or is_branch_manager(branch_id));
create policy broles_write on branch_roles for all    to authenticated using (is_owner()) with check (is_owner());

-- chart of accounts: shared accounts visible to all; branch cash/bank only to that branch
create policy accounts_read  on accounts for select to authenticated using (branch_id is null or can_read_branch(branch_id));
create policy accounts_write on accounts for all    to authenticated using (is_company_wide()) with check (is_company_wide());

-- contacts are shared across branches (one member, many branches)
create policy customers_read  on customers for select to authenticated using (exists (select 1 from my_branch_ids()));
create policy customers_ins   on customers for insert to authenticated with check (exists (select 1 from my_branch_ids() b where can_write_branch(b)));
create policy customers_upd   on customers for update to authenticated using (exists (select 1 from my_branch_ids() b where can_write_branch(b)));
create policy customers_del   on customers for delete to authenticated using (is_owner());
create policy vendors_read    on vendors for select to authenticated using (exists (select 1 from my_branch_ids()));
create policy vendors_write   on vendors for all to authenticated using (exists (select 1 from my_branch_ids() b where is_branch_manager(b)))
  with check (exists (select 1 from my_branch_ids() b where is_branch_manager(b)));

create policy seq_read on doc_sequences for select to authenticated using (can_read_branch(branch_id));

-- documents: drafts are edited directly; posting goes through post_document()
create policy docs_read on documents for select to authenticated
  using (can_read_branch(branch_id) or (counter_branch_id is not null and can_read_branch(counter_branch_id)));
create policy docs_ins on documents for insert to authenticated
  with check (can_write_branch(branch_id) and status = 'draft'
              and (doc_type not in ('journal','branch_transfer') or is_branch_manager(branch_id)));
create policy docs_upd on documents for update to authenticated
  using (can_write_branch(branch_id) and status in ('draft','pending_approval'))
  with check (can_write_branch(branch_id) and status in ('draft','pending_approval'));
create policy docs_del on documents for delete to authenticated
  using (can_write_branch(branch_id) and status = 'draft');

create policy lines_read on document_lines for select to authenticated
  using (exists (select 1 from documents d where d.id = document_id));
create policy lines_write on document_lines for all to authenticated
  using (exists (select 1 from documents d where d.id = document_id and can_write_branch(d.branch_id) and d.status = 'draft'))
  with check (exists (select 1 from documents d where d.id = document_id and can_write_branch(d.branch_id) and d.status = 'draft'));
create policy alloc_read on allocations for select to authenticated
  using (exists (select 1 from documents d where d.id = payment_doc_id));
create policy alloc_write on allocations for all to authenticated
  using (exists (select 1 from documents d where d.id = payment_doc_id and can_write_branch(d.branch_id) and d.status = 'draft'))
  with check (exists (select 1 from documents d where d.id = payment_doc_id and can_write_branch(d.branch_id) and d.status = 'draft'));

-- ledger: read only; written only by the posting functions
create policy jl_read on journal_lines for select to authenticated using (can_read_branch(branch_id));
create policy je_read on journal_entries for select to authenticated
  using (exists (select 1 from journal_lines l where l.entry_id = journal_entries.id and can_read_branch(l.branch_id)));

-- gym tables
create policy mt_read  on membership_types for select to authenticated using (can_read_branch(branch_id));
create policy mt_write on membership_types for all to authenticated using (is_branch_manager(branch_id)) with check (is_branch_manager(branch_id));
create policy ms_read  on memberships for select to authenticated using (can_read_branch(branch_id));
create policy ms_write on memberships for update to authenticated using (is_branch_manager(branch_id));
create policy mf_read  on membership_freezes for select to authenticated
  using (exists (select 1 from memberships m where m.id = membership_id));
create policy mf_write on membership_freezes for insert to authenticated
  with check (exists (select 1 from memberships m where m.id = membership_id and is_branch_manager(m.branch_id)));

create policy tr_read  on trainers for select to authenticated using (is_company_wide()
  or exists (select 1 from trainer_branches tb where tb.trainer_id = trainers.id and can_read_branch(tb.branch_id))
  or not exists (select 1 from trainer_branches tb where tb.trainer_id = trainers.id));
create policy tr_ins   on trainers for insert to authenticated with check (exists (select 1 from my_branch_ids() b where is_branch_manager(b)));
create policy tr_upd   on trainers for update to authenticated using (is_company_wide()
  or exists (select 1 from trainer_branches tb where tb.trainer_id = trainers.id and is_branch_manager(tb.branch_id)));
create policy tb_read  on trainer_branches for select to authenticated using (can_read_branch(branch_id));
create policy tb_write on trainer_branches for all to authenticated using (is_branch_manager(branch_id)) with check (is_branch_manager(branch_id));

create policy cp_read  on commission_plans for select to authenticated using (can_read_branch(branch_id));
create policy cp_write on commission_plans for all to authenticated using (is_owner()) with check (is_owner());
create policy cb_read  on commission_brackets for select to authenticated
  using (exists (select 1 from commission_plans p where p.id = plan_id));
create policy cb_write on commission_brackets for all to authenticated using (is_owner()) with check (is_owner());
create policy cr_read  on commission_runs for select to authenticated using (is_branch_manager(branch_id));
create policy crl_read on commission_run_lines for select to authenticated
  using (exists (select 1 from commission_runs r where r.id = run_id));

create policy pt_read  on pt_sessions for select to authenticated using (can_read_branch(branch_id));
create policy pt_write on pt_sessions for insert to authenticated with check (can_write_branch(branch_id));
create policy rs_read  on revenue_schedule for select to authenticated using (can_read_branch(branch_id));

create policy cc_read  on cash_closes for select to authenticated using (can_read_branch(branch_id));
create policy cc_ins   on cash_closes for insert to authenticated with check (can_write_branch(branch_id));
create policy cc_rev   on cash_closes for update to authenticated using (is_branch_manager(branch_id));

create policy ar_read  on approval_requests for select to authenticated
  using (exists (select 1 from documents d where d.id = document_id));
create policy ar_ins   on approval_requests for insert to authenticated
  with check (exists (select 1 from documents d where d.id = document_id and can_write_branch(d.branch_id)));
create policy ar_dec   on approval_requests for update to authenticated
  using (exists (select 1 from documents d where d.id = document_id and is_branch_manager(d.branch_id)));

create policy audit_read on audit_log for select to authenticated
  using (is_owner() or (branch_id is not null and is_branch_manager(branch_id)));
