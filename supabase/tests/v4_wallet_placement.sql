-- v4 WP10 — Wallet dua role + Promoted Placement (QA V4-TV-004..017). Redemption OFF; jalur pakai diuji dengan flag dinyalakan HANYA di dalam transaksi ini.
-- Satu transaksi lalu ROLLBACK. Dijalankan setelah migrasi 20261201a.
-- Dry-run 2026-12-01 (migrasi + tes dalam satu transaksi, rollback): 54/54.
-- Hasil 2026-12-01 di produksi setelah 20261201a (rollback): 54/54.
begin;
create temp table _r (t text, ok boolean, info text) on commit drop;
grant all on _r to authenticated, anon, service_role;
create temp table _v (k text primary key, v text) on commit drop;
grant all on _v to authenticated, anon, service_role;
create or replace function pg_temp.expect_fail(q text) returns text language plpgsql as $$
begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $$;
create or replace function pg_temp.as_user(p_sub text, p_aal text default 'aal1') returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_sub, 'role', 'authenticated', 'aal', p_aal)::text, true)
$$;
create or replace function pg_temp.bal(p uuid, w text, k text) returns bigint language sql as $$
  select (public.st_token_balance(p, w) ->> k)::bigint
$$;

insert into auth.users (id, email, aud, role, email_confirmed_at) values
 ('00000000-0000-0000-0000-0000000e10c1','cmdtv@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e10a1','lrntv@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e10b1','ctrtv@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e10b2','ctrtv2@x.test','authenticated','authenticated', now());
insert into public.st_profiles (id, email, display_name, active_role) values
 ('00000000-0000-0000-0000-0000000e10c1','cmdtv@x.test','Commander TV','commander'),
 ('00000000-0000-0000-0000-0000000e10a1','lrntv@x.test','Learner TV','learner'),
 ('00000000-0000-0000-0000-0000000e10b1','ctrtv@x.test','Contributor TV','trainer'),
 ('00000000-0000-0000-0000-0000000e10b2','ctrtv2@x.test','Contributor Dua','trainer')
on conflict (id) do nothing;
insert into public.st_role_grants (person_id, role) values
 ('00000000-0000-0000-0000-0000000e10c1','commander'), ('00000000-0000-0000-0000-0000000e10a1','learner'),
 ('00000000-0000-0000-0000-0000000e10b1','trainer'), ('00000000-0000-0000-0000-0000000e10b2','trainer');
insert into public.edu_programs (id, slug, data, published, contributor_id) values
 ('00000000-0000-0000-0000-0000000e10e1', 'uji-tv-webinar-zz', '{"title":"Webinar Uji Token","type":"webinar"}', true, '00000000-0000-0000-0000-0000000e10b1');

-- ===== V4-TV-004/005 wallet kosong + struktur =====
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e10a1');
insert into _v select 'wL', public.st_my_wallet()::text;
insert into _r select 'V4-TV-004 wallet learner: saldo 0 + redemption OFF', (v::jsonb -> 'learner' ->> 'available')::int = 0 and not (v::jsonb ->> 'redemption_enabled')::boolean
  and not (v::jsonb ? 'contributor'), v from _v where k = 'wL';
insert into _r select 'V4-TV-009 1-on-1 tidak tersedia', not (v::jsonb ->> 'one_on_one_available')::boolean, '' from _v where k = 'wL';
insert into _r select 'klien tidak bisa menulis ledger', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$insert into public.st_token_ledger (person_id, wallet, delta, state, source, idem_key) values (auth.uid(), 'learner', 99999, 'AVAILABLE', 'curang', 'x')$$) r) q;
insert into _r select 'klien tidak bisa menerbitkan token', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$select public.st_token_award(auth.uid(), 'learner', 100, 'curang', 'x2')$$) r) q;
insert into _r select 'klien tidak bisa reserve langsung', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$select public.st_token_reserve(auth.uid(), 'learner', 'edu', 100000, 10, 'o', 'i')$$) r) q;
insert into _r select 'TOK-019 st_token_redeem tetap ditolak', r like '%belum aktif%', r from (select pg_temp.expect_fail(
  $$select public.st_token_redeem('X', 10)$$) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e10b1');
insert into _r select 'V4-TV-005 wallet contributor: sales + saldo token', (w -> 'contributor' -> 'sales' ->> 'orders')::int = 0 and (w -> 'contributor' ->> 'available')::int = 0
  and jsonb_array_length(w -> 'contributor' -> 'programs') = 1, w::text from (select public.st_my_wallet() w) q;
reset role;

-- ===== V4-TV-014 award idempoten =====
select public.st_token_award('00000000-0000-0000-0000-0000000e10a1', 'learner', 3000, 'campaign_qa', 'award:qa:1');
select public.st_token_award('00000000-0000-0000-0000-0000000e10a1', 'learner', 3000, 'campaign_qa', 'award:qa:1');
insert into _r select 'V4-TV-014 callback ganda tidak menggandakan', pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'available') = 3000,
  pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'available')::text;

