-- v4.1 — pengajuan pencairan (biaya Rp10.000, SLA 3 hari kerja, transfer manual berbukti), DOKU menggantikan Midtrans,
-- payout otomatis OFF, CMS EDU untuk Commander, daftar akun untuk manajemen user.
-- Satu transaksi lalu ROLLBACK. Dijalankan setelah migrasi 20261202a.
-- Hasil 2026-12-02 (produksi, rollback): 36/36. Catatan: semua baris dalam satu transaksi punya created_at sama → cari per status, bukan urutan.
begin;
create temp table _r (t text, ok boolean, info text) on commit drop;
grant all on _r to authenticated, anon, service_role;
create temp table _ids (k text primary key, v uuid) on commit drop;
grant all on _ids to authenticated, anon, service_role;
create or replace function pg_temp.expect_fail(q text) returns text language plpgsql as $$
begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $$;
create or replace function pg_temp.as_user(p_sub text) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_sub, 'role', 'authenticated', 'aal', 'aal1',
    'amr', jsonb_build_array(jsonb_build_object('method', 'password', 'timestamp', extract(epoch from now())::bigint)))::text, true)
$$;

insert into auth.users (id, email, aud, role, email_confirmed_at) values
 ('00000000-0000-0000-0000-00000000d1c1','cmdwd@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-00000000d1a1','rangerwd@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-00000000d1a2','ranger2wd@x.test','authenticated','authenticated', now());
insert into public.st_profiles (id, email, display_name, active_role) values
 ('00000000-0000-0000-0000-00000000d1c1','cmdwd@x.test','Commander WD','commander'),
 ('00000000-0000-0000-0000-00000000d1a1','rangerwd@x.test','Ranger WD','ranger'),
 ('00000000-0000-0000-0000-00000000d1a2','ranger2wd@x.test','Ranger2 WD','ranger')
on conflict (id) do nothing;
insert into public.st_role_grants (person_id, role) values ('00000000-0000-0000-0000-00000000d1c1','commander'),
 ('00000000-0000-0000-0000-00000000d1a1','ranger'), ('00000000-0000-0000-0000-00000000d1a2','ranger');
with x as (insert into public.st_payables (beneficiary_id, source_type, label, amount, status, created_at) values
  ('00000000-0000-0000-0000-00000000d1a1', 'adjustment', 'Honor A', 60000, 'approved', now() - interval '3 days') returning id) insert into _ids select 'p1', id from x;
with x as (insert into public.st_payables (beneficiary_id, source_type, label, amount, status, created_at) values
  ('00000000-0000-0000-0000-00000000d1a1', 'adjustment', 'Honor B', 150000, 'approved', now() - interval '2 days') returning id) insert into _ids select 'p2', id from x;
insert into public.st_payables (beneficiary_id, source_type, label, amount, status) values
  ('00000000-0000-0000-0000-00000000d1a1', 'adjustment', 'Honor C (belum disetujui)', 50000, 'pending_approval');
insert into public.st_payables (beneficiary_id, source_type, label, amount, status, hold_reason) values
  ('00000000-0000-0000-0000-00000000d1a1', 'adjustment', 'Honor D (ditahan)', 30000, 'approved', 'refund hold');
insert into public.st_payables (beneficiary_id, source_type, label, amount, status) values
  ('00000000-0000-0000-0000-00000000d1a2', 'adjustment', 'Honor R2', 80000, 'approved');

-- ===== Switch v4.1 =====
insert into _r select 'gateway order baru = doku', pg_get_functiondef('public.edu_create_order(text, text, text, text, uuid, text, text, boolean, text, jsonb, jsonb, boolean)'::regprocedure) like '%else ''doku'' end%', '';
insert into _r select 'payout otomatis OFF + cron dihapus', (select not enabled from public.st_flags where key = 'automatic_payouts') and not exists (select 1 from cron.job where jobname = 'st-payout-dispatch'), '';
insert into _r select 'flag pencairan ON, biaya 10.000, SLA 3', (select enabled and (config ->> 'fee_idr')::int = 10000 and (config ->> 'sla_workdays')::int = 3 from public.st_flags where key = 'payout_withdrawal'), '';
insert into _r select 'SLA: Jumat + 3 hari kerja = Rabu 17:00 WIB',
  public.st_add_workdays('2026-12-04 10:00+07', 3) = '2026-12-09 17:00+07'::timestamptz, public.st_add_workdays('2026-12-04 10:00+07', 3)::text;

set local role authenticated;
-- ===== Ranger: rekening + saldo =====
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1a1');
insert into _r select 'Ranger simpan rekening', (public.st_beneficiary_save('Ranger WD', 'bca', 'BCA', '5550001111') ->> 'version')::int = 1, '';
reset role;
update public.st_payment_beneficiaries set hold_until = null where person_id = '00000000-0000-0000-0000-00000000d1a1';
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1a1');
insert into _r select 'saldo = disetujui & tidak ditahan (210.000)', (s ->> 'payable')::numeric = 210000 and (s ->> 'on_hold')::numeric = 30000 and (s ->> 'agreed')::numeric = 50000
  and (s -> 'withdraw' ->> 'fee')::numeric = 10000 and (s -> 'withdraw' ->> 'min')::numeric = 50000, s::text from (select public.st_my_payout_summary() s) q;
