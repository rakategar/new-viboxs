-- v4 WP11 — In-house Training Coming Soon (QA V4-IH-001..006). Satu transaksi lalu ROLLBACK.
-- Hasil 2026-11-29 (dry-run produksi: migrasi 20261127i + tes, rollback): 17/17.
begin;
create temp table _r (t text, ok boolean, info text) on commit drop;
grant all on _r to authenticated, anon;
create temp table _k (k text primary key, v text) on commit drop;
grant all on _k to authenticated, anon;
create or replace function pg_temp.expect_fail(q text) returns text language plpgsql as $$
begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $$;

insert into auth.users (id, email, aud, role, email_confirmed_at) values
 ('00000000-0000-0000-0000-0000000d1c01','cmdih@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000d1a01','hrih@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000d1b01','learnerih@x.test','authenticated','authenticated', now());
insert into public.st_profiles (id, email, display_name, active_role) values
 ('00000000-0000-0000-0000-0000000d1a01','hrih@x.test','HR IH','company_partner'),
 ('00000000-0000-0000-0000-0000000d1b01','learnerih@x.test','Learner IH','learner')
on conflict (id) do nothing;
insert into public.st_role_grants (person_id, role) values ('00000000-0000-0000-0000-0000000d1a01','company_partner'), ('00000000-0000-0000-0000-0000000d1b01','learner');
insert into public.st_companies (id, ref, owner_id, legal_name, business_email, pic_name, pic_role, hiring_needs, industry, authority_statement, terms_version, status, source, grants)
values ('00000000-0000-0000-0000-0000000d1f01','CMP-IH-1','00000000-0000-0000-0000-0000000d1a01','PT Latih Uji','hr@latihuji.test','HR IH','HR Lead',
  'Butuh pelatihan AI untuk tim operasional dan pemasaran kuartal depan.','Manufaktur', true, 'company-terms-draft-2026-11', 'ACTIVE', 'studio', array['HIRING_VIEW','SERVICES_LEAD']);

set local role authenticated;
-- bukan perusahaan
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d1b01","email":"learnerih@x.test","role":"authenticated"}';
insert into _r select 'V4-IH-002 non-perusahaan ditolak', r like '%terverifikasi%', r from (select pg_temp.expect_fail(
  $$select public.st_company_training_interest('{"goal":"Pelatihan AI untuk seluruh tim operasional kami tahun depan","participants":20,"mode":"remote"}')$$) r) q;

set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d1a01","email":"hrih@x.test","role":"authenticated"}';
insert into _r select 'tujuan terlalu pendek ditolak', r like '%min. 40%', r from (select pg_temp.expect_fail($$select public.st_company_training_interest('{"goal":"AI","participants":20,"mode":"remote"}')$$) r) q;
insert into _r select 'format tidak dikenal ditolak', r like '%format%', r from (select pg_temp.expect_fail(
  $$select public.st_company_training_interest('{"goal":"Pelatihan AI untuk seluruh tim operasional kami tahun depan","participants":20,"mode":"zoom"}')$$) r) q;
insert into _r select 'jumlah peserta wajib', r like '%peserta%', r from (select pg_temp.expect_fail(
  $$select public.st_company_training_interest('{"goal":"Pelatihan AI untuk seluruh tim operasional kami tahun depan","mode":"remote"}')$$) r) q;
insert into _k values ('ref', public.st_company_training_interest('{"goal":"Pelatihan AI untuk seluruh tim operasional kami tahun depan","participants":"25","mode":"hybrid","budget":"Rp20 juta","timeframe":"Q1 2027"}'));
reset role;
insert into _r select 'V4-IH-002 lead tersimpan source inhouse_training', count(*) = 1 and bool_and(source = 'inhouse_training' and status = 'new' and company_id = '00000000-0000-0000-0000-0000000d1f01'
  and payload ->> 'kind' = 'interest_only' and (payload ->> 'participants')::int = 25), count(*)::text from public.st_leads where ref = (select v from _k where k = 'ref');
