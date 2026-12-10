-- =====================================================================
-- Ledgerbook Multi-Branch · 008 Branding: logo, company details, theme
-- Owner sets these in Settings. They print on every receipt, invoice and
-- quotation and colour the app for every login.
-- Logo: kept here as a small image (data URL, max ~300 KB) so it prints
-- offline. In Supabase it can later move to Storage with only a URL here.
-- =====================================================================

alter table company_settings
  add column if not exists company_name_ar text not null default '',
  add column if not exists address        text not null default '',
  add column if not exists phone          text not null default '',
  add column if not exists email          text not null default '',
  add column if not exists website        text not null default '',
  add column if not exists footer_note    text not null default '',  -- printed under documents (bank details, terms)
  add column if not exists logo_data      text,
  add column if not exists theme          text not null default 'ocean',
  add column if not exists accent_color   text;                      -- custom colour, overrides the theme accent

do $$ begin
  alter table company_settings add constraint company_logo_size check (logo_data is null or (logo_data like 'data:image/%' and length(logo_data) <= 400000));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table company_settings add constraint company_theme_ok check (theme in ('ocean','emerald','royal','sunset','charcoal','crimson'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table company_settings add constraint company_accent_ok check (accent_color is null or accent_color ~ '^#[0-9a-fA-F]{6}$');
exception when duplicate_object then null; end $$;
