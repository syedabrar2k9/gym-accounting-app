-- =====================================================================
-- Ledgerbook Multi-Branch · 001 Core: settings, branches, people, roles
-- Target: Supabase (Postgres 15+). Money is stored in whole fils (bigint):
-- AED 12.50 = 1250. Rates are stored in basis points: 5% = 500.
-- =====================================================================

-- gen_random_uuid() is built into Postgres 13+; no extension needed.

-- ---------- enums ----------
create type app_role as enum ('owner','finance','branch_manager','front_desk','viewer');
create type account_type as enum ('asset','liability','equity','income','expense');
create type vat_code as enum ('S','Z','E','O');           -- standard, zero-rated, exempt, out of scope
create type income_recognition as enum ('when_paid','spread');
create type commission_rule as enum ('progressive','flat_tier');
create type commission_base as enum ('received','delivered');

-- ---------- company settings (one row) ----------
create table company_settings (
  id                    boolean primary key default true check (id),   -- forces a single row
  company_name          text not null default '',
  company_details       text not null default '',
  currency              text not null default 'AED',
  vat_registered        boolean not null default true,
  trn                   text,
  vat_rate_bp           integer not null default 500 check (vat_rate_bp between 0 and 10000),
  default_vat_inclusive boolean not null default true,
  default_recognition   income_recognition not null default 'spread',
  spread_min_months     integer not null default 3,      -- plans this long or longer are spread
  freeze_max_days_year  integer not null default 30,
  expiring_days_ahead   integer not null default 14,
  front_desk_discount_limit_bp integer not null default 1000, -- 10%; above needs branch manager
  refund_needs_approval boolean not null default true,
  cash_close_required   boolean not null default true,
  lock_date             date,                              -- nothing on/before this date can post
  updated_at            timestamptz not null default now()
);
insert into company_settings default values;

-- ---------- branches ----------
create table branches (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique check (code ~ '^[A-Z0-9]{2,6}$'),  -- DXB, SHJ
  name        text not null,
  address     text not null default '',
  phone       text not null default '',
  trn         text,                                -- only if the branch registers separately
  vat_applies boolean,                             -- null = follow company
  lock_date   date,                                -- optional extra lock for one branch
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

-- ---------- people ----------
-- One profile per login (Supabase auth.users). Each branch has its own logins.
create table profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  full_name   text not null default '',
  username    text unique,
  phone       text,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

-- Company-wide roles: owner and finance see every branch.
create table company_roles (
  user_id uuid primary key references profiles(id) on delete cascade,
  role    app_role not null check (role in ('owner','finance'))
);

-- Branch roles: a branch login sees only the branches listed here.
create table branch_roles (
  user_id   uuid not null references profiles(id) on delete cascade,
  branch_id uuid not null references branches(id) on delete cascade,
  role      app_role not null check (role in ('branch_manager','front_desk','viewer')),
  primary key (user_id, branch_id)
);

-- ---------- contacts ----------
create table customers (               -- gym members are customers
  id              uuid primary key default gen_random_uuid(),
  member_no       text unique,
  name            text not null,
  phone           text,
  email           text,
  emirates_id     text,
  trn             text,
  address         text not null default '',
  home_branch_id  uuid references branches(id),
  crm_member_id   text unique,           -- link to the gym CRM record
  active          boolean not null default true,
  created_at      timestamptz not null default now()
);

create table vendors (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  phone       text,
  email       text,
  trn         text,
  address     text not null default '',
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);