insert into _r select 'V4-IH-002 Commander diberi notifikasi', count(*) >= 1, count(*)::text from public.st_notifications where kind = 'inhouse.lead' and body = 'PT Latih Uji';
insert into _r select 'V4-IH-003 tanpa kuotasi/jadwal/slot trainer', not exists (select 1 from public.st_leads where ref = (select v from _k where k = 'ref')
  and (payload ? 'quote' or payload ? 'schedule' or payload ? 'trainer_id' or payload ? 'price')), '';
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d1a01","email":"hrih@x.test","role":"authenticated"}';
insert into _r select 'perusahaan melihat minat training sendiri', count(*) = 1, count(*)::text from public.st_company_training_leads();
insert into _r select 'brief Services tidak tercampur minat training', count(*) = 0, count(*)::text from public.st_company_leads();
select public.st_company_training_interest('{"goal":"Pelatihan AI lanjutan untuk tim pemasaran dan penjualan kami","participants":10,"mode":"remote"}');
select public.st_company_training_interest('{"goal":"Pelatihan AI untuk manajer lini produksi di dua pabrik kami","participants":12,"mode":"onsite"}');
select public.st_company_lead('Butuh dashboard operasional gudang dengan integrasi data penjualan harian', 'Rp30 juta', 'Januari');
insert into _r select 'maks. 3 minat aktif per perusahaan', r like '%3 minat%', r from (select pg_temp.expect_fail(
  $$select public.st_company_training_interest('{"goal":"Pelatihan AI keempat untuk divisi keuangan dan akuntansi kami","participants":8,"mode":"remote"}')$$) r) q;

-- V4-IH-006: tidak bisa jadi mission / converted
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d1c01","email":"cmdih@x.test","role":"authenticated","aal":"aal2","app_metadata":{"role":"admin"}}';
insert into _r select 'Commander melihat lead training', count(*) = 3, count(*)::text from public.st_leads where company_id = '00000000-0000-0000-0000-0000000d1f01' and source = 'inhouse_training';
insert into _r select 'V4-IH-006 status converted ditolak', r like '%perjanjian training%', r from (select pg_temp.expect_fail(
  format('update public.st_leads set status = %L where ref = %L', 'converted', (select v from _k where k = 'ref'))) r) q;
with m as (insert into public.st_missions (title, brief) values ('Uji training', '') returning id) insert into _k select 'mid', id::text from m;
insert into _r select 'V4-IH-006 lead training tidak bisa jadi mission', r like '%tidak bisa dijadikan mission%', r from (select pg_temp.expect_fail(
  format('insert into public.st_mission_private (mission_id, lead_id) values (%L, (select id from public.st_leads where ref = %L))', (select v from _k where k = 'mid'), (select v from _k where k = 'ref'))) r) q;
insert into _r select 'semua lead perusahaan punya source_ref', count(*) = 0, count(*)::text from public.st_leads where source in ('company','inhouse_training') and source_ref is null;
insert into _r select 'status prospek lain tetap bisa', r = 'NO ERROR', r from (select pg_temp.expect_fail(
  format('update public.st_leads set status = %L, notes = %L where ref = %L', 'contacted', 'Telepon PIC, jadwalkan discovery', (select v from _k where k = 'ref'))) r) q;
insert into _r select 'regresi: lead Services perusahaan bisa diubah Commander', r = 'NO ERROR', r from (select pg_temp.expect_fail(
  $$update public.st_leads set status = 'contacted' where source = 'company' and company_id = '00000000-0000-0000-0000-0000000d1f01'$$) r) q;

-- anon
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
insert into _r select 'anon tidak bisa kirim minat', r like '%permission denied%', r from (select pg_temp.expect_fail($$select public.st_company_training_interest('{}')$$) r) q;

select count(*) filter (where ok) pass, count(*) total, jsonb_agg(jsonb_build_object('t', t, 'info', info)) filter (where ok is not true) fails from _r;
rollback;