-- ===== redemption OFF =====
insert into _r select 'reserve ditolak selama flag OFF', r like '%belum aktif%', r from (select pg_temp.expect_fail(
  $$select public.st_token_reserve('00000000-0000-0000-0000-0000000e10a1', 'learner', 'edu', 100000, 100, 'order:qa1', 'hold:qa1')$$) r) q;

-- ===== cap (V4-TV-007/008/009/012/013) =====
insert into _r select 'V4-TV-007 EDU 20%: harga 100rb → 2000 token', (public.st_token_cap('00000000-0000-0000-0000-0000000e10a1', 'learner', 'edu', 100000) ->> 'max_tokens')::int = 2000, '';
insert into _r select 'V4-TV-007 EDU maks Rp50rb (dibatasi saldo 3000)', (public.st_token_cap('00000000-0000-0000-0000-0000000e10a1', 'learner', 'edu', 1000000) ->> 'max_tokens')::int = 3000, '';
insert into _r select 'V4-TV-008 CV: HPP belum dikonfirmasi → 0', (c ->> 'max_tokens')::int = 0 and c ->> 'reason' like '%HPP%', c::text
  from (select public.st_token_cap('00000000-0000-0000-0000-0000000e10a1', 'learner', 'cv', 49000) c) q;
insert into _r select 'V4-TV-009 1-on-1 tanpa jadwal → 0', (c ->> 'max_tokens')::int = 0 and c ->> 'reason' like '%1-on-1%', c::text
  from (select public.st_token_cap('00000000-0000-0000-0000-0000000e10a1', 'learner', 'service_learner', 500000) c) q;
insert into _r select 'V4-TV-013 AI Tools tidak bisa token', r like '%Coming Soon%', r from (select pg_temp.expect_fail(
  $$select public.st_token_cap('00000000-0000-0000-0000-0000000e10a1', 'learner', 'tools', 100000)$$) r) q;
insert into _r select 'wallet learner tidak untuk placement', r like '%tidak bisa dipakai%', r from (select pg_temp.expect_fail(
  $$select public.st_token_cap('00000000-0000-0000-0000-0000000e10a1', 'learner', 'placement', 100000)$$) r) q;
insert into _r select 'produk gratis tidak bisa ditutup token', r like '%lebih dari 0%', r from (select pg_temp.expect_fail(
  $$select public.st_token_cap('00000000-0000-0000-0000-0000000e10a1', 'learner', 'edu', 0)$$) r) q;

-- ===== V4-TV-015 hold atomik, tidak pernah negatif =====
update public.st_flags set enabled = true where key = 'token_redemption_enabled';
insert into _v select 'h1', public.st_token_reserve('00000000-0000-0000-0000-0000000e10a1', 'learner', 'edu', 100000, 2000, 'order:qa1', 'hold:qa1')::text;
insert into _r select 'reserve idempoten (retry tab sama)', public.st_token_reserve('00000000-0000-0000-0000-0000000e10a1', 'learner', 'edu', 100000, 2000, 'order:qa1', 'hold:qa1')::text = (select v from _v where k = 'h1'), '';
insert into _r select 'V4-TV-004 available/reserved akurat', pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'available') = 1000
  and pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'reserved') = 2000, public.st_token_balance('00000000-0000-0000-0000-0000000e10a1', 'learner')::text;
insert into _r select 'V4-TV-015 tab kedua melebihi saldo ditolak', r like '%Melebihi batas%', r from (select pg_temp.expect_fail(
  $$select public.st_token_reserve('00000000-0000-0000-0000-0000000e10a1', 'learner', 'edu', 100000, 1500, 'order:qa2', 'hold:qa2')$$) r) q;
