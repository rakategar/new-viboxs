-- v4 WP07 — rekening bank terenkripsi + kerangka payout otomatis (QA V4-BP-001..004, V4-FA-004..012, TOK-022/RAN-010 makna baru).
-- Satu transaksi lalu ROLLBACK. Dijalankan setelah migrasi 20261130a.
-- Hasil 2026-11-30 (produksi setelah 20261130a+b, rollback): 48/48. Kasus V4-FA-009 awalnya gagal karena Finance (FINANCE_APPROVE) tak bisa melihat st_payouts → diperbaiki di 20261130b.
-- 2026-12-01 (WP12): cek 'Ranger tak bisa memverifikasi' memanggil RPC dengan id acak (subquery ke tabel rekening
-- ditolak lebih dulu oleh grant, sehingga guard RPC tak teruji). Guard RPC: 'Hanya Commander/Finance.' → 48/48.
-- 2026-12-02 (v4.1): payout otomatis dinonaktifkan (cron dihapus), kerangka tetap; st_my_payout_summary + st_payout_inflight kini juga menghitung pengajuan pencairan → 48/48.
begin;
create temp table _r (t text, ok boolean, info text) on commit drop;
grant all on _r to authenticated, anon, service_role;
create temp table _ids (k text primary key, v uuid) on commit drop;
grant all on _ids to authenticated, anon, service_role;
create temp table _v (k text primary key, v text) on commit drop;
grant all on _v to authenticated, anon, service_role;
create or replace function pg_temp.expect_fail(q text) returns text language plpgsql as $$
begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $$;
-- JWT dengan login segar (amr timestamp = sekarang) / aal2 / login lama.
create or replace function pg_temp.as_user(p_sub text, p_extra jsonb default '{}') returns void language sql as $$
  select set_config('request.jwt.claims', (jsonb_build_object('sub', p_sub, 'role', 'authenticated', 'aal', 'aal1',
    'amr', jsonb_build_array(jsonb_build_object('method', 'password', 'timestamp', extract(epoch from now())::bigint))) || p_extra)::text, true)
$$;

insert into auth.users (id, email, aud, role, email_confirmed_at) values
 ('00000000-0000-0000-0000-0000000b7c01','cmdbp@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000b7f01','finbp@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000b7a01','rangerbp@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000b7a02','trainerbp@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000b7a03','learnerbp@x.test','authenticated','authenticated', now());
insert into public.st_profiles (id, email, display_name, active_role) values
 ('00000000-0000-0000-0000-0000000b7c01','cmdbp@x.test','Commander BP','commander'),
 ('00000000-0000-0000-0000-0000000b7f01','finbp@x.test','Finance BP','operator'),
 ('00000000-0000-0000-0000-0000000b7a01','rangerbp@x.test','Ranger BP','ranger'),
 ('00000000-0000-0000-0000-0000000b7a02','trainerbp@x.test','Trainer BP','trainer'),
 ('00000000-0000-0000-0000-0000000b7a03','learnerbp@x.test','Learner BP','learner')
on conflict (id) do nothing;
insert into public.st_role_grants (person_id, role) values ('00000000-0000-0000-0000-0000000b7c01','commander'), ('00000000-0000-0000-0000-0000000b7f01','operator'),
 ('00000000-0000-0000-0000-0000000b7a01','ranger'), ('00000000-0000-0000-0000-0000000b7a02','trainer'), ('00000000-0000-0000-0000-0000000b7a03','learner');
insert into public.st_staff_permissions (person_id, permission) values ('00000000-0000-0000-0000-0000000b7f01','FINANCE_APPROVE');
with x as (insert into public.st_payables (beneficiary_id, source_type, label, amount, status) values ('00000000-0000-0000-0000-0000000b7a01', 'adjustment', 'Uji honor BP', 300000, 'approved') returning id)
insert into _ids select 'payable', id from x;

