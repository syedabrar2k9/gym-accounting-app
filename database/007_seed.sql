-- =====================================================================
-- Ledgerbook Multi-Branch · 007 Starting data
-- Ledgerbook2027's default chart + gym and multi-branch accounts.
-- =====================================================================

insert into accounts (code, name, type, system_key) values
  ('1100','Accounts Receivable','asset','receivable'),
  ('1200','Inventory','asset',null),
  ('1300','VAT Input (Recoverable)','asset','vat_input'),
  ('1500','Equipment and Furniture','asset',null),
  ('1600','Due from other branches','asset','due_from_branches'),
  ('2010','Accounts Payable','liability','payable'),
  ('2100','Loans Payable','liability',null),
  ('2200','VAT Output (Payable)','liability','vat_output'),
  ('2300','Membership fees received in advance','liability','deferred_income'),
  ('2400','Commissions payable','liability','commission_payable'),
  ('2600','Due to other branches','liability','due_to_branches'),
  ('3010','Owner''s Capital','equity',null),
  ('3020','Owner''s Drawings','equity',null),
  ('3030','Retained Earnings','equity','retained_earnings'),
  ('4010','Sales Revenue','income',null),
  ('4020','Service Revenue','income',null),
  ('4030','Membership fees','income',null),
  ('4040','Personal training','income',null),
  ('4050','Day passes and classes','income',null),
  ('4060','Merchandise and supplements','income',null),
  ('4900','Other Income','income',null),
  ('5010','Cost of Goods Sold','expense',null),
  ('5100','Salaries and Wages','expense',null),
  ('5110','Rent','expense',null),
  ('5120','Utilities','expense',null),
  ('5130','Office Supplies','expense',null),
  ('5140','Transport and Fuel','expense',null),
  ('5150','Marketing','expense',null),
  ('5160','Professional Fees','expense',null),
  ('5170','Bank Charges and card fees','expense',null),
  ('5180','Trainer commissions','expense','commission_expense'),
  ('5190','Equipment maintenance','expense',null),
  ('5900','Miscellaneous Expense','expense',null);

-- Owner adds a branch: creates its cash and bank accounts and number series.
create or replace function add_branch(p_code text, p_name text, p_address text default '', p_phone text default '')
returns uuid language plpgsql security definer set search_path = public as $$
declare b uuid;
begin
  if not is_owner() and auth.uid() is not null then raise exception 'Only the owner can add branches.'; end if;
  insert into branches (code, name, address, phone) values (upper(p_code), p_name, p_address, p_phone) returning id into b;
  insert into accounts (code, name, type, branch_id, is_cash) values
    ('1010-' || upper(p_code), 'Cash in Hand: ' || p_name, 'asset', b, true),
    ('1020-' || upper(p_code), 'Bank Account: ' || p_name, 'asset', b, true),
    ('1030-' || upper(p_code), 'Card clearing: ' || p_name, 'asset', b, true);
  return b;
end $$;

-- Owner creates a login for a branch (the auth user is created first in
-- Supabase Auth; this links it to a branch and role).
create or replace function assign_branch_login(p_user uuid, p_full_name text, p_username text, p_branch uuid, p_role app_role)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_owner() and auth.uid() is not null then raise exception 'Only the owner can create logins.'; end if;
  insert into profiles (id, full_name, username) values (p_user, p_full_name, p_username)
  on conflict (id) do update set full_name = excluded.full_name, username = excluded.username;
  insert into branch_roles (user_id, branch_id, role) values (p_user, p_branch, p_role)
  on conflict (user_id, branch_id) do update set role = excluded.role;
end $$;
