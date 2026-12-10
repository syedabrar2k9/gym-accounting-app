insert into app_sql (hash, sql) values
  ('af89e4df4ada7f86ec3d0ad72ff7e041', 'select company_name, logo_data, theme, accent_color from company_settings'),
  ('fd5ec7b0241348fe461faa47e81ac18d', 'select p.full_name, cr.role crole, (select string_agg(br.role::text || '' · '' || b.code, '', '' order by b.code) from branch_roles br join branches b on b.id=br.branch_id where br.user_id=p.id) broles
     from profiles p left join company_roles cr on cr.user_id=p.id where p.id = auth.uid()'),
  ('b971b8c4f68e004ec59cacad300e110e', 'select id, code, name from branches order by code'),
  ('cc2da3b6a1e695c38eeaec67b68cc738', 'select is_company_wide() w'),
  ('1474e2261734a7feea35b5827743d439', 'select is_owner() o'),
  ('6f0e1ffb0a394d42397c95dfec31c52f', 'select * from branch_dashboard_v order by code'),
  ('b5fd5a54bfec64a197d95fa2758fb3c3', 'select * from expiring_memberships() where ($1::text is null or branch_code=$1)'),
  ('6e746d1b90b93bfdf77891a8da5e9180', 'select id, code, name from branches where can_write_branch(id) order by code'),
  ('284ef3863507de7b23dd89b3a3b50184', 'select * from company_settings'),
  ('d98524aa0b128eb7483dbc7571d14e11', 'select * from membership_types where branch_id=$1 and active order by price_fils'),
  ('95316fe19dc6a595980794561c1fa126', 'select t.id, t.full_name from trainers t join trainer_branches tb on tb.trainer_id=t.id where tb.branch_id=$1 and tb.active and t.active order by 2'),
  ('ee3ae4a41b806f1d10915d0d5bd67006', 'select id, name from accounts where is_cash and (branch_id=$1 or branch_id is null) order by code'),
  ('649999221abd8fe9dfaa579c2aa2fba0', 'select id, code, name from accounts where type=''income'' order by code'),
  ('ed5b0253f1fdd4dca4360cb687b9ac61', 'select id, member_no, name from customers where active order by name'),
  ('77649124cb0d1ea54e63f10ac0deade6', 'select membership_end_date($1,$2::date)::text e'),
  ('8a950a52d8da6f2e79cdce03e0a87755', 'insert into documents (branch_id,doc_type,doc_date,customer_id,party_name,vat_applicable,vat_inclusive,cash_account_id,payment_method,discount_bp)
       values ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) returning id'),
  ('fe6b6e4488bab1c869d3415d360d0adc', 'insert into document_lines (document_id,line_no,description,unit_price_fils,discount_fils,membership_type_id,membership_start,membership_end,trainer_id,account_id,vat_code)
        values ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)'),
  ('7a84d2b9ea1992a7747931dfaabcb51a', 'select post_document($1) r'),
  ('da890f06fc66613d890b599ce23446f7', 'select number from documents where id=$1'),
  ('04b6b7140ff6af65366315b21d895477', 'select d.id, d.number, d.doc_type, d.doc_date, d.status, d.party_name, d.total_fils, d.vat_fils, b.code,
      q.number qn, (select string_agg(p.number, '', '') from allocations a join documents p on p.id=a.payment_doc_id where a.target_doc_id=d.id and p.status=''posted'') paid_by,
      (select string_agg(t.number, '', '') from allocations a join documents t on t.id=a.target_doc_id where a.payment_doc_id=d.id) pays,
      (select string_agg(i.number, '', '') from documents i where i.quotation_id=d.id) inv_from_q,
      case when d.doc_type=''invoice'' and d.status=''posted'' then doc_outstanding(d.id) end outstanding,
      can_write_branch(d.branch_id) w, is_branch_manager(d.branch_id) m
    from documents d join branches b on b.id=d.branch_id left join documents q on q.id=d.quotation_id
    where ($1::uuid is null or d.branch_id=$1 or d.counter_branch_id=$1) and ($2=''all'' or d.doc_type::text=$2)
    order by d.created_at desc limit 200'),
  ('ca639c4e9c71472ed7dbb3c38f9432ef', 'select convert_quotation($1) i'),
  ('dede51184db506444fe70abc060e2289', 'select void_document($1,$2)'),
  ('6ed083a8f34b492ac2dbe2aea621885d', 'select d.*, doc_outstanding(d.id) due from documents d where id=$1'),
  ('5082257a2cf3520a1f4bd87258af7af3', 'select id, name from accounts where is_cash and branch_id=$1 order by code'),
  ('1fe7be7d621f6d16a3b0212248fd24f2', 'insert into documents (branch_id,doc_type,customer_id,party_name,cash_account_id,doc_date,payment_method) values ($1,''receipt'',$2,$3,$4,$5,$6) returning id'),
  ('6db317406d4657f0cb6b6822cb16ed75', 'insert into allocations (payment_doc_id,target_doc_id,amount_fils) values ($1,$2,$3)'),
  ('7f3fd44232ff25fbea90aa1b98807f87', 'select * from documents where id=$1'),
  ('518ab55377a595eff9a6ab16e10393d5', 'insert into documents (branch_id,doc_type,customer_id,party_name,against_doc_id,doc_date,vat_applicable,vat_inclusive) values ($1,''credit_note'',$2,$3,$4,$5,$6,$7) returning id'),
  ('5708aaa4cd738b730170665baf47b09e', 'insert into document_lines (document_id,line_no,description,qty,unit_price_fils,discount_fils,vat_code,vat_rate_bp,account_id,membership_type_id,trainer_id)
             select $1,line_no,''Refund: ''||description,qty,unit_price_fils,discount_fils,vat_code,vat_rate_bp,coalesce(account_id,(select income_account_id from membership_types where id=membership_type_id)),membership_type_id,trainer_id from document_lines where document_id=$2'),
  ('4344c8dfd65d557f0839741d39c6b637', 'select d.*, b.name bname, b.address baddr, b.phone bphone, coalesce(b.trn, s.trn) trn, s.company_name, s.company_name_ar, s.logo_data, s.address caddr, s.phone cphone, s.email cemail, s.website cweb, s.footer_note, a.name cash_name,
      q.number qn, c.member_no from documents d join branches b on b.id=d.branch_id cross join company_settings s
      left join accounts a on a.id=d.cash_account_id left join documents q on q.id=d.quotation_id left join customers c on c.id=d.customer_id where d.id=$1'),
  ('87072f9cf962db07188f3d1ffb51da76', 'select l.*, t.name tname, tr.full_name trainer from document_lines l left join membership_types t on t.id=l.membership_type_id left join trainers tr on tr.id=l.trainer_id where document_id=$1 order by line_no'),
  ('79bb4511e8be8d2e5cbe86c28836a1cb', 'select t.number, a.amount_fils from allocations a join documents t on t.id=a.target_doc_id where a.payment_doc_id=$1'),
  ('136249eebbfa5855051b26ddddbd8292', 'select id, code, name from accounts'),
  ('54d2c6fb214b7a66ba099cb36f42b473', 'select l.debit_fils, l.credit_fils, l.memo, a.code, a.name, b.code bcode from journal_lines l join accounts a on a.id=l.account_id join branches b on b.id=l.branch_id where l.entry_id=$1 order by l.id'),
  ('4dfa00eb38f2ba9ce03d819d6191c7c5', 'select r.*, d.number, d.doc_type, d.party_name, d.total_fils, d.discount_bp, b.code, p.full_name requester, is_branch_manager(d.branch_id) can
      from approval_requests r join documents d on d.id=r.document_id join branches b on b.id=d.branch_id left join profiles p on p.id=r.requested_by
      where ($1::uuid is null or d.branch_id=$1) order by r.created_at desc'),
  ('7366bf7ef8ab74fa7a6012958e537c41', 'select decide_approval($1,true)'),
  ('27675204edc1349e28a94eea1b49480d', 'select decide_approval($1,false)'),
  ('f67c21072ba7d65f4a7642539f28ccc5', 'select m.*, c.name, c.member_no, t.name tname, b.code, is_branch_manager(m.branch_id) can,
       (select coalesce(sum(days),0) from membership_freezes f where f.membership_id=m.id) frozen
     from memberships m join customers c on c.id=m.customer_id join membership_types t on t.id=m.membership_type_id join branches b on b.id=m.branch_id
     where ($1::uuid is null or m.branch_id=$1) order by m.end_date'),
  ('50997bbebd65fc1c060509b0eda071d7', 'select t.*, b.code, a.name acc, s.spread_min_months, s.default_recognition from membership_types t join branches b on b.id=t.branch_id join accounts a on a.id=t.income_account_id cross join company_settings s where ($1::uuid is null or t.branch_id=$1) order by b.code, t.price_fils'),
  ('6f4845eae8d159b29aa8223270146b61', 'insert into membership_freezes (membership_id, from_date, to_date) values ($1, current_date, current_date + ($2::int - 1))'),
  ('522fc9cc0877e038f9a2751f8812e08c', 'select t.*, (select string_agg(b.code||'' (''||coalesce(p.name,''no plan'')||'')'', '', '' order by b.code) from trainer_branches tb join branches b on b.id=tb.branch_id left join commission_plans p on p.id=tb.plan_id where tb.trainer_id=t.id and tb.active) br from trainers t order by full_name'),
  ('ce5851876455c866c9583bc2a0fd781d', 'select p.*, b.code from commission_plans p join branches b on b.id=p.branch_id where ($1::uuid is null or p.branch_id=$1) order by b.code'),
  ('0d8f3f0f35d651a332b495ed336dde6c', 'select * from commission_brackets where plan_id = any($1::uuid[]) order by from_fils'),
  ('47d2b0c30c18a60f2bc5dc605751e1d8', 'select * from commission_runs where branch_id=$1 and period=$2'),
  ('882c3b3f170f54c859a597d752542662', 'select l.*, t.full_name, p.rule from commission_run_lines l join trainers t on t.id=l.trainer_id left join commission_plans p on p.id=l.plan_id where run_id=$1 order by 2'),
  ('d07ead90f275901de96e9ec588f93c87', 'select is_branch_manager($1) m'),
  ('2172c52266fded29fc6d0565c50678dc', 'insert into trainers (full_name, phone, start_date) values ($1,$2,$3) returning id'),
  ('d61c3057b5f35db590157bfaf681712f', 'insert into trainer_branches values ($1,$2,(select id from commission_plans where branch_id=$2 limit 1),true)'),
  ('ef2da0aef3832050ef7439050e489916', 'insert into trainer_branches values ($1,$2,(select id from commission_plans where branch_id=$2 limit 1),true) on conflict (trainer_id,branch_id) do update set active=true'),
  ('0e9fd9f1f85aee3d4e7d9079c81383c3', 'update commission_plans set rule=$2 where id=$1'),
  ('d417cbf769ae2f0ab582751ce37e7060', 'update commission_plans set base=$2 where id=$1'),
  ('a63acebe581042236691f7d0be720ffb', 'delete from commission_brackets where plan_id=$1'),
  ('7d42220b834de2ac75a2cc9188ce6dd0', 'insert into commission_brackets values ($1,$2,$3,$4)'),
  ('5edd1d0ffd7e0dd69d911982898c1972', 'select p.name, b.code, p.rule, calc_commission(p.id,$1) c,
       (select calc_commission(p.id,$1) from (select 1) x) dummy from commission_plans p join branches b on b.id=p.branch_id where ($2::uuid is null or p.branch_id=$2) order by b.code'),
  ('fc859891b4b50c6b3ec5c5f6cd251dd4', 'select build_commission_run($1,$2::date)'),
  ('c3ed888541f031dc41e5a286c28083c4', 'select id from commission_runs where branch_id=$1 and period=$2'),
  ('c54558944c0b5202d716a49ecc032f29', 'select approve_and_post_commission_run($1)'),
  ('efcc3ce1d7582651c2317aadfa0dad9e', 'select id,name from accounts where is_cash and branch_id=$1 order by code'),
  ('cb808e885963b9024ac237461063f866', 'select id,name from accounts where (is_cash and branch_id=$1) or (type=''expense'') order by is_cash desc, code'),
  ('60485f19a09e8c729eebf4aa7e22c4ad', 'insert into documents (branch_id,doc_type,cash_account_id,counter_branch_id,counter_account_id,doc_date,notes) values ($1,''branch_transfer'',$2,$3,$4,$5,$6) returning id'),
  ('bc1139340327a4fb3afab052041fd1e2', 'insert into document_lines (document_id,description,debit_fils) values ($1,$2,$3)'),
  ('b462ad2b3c1454099706b58d45c6e7b0', 'select c.*, a.name acc, b.code, p.full_name who from cash_closes c join accounts a on a.id=c.account_id join branches b on b.id=c.branch_id left join profiles p on p.id=c.closed_by where ($1::uuid is null or c.branch_id=$1) order by close_date desc'),
  ('f59e18d9c969fbaeb0999cf3815b4fcd', 'select cash_expected($1,$2,$3::date) e'),
  ('47043fa136fcdd7f3ab730b0b3d62cf4', 'insert into cash_closes (branch_id,close_date,account_id,expected_fils,counted_fils,note) values ($1,$2,$3,$4,$5,$6)'),
  ('f3cff972a7f8404795dbac11d9158496', 'select * from profit_and_loss($1::uuid[],$2::date,$3::date)'),
  ('441be76a6cb658146593cc5ddfecd102', 'select * from balance_sheet($1::uuid[],$2::date)'),
  ('503d28b89f51941cca71f861f3338a44', 'select * from trial_balance($1::uuid[],$2::date)'),
  ('910b988eda4fc83285703c3aa4611d74', 'select * from branch_comparison($1::date,$2::date)'),
  ('248d485d15d791ee879a71c49e271451', 'select s.*, b.code from invoice_status s join branches b on b.id=s.branch_id where ($1::uuid is null or s.branch_id=$1) order by doc_date desc'),
  ('5e83099dc5706116b7bda4b829a6fd49', 'select coalesce(sum(case when a.system_key=''vat_output'' then l.credit_fils-l.debit_fils end),0) outv, coalesce(sum(case when a.system_key=''vat_input'' then l.debit_fils-l.credit_fils end),0) inv
      from journal_lines l join journal_entries e on e.id=l.entry_id join accounts a on a.id=l.account_id where e.entry_date between $1 and $2 and ($3::uuid[] is null or l.branch_id=any($3))'),
  ('72d81792350de5650212b2bb35313a9e', 'select d.id, d.number, d.doc_date, coalesce(d.due_date, d.doc_date) due_on, d.party_name, d.total_fils, b.code, doc_outstanding(d.id) due,
        ($1::date - coalesce(d.due_date, d.doc_date)) age
      from documents d join branches b on b.id=d.branch_id where d.doc_type=$2::doc_type and d.status=''posted'' and d.doc_date <= $1 and ($3::uuid is null or d.branch_id=$3)
      order by d.party_name, d.doc_date'),
  ('f9abd2828ad2a5dc8828640270e7b79f', 'select post_spread_income($1::date) n'),
  ('ad0acf738876838ede0922f752faff93', 'select id, code, name from branches where is_branch_manager(id) order by code'),
  ('20d5b7ee0e80cdf97eaa54d16c8eabd7', 'select c.*, b.code,
        (select coalesce(sum(doc_outstanding(d.id)),0) from documents d where d.customer_id=c.id and d.doc_type=''invoice'' and d.status=''posted'' and ($1::uuid is null or d.branch_id=$1)) due,
        (select coalesce(sum(d.total_fils),0) from documents d where d.customer_id=c.id and d.doc_type in (''invoice'',''receipt'') and d.status=''posted'' and ($1::uuid is null or d.branch_id=$1)) sold
      from customers c left join branches b on b.id=c.home_branch_id order by c.name'),
  ('b5f6781af7e0715d2d3125851b564b1e', 'select v.*,
      (select coalesce(sum(doc_outstanding(d.id)),0) from documents d where d.vendor_id=v.id and d.doc_type=''bill'' and d.status=''posted'' and ($1::uuid is null or d.branch_id=$1)) due,
      (select coalesce(sum(d.total_fils),0) from documents d where d.vendor_id=v.id and d.status=''posted'' and ($1::uuid is null or d.branch_id=$1)
        and (d.doc_type=''bill'' or (d.doc_type=''payment'' and not exists (select 1 from allocations x where x.payment_doc_id=d.id)))) bought
    from vendors v order by v.name'),
  ('dbf777a4d5435ae2a2582ec9bd6094d4', 'insert into customers (name, member_no, phone, email, trn, home_branch_id) values ($1,$2,$3,$4,$5,$6)'),
  ('913da5a8c38224ae1138cd7bfcaab6e5', 'insert into vendors (name, phone, email, trn) values ($1,$2,$3,$4)'),
  ('3c0f2f6d9a0ea8c7f05ca0cd99864c4e', 'select * from customers where id=$1'),
  ('000d7df2a05b51a2fb8c9fa3e2296cae', 'update customers set name=$2, member_no=$3, phone=$4, email=$5, trn=$6, active=$7 where id=$1'),
  ('abe6553e8e57fbd775a92d78d42c69c5', 'select * from vendors where id=$1'),
  ('fffabec56b9dd113bc9985a7e1776a6a', 'update vendors set name=$2, phone=$3, email=$4, trn=$5, active=$6 where id=$1'),
  ('49c9cc85db40b3fa6f0a739cbba2c19f', 'select name, member_no extra from customers where id=$1'),
  ('d8e0dc58947b095127833f9350b9f4aa', 'select name, trn extra from vendors where id=$1'),
  ('6fc8377812e180174d742f0a0ea5893c', 'select company_name, logo_data from company_settings'),
  ('0ea144725244e2237cba5e71649cc3f0', 'select d.id, d.number, d.doc_type, d.doc_date, d.total_fils, b.code,
       coalesce((select sum(amount_fils) from allocations a where a.payment_doc_id=d.id),0) alloc
     from documents d join branches b on b.id=d.branch_id
     where d.status=''posted'' and (($3::boolean and d.customer_id=$1 and d.doc_type in (''invoice'',''receipt'',''credit_note''))
                               or (not $3::boolean and d.vendor_id=$1 and d.doc_type in (''bill'',''payment'',''debit_note'')))
       and ($2::uuid is null or d.branch_id=$2) order by d.doc_date, d.created_at'),
  ('e0edf874b725162ef6b00ebcc9ccf824', 'select d.id, d.number, d.doc_type, d.doc_date, d.due_date, d.status, d.party_name, d.total_fils, d.vat_fils, d.notes, b.code,
      case when d.doc_type=''bill'' and d.status=''posted'' then doc_outstanding(d.id) end due,
      (select string_agg(t.number, '', '') from allocations a join documents t on t.id=a.target_doc_id where a.payment_doc_id=d.id) pays,
      (select string_agg(p.number, '', '') from allocations a join documents p on p.id=a.payment_doc_id where a.target_doc_id=d.id and p.status=''posted'') paid_by,
      can_write_branch(d.branch_id) w, is_branch_manager(d.branch_id) m
    from documents d join branches b on b.id=d.branch_id where d.doc_type in (''bill'',''payment'',''debit_note'') and ($1::uuid is null or d.branch_id=$1)
    order by d.doc_date desc, d.created_at desc limit 200'),
  ('a177f08a577a8ff3f4957b147d19b6f1', 'select id, name from vendors where active order by name'),
  ('0245243ad36d8ff04b36cb6f7c708ca3', 'select id, code, name from accounts where active and not is_cash and (type=''expense'' or (type=''asset'' and system_key is null)) order by type desc, code'),
  ('d3079fb387dc6ac94ab900bc56dfc516', 'select id, name from accounts where is_cash and active and branch_id=$1 order by code'),
  ('221098af8cc0da688373ebbc18db5f3d', 'insert into documents (branch_id,doc_type,doc_date,due_date,vendor_id,party_name,vat_applicable,vat_inclusive,cash_account_id,payment_method,notes)
      values ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11) returning id'),
  ('d6ac213490369dff8d4922eba53fc5c6', 'insert into document_lines (document_id,line_no,description,unit_price_fils,account_id,vat_code) values ($1,$2,$3,$4,$5,$6)'),
  ('fe73dccecc2e6aee9da5897765fdf3d4', 'insert into documents (branch_id,doc_type,vendor_id,party_name,cash_account_id,doc_date,payment_method) values ($1,''payment'',$2,$3,$4,$5,$6) returning id'),
  ('ca473d62bd71cf62f01fb9e7b461c522', 'insert into documents (branch_id,doc_type,vendor_id,party_name,against_doc_id,doc_date,vat_applicable,vat_inclusive) values ($1,''debit_note'',$2,$3,$4,$5,$6,$7) returning id'),
  ('e0ad1c0dc55fb5750ca8daef034d2409', 'insert into document_lines (document_id,line_no,description,qty,unit_price_fils,discount_fils,vat_code,vat_rate_bp,account_id)
             select $1,line_no,''Return: ''||description,qty,unit_price_fils,discount_fils,vat_code,vat_rate_bp,account_id from document_lines where document_id=$2'),
  ('4df01254697fa1d56da445c726cd0d76', 'select d.id, d.number, d.doc_date, d.status, d.notes, d.total_fils, b.code, is_branch_manager(d.branch_id) m, can_write_branch(d.branch_id) w
     from documents d join branches b on b.id=d.branch_id where d.doc_type=''journal'' and ($1::uuid is null or d.branch_id=$1 or exists (select 1 from document_lines l where l.document_id=d.id and l.line_branch_id=$1))
     order by d.doc_date desc, d.created_at desc limit 200'),
  ('ca20dc9efb30279a96cb8818bad60c96', 'select id, code, name, type, branch_id, is_cash from accounts where active order by code'),
  ('7511d1a766f3256647fa409383b5df60', 'insert into documents (branch_id,doc_type,doc_date,party_name,notes,vat_applicable) values ($1,''journal'',$2,'''',$3,false) returning id'),
  ('46e0ddb6ab934e01522494a986389a77', 'insert into document_lines (document_id,line_no,description,account_id,line_branch_id,debit_fils,credit_fils) values ($1,$2,$3,$4,$5,$6,$7)'),
  ('bff36c31c2795909d0aa168781cbf0ec', 'select a.*, b.code bcode from accounts a left join branches b on b.id=a.branch_id order by a.code'),
  ('278c37db8ff02e0b27b951b3f5485e70', 'select * from trial_balance($1::uuid[], $2::date)'),
  ('adf1520dd1ccdae147430d297e3efb2c', 'insert into accounts (code,name,name_ar,type,is_cash,branch_id) values ($1,$2,$3,$4,$5,$6)'),
  ('c2fb16c96afa238e41325d2488796851', 'select * from accounts where id=$1'),
  ('39a699b2c158e7042e33b80dc2219451', 'update accounts set name=$2, name_ar=$3, active=$4 where id=$1'),
  ('6e0e03692dac24777b8102e2049b144a', 'select id, code, name, type from accounts order by code'),
  ('6cd78606a26f49e46268d7fb6b878c98', 'select coalesce(sum(l.debit_fils - l.credit_fils),0) b from journal_lines l join journal_entries e on e.id=l.entry_id where l.account_id=$1 and e.entry_date < $2 and ($3::uuid is null or l.branch_id=$3)'),
  ('c67a44d3908521e19130a3f74de3a4b6', 'select e.entry_date, d.id doc_id, coalesce(d.number, '''') num, d.doc_type, coalesce(d.party_name,'''') party, l.memo, e.memo emo, b.code, l.debit_fils, l.credit_fils
      from journal_lines l join journal_entries e on e.id=l.entry_id join branches b on b.id=l.branch_id left join documents d on d.id=e.source_doc_id
     where l.account_id=$1 and e.entry_date between $2 and $3 and ($4::uuid is null or l.branch_id=$4) order by e.entry_date, e.posted_at, l.id'),
  ('e92319d2ca3a93dac508775d0abf06a9', 'select r.*, is_branch_manager(r.branch_id) m from asset_register r where ($1::uuid is null or r.branch_id=$1) order by r.branch_code, r.purchase_date'),
  ('8ef2c069f6d52a64eee22e006edf9418', 'select id, code, name from accounts where active and type=''asset'' and not is_cash and system_key is null order by code'),
  ('5a096f3423fdad21e2aaf026206f21d6', 'select register_asset($1,$2,$3,$4,$5,$6,$7,$8::dep_method,$9,$10,$11,$12)'),
  ('85c28492696757ce91bfb9bd481f3606', 'select run_depreciation($1::date, $2::uuid) n'),
  ('ad6e2f1f3eb79e685ff29d0831861467', 'select * from asset_register where id=$1'),
  ('ab92a4284c291f3cd44e1b76c93683aa', 'select dispose_asset($1,$2,$3,$4)'),
  ('9e6d4f9adf623eb938d10820f763734a', 'select t.*, b.code, v.name vname, d.number last_no, is_branch_manager(t.branch_id) m,
      (select coalesce(sum(coalesce((x->>''amount_fils'')::bigint,0) + coalesce((x->>''debit_fils'')::bigint,0)),0) from jsonb_array_elements(t.lines) x) amt
    from recurring_templates t join branches b on b.id=t.branch_id left join vendors v on v.id=t.vendor_id left join documents d on d.id=t.last_doc_id
    where ($1::uuid is null or t.branch_id=$1) order by t.active desc, t.next_date'),
  ('7ecc935832d7e7387f97e9965cbccdb4', 'select post_due_recurring(current_date, $1::uuid) n'),
  ('6ecab658ea492b1208452689627242ea', 'select post_recurring($1) r'),
  ('c14fdf2c8c789c898223fca43d258afc', 'select skip_recurring($1)::text d'),
  ('0d77301f2aea34f92cf55a8168aa35d6', 'update recurring_templates set active = not active where id=$1'),
  ('ab8e2cad51c72a62e3ac4f786d2a67dc', 'delete from recurring_templates where id=$1'),
  ('8c18cd5e956a6f3a0e4f06054149be10', 'select id, name from customers where active order by name'),
  ('39ee4a288fad5c055c729f6019176d07', 'insert into recurring_templates (branch_id,name,doc_type,frequency,next_date,end_date,vendor_id,customer_id,party_name,cash_account_id,payment_method,vat_applicable,vat_inclusive,due_days,lines)
      values ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,false,$13,$14::jsonb)'),
  ('7e4f4f8b76205bbdd3df72aa9ef42c75', 'select a.id, a.code, a.name, b.code bcode from accounts a join branches b on b.id=a.branch_id where a.is_cash and a.active and is_branch_manager(a.branch_id) and ($1::uuid is null or a.branch_id=$1) order by a.code'),
  ('91d64df239a145e810a66a13eb4d3932', 'select r.*, a.name acc, b.code bcode, p.full_name who from bank_reconciliations r join accounts a on a.id=r.account_id join branches b on b.id=r.branch_id left join profiles p on p.id=r.completed_by
     where ($1::uuid is null or r.branch_id=$1) order by r.statement_date desc'),
  ('fdef68e58d3ac86e1d4f2ec27d1e9fe2', 'select * from bank_reconciliations where account_id=$1 and status=''open'''),
  ('e15857b7e0cabe0ef8613a640893ed10', 'select * from recon_summary($1)'),
  ('7cf2aa01f6c9b4032fad97ad9255b6a2', 'select l.id, e.entry_date, l.debit_fils, l.credit_fils, l.memo, d.number, d.party_name, c.recon_id
        from journal_lines l join journal_entries e on e.id=l.entry_id left join documents d on d.id=e.source_doc_id
        left join bank_cleared c on c.journal_line_id=l.id
       where l.account_id=$1 and e.entry_date <= $2 and (c.recon_id is null or c.recon_id=$3) order by e.entry_date, l.id'),
  ('670f9d294de1d8059087468fb0687dcb', 'select start_reconciliation($1,$2,$3)'),
  ('e81f3c4dccc03f3d3c6c8a03a8d5b4c3', 'select id from bank_reconciliations where account_id=$1 and status=''open'''),
  ('0e2e3e61afa68e47e1cebf2db963bdf0', 'select recon_toggle($1,$2,$3)'),
  ('b4b36bc29bbe990d7e51744759385f1d', 'select recon_toggle($1,$2,true)'),
  ('a010cb442baf058c90cf47b6c171d0ce', 'select complete_reconciliation($1)'),
  ('95ca1485f5dfba5568fff7559f43e0f0', 'select delete_reconciliation($1)'),
  ('221ab3ccbf51542ecf689a322720279d', 'select y.*, b.code, b.name bname, p.full_name who from year_closings y join branches b on b.id=y.branch_id left join profiles p on p.id=y.closed_by
     where ($1::uuid is null or y.branch_id=$1) order by y.year_end desc, b.code'),
  ('8fe4abbaea13e2d8deb9d999430e20eb', 'select lock_date from company_settings'),
  ('2a6b91b6d589800f2d2f661bf5f3b3b0', 'select b.code, b.name, (select coalesce(sum(case when a.type=''income'' then l.credit_fils-l.debit_fils else -(l.debit_fils-l.credit_fils) end),0)
        from journal_lines l join journal_entries e on e.id=l.entry_id join accounts a on a.id=l.account_id where l.branch_id=b.id and e.entry_date <= $1 and a.type in (''income'',''expense'')) open_profit,
        (select count(*) from documents d where d.branch_id=b.id and d.status in (''draft'',''pending_approval'') and d.doc_type<>''quotation'' and d.doc_date <= $1) drafts
      from branches b order by b.code'),
  ('79778ba24bf39d1632af14762a4b3768', 'select close_year($1::date, $2::uuid[]) n'),
  ('6f03ed41684fd278996972c3b3c6167f', 'select reopen_year($1,$2)'),
  ('d9e73cc88b0931b070e11681071e41be', 'select * from branches order by code'),
  ('6509f179a952a9d54c08f551e4a04e1b', 'select theme from company_settings'),
  ('d331940aba926db3fff5dd9b1d87df78', 'update company_settings set company_name=$1, company_name_ar=$2, address=$3, phone=$4, email=$5, website=$6, footer_note=$7, theme=$8, accent_color=$9,
             logo_data = case when $10::boolean then $11 else logo_data end, updated_at=now()'),
  ('af21d99eb7f32d48d53b120476e81f50', 'update company_settings set vat_registered=$1, trn=$2, vat_rate_bp=$3, default_vat_inclusive=$4, default_recognition=$5, spread_min_months=$6, front_desk_discount_limit_bp=$7, freeze_max_days_year=$8, lock_date=$9, updated_at=now()'),
  ('4f6dc5549e1419bf75f249ab237e428f', 'update branches set vat_applies=$2 where id=$1'),
  ('426bbb7a3349a57f492ce5eb4a6f910b', 'select add_branch($1,$2)'),
  ('2479a9f3a74b594be64031201011dfe9', 'select a.at, a.table_name, a.action, a.row_id, p.full_name who, b.code from audit_log a left join profiles p on p.id=a.user_id left join branches b on b.id=a.branch_id order by a.id desc limit 150')
on conflict (hash) do nothing;