insert into _r select 'di bawah minimum ditolak', r like 'Minimal pencairan%', r from (select pg_temp.expect_fail($$select public.st_withdrawal_request(40000)$$) r) q;
insert into _r select 'melebihi saldo ditolak', r like '%melebihi saldo%', r from (select pg_temp.expect_fail($$select public.st_withdrawal_request(220000)$$) r) q;
insert into _r select 'tabel pencairan tak bisa dibaca klien', r like '%permission denied%', r from (select pg_temp.expect_fail($$select count(*) from public.st_withdrawals$$) r) q;
with x as (select public.st_withdrawal_request(120000, 'tolong cepat') j) insert into _ids select 'w1', (j ->> 'id')::uuid from x;
insert into _r select 'ajukan 120.000 → bersih 110.000', true, '';
insert into _r select 'pengajuan kedua saat masih berjalan ditolak', r like 'Masih ada pengajuan%', r from (select pg_temp.expect_fail($$select public.st_withdrawal_request(50000)$$) r) q;
insert into _r select 'saldo turun, sedang dicairkan 120.000', (s ->> 'payable')::numeric = 90000 and (s ->> 'payout_pending')::numeric = 120000
  and s -> 'withdrawals' -> 0 ->> 'status' = 'REQUESTED' and (s -> 'withdrawals' -> 0 ->> 'net')::numeric = 110000, s::text from (select public.st_my_payout_summary() s) q;
insert into _r select 'Ranger tak bisa melihat antrean', r like 'Hanya Commander%', r from (select pg_temp.expect_fail($$select public.st_withdrawals_admin()$$) r) q;
insert into _r select 'Ranger tak bisa melunasi', r like 'Hanya Commander%', r from (select pg_temp.expect_fail(
  format($$select public.st_withdrawal_settle(%L, 'REF123', current_date, 'payments/withdrawals/%s/x.pdf', repeat('a', 64))$$, (select v from _ids where k = 'w1'), (select v from _ids where k = 'w1'))) r) q;
insert into _r select 'Ranger tak bisa melihat daftar akun', r like 'Hanya Commander%', r from (select pg_temp.expect_fail($$select count(*) from public.st_admin_accounts()$$) r) q;
insert into _r select 'Ranger bukan admin CMS', not public.is_admin(), '';
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1a2');
insert into _r select 'tanpa rekening ditolak', r like 'Isi rekening payout%', r from (select pg_temp.expect_fail($$select public.st_withdrawal_request(60000)$$) r) q;

-- ===== Commander =====
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1c1');
insert into _r select 'Commander (grant, bukan app_metadata) = admin CMS', public.is_admin(), '';
insert into _r select 'Commander melihat daftar akun', (select count(*) from public.st_admin_accounts() where email = 'rangerwd@x.test') = 1, '';
insert into _r select 'antrean: 1 terbuka, alokasi FIFO 60.000 + 60.000',
  (select count(*) from jsonb_array_elements(a) e where (e ->> 'open')::boolean) = 1
  and (select (e -> 'items')::text from jsonb_array_elements(a) e where e ->> 'id' = (select v::text from _ids where k = 'w1')) like '%Honor A%60000%'
  and (select (e ->> 'net')::numeric from jsonb_array_elements(a) e where e ->> 'id' = (select v::text from _ids where k = 'w1')) = 110000, a::text
  from (select public.st_withdrawals_admin() a) q;
insert into _r select 'catat transfer langsung tidak bisa membayar saldo yang diajukan', r like '%Nominal melebihi sisa payable%', r from (select pg_temp.expect_fail(
  format($$select public.st_record_payment(%L, 150000, 'REF-LANGSUNG', current_date)$$, (select v from _ids where k = 'p2'))) r) q;
insert into _r select 'lunas tanpa bukti ditolak', r like 'Lampirkan bukti%', r from (select pg_temp.expect_fail(
  format($$select public.st_withdrawal_settle(%L, 'REF123', current_date, null, null)$$, (select v from _ids where k = 'w1'))) r) q;
insert into _r select 'lokasi bukti asing ditolak', r like 'Lokasi bukti%', r from (select pg_temp.expect_fail(
  format($$select public.st_withdrawal_settle(%L, 'REF123', current_date, 'payments/lain/x.pdf', repeat('a', 64))$$, (select v from _ids where k = 'w1'))) r) q;
select public.st_withdrawal_start((select v from _ids where k = 'w1'));
insert into _r select 'tandai sedang ditransfer', true, '';
select public.st_withdrawal_settle((select v from _ids where k = 'w1'), 'BCA-998877', current_date,
  'payments/withdrawals/' || (select v from _ids where k = 'w1') || '/bukti.pdf', repeat('b', 64));
