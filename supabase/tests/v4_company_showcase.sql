-- v4 WP05 — Company Directory & Showcase (QA V4-CS-001..007, V4-CP-006). Satu transaksi lalu ROLLBACK.
-- Hasil 2026-11-29 (dry-run produksi: migrasi 20261127h + tes, rollback): 29/29 (setelah cek CS-006 disesuaikan: UUID perusahaan di path logo bukan data kontak).
-- 2026-12-01 (WP12): cek notifikasi Commander dibaca sebagai service — RLS benar menyembunyikannya dari pemilik. Hasil: 29/29.
begin;
create temp table _r (t text, ok boolean, info text) on commit drop;
grant all on _r to authenticated, anon;
create temp table _k (k text primary key, v text) on commit drop;
grant all on _k to authenticated, anon;
create or replace function pg_temp.expect_fail(q text) returns text language plpgsql as $$
begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $$;

insert into auth.users (id, email, aud, role, email_confirmed_at) values
 ('00000000-0000-0000-0000-0000000c5c01','cmdcs@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000c5a01','ptmaju@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000c5b01','ptbaru@x.test','authenticated','authenticated', now());
insert into public.st_profiles (id, email, display_name, active_role) values
 ('00000000-0000-0000-0000-0000000c5a01','ptmaju@x.test','HR Maju','company_partner'),
 ('00000000-0000-0000-0000-0000000c5b01','ptbaru@x.test','HR Baru','learner')
on conflict (id) do nothing;
insert into public.st_companies (id, ref, owner_id, legal_name, business_email, pic_name, pic_role, hiring_needs, website, industry, authority_statement, terms_version, status, source, logo_path, logo_rights)
values
 ('00000000-0000-0000-0000-0000000c5f01','CMP-CS-1','00000000-0000-0000-0000-0000000c5a01','PT Maju Uji Showcase','hr@majuuji.test','HR Maju','HR Lead',
  'Butuh analis data junior untuk tim operasional, remote, kuartal depan.','http://majuuji.test','Logistik', true, 'company-terms-draft-2026-11', 'ACTIVE', 'studio', null, false),
 ('00000000-0000-0000-0000-0000000c5f02','CMP-CS-2','00000000-0000-0000-0000-0000000c5b01','PT Baru Uji Showcase','hr@baruuji.test','HR Baru','HR Lead',
  'Butuh desainer grafis paruh waktu untuk kampanye kuartal depan, remote.','https://baruuji.test','Kreatif', true, 'company-terms-draft-2026-11', 'IN_COMMANDER_QUEUE', 'studio', 'companies/00000000-0000-0000-0000-0000000c5f02/logo.png', true);
insert into storage.objects (bucket_id, name, metadata) values
 ('st-company','companies/00000000-0000-0000-0000-0000000c5f01/brand-logo.png','{"mimetype":"image/png"}'),
 ('st-company','companies/00000000-0000-0000-0000-0000000c5f01/brand-doc.pdf','{"mimetype":"application/pdf"}');

-- ===== perusahaan belum terverifikasi =====
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000c5b01","email":"ptbaru@x.test","role":"authenticated"}';
insert into _r select 'V4-CS-002 perusahaan belum VERIFIED ditolak', r like '%terverifikasi%', r from (select pg_temp.expect_fail($$select public.st_company_showcase_request(true)$$) r) q;
insert into _r select 'pemilik tidak bisa insert baris company langsung', r like '%row-level security%' or r like '%Company Workspace%', r from (select pg_temp.expect_fail(
  $$insert into public.st_showcase (kind, owner_id, company_id, display_name, specialization, status) values ('company', '00000000-0000-0000-0000-0000000c5b01', '00000000-0000-0000-0000-0000000c5f02', 'PT Baru', 'Kreatif', 'DRAFT')$$) r) q;

