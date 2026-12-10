# Gym accounting app (live)

Static web app (`index.html` + `supabase-2.119.2.js`) for the multi-branch gym accounting system.
Data and logins live in Supabase project "Gym CRM Accounting" (ref wnztsgvagfdvaifxkhwr).

- Hosting: Cloudflare (Workers static assets), connected to this repository. Site files are in `public/`; `wrangler.jsonc` points Cloudflare at them. Build command: none. Deploy command: `npx wrangler deploy`.
- Logins: Supabase Auth (email + password). The Owner email signs up once and becomes Owner; the Owner creates staff logins in Settings (edge function `staff-admin`).
- Security: row-level security per branch. The page sends only its own known statements to `app_query`, which runs them as the signed-in person; the database refuses any statement not in the `app_sql` list.
- Changing a screen's SQL: rebuild with `build_live.py live`, then add the new hashes from `app_sql_live.sql` to the `app_sql` table, or the new statement is refused.