insert into _r select 'V4-TV-015 saldo tidak negatif', pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'available') >= 0, '';
select public.st_token_settle('order:qa1', true);
insert into _r select 'settle → SPENT, reserved 0', pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'reserved') = 0
  and (select state from public.st_token_ledger where id = (select v::uuid from _v where k = 'h1')) = 'SPENT', '';
select public.st_token_reserve('00000000-0000-0000-0000-0000000e10a1', 'learner', 'edu', 50000, 500, 'order:qa3', 'hold:qa3');
select public.st_token_settle('order:qa3', false);
insert into _r select 'hold dilepas → saldo kembali', pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'available') = 1000, '';

-- ===== ledger append-only =====
insert into _r select 'delta tidak bisa diubah', r like '%append-only%', r from (select pg_temp.expect_fail(
  $$update public.st_token_ledger set delta = -1 where idem_key = 'hold:qa1'$$) r) q;
insert into _r select 'SPENT tidak bisa kembali ke RESERVED', r like '%tidak diizinkan%', r from (select pg_temp.expect_fail(
  $$update public.st_token_ledger set state = 'RESERVED' where idem_key = 'hold:qa1'$$) r) q;

-- ===== penjualan dengan token → kredit Contributor; refund membalik (V4-TV-016) =====
insert into public.edu_orders (id, order_no, order_source, buyer_id, email, email_hash, buyer_name, program_id, program_slug, product, list_price, token_value, cash_charged, status, idempotency_key, access_token_hash)
values ('00000000-0000-0000-0000-0000000e10f1', 'T-TV-0001', 'STUDIO_MEMBER', '00000000-0000-0000-0000-0000000e10a1', 'lrntv@x.test', md5('lrntv@x.test'), 'Learner TV',
 '00000000-0000-0000-0000-0000000e10e1', 'uji-tv-webinar-zz', '{}', 100000, 20000, 80000, 'PAID_VERIFIED', 'idem-tv-0001', 'h');
insert into public.edu_order_splits (order_id, program_id, contributor_id, kind, basis, contributor_share, platform_fee, reserve, token_value, contributor_cash, rule_version)
values ('00000000-0000-0000-0000-0000000e10f1', '00000000-0000-0000-0000-0000000e10e1', '00000000-0000-0000-0000-0000000e10b1', 'sale', 100000, 95000, 4000, 1000, 20000, 75000, 'edu-policy-v1.1');
insert into _r select 'sale bertoken → Contributor +2000 token (T/10)', pg_temp.bal('00000000-0000-0000-0000-0000000e10b1', 'contributor', 'available') = 2000,
  pg_temp.bal('00000000-0000-0000-0000-0000000e10b1', 'contributor', 'available')::text;
-- produksi memakai ref 'order:<id>' untuk kedua sisi; di sini pemakaian learner ber-ref order:qa1
insert into _v select 'rev', (public.st_token_reverse_ref('order:qa1') + public.st_token_reverse_ref('order:00000000-0000-0000-0000-0000000e10f1'))::text;
insert into _r select 'V4-TV-016 refund: learner kembali + contributor dibalik', pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'available') = 3000
  and pg_temp.bal('00000000-0000-0000-0000-0000000e10b1', 'contributor', 'available') = 0, (select v from _v where k = 'rev');
insert into _r select 'V4-TV-016 refund ulang tidak dobel', public.st_token_reverse_ref('order:qa1') = 0 and public.st_token_reverse_ref('order:00000000-0000-0000-0000-0000000e10f1') = 0, '';
insert into _r select 'V4-TV-016 histori tetap (baris REVERSED, bukan hapus)', (select count(*) from public.st_token_ledger where person_id in ('00000000-0000-0000-0000-0000000e10a1','00000000-0000-0000-0000-0000000e10b1') and state = 'REVERSED') = 2
  and exists (select 1 from public.st_token_ledger where idem_key = 'hold:qa1' and state = 'SPENT'), '';

