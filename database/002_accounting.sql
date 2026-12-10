-- =====================================================================
-- Ledgerbook Multi-Branch · 002 Accounting: chart, documents, ledger
-- Rules enforced here, not in screens:
--   * every posted entry balances (debits = credits) for EACH branch in it
--   * posted entries are never edited or deleted; corrections are reversals
--   * nothing posts on or before the lock date
--   * document numbers come from a per-branch sequence (DXB-INV-0001)
-- =====================================================================

-- ---------- chart of accounts (shared by all branches) ----------
create table accounts (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  name        text not null,
  name_ar     text,
  type        account_type not null,
  branch_id   uuid references branches(id),     -- set for cash/bank accounts that belong to one branch
  is_cash     boolean not null default false,   -- cash or bank: can receive/pay money
  system_key  text unique,                      -- accounts the engine posts to automatically
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  check (not is_cash or type = 'asset')
);

-- ---------- documents (quotation, invoice, receipt, payment, bill, notes, journal, transfer) ----------
create type doc_type as enum ('quotation','invoice','receipt','payment','bill','credit_note','debit_note','journal','branch_transfer');
create type doc_status as enum ('draft','pending_approval','posted','void','converted');

create table doc_sequences (
  branch_id uuid not null references branches(id) on delete cascade,
  doc_type  doc_type not null,
  prefix    text not null,
  next_no   integer not null default 1,
  primary key (branch_id, doc_type)
);

create table documents (
  id               uuid primary key default gen_random_uuid(),
  branch_id        uuid not null references branches(id),
  doc_type         doc_type not null,
  number           text,                                  -- issued on posting (quotations: on save)
  doc_date         date not null default current_date,
  due_date         date,
  supply_date      date,
  status           doc_status not null default 'draft',
  customer_id      uuid references customers(id),
  vendor_id        uuid references vendors(id),
  party_name       text not null default '',             -- printed name (walk-in, etc.)
  party_trn        text,
  -- links in the chain: quotation -> invoice -> receipt; note -> invoice/bill
  quotation_id     uuid references documents(id),
  against_doc_id   uuid references documents(id),        -- credit note -> invoice, debit note -> bill
  -- money documents
  cash_account_id  uuid references accounts(id),         -- receipt/payment: cash or bank used; transfer: source
  counter_branch_id uuid references branches(id),        -- transfer: receiving branch
  counter_account_id uuid references accounts(id),       -- transfer: account in receiving branch
  payment_method   text check (payment_method in ('cash','card','bank_transfer','cheque','online')),
  -- VAT option on every document
  vat_applicable   boolean not null default true,
  vat_inclusive    boolean not null default true,
  place_of_supply  text not null default 'Dubai',
  -- totals (filled by trigger from lines)
  net_fils         bigint not null default 0,
  vat_fils         bigint not null default 0,
  total_fils       bigint not null default 0,
  discount_bp      integer not null default 0,           -- for the approval rule
  notes            text not null default '',
  posted_entry_id  uuid,                                  -- set when posted
  created_by       uuid references profiles(id) default auth.uid(),
  approved_by      uuid references profiles(id),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (branch_id, doc_type, number),
  check (doc_type <> 'branch_transfer' or (counter_branch_id is not null and counter_branch_id <> branch_id))
);
create index on documents (branch_id, doc_type, doc_date);
create index on documents (customer_id);

create table document_lines (
  id                 uuid primary key default gen_random_uuid(),
  document_id        uuid not null references documents(id) on delete cascade,
  line_no            integer not null default 1,
  description        text not null default '',
  qty                numeric(12,3) not null default 1 check (qty >= 0),
  unit_price_fils    bigint not null default 0,
  discount_fils      bigint not null default 0 check (discount_fils >= 0),
  vat_code           vat_code not null default 'S',
  vat_rate_bp        integer not null default 500,
  account_id         uuid references accounts(id),      -- income (sales) or expense (purchases); journal: any
  -- journal / transfer lines
  line_branch_id     uuid references branches(id),       -- journal lines may name another branch
  debit_fils         bigint not null default 0 check (debit_fils >= 0),
  credit_fils        bigint not null default 0 check (credit_fils >= 0),
  -- gym fields (shown on receipts, invoices, quotations)
  membership_type_id uuid,                                -- fk added in 003
  membership_start   date,
  membership_end     date,
  trainer_id         uuid,                                -- fk added in 003
  -- computed by trigger
  net_fils           bigint not null default 0,
  vat_fils           bigint not null default 0,
  check (membership_end is null or membership_start is null or membership_end >= membership_start)
);
create index on document_lines (document_id);