reset role;
insert into _r select 'lunas: status, 2 pembayaran 120.000, payable A paid & B sebagian',
  (select status from public.st_withdrawals where id = (select v from _ids where k = 'w1')) = 'PAID'
  and (select sum(amount) from public.st_payments where method = 'withdrawal' and payable_id in (select v from _ids where k in ('p1', 'p2'))) = 120000
  and (select status from public.st_payables where id = (select v from _ids where k = 'p1')) = 'paid'
  and (select status from public.st_payables where id = (select v from _ids where k = 'p2')) = 'partially_paid', '';
insert into _r select 'rekening jadi terverifikasi setelah transfer', (select verify_status from public.st_payment_beneficiaries where person_id = '00000000-0000-0000-0000-00000000d1a1') = 'verified', '';
insert into _r select 'email "Pembayaran berhasil" 1x dengan jumlah bersih', (select count(*) from public.st_outbox where aggregate_id = (select v from _ids where k = 'w1') and topic = 'payout.paid') = 1
  and (select (payload ->> 'amount')::numeric from public.st_outbox where aggregate_id = (select v from _ids where k = 'w1')) = 110000, '';
insert into _r select 'audit tercatat', (select count(*) from public.st_audit where entity = 'st_withdrawals' and entity_id = (select v::text from _ids where k = 'w1')) >= 3, '';
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1c1');
insert into _r select 'lunas dua kali ditolak', r like '%sudah selesai%', r from (select pg_temp.expect_fail(
  format($$select public.st_withdrawal_settle(%L, 'REF999', current_date, 'payments/withdrawals/%s/b2.pdf', repeat('c', 64))$$, (select v from _ids where k = 'w1'), (select v from _ids where k = 'w1'))) r) q;

-- ===== Ranger: riwayat, batal, ditolak, rekening berubah =====
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1a1');
insert into _r select 'Ranger melihat lunas tanpa bukti bank', (s ->> 'paid')::numeric = 120000 and (s ->> 'payable')::numeric = 90000
  and s -> 'withdrawals' -> 0 ->> 'status' = 'PAID' and s::text not like '%bukti.pdf%' and s -> 'withdrawals' -> 0 ->> 'reference_masked' = '••••8877', s::text
  from (select public.st_my_payout_summary() s) q;
with x as (select public.st_withdrawal_request(60000) j) insert into _ids select 'w2', (j ->> 'id')::uuid from x;
select public.st_withdrawal_cancel((select v from _ids where k = 'w2'));
insert into _r select 'batal oleh pemohon → saldo kembali', (public.st_my_payout_summary() ->> 'payable')::numeric = 90000, '';
with x as (select public.st_withdrawal_request(50000) j) insert into _ids select 'w3', (j ->> 'id')::uuid from x;
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1c1');
insert into _r select 'tolak tanpa alasan ditolak', r like 'Tulis alasan%', r from (select pg_temp.expect_fail(
  format($$select public.st_withdrawal_reject(%L, 'x')$$, (select v from _ids where k = 'w3'))) r) q;
select public.st_withdrawal_start((select v from _ids where k = 'w3'));
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1a1');
insert into _r select 'tak bisa batal saat sedang ditransfer', r like '%sudah diproses%', r from (select pg_temp.expect_fail(
  format($$select public.st_withdrawal_cancel(%L)$$, (select v from _ids where k = 'w3'))) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1c1');
select public.st_withdrawal_reject((select v from _ids where k = 'w3'), 'Nama rekening tidak cocok');
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1a1');
insert into _r select 'ditolak → saldo kembali + alasan terlihat', (s ->> 'payable')::numeric = 90000
  and exists (select 1 from jsonb_array_elements(s -> 'withdrawals') e where e ->> 'status' = 'REJECTED' and e ->> 'reason' = 'Nama rekening tidak cocok'), s::text
  from (select public.st_my_payout_summary() s) q;
with x as (select public.st_withdrawal_request(70000) j) insert into _ids select 'w4', (j ->> 'id')::uuid from x;
reset role;
update public.st_payment_beneficiaries set version = version + 1 where person_id = '00000000-0000-0000-0000-00000000d1a1';
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-00000000d1c1');
insert into _r select 'rekening berubah setelah pengajuan → lunas diblokir', r like 'Rekening penerima berubah%', r from (select pg_temp.expect_fail(
  format($$select public.st_withdrawal_settle(%L, 'REF555', current_date, 'payments/withdrawals/%s/c.pdf', repeat('d', 64))$$, (select v from _ids where k = 'w4'), (select v from _ids where k = 'w4'))) r) q;
reset role;
set local role anon;
insert into _r select 'anon tetap bisa membaca katalog (is_admin = false)', r = 'NO ERROR', r from (select pg_temp.expect_fail($$select count(*) from public.edu_programs$$) r) q;
reset role;

select count(*) filter (where ok) || '/' || count(*) as hasil from _r;
select t, info from _r where ok is not true;
rollback;