-- ===== V4-TV-012 Services Contributor: 10%/Rp100k + Rp250k per 30 hari =====
select public.st_token_award('00000000-0000-0000-0000-0000000e10b1', 'contributor', 40000, 'campaign_qa', 'award:qa:c');
insert into _r select 'V4-TV-012 10% invoice, maks Rp100rb', (public.st_token_cap('00000000-0000-0000-0000-0000000e10b1', 'contributor', 'service_contributor', 5000000) ->> 'max_tokens')::int = 10000, '';
select public.st_token_reserve('00000000-0000-0000-0000-0000000e10b1', 'contributor', 'service_contributor', 5000000, 10000, 'svc:1', 'svc:1');
select public.st_token_settle('svc:1', true);
select public.st_token_reserve('00000000-0000-0000-0000-0000000e10b1', 'contributor', 'service_contributor', 5000000, 10000, 'svc:2', 'svc:2');
insert into _r select 'V4-TV-012 sisa limit 30 hari Rp50rb', (c ->> 'max_tokens')::int = 5000 and (c ->> 'used_30d_idr')::numeric = 200000, c::text
  from (select public.st_token_cap('00000000-0000-0000-0000-0000000e10b1', 'contributor', 'service_contributor', 5000000) c) q;
insert into _r select 'V4-TV-012 pecah transaksi tidak lolos limit', r like '%Melebihi batas%', r from (select pg_temp.expect_fail(
  $$select public.st_token_reserve('00000000-0000-0000-0000-0000000e10b1', 'contributor', 'service_contributor', 600000, 6000, 'svc:3', 'svc:3')$$) r) q;
insert into _r select 'placement: 20% fee', (public.st_token_cap('00000000-0000-0000-0000-0000000e10b1', 'contributor', 'placement', 300000) ->> 'max_tokens')::int = 6000, '';

-- ===== V4-TV-017 kedaluwarsa + pengingat =====
update public.st_flags set enabled = false where key = 'token_redemption_enabled';
select public.st_token_award('00000000-0000-0000-0000-0000000e10a1', 'learner', 400, 'campaign_qa', 'award:qa:exp', now() + interval '10 days');
insert into _r select 'V4-TV-017 akan kedaluwarsa terlihat', pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'expiring_soon') = 400
  and public.st_token_balance('00000000-0000-0000-0000-0000000e10a1', 'learner') ->> 'next_expiry' is not null, public.st_token_balance('00000000-0000-0000-0000-0000000e10a1', 'learner')::text;
select public.st_token_expiry_sweep();
select public.st_token_expiry_sweep();
insert into _r select 'V4-TV-017 pengingat sekali', count(*) = 1, count(*)::text from public.st_notifications
  where recipient_id = '00000000-0000-0000-0000-0000000e10a1' and kind = 'wallet.token.expiring';
select public.st_token_award('00000000-0000-0000-0000-0000000e10a1', 'learner', 250, 'campaign_qa', 'award:qa:old', now() - interval '1 day');
insert into _r select 'lot lewat tanggal tidak dihitung tersedia', pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'available') = 3400, '';
select public.st_token_expiry_sweep();
select public.st_token_expiry_sweep();
insert into _r select 'sweep: EXPIRED sekali untuk sisa lot', (select count(*) from public.st_token_ledger where idem_key like 'exp:%' and person_id = '00000000-0000-0000-0000-0000000e10a1') = 1
  and (select delta from public.st_token_ledger where idem_key like 'exp:%' and person_id = '00000000-0000-0000-0000-0000000e10a1') = -250
  and pg_temp.bal('00000000-0000-0000-0000-0000000e10a1', 'learner', 'available') = 3400, '';

-- ===== placement (V4-TV-010/011) =====
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e10b1');
insert into _r select 'placement ditolak selama flag OFF', r like '%belum dibuka%', r from (select pg_temp.expect_fail(
  $$select public.st_placement_request('00000000-0000-0000-0000-0000000e10e1', 'edu_programs', current_date + 5, 1)$$) r) q;