-- receipt pays invoice(s); payment pays bill(s)
create table allocations (
  id          uuid primary key default gen_random_uuid(),
  payment_doc_id uuid not null references documents(id) on delete cascade,  -- receipt or payment
  target_doc_id  uuid not null references documents(id),                    -- invoice or bill
  amount_fils bigint not null check (amount_fils > 0),
  unique (payment_doc_id, target_doc_id)
);

-- ---------- ledger (posted, immutable) ----------
create table journal_entries (
  id            uuid primary key default gen_random_uuid(),
  entry_date    date not null,
  source_doc_id uuid references documents(id),
  memo          text not null default '',
  reversal_of   uuid references journal_entries(id),
  is_closing    boolean not null default false,
  posted_by     uuid references profiles(id) default auth.uid(),
  posted_at     timestamptz not null default now()
);
create index on journal_entries (entry_date);

create table journal_lines (
  id          bigserial primary key,
  entry_id    uuid not null references journal_entries(id),
  branch_id   uuid not null references branches(id),
  account_id  uuid not null references accounts(id),
  debit_fils  bigint not null default 0 check (debit_fils >= 0),
  credit_fils bigint not null default 0 check (credit_fils >= 0),
  memo        text not null default '',
  check ((debit_fils > 0) <> (credit_fils > 0))       -- exactly one side
);
create index on journal_lines (branch_id, account_id);
create index on journal_lines (entry_id);

alter table documents add constraint documents_posted_entry_fk
  foreign key (posted_entry_id) references journal_entries(id);

-- =====================================================================
-- Helpers
-- =====================================================================
create or replace function sys_account(p_key text) returns uuid
language sql stable as $$ select id from accounts where system_key = p_key $$;

create or replace function branch_vat_on(p_branch uuid) returns boolean
language sql stable as $$
  select coalesce(b.vat_applies, s.vat_registered) and s.vat_registered
  from branches b, company_settings s where b.id = p_branch
$$;

-- Next number for a branch and document type, safe when two desks post at once.
create or replace function next_doc_number(p_branch uuid, p_type doc_type) returns text
language plpgsql as $$
declare v_no integer; v_prefix text; v_code text;
begin
  select code into v_code from branches where id = p_branch;
  insert into doc_sequences (branch_id, doc_type, prefix)
  values (p_branch, p_type, case p_type
      when 'quotation' then 'QT' when 'invoice' then 'INV' when 'receipt' then 'RV'
      when 'payment' then 'PV' when 'bill' then 'BILL' when 'credit_note' then 'CN'
      when 'debit_note' then 'DN' when 'journal' then 'JV' when 'branch_transfer' then 'BT' end)
  on conflict do nothing;
  update doc_sequences set next_no = next_no + 1
   where branch_id = p_branch and doc_type = p_type
  returning next_no - 1, prefix into v_no, v_prefix;
  return v_code || '-' || v_prefix || '-' || lpad(v_no::text, 4, '0');
end $$;

-- ---------- line and document totals (VAT option) ----------
create or replace function calc_line() returns trigger language plpgsql as $$
declare d documents; gross bigint;
begin
  select * into d from documents where id = new.document_id;
  if d.doc_type in ('journal','branch_transfer') then
    new.net_fils := greatest(new.debit_fils, new.credit_fils); new.vat_fils := 0; return new;
  end if;
  gross := round(new.qty * new.unit_price_fils)::bigint - new.discount_fils;
  if d.vat_applicable and branch_vat_on(d.branch_id) and new.vat_code = 'S' and new.vat_rate_bp > 0 then
    if d.vat_inclusive then
      new.net_fils := round(gross * 10000.0 / (10000 + new.vat_rate_bp))::bigint;
      new.vat_fils := gross - new.net_fils;
    else
      new.net_fils := gross;
      new.vat_fils := round(gross * new.vat_rate_bp / 10000.0)::bigint;
    end if;
  else
    new.net_fils := gross; new.vat_fils := 0;
  end if;
  return new;
end $$;
create trigger trg_calc_line before insert or update on document_lines
  for each row execute function calc_line();

