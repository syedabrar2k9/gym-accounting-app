-- =====================================================================
-- Ledgerbook Multi-Branch · 010 Supabase hardening (applied live 2026-12-10)
-- Fixes from the Supabase security advisor after 001-009:
--   * every function gets a fixed search_path
--   * signed-out visitors (anon) cannot call any function
--   * internal helpers and trigger functions cannot be called through the API
-- sum_document stays callable: the line/allocation triggers run as the user.
-- =====================================================================
do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prokind = 'f' and p.proconfig is null loop
    execute format('alter function %s set search_path = public', f.sig);
  end loop;
end $$;

revoke execute on all functions in schema public from public, anon;
alter default privileges in schema public revoke execute on functions from public, anon;
revoke execute on function _jl(uuid, uuid, uuid, bigint, bigint, text), _schedule_line(document_lines, uuid),
  _post_sales_lines(uuid, documents, integer), _post_purchase_lines(uuid, documents, integer), audit_row(),
  calc_line(), trg_sum_document(), trg_sum_alloc(), check_entry_balanced(), block_ledger_change(), check_lock_date(),
  block_posted_doc_change(), block_posted_line_change(), fill_membership_dates(), apply_freeze(), check_line_trainer(),
  _recon_check(), next_doc_number(uuid, doc_type) from authenticated;
