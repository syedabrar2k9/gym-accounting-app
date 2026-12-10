-- =====================================================================
-- Ledgerbook Multi-Branch · 003 Gym: memberships, trainers, commissions,
-- income spreading, cash close, approvals
-- =====================================================================

-- ---------- membership types (per branch) ----------
create table membership_types (
  id                uuid primary key default gen_random_uuid(),
  branch_id         uuid not null references branches(id),
  name              text not null,                  -- Monthly, 3 months, Annual, PT 10 sessions
  kind              text not null default 'membership' check (kind in ('membership','pt','class_pack','day_pass','other')),
  duration_months   integer not null default 0 check (duration_months >= 0),
  duration_days     integer not null default 0 check (duration_days >= 0),
  sessions          integer,                        -- PT / class packs
  price_fils        bigint not null default 0,
  vat_code          vat_code not null default 'S',
  income_account_id uuid not null references accounts(id),
  recognition       income_recognition,             -- null = company rule (spread if >= spread_min_months)
  active            boolean not null default true,
  unique (branch_id, name)
);

alter table document_lines
  add constraint document_lines_mtype_fk foreign key (membership_type_id) references membership_types(id);

-- End date from start date + duration (start + 1 month - 1 day).
create or replace function membership_end_date(p_type uuid, p_start date) returns date
language sql stable as $$
  select (p_start + make_interval(months => t.duration_months, days => t.duration_days) - interval '1 day')::date
  from membership_types t where t.id = p_type
$$;

create or replace function fill_membership_dates() returns trigger language plpgsql as $$
begin
  if new.membership_type_id is not null then
    new.membership_start := coalesce(new.membership_start, (select doc_date from documents where id = new.document_id));
    new.membership_end   := coalesce(new.membership_end, membership_end_date(new.membership_type_id, new.membership_start));
  end if;
  return new;
end $$;
create trigger trg_aa_membership_dates before insert or update on document_lines
  for each row execute function fill_membership_dates();   -- 'aa' runs before VAT calc

-- Should this line's income be spread?
create or replace function line_is_spread(p_line document_lines) returns boolean
language sql stable as $$
  select p_line.membership_type_id is not null
     and p_line.membership_start is not null and p_line.membership_end is not null
     and case coalesce(t.recognition,
                       case when t.duration_months >= s.spread_min_months then s.default_recognition
                            else 'when_paid'::income_recognition end)
           when 'spread' then true else false end
  from membership_types t, company_settings s where t.id = p_line.membership_type_id
$$;

-- ---------- memberships (one per sold membership line) ----------
create table memberships (
  id                 uuid primary key default gen_random_uuid(),
  customer_id        uuid not null references customers(id),
  branch_id          uuid not null references branches(id),
  membership_type_id uuid not null references membership_types(id),
  source_line_id     uuid unique references document_lines(id),
  start_date         date not null,
  end_date           date not null,
  sessions_total     integer,
  status             text not null default 'active' check (status in ('active','frozen','expired','cancelled')),
  created_at         timestamptz not null default now()
);
create index on memberships (branch_id, end_date);

create table membership_freezes (
  id            uuid primary key default gen_random_uuid(),
  membership_id uuid not null references memberships(id) on delete cascade,
  from_date     date not null,
  to_date       date not null check (to_date >= from_date),
  days          integer generated always as (to_date - from_date + 1) stored,
  approved_by   uuid references profiles(id),
  created_at    timestamptz not null default now()
);

-- A freeze moves the end date and respects the yearly cap.
create or replace function apply_freeze() returns trigger language plpgsql as $$
declare used integer; cap integer;
begin
  select freeze_max_days_year into cap from company_settings;
  select coalesce(sum(days),0) into used from membership_freezes
   where membership_id = new.membership_id
     and from_date >= (new.from_date - interval '1 year')::date;
  if used + (new.to_date - new.from_date + 1) > cap then
    raise exception 'Freeze limit is % days a year; % already used.', cap, used;
  end if;
  update memberships set end_date = end_date + (new.to_date - new.from_date + 1)
   where id = new.membership_id;
  return new;
end $$;
create trigger trg_apply_freeze before insert on membership_freezes
  for each row execute function apply_freeze();

-- ---------- trainers ----------
create table trainers (
  id          uuid primary key default gen_random_uuid(),
  full_name   text not null,
  phone       text,
  id_number   text,
  start_date  date,
  active      boolean not null default true,
  profile_id  uuid references profiles(id),       -- if the trainer has a login
  created_at  timestamptz not null default now()
);

create table commission_plans (
  id         uuid primary key default gen_random_uuid(),
  branch_id  uuid not null references branches(id),
  name       text not null,
  rule       commission_rule not null default 'progressive',
  base       commission_base not null default 'received',
  active     boolean not null default true,
  unique (branch_id, name)
);