insert into _r select 'klien tidak bisa menulis placement langsung', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$insert into public.st_promoted_placements (program_id, contributor_id, slot, starts_on, ends_on, status) values ('00000000-0000-0000-0000-0000000e10e1', auth.uid(), 'edu_home', current_date, current_date, 'live')$$) r) q;
reset role;
update public.st_flags set enabled = true, config = config || '{"fee_per_week_idr":150000}' where key = 'paid_placement_enabled';
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e10b2');
insert into _r select 'placement program orang lain ditolak', r like '%milikmu%', r from (select pg_temp.expect_fail(
  $$select public.st_placement_request('00000000-0000-0000-0000-0000000e10e1', 'edu_programs', current_date + 5, 1)$$) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e10a1');
insert into _r select 'learner tidak bisa mengajukan placement', r like '%Contributor%', r from (select pg_temp.expect_fail(
  $$select public.st_placement_request('00000000-0000-0000-0000-0000000e10e1', 'edu_programs', current_date + 5, 1)$$) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e10b1');
insert into _r select 'mulai terlalu cepat ditolak', r like '%H+2%', r from (select pg_temp.expect_fail(
  $$select public.st_placement_request('00000000-0000-0000-0000-0000000e10e1', 'edu_programs', current_date, 1)$$) r) q;
insert into _v select 'pl', public.st_placement_request('00000000-0000-0000-0000-0000000e10e1', 'edu_programs', current_date + 3, 2, 'Promo batch Desember')::text;
insert into _r select 'pengajuan → review, label Promosi, fee dari config', status = 'review' and label = 'Promosi' and fee_cash = 300000 and ends_on = starts_on + 13, row_to_json(p)::text
  from public.st_promoted_placements p where id = (select v::uuid from _v where k = 'pl');
insert into _r select 'contributor tidak bisa menyetujui sendiri', r like '%Hanya Commander%', r from (select pg_temp.expect_fail(
  format($$select public.st_placement_decide(%L, true, 'setuju sendiri')$$, (select v from _v where k = 'pl'))) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e10c1', 'aal2');
select public.st_placement_decide((select v::uuid from _v where k = 'pl'), true, 'Relevan, kualitas cukup');
insert into _r select 'approval diaudit', exists (select 1 from public.st_audit where action = 'placement.approve' and entity_id = (select v from _v where k = 'pl')), '';
insert into _r select 'commander tidak bisa menandai tayang (dibayar)', r like '%permission denied%', r from (select pg_temp.expect_fail(
  format($$select public.st_placement_activate(%L)$$, (select v from _v where k = 'pl'))) r) q;
reset role;
set local role anon;
insert into _r select 'disetujui belum dibayar → tidak tayang', count(*) = 0, count(*)::text from public.edu_promotions('edu_programs');
reset role;
select public.st_placement_activate((select v::uuid from _v where k = 'pl'));
update public.st_promoted_placements set starts_on = current_date where id = (select v::uuid from _v where k = 'pl');
set local role anon;
insert into _r select 'V4-TV-010 tayang hanya di inventori Promosi berlabel', count(*) = 1 and bool_and(label = 'Promosi') and bool_and(slug = 'uji-tv-webinar-zz'), count(*)::text
  from public.edu_promotions('edu_programs');
insert into _r select 'slot lain tidak ikut', count(*) = 0, '' from public.edu_promotions('edu_home');
insert into _r select 'anon tidak bisa baca tabel placement', r like '%permission denied%', r from (select pg_temp.expect_fail($$select count(*) from public.st_promoted_placements$$) r) q;
reset role;
insert into _r select 'V4-TV-011 rekomendasi personal tidak membaca placement', not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace
  and (proname like 'st_discovery%' or proname in ('st_my_path','st_path_state','st_my_report')) and prosrc ilike '%promoted%'), '';
update public.st_flags set enabled = false where key = 'paid_placement_enabled';
set local role anon;
insert into _r select 'flag OFF → promosi hilang', count(*) = 0, '' from public.edu_promotions('edu_programs');
reset role;
update public.st_promoted_placements set ends_on = current_date - 1, starts_on = current_date - 3 where id = (select v::uuid from _v where k = 'pl');
select public.st_placement_sweep();
insert into _r select 'sweep: live lewat periode → ended', (select status from public.st_promoted_placements where id = (select v::uuid from _v where k = 'pl')) = 'ended', '';

-- ===== wallet contributor memuat placement =====
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e10b1');
insert into _r select 'wallet contributor: placement & token terlihat', jsonb_array_length(w -> 'contributor' -> 'placements') = 1 and (w -> 'contributor' -> 'sales' ->> 'token_value')::numeric = 20000, w::text
  from (select public.st_my_wallet() w) q;
reset role;

-- ===== konfigurasi =====
insert into _r select 'edu_policy v1.1 memuat cap CV & placement', (config ->> 'cv_token_max_pct')::int = 20 and (config ->> 'placement_token_max_pct')::int = 20 and config ->> 'version' = 'edu-policy-v1.1', ''
  from public.st_flags where key = 'edu_policy';

select count(*) filter (where ok) || '/' || count(*) as hasil from _r;
select t, info from _r where ok is not true;
rollback;