set local role authenticated;
-- ===== Ranger: simpan rekening =====
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000b7a01","role":"authenticated","aal":"aal1","amr":[{"method":"password","timestamp":1000}]}', true);
insert into _r select 'V4-BP-003 tanpa step-up ditolak', r like 'STEP_UP_REQUIRED%', r from (select pg_temp.expect_fail(
  $$select public.st_beneficiary_save('Ranger BP', 'bca', 'BCA', '1234567890')$$) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7a01');
insert into _r select 'V4-BP-004 nomor bukan angka ditolak', r like '%6–20 digit%', r from (select pg_temp.expect_fail(
  $$select public.st_beneficiary_save('Ranger BP', 'bca', 'BCA', '12AB567890')$$) r) q;
insert into _r select 'V4-BP-001 simpan setelah login ulang', (public.st_beneficiary_save('Ranger BP', 'bca', 'BCA', '1234-5678-90') ->> 'version')::int = 1, '';
insert into _r select 'V4-BP-001 tabel tak bisa dibaca klien', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$select count(*) from public.st_payment_beneficiaries$$) r) q;
insert into _r select 'V4-BP-001 hanya 4 digit terakhir', b ->> 'account_masked' = '•••• 7890' and b::text not like '%1234567890%' and b ->> 'verify_status' = 'pending', b::text
  from (select public.st_my_beneficiary() b) q;
reset role;
insert into _r select 'V4-BP-001 tersimpan terenkripsi', convert_from(account_enc, 'LATIN1') not like '%1234567890%' and account_last4 = '7890', ''
  from public.st_payment_beneficiaries where person_id = '00000000-0000-0000-0000-0000000b7a01';
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7a02');
insert into _r select 'V4-BP-002 Kontributor simpan rekening', (public.st_beneficiary_save('Trainer BP', 'mandiri', 'Mandiri', '9988776655', 'personal', '1234567890123456') ->> 'version')::int = 1, '';
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7a03');
insert into _r select 'learner biasa tak bisa simpan rekening', r like '%hanya untuk Ranger dan Kontributor%', r from (select pg_temp.expect_fail(
  $$select public.st_beneficiary_save('Learner BP', 'bca', 'BCA', '1112223334')$$) r) q;

-- ubah rekening → versi 2, tahan 24 jam, notifikasi keamanan + email + audit
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7a01');
insert into _r select 'V4-BP-003 ubah rekening → versi 2 + masa tahan', (r ->> 'version')::int = 2 and (r ->> 'hold_until')::timestamptz > now() + interval '23 hour', r::text
  from (select public.st_beneficiary_save('Ranger BP', 'bni', 'BNI', '5555666677') r) q;
insert into _r select 'V4-BP-003 notifikasi keamanan', count(*) = 2, count(*)::text from public.st_notifications where recipient_id = auth.uid() and kind = 'security.bank_changed';
reset role;
insert into _r select 'V4-BP-003 email keamanan diantrikan tanpa nomor lengkap', count(*) = 2 and bool_and(payload::text not like '%5555666677%'), count(*)::text
  from public.st_outbox where topic = 'security.bank_changed' and subject_id = '00000000-0000-0000-0000-0000000b7a01';
insert into _r select 'V4-BP-003 audit tanpa nomor lengkap', count(*) = 2 and bool_and(detail::text not like '%5555666677%'), count(*)::text
  from public.st_audit where entity = 'st_payment_beneficiaries' and actor_id = '00000000-0000-0000-0000-0000000b7a01';
set local role authenticated;
insert into _r select 'Ranger tak bisa membuka daftar rekening', r like '%Hanya Commander/Finance%', r from (select pg_temp.expect_fail(
  $$select * from public.st_beneficiaries_admin()$$) r) q;
insert into _r select 'Ranger tak bisa memverifikasi', r like '%Hanya Commander/Finance%', r from (select pg_temp.expect_fail(
  $$select public.st_beneficiary_verify(gen_random_uuid(), true, 'cek sendiri')$$) r) q;
insert into _r select 'RPC service-only tertutup untuk klien', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$select public.st_payout_apply_event('midtrans_iris', 'x', 'completed', 1, 'webhook', true)$$) r) q;