create or replace function sum_document(p_doc uuid) returns void language plpgsql as $$
declare d documents; n bigint; v bigint; a bigint;
begin
  select * into d from documents where id = p_doc;
  if d.status = 'posted' then return; end if;
  select coalesce(sum(net_fils),0), coalesce(sum(vat_fils),0) into n, v
    from document_lines where document_id = p_doc;
  if d.doc_type in ('journal','branch_transfer') then
    select coalesce(sum(debit_fils),0) into n from document_lines where document_id = p_doc;
    v := 0;
  end if;
  select coalesce(sum(amount_fils),0) into a from allocations where payment_doc_id = p_doc;
  update documents set net_fils = n + a, vat_fils = v, total_fils = n + v + a, updated_at = now()
   where id = p_doc;
end $$;

create or replace function trg_sum_document() returns trigger language plpgsql as $$
begin
  perform sum_document(coalesce(new.document_id, old.document_id)); return null;
end $$;
create trigger trg_lines_sum after insert or update or delete on document_lines
  for each row execute function trg_sum_document();

create or replace function trg_sum_alloc() returns trigger language plpgsql as $$
begin
  perform sum_document(coalesce(new.payment_doc_id, old.payment_doc_id)); return null;
end $$;
create trigger trg_alloc_sum after insert or update or delete on allocations
  for each row execute function trg_sum_alloc();

-- ---------- ledger integrity ----------
-- Each entry must balance for every branch it touches (checked at commit).
create or replace function check_entry_balanced() returns trigger language plpgsql as $$
declare bad record;
begin
  select branch_id, sum(debit_fils) dr, sum(credit_fils) cr into bad
    from journal_lines where entry_id = new.entry_id
   group by branch_id having sum(debit_fils) <> sum(credit_fils) limit 1;
  if found then
    raise exception 'Entry % does not balance for branch % (Dr % / Cr %)', new.entry_id, bad.branch_id, bad.dr, bad.cr;
  end if;
  return null;
end $$;
create constraint trigger trg_entry_balanced after insert on journal_lines
  deferrable initially deferred for each row execute function check_entry_balanced();

-- Posted ledger is append-only.
create or replace function block_ledger_change() returns trigger language plpgsql as $$
begin raise exception 'Posted entries cannot be changed or deleted. Post a reversal instead.'; end $$;
create trigger trg_je_immutable before update or delete on journal_entries
  for each row execute function block_ledger_change();
create trigger trg_jl_immutable before update or delete on journal_lines
  for each row execute function block_ledger_change();

-- Period lock (company and branch).
create or replace function check_lock_date() returns trigger language plpgsql as $$
declare d date; e date;
begin
  select entry_date into e from journal_entries where id = new.entry_id;
  select greatest(s.lock_date, b.lock_date) into d
    from company_settings s, branches b where b.id = new.branch_id;
  if d is not null and e <= d then
    raise exception 'Period is locked up to %. Entry dated % cannot be posted.', d, e;
  end if;
  return new;
end $$;
create trigger trg_jl_lock before insert on journal_lines
  for each row execute function check_lock_date();

-- Posted documents are frozen too.
create or replace function block_posted_doc_change() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    if old.status in ('posted','void') then raise exception 'Posted documents cannot be deleted. Void it instead.'; end if;
    return old;
  end if;
  if old.status = 'posted' and not (new.status = 'void' and new.posted_entry_id is not distinct from old.posted_entry_id)
     and (new.net_fils, new.vat_fils, new.total_fils, new.branch_id, new.doc_date)
         is distinct from (old.net_fils, old.vat_fils, old.total_fils, old.branch_id, old.doc_date) then
    raise exception 'Posted document % cannot be edited. Void it or issue a credit note.', old.number;
  end if;
  return new;
end $$;
create trigger trg_doc_frozen before update or delete on documents
  for each row execute function block_posted_doc_change();

create or replace function block_posted_line_change() returns trigger language plpgsql as $$
declare s doc_status;
begin
  select status into s from documents where id = coalesce(new.document_id, old.document_id);
  if s in ('posted','void') then raise exception 'Lines of a posted document cannot be changed.'; end if;
  return coalesce(new, old);
end $$;
create trigger trg_line_frozen before insert or update or delete on document_lines
  for each row execute function block_posted_line_change();