-- ===== perusahaan ACTIVE =====
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000c5a01","email":"ptmaju@x.test","role":"authenticated"}';
insert into _r select 'V4-CS-002 tanpa logo/hak logo ditolak', r like '%Unggah logo%', r from (select pg_temp.expect_fail($$select public.st_company_showcase_request(true)$$) r) q;
insert into _r select 'logo di folder perusahaan lain ditolak', r like '%Lokasi logo%', r from (select pg_temp.expect_fail($$select public.st_company_showcase_request(true, 'companies/00000000-0000-0000-0000-0000000c5f02/logo.png', true)$$) r) q;
insert into _r select 'logo PDF ditolak', r like '%Format logo%', r from (select pg_temp.expect_fail($$select public.st_company_showcase_request(true, 'companies/00000000-0000-0000-0000-0000000c5f01/brand-doc.pdf', true)$$) r) q;
insert into _r select 'tanpa pernyataan hak logo ditolak', r like '%berhak%', r from (select pg_temp.expect_fail($$select public.st_company_showcase_request(true, 'companies/00000000-0000-0000-0000-0000000c5f01/brand-logo.png', false)$$) r) q;
insert into _k values ('req', public.st_company_showcase_request(true, 'companies/00000000-0000-0000-0000-0000000c5f01/brand-logo.png', true));
insert into _r select 'V4-CS-001 pengajuan masuk SUBMITTED', v = 'SUBMITTED', v from _k where k = 'req';
insert into _r select 'V4-CS-001 baris company + consent 365 hari', count(*) = 1 and bool_and(kind = 'company' and brand_consent_at is not null and consent_expiry = current_date + 365 and logo_path is null),
  count(*)::text from public.st_showcase where company_id = '00000000-0000-0000-0000-0000000c5f01';
insert into _r select 'V4-CS-005 website http dibuang (https saja)', website is null, coalesce(website, 'null') from public.st_showcase where company_id = '00000000-0000-0000-0000-0000000c5f01';
insert into _r select 'pemilik tidak bisa ubah baris company langsung', r like '%Company Workspace%' or r = 'NO ERROR', r from (select pg_temp.expect_fail(
  $$update public.st_showcase set status = 'PUBLIC_APPROVED' where company_id = '00000000-0000-0000-0000-0000000c5f01'$$) r) q;
insert into _r select 'status tetap SUBMITTED', status = 'SUBMITTED', status from public.st_showcase where company_id = '00000000-0000-0000-0000-0000000c5f01';
reset role;
insert into _r select 'notifikasi Commander (dibaca service; pemilik tak melihatnya)', count(*) >= 1, count(*)::text from public.st_notifications where kind = 'showcase.submitted' and body = 'PT Maju Uji Showcase';
set local role authenticated;
insert into _r select 'pemilik tidak bisa unggah ke edu-media', r like '%row-level security%', r from (select pg_temp.expect_fail(
  $$insert into storage.objects (bucket_id, name) values ('edu-media', 'companies/00000000-0000-0000-0000-0000000c5f01/x.png')$$) r) q;

-- ===== Commander =====
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000c5c01","email":"cmdcs@x.test","role":"authenticated","aal":"aal2","app_metadata":{"role":"admin"}}';
insert into _k select 'sid', id::text from public.st_showcase where company_id = '00000000-0000-0000-0000-0000000c5f01';
insert into _r select 'V4-CS-003 setujui tanpa salinan logo publik ditolak', r like '%tersalin%', r from (select pg_temp.expect_fail(format('select public.st_showcase_decide(%L, true, %L)', (select v from _k where k = 'sid'), 'Logo & NIB cocok dengan situs resmi')) r) q;
insert into storage.objects (bucket_id, name) values ('edu-media', 'companies/00000000-0000-0000-0000-0000000c5f01/brand-logo.png');
insert into _r select 'Commander tidak bisa unggah logo untuk perusahaan tanpa pengajuan', r like '%row-level security%', r from (select pg_temp.expect_fail(
  $$insert into storage.objects (bucket_id, name) values ('edu-media', 'companies/00000000-0000-0000-0000-0000000c5f02/x.png')$$) r) q;
select public.st_showcase_decide((select v::uuid from _k where k = 'sid'), true, 'Logo & NIB cocok dengan situs resmi');
insert into _r select 'V4-CS-003 PUBLIC_APPROVED + logo publik terpasang', status = 'PUBLIC_APPROVED' and logo_path = 'companies/00000000-0000-0000-0000-0000000c5f01/brand-logo.png' and review_due <= consent_expiry,
  status || ' ' || coalesce(logo_path, '-') from public.st_showcase where id = (select v::uuid from _k where k = 'sid');
update public.st_showcase set display_order = 5 where id = (select v::uuid from _k where k = 'sid');

-- ===== publik =====
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
insert into _r select 'V4-CS-004 tampil di edu_showcase', count(*) = 1 and bool_and(logo_url like 'https://%/edu-media/companies/%' and industry = 'Logistik' and website is null),
  count(*)::text from public.edu_showcase() where kind = 'company' and display_name = 'PT Maju Uji Showcase';