-- Brackets: from_fils inclusive, to_fils exclusive (null = no upper limit).
create table commission_brackets (
  plan_id    uuid not null references commission_plans(id) on delete cascade,
  from_fils  bigint not null check (from_fils >= 0),
  to_fils    bigint check (to_fils is null or to_fils > from_fils),
  rate_bp    integer not null check (rate_bp between 0 and 10000),
  primary key (plan_id, from_fils)
);

-- Trainer assigned to a branch, with the plan used in that branch.
create table trainer_branches (
  trainer_id uuid not null references trainers(id) on delete cascade,
  branch_id  uuid not null references branches(id) on delete cascade,
  plan_id    uuid references commission_plans(id),
  active     boolean not null default true,
  primary key (trainer_id, branch_id)
);

alter table document_lines
  add constraint document_lines_trainer_fk foreign key (trainer_id) references trainers(id);

-- Only active trainers assigned to the document's branch can be chosen.
create or replace function check_line_trainer() returns trigger language plpgsql as $$
begin
  if new.trainer_id is not null and not exists (
       select 1 from trainer_branches tb join trainers t on t.id = tb.trainer_id
        join documents d on d.id = new.document_id
       where tb.trainer_id = new.trainer_id and tb.branch_id = d.branch_id and tb.active and t.active) then
    raise exception 'This trainer is not assigned to this branch.';
  end if;
  return new;
end $$;
create trigger trg_line_trainer before insert or update on document_lines
  for each row execute function check_line_trainer();

-- PT sessions delivered (filled by the CRM later; used when base = delivered).
create table pt_sessions (
  id            uuid primary key default gen_random_uuid(),
  branch_id     uuid not null references branches(id),
  trainer_id    uuid not null references trainers(id),
  customer_id   uuid not null references customers(id),
  membership_id uuid references memberships(id),
  session_date  date not null,
  value_fils    bigint not null default 0,          -- package price / sessions
  created_at    timestamptz not null default now()
);

-- Commission for an amount under a plan. Both rules supported.
create or replace function calc_commission(p_plan uuid, p_revenue bigint) returns bigint
language plpgsql stable as $$
declare r commission_rule; total numeric := 0; b record; top_rate integer := 0;
begin
  select rule into r from commission_plans where id = p_plan;
  if p_revenue <= 0 then return 0; end if;
  for b in select * from commission_brackets where plan_id = p_plan order by from_fils loop
    if p_revenue > b.from_fils then
      top_rate := b.rate_bp;
      total := total + (least(p_revenue, coalesce(b.to_fils, p_revenue)) - b.from_fils) * b.rate_bp / 10000.0;
    end if;
  end loop;
  if r = 'flat_tier' then return round(p_revenue * top_rate / 10000.0)::bigint; end if;
  return round(total)::bigint;
end $$;

create table commission_runs (
  id          uuid primary key default gen_random_uuid(),
  branch_id   uuid not null references branches(id),
  period      date not null check (extract(day from period) = 1),   -- first day of month
  status      text not null default 'draft' check (status in ('draft','approved','posted')),
  entry_id    uuid references journal_entries(id),
  approved_by uuid references profiles(id),
  created_at  timestamptz not null default now(),
  unique (branch_id, period)
);

create table commission_run_lines (
  run_id         uuid not null references commission_runs(id) on delete cascade,
  trainer_id     uuid not null references trainers(id),
  plan_id        uuid references commission_plans(id),
  revenue_fils   bigint not null default 0,
  clawback_fils  bigint not null default 0,          -- refunds/credit notes this month
  commission_fils bigint not null default 0,
  primary key (run_id, trainer_id)
);

-- ---------- spread income (deferred revenue schedule) ----------
create table revenue_schedule (
  id          bigserial primary key,
  line_id     uuid not null references document_lines(id),
  branch_id   uuid not null references branches(id),
  account_id  uuid not null references accounts(id),   -- income account to recognise into
  month       date not null check (extract(day from month) = 1),
  amount_fils bigint not null,
  entry_id    uuid references journal_entries(id),
  unique (line_id, month)
);

-- ---------- daily cash close ----------
create table cash_closes (
  id            uuid primary key default gen_random_uuid(),
  branch_id     uuid not null references branches(id),
  close_date    date not null,
  account_id    uuid not null references accounts(id),
  expected_fils bigint not null,
  counted_fils  bigint not null,
  variance_fils bigint generated always as (counted_fils - expected_fils) stored,
  note          text not null default '',
  closed_by     uuid references profiles(id) default auth.uid(),
  reviewed_by   uuid references profiles(id),
  created_at    timestamptz not null default now(),
  unique (branch_id, close_date, account_id)
);

-- ---------- approvals (discounts over limit, refunds) ----------
create table approval_requests (
  id           uuid primary key default gen_random_uuid(),
  document_id  uuid not null references documents(id) on delete cascade,
  kind         text not null check (kind in ('discount','refund','void','freeze')),
  reason       text not null default '',
  status       text not null default 'pending' check (status in ('pending','approved','rejected')),
  requested_by uuid references profiles(id) default auth.uid(),
  decided_by   uuid references profiles(id),
  decided_at   timestamptz,
  created_at   timestamptz not null default now()
);
