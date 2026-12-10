-- =====================================================================
-- Ledgerbook Multi-Branch · 014 App gateway
-- The app's screens keep their own SQL. The browser sends one of the app's
-- known statements plus its values; app_query runs it AS THE SIGNED-IN USER,
-- so row-level security still decides what each login can see and change.
-- Only statements registered in app_sql can run (no free SQL from browsers).
-- Values are inserted as quoted literals, never as SQL.
-- =====================================================================
create table if not exists app_sql (
  hash     text primary key,          -- md5 of the exact statement text
  sql      text not null,
  added_at timestamptz not null default now()
);
alter table app_sql enable row level security;   -- no policies: nobody reads it through the API

create or replace function _app_sql_known(p_hash text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from app_sql where hash = p_hash)
$$;
revoke execute on function _app_sql_known(text) from public, anon;
grant execute on function _app_sql_known(text) to authenticated;

create or replace function _app_literal(v jsonb) returns text
language sql immutable set search_path = public as $$
  select case jsonb_typeof(v)
    when 'null'   then 'NULL'
    when 'string' then quote_literal(v #>> '{}')
    when 'array'  then quote_literal(coalesce((select array_agg(e #>> '{}' order by o) from jsonb_array_elements(v) with ordinality x(e, o)), '{}'::text[])::text)
    else quote_literal(v #>> '{}')
  end
$$;

create or replace function app_query(p_sql text, p_params jsonb default '[]'::jsonb) returns jsonb
language plpgsql security invoker set search_path = public as $$
declare s text := ''; rest text := p_sql; pos int; tok text; res jsonb; head text;
begin
  if auth.uid() is null then raise exception 'Please sign in.'; end if;
  if not _app_sql_known(md5(p_sql)) then raise exception 'This action is not allowed (unknown statement).'; end if;
  -- one pass, left to right: each $n becomes the quoted value; inserted values are never scanned again
  loop
    pos := regexp_instr(rest, '\$[0-9]+');
    exit when pos = 0;
    tok := regexp_substr(rest, '\$[0-9]+');
    s := s || left(rest, pos - 1) || _app_literal(p_params -> (substr(tok, 2)::int - 1));
    rest := substr(rest, pos + length(tok));
  end loop;
  s := s || rest;
  head := lower(ltrim(s, E' \t\r\n('));
  if head like 'select%' or (head like 'with%' and s !~* '\m(insert|update|delete)\M') then
    execute 'select coalesce(jsonb_agg(to_jsonb(t)), ''[]''::jsonb) from (' || s || ') t' into res;
  elsif s ~* '\mreturning\M' then
    execute 'with t as (' || s || ') select coalesce(jsonb_agg(to_jsonb(t)), ''[]''::jsonb) from t' into res;
  else
    execute s; res := '[]'::jsonb;
  end if;
  return res;
end $$;
revoke execute on function app_query(text, jsonb) from public, anon;
grant execute on function app_query(text, jsonb) to authenticated;

-- Owner backup: every table of the app as JSON (owner only).
create or replace function export_backup() returns jsonb
language plpgsql security definer set search_path = public as $$
declare t text; out jsonb := '{}'::jsonb; rows jsonb;
begin
  if not is_owner() then raise exception 'Only the owner can back up.'; end if;
  for t in select table_name from information_schema.tables where table_schema = 'public' and table_type = 'BASE TABLE' and table_name <> 'app_sql' order by 1 loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x', t) into rows;
    out := out || jsonb_build_object('public.' || t, rows);
  end loop;
  return jsonb_build_object('app','ledgerbook-multibranch','format',1,'live',true,'created_at',now(),'tables',out);
end $$;
revoke execute on function export_backup() from public, anon;
grant execute on function export_backup() to authenticated;

-- Logins list for the Owner's Settings screen (emails live in auth.users).
create or replace function staff_logins() returns table (user_id uuid, email text, full_name text, branch_code text, role text, active boolean, last_sign_in timestamptz)
language sql stable security definer set search_path = public as $$
  select u.id, u.email::text, p.full_name, b.code, coalesce(cr.role::text, br.role::text), p.active, u.last_sign_in_at
    from auth.users u join profiles p on p.id = u.id
    left join company_roles cr on cr.user_id = u.id
    left join branch_roles br on br.user_id = u.id
    left join branches b on b.id = br.branch_id
   where is_owner()
   order by 4 nulls first, 3
$$;
revoke execute on function staff_logins() from public, anon;
grant execute on function staff_logins() to authenticated;