-- ===== Commander / Finance =====
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7c01', '{"app_metadata":{"role":"admin"}}');
insert into _ids select 'ben', id from public.st_beneficiaries_admin() where person_id = '00000000-0000-0000-0000-0000000b7a01';
insert into _r select 'daftar admin tersamar', (select account_masked from public.st_beneficiaries_admin() where id = (select v from _ids where k = 'ben')) = '•••• 6677', '';
insert into _r select 'reveal tanpa aal2 ditolak', r like 'MFA_REQUIRED%', r from (select pg_temp.expect_fail(
  $$select public.st_beneficiary_reveal((select v from _ids where k = 'ben'), 'transfer manual')$$) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7c01', '{"app_metadata":{"role":"admin"},"aal":"aal2"}');
insert into _v select 'reveal', public.st_beneficiary_reveal((select v from _ids where k = 'ben'), 'transfer manual') ->> 'account';
insert into _r select 'reveal aal2 + alasan → nomor + audit', (select v from _v where k = 'reveal') = '5555666677'
  and exists (select 1 from public.st_audit where action = 'beneficiary.reveal' and entity_id = (select v from _ids where k = 'ben')::text), '';
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7c01', '{"app_metadata":{"role":"admin"}}');
insert into _r select 'payout melebihi sisa ditolak', r like '%melebihi sisa%', r from (select pg_temp.expect_fail(
  $$select public.st_payout_request((select v from _ids where k = 'payable'), 300001)$$) r) q;
insert into _ids select 'po1', public.st_payout_request((select v from _ids where k = 'payable'), 100000, 'termin 1');
insert into _r select 'payout masuk antrean QUEUED', (select status from public.st_payouts where id = (select v from _ids where k = 'po1')) = 'QUEUED', '';
insert into _r select 'V4-FA-005 pengaju tak bisa menyetujui sebagai Finance', r like 'Dual control%', r from (select pg_temp.expect_fail(
  $$select public.st_payout_finance_decide((select v from _ids where k = 'po1'), true)$$) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7a01');
insert into _r select 'V4-FA-005 Ranger tak bisa approve', r like '%Hanya Finance%', r from (select pg_temp.expect_fail(
  $$select public.st_payout_finance_decide((select v from _ids where k = 'po1'), true)$$) r) q;
insert into _r select 'Ranger tak melihat tabel payout', count(*) = 0, count(*)::text from public.st_payouts;
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7f01');
insert into _v select 'fd1', public.st_payout_finance_decide((select v from _ids where k = 'po1'), true);
insert into _r select 'V4-FA-009 gate gagal → MANUAL_PROCESSING berlabel', (select v from _v where k = 'fd1') = 'MANUAL_PROCESSING'
  and (select manual_reason from public.st_payouts where id = (select v from _ids where k = 'po1')) like '%Rekening terverifikasi%Flag automatic_payouts%',
  (select manual_reason from public.st_payouts where id = (select v from _ids where k = 'po1'));
insert into _r select 'V4-BP-004 payout terblokir saat rekening belum valid', (select x ->> 'ok' from jsonb_array_elements(public.st_payout_gate((select v from _ids where k = 'po1'))) x where x ->> 'gate' = 'beneficiary') = 'false', '';
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7c01', '{"app_metadata":{"role":"admin"}}');
select public.st_payout_cancel((select v from _ids where k = 'po1'), 'uji: diganti otomatis');

-- ===== siapkan otomatis: verifikasi provider, lewati masa tahan, nyalakan flag =====
reset role;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
insert into _r select 'verifikasi provider versi lama diabaikan', public.st_beneficiary_set_verification((select v from _ids where k = 'ben'), 1, 'verified', 'RANGER BP', 'cocok') = 'stale', '';
insert into _r select 'verifikasi provider versi aktif', public.st_beneficiary_set_verification((select v from _ids where k = 'ben'), 2, 'verified', 'RANGER BP', 'Nama cocok') = 'verified', '';
reset role;
update public.st_payment_beneficiaries set hold_until = now() - interval '1 minute' where id = (select v from _ids where k = 'ben');
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7c01', '{"app_metadata":{"role":"admin"}}');
insert into _r select 'flag tak bisa ON tanpa provider', r like '%Pilih provider%', r from (select pg_temp.expect_fail(
  $$select public.st_payout_settings_set(true, '{"provider":"none"}')$$) r) q;
select public.st_payout_settings_set(true, '{"provider":"midtrans_iris","env":"sandbox","daily_budget":1000000,"max_per_payout":500000}');
insert into _ids select 'po2', public.st_payout_request((select v from _ids where k = 'payable'), 100000, 'termin 1');
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7f01');
insert into _r select 'semua gate lolos → tetap QUEUED', public.st_payout_finance_decide((select v from _ids where k = 'po2'), true) = 'QUEUED', '';
reset role;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
insert into _r select 'V4-FA-004 klaim sekali dengan rekening terdekripsi', jsonb_array_length(c) = 1 and c -> 0 ->> 'account' = '5555666677' and c -> 0 ->> 'bank' = 'bni', jsonb_array_length(c)::text
  from (select public.st_payout_claim() c) q;
insert into _r select 'V4-FA-004 klaim kedua kosong (idempoten)', jsonb_array_length(public.st_payout_claim()) = 0, '';
select public.st_payout_dispatch_result((select v from _ids where k = 'po2'), true, 'IRIS-REF-1', 'queued', null);
insert into _r select 'V4-FA-003 webhook palsu ditolak', public.st_payout_apply_event('midtrans_iris', 'IRIS-REF-1', 'completed', 100000, 'webhook', false) = 'invalid_signature'
  and (select count(*) from public.st_payments where payable_id = (select v from _ids where k = 'payable')) = 0, '';
insert into _r select 'V4-FA-007 callback tertunda tetap PROCESSING', public.st_payout_apply_event('midtrans_iris', 'IRIS-REF-1', 'processed', 100000, 'webhook', true) = 'pending'
  and (select status from public.st_payouts where id = (select v from _ids where k = 'po2')) = 'PAYOUT_PROCESSING'
  and not exists (select 1 from public.st_notifications where recipient_id = '00000000-0000-0000-0000-0000000b7a01' and title like 'Pembayaran%berhasil'), '';
insert into _v select 'settle', public.st_payout_apply_event('midtrans_iris', 'IRIS-REF-1', 'completed', 100000, 'webhook', true);
insert into _r select 'settlement → PAID + st_payments', (select v from _v where k = 'settle') = 'paid'
  and (select status from public.st_payouts where id = (select v from _ids where k = 'po2')) = 'PAID', '';
insert into _r select 'V4-FA-008 webhook ganda tak menggandakan uang', public.st_payout_apply_event('midtrans_iris', 'IRIS-REF-1', 'completed', 100000, 'webhook', true) = 'duplicate'
  and public.st_payout_apply_event('midtrans_iris', 'IRIS-REF-1', 'completed', 100000, 'poll', true) = 'duplicate'
  and (select count(*) from public.st_payments where payable_id = (select v from _ids where k = 'payable')) = 1, '';
insert into _r select 'V4-FA-007 event lama setelah PAID tak menurunkan status', public.st_payout_apply_event('midtrans_iris', 'IRIS-REF-1', 'queued', 100000, 'webhook', true) = 'pending'
  and (select status from public.st_payouts where id = (select v from _ids where k = 'po2')) = 'PAID', '';
insert into _r select 'V4-FA-011 sebagian → partially_paid', (select status from public.st_payables where id = (select v from _ids where k = 'payable')) = 'partially_paid', '';
insert into _r select 'V4-FA-010 / V4-BP-008 notifikasi berhasil hanya setelah PAID', (select count(*) from public.st_notifications where recipient_id = '00000000-0000-0000-0000-0000000b7a01' and title = 'Pembayaran sebagian berhasil') = 1, '';

-- gagal di provider → FAILED tanpa notifikasi berhasil, lalu dilunasi manual dengan bukti
reset role;
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7c01', '{"app_metadata":{"role":"admin"}}');
insert into _ids select 'po3', public.st_payout_request((select v from _ids where k = 'payable'), 50000);
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7f01');
select public.st_payout_finance_decide((select v from _ids where k = 'po3'), true);
reset role;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.st_payout_claim();
select public.st_payout_dispatch_result((select v from _ids where k = 'po3'), true, 'IRIS-REF-2', 'queued', null);
insert into _v select 'fail', public.st_payout_apply_event('midtrans_iris', 'IRIS-REF-2', 'failed', 50000, 'webhook', true, '{}', 'Rekening tutup');
insert into _r select 'V4-FA-006 callback gagal → PAYOUT_FAILED tanpa notifikasi berhasil', (select v from _v where k = 'fail') = 'failed'
  and (select status from public.st_payouts where id = (select v from _ids where k = 'po3')) = 'PAYOUT_FAILED'
  and (select count(*) from public.st_notifications where recipient_id = '00000000-0000-0000-0000-0000000b7a01' and title like 'Pembayaran%berhasil') = 1, '';
reset role;
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7c01', '{"app_metadata":{"role":"admin"}}');
insert into _r select 'V4-FA-009 manual tanpa bukti ditolak', r like '%wajib melampirkan bukti%', r from (select pg_temp.expect_fail(
  $$select public.st_payout_manual_settle((select v from _ids where k = 'po3'), 'TRF-0001', current_date, 'bank_transfer', null, null)$$) r) q;
insert into _v select 'manual', public.st_payout_manual_settle((select v from _ids where k = 'po3'), 'TRF-0001', current_date, 'bank_transfer',
  'payments/' || (select v from _ids where k = 'payable') || '/bukti.pdf', repeat('a', 64));
insert into _r select 'V4-FA-009 manual dengan bukti → PAID manual', (select v from _v where k = 'manual') = 'partially_paid'
  and (select status || '/' || provider from public.st_payouts where id = (select v from _ids where k = 'po3')) = 'PAID/manual', '';
insert into _r select 'catat manual tak bisa melampaui sisa + payout berjalan', r like '%melebihi sisa%', r from (select pg_temp.expect_fail(
  $$select public.st_record_payment((select v from _ids where k = 'payable'), 150001, 'TRF-0002', current_date)$$) r) q;

-- mismatch rekonsiliasi → freeze
insert into _ids select 'po4', public.st_payout_request((select v from _ids where k = 'payable'), 20000);
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7f01');
select public.st_payout_finance_decide((select v from _ids where k = 'po4'), true);
reset role;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.st_payout_claim();
select public.st_payout_dispatch_result((select v from _ids where k = 'po4'), true, 'IRIS-REF-3', 'queued', null);
insert into _v select 'mm', public.st_payout_apply_event('midtrans_iris', 'IRIS-REF-3', 'completed', 99999, 'webhook', true);
insert into _r select 'V4-FA-012 nominal tak cocok → freeze + flag OFF', (select v from _v where k = 'mm') = 'mismatch'
  and (select not enabled and (config ->> 'frozen')::boolean from public.st_flags where key = 'automatic_payouts')
  and (select hold_reason is not null from public.st_payables where id = (select v from _ids where k = 'payable'))
  and (select count(*) from public.st_payments where payable_id = (select v from _ids where k = 'payable')) = 2, '';
reset role;
insert into _r select 'V4-FA-012 alert ke Commander/Finance', count(*) >= 2, count(*)::text from public.st_notifications where kind = 'finance.payout_alert' and title like 'FREEZE%';
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7c01', '{"app_metadata":{"role":"admin"}}');
insert into _r select 'flag tak bisa ON saat freeze', r like '%di-freeze%', r from (select pg_temp.expect_fail(
  $$select public.st_payout_settings_set(true, '{"provider":"midtrans_iris"}')$$) r) q;
insert into _r select 'payable ditahan tak bisa diajukan lagi', r like '%ditahan%', r from (select pg_temp.expect_fail(
  $$select public.st_payout_request((select v from _ids where k = 'payable'), 1000)$$) r) q;

-- ringkasan penerima
select pg_temp.as_user('00000000-0000-0000-0000-0000000b7a01');
insert into _r select 'ringkasan agreed/earned/paid/pending', (s ->> 'paid')::numeric = 150000 and (s ->> 'earned')::numeric = 300000 and jsonb_array_length(s -> 'payouts') = 3
  and s::text not like '%IRIS-REF%', s::text from (select public.st_my_payout_summary() s) q;
reset role;
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
insert into _r select 'anon tak bisa membaca rekening', r like '%permission denied%', r from (select pg_temp.expect_fail($$select public.st_my_beneficiary()$$) r) q;
reset role;

select count(*) filter (where ok) || '/' || count(*) as hasil from _r;
select t, info from _r where ok is not true;
rollback;