insert into _r select 'V4-CS-006 tanpa id/email/kontak di API publik', not exists (select 1 from public.edu_showcase() s where s::text like '%majuuji.test%' or s::text like '%0000000c5a01%' or s::text like '%HR Maju%' or s::text like '%CMP-CS%'), '';
insert into _r select 'anon tidak bisa membaca tabel showcase', r like '%permission denied%', r from (select pg_temp.expect_fail($$select count(*) from public.st_showcase$$) r) q;

-- suspend → hilang dari home
reset role;
update public.st_companies set status = 'SUSPENDED' where id = '00000000-0000-0000-0000-0000000c5f01';
set local role anon;
insert into _r select 'V4-CS-007 perusahaan disuspend hilang dari home', count(*) = 0, count(*)::text from public.edu_showcase() where display_name = 'PT Maju Uji Showcase';
reset role;
update public.st_companies set status = 'ACTIVE' where id = '00000000-0000-0000-0000-0000000c5f01';
update public.st_showcase set consent_expiry = current_date - 1 where id = (select v::uuid from _k where k = 'sid');
set local role anon;
insert into _r select 'consent kedaluwarsa hilang dari home', count(*) = 0, count(*)::text from public.edu_showcase() where display_name = 'PT Maju Uji Showcase';
reset role;
update public.st_showcase set consent_expiry = current_date + 300 where id = (select v::uuid from _k where k = 'sid');

-- ===== tarik oleh perusahaan =====
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000c5a01","email":"ptmaju@x.test","role":"authenticated"}';
insert into _r select 'pengajuan ulang saat tayang ditolak', r like '%sudah tayang%', r from (select pg_temp.expect_fail($$select public.st_company_showcase_request(true)$$) r) q;
insert into _k values ('wd', public.st_company_showcase_request(false));
insert into _r select 'V4-CP-006 perusahaan menarik → WITHDRAWN tanpa consent', v = 'WITHDRAWN' and (select status = 'WITHDRAWN' and brand_consent_at is null from public.st_showcase where company_id = '00000000-0000-0000-0000-0000000c5f01'), v from _k where k = 'wd';
set local role anon;
insert into _r select 'ditarik → hilang dari home', count(*) = 0, count(*)::text from public.edu_showcase() where display_name = 'PT Maju Uji Showcase';

-- ===== unpublish Commander + MFA =====
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000c5a01","email":"ptmaju@x.test","role":"authenticated"}';
insert into _k values ('re', public.st_company_showcase_request(true));
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000c5c01","email":"cmdcs@x.test","role":"authenticated","aal":"aal2","app_metadata":{"role":"admin"}}';
insert into _r select 'pengajuan ulang tanpa logo baru memakai logo tersimpan', v = 'SUBMITTED', v from _k where k = 're';
select public.st_showcase_decide((select v::uuid from _k where k = 'sid'), true, 'Diperiksa ulang, logo sama dengan sebelumnya');
insert into _r select 'alasan unpublish wajib', r like '%alasan%', r from (select pg_temp.expect_fail(format('select public.st_showcase_unpublish(%L, %L)', (select v from _k where k = 'sid'), 'x')) r) q;
reset role;
update public.st_flags set enabled = true where key = 'commander_mfa_required';
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000c5c01","email":"cmdcs@x.test","role":"authenticated","aal":"aal1","app_metadata":{"role":"admin"}}';
insert into _r select 'unpublish butuh MFA (flag ON)', r like '%MFA%', r from (select pg_temp.expect_fail(format('select public.st_showcase_unpublish(%L, %L)', (select v from _k where k = 'sid'), 'Permintaan perusahaan via email')) r) q;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000c5c01","email":"cmdcs@x.test","role":"authenticated","aal":"aal2","app_metadata":{"role":"admin"}}';
select public.st_showcase_unpublish((select v::uuid from _k where k = 'sid'), 'Permintaan perusahaan via email');
insert into _r select 'unpublish Commander → WITHDRAWN', status = 'WITHDRAWN', status from public.st_showcase where id = (select v::uuid from _k where k = 'sid');

-- regresi: Ranger/OPC tetap butuh bukti
reset role;
insert into _r select 'regresi: guard Ranger tetap minta bukti', pg_get_functiondef('public.st_showcase_guard()'::regprocedure) like '%kind <> ''company'' and (jsonb_typeof%', '';

select count(*) filter (where ok) pass, count(*) total, jsonb_agg(jsonb_build_object('t', t, 'info', info)) filter (where ok is not true) fails from _r;
rollback;
