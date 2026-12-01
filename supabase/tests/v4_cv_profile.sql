-- v4 WP09 — Professional Profile / CV (QA V4-CV-001..006, 009, 011, 013..016). Checkout OFF: V4-CV-007/008/010/012 HOLD.
-- Satu transaksi lalu ROLLBACK. Dijalankan setelah migrasi 20261130e.
-- Dry-run 2026-11-30 (migrasi + tes dalam satu transaksi, rollback): 46/47; satu kasus salah urut (akun uji belum punya profil) → tes dipindah.
-- Hasil 2026-11-30 di produksi setelah 20261130e (rollback): 50/50.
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

insert into auth.users (id, email, aud, role, email_confirmed_at) values
 ('00000000-0000-0000-0000-0000000e09c1','cmdcv@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e09a1','lrncv@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e09a2','lrncv2@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e09a3','rgrcv@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e09a5','cmpcv@x.test','authenticated','authenticated', now());
insert into public.st_profiles (id, email, display_name, active_role) values
 ('00000000-0000-0000-0000-0000000e09c1','cmdcv@x.test','Commander CV','commander'),
 ('00000000-0000-0000-0000-0000000e09a1','lrncv@x.test','Learner CV','learner'),
 ('00000000-0000-0000-0000-0000000e09a2','lrncv2@x.test','Learner Dua','learner'),
 ('00000000-0000-0000-0000-0000000e09a3','rgrcv@x.test','Ranger CV','ranger'),
 ('00000000-0000-0000-0000-0000000e09a5','cmpcv@x.test','Company CV','company_partner')
on conflict (id) do nothing;
insert into public.st_role_grants (person_id, role) values
 ('00000000-0000-0000-0000-0000000e09c1','commander'), ('00000000-0000-0000-0000-0000000e09a1','learner'),
 ('00000000-0000-0000-0000-0000000e09a2','learner'), ('00000000-0000-0000-0000-0000000e09a3','learner'),
 ('00000000-0000-0000-0000-0000000e09a3','ranger'), ('00000000-0000-0000-0000-0000000e09a5','company_partner');
insert into public.st_companies (id, owner_id, legal_name, business_email, pic_name, pic_role, hiring_needs, authority_statement, terms_version, status, grants) values
 ('00000000-0000-0000-0000-0000000e09cc','00000000-0000-0000-0000-0000000e09a5','PT Uji CV','hr@cv.test','HR CV','HR','Rekrut admin operasional dua orang remote', true,'t','ACTIVE', array['HIRING_VIEW']);

-- Rekam EDU sumber: program + order + entitlement + kehadiran + asesmen lulus
insert into public.edu_programs (id, slug, data, published) values
 ('00000000-0000-0000-0000-0000000e09e1', 'uji-cv-webinar-zz', '{"title":"Webinar Uji CV","type":"webinar"}', false);
insert into public.edu_orders (id, order_no, order_source, buyer_id, email, email_hash, buyer_name, program_id, program_slug, product, list_price, cash_charged, status, idempotency_key, access_token_hash)
values ('00000000-0000-0000-0000-0000000e09f1', 'T-CV-0001', 'STUDIO_MEMBER', '00000000-0000-0000-0000-0000000e09a1', 'lrncv@x.test', md5('lrncv@x.test'), 'Learner CV',
 '00000000-0000-0000-0000-0000000e09e1', 'uji-cv-webinar-zz', '{}', 0, 0, 'FULFILLED', 'idem-cv-0001', 'h');
insert into public.edu_entitlements (id, order_id, program_id, program_slug, buyer_id, email_hash) values
 ('00000000-0000-0000-0000-0000000e09f2', '00000000-0000-0000-0000-0000000e09f1', '00000000-0000-0000-0000-0000000e09e1', 'uji-cv-webinar-zz', '00000000-0000-0000-0000-0000000e09a1', md5('lrncv@x.test'));
insert into public.edu_attendance (id, entitlement_id, program_id, evidence) values
 ('00000000-0000-0000-0000-0000000e09f3', '00000000-0000-0000-0000-0000000e09f2', '00000000-0000-0000-0000-0000000e09e1', 'laporan zoom 90 menit');
insert into public.st_assessments (id, program_id, kind, title, pass_score, author_id) values ('00000000-0000-0000-0000-0000000e09f4', '00000000-0000-0000-0000-0000000e09e1', 'webinar', 'Asesmen CV', 70, '00000000-0000-0000-0000-0000000e09c1');
insert into public.st_assessment_attempts (id, assessment_id, person_id, assessment_version, answers, status, score) values
 ('00000000-0000-0000-0000-0000000e09f5', '00000000-0000-0000-0000-0000000e09f4', '00000000-0000-0000-0000-0000000e09a1', 1, '{}', 'REVIEWED', 82),
 ('00000000-0000-0000-0000-0000000e09f6', '00000000-0000-0000-0000-0000000e09f4', '00000000-0000-0000-0000-0000000e09a2', 1, '{}', 'REVIEWED', 95);

-- ===== learner A menyusun CV =====
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09a1');
insert into public.st_cv_profiles (headline, field, summary, location, contact_email, contact_phone, field_visibility)
values ('Admin operasional · otomasi laporan', 'Operasional', 'Merapikan laporan stok mingguan.', 'Bandung', 'lrncv@x.test', '+62 812 0000 0000',
        '{"location":"hiring","phone":"private","email":"public"}');
insert into public.st_cv_work (title, org, start_on, description) values ('Admin Gudang', 'PT Contoh Distribusi', '2023-01-01', 'Rekap stok.');
insert into public.st_cv_education (school, degree, end_year) values ('SMK Negeri Uji', 'Akuntansi', 2020);
insert into public.st_cv_certs (name, issuer, year) values ('Sertifikat Excel', 'Lembaga X', 2024);
insert into public.st_cv_portfolio (title, url) values ('Dashboard stok', 'https://contoh.test/dashboard');
insert into _r select 'V4-CV-001 entri terstruktur tersimpan', (select count(*) from public.st_cv_work) = 1 and (select count(*) from public.st_cv_education) = 1
  and (select count(*) from public.st_cv_certs) = 1 and (select count(*) from public.st_cv_portfolio) = 1, '';
insert into _r select 'V4-CV-001 versi naik saat entri berubah', (select version from public.st_cv_profiles) >= 5, (select version::text from public.st_cv_profiles);
insert into _r select 'V4-CV-002 riwayat kerja tak bisa diklaim verified', r like '%st_cv_work_source_check%' or r like '%violates check%', r from (select pg_temp.expect_fail(
  $$insert into public.st_cv_work (title, org, source) values ('CEO', 'PT Palsu', 'verified')$$) r) q;
insert into _r select 'visibilitas tak dikenal ditolak', r like '%private, hiring, atau public%', r from (select pg_temp.expect_fail(
  $$update public.st_cv_profiles set field_visibility = '{"phone":"everyone"}'$$) r) q;
insert into _r select 'V4-CV-003 rekam EDU diturunkan (hadir + lulus)', jsonb_array_length(public.st_my_cv() -> 'edu_records') = 2, (public.st_my_cv() -> 'edu_records')::text;
insert into _r select 'V4-CV-003 rekam EDU tak bisa disuntik klien', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$insert into public.edu_attendance (entitlement_id, program_id, evidence) values ('00000000-0000-0000-0000-0000000e09f2', '00000000-0000-0000-0000-0000000e09e1', 'palsu')$$) r) q;
insert into _r select 'V4-CV-015 preview: telepon private tidak ikut, lokasi hiring tidak publik', not (p ? 'phone') and not (p ? 'location') and p ->> 'email' = 'lrncv@x.test', p::text
  from (select public.st_cv_preview() p) q;

-- ===== publikasi =====
insert into _r select 'V4-CV-004 tanpa consent ditolak', r like '%persetujuan%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_publish('learner-cv', 'core', false)$$) r) q;
insert into _r select 'V4-CV-009 tanpa hak CV (belum bayar) ditolak', r like '%paket Profil & CV aktif%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_publish('learner-cv', 'core', true)$$) r) q;
insert into _r select 'klien tidak bisa membuat hak CV sendiri', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$insert into public.st_cv_entitlements (person_id, tier, source, expires_at, granted_by, note) values (auth.uid(), 'premium', 'complimentary', now() + interval '1 year', auth.uid(), 'curang')$$) r) q;
insert into _r select 'klien tidak bisa set publikasi langsung', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$insert into public.st_cv_publications (person_id, slug, status, consent_at, expires_at) values (auth.uid(), 'langsung', 'public', now(), now() + interval '1 year')$$) r) q;
insert into _r select 'learner tak bisa memberi komplimen', r like '%Hanya Commander%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_grant_comp(auth.uid(), 'premium', 12, 'diri sendiri')$$) r) q;

select pg_temp.as_user('00000000-0000-0000-0000-0000000e09c1', 'aal2');
insert into _r select 'komplimen tanpa alasan ditolak', r like '%alasan%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_grant_comp('00000000-0000-0000-0000-0000000e09a1', 'core', 12, '')$$) r) q;
insert into _v select 'entA', public.st_cv_grant_comp('00000000-0000-0000-0000-0000000e09a1', 'core', 12, 'QA WP09 learner A')::text;
select public.st_cv_grant_comp('00000000-0000-0000-0000-0000000e09a3', 'core', 12, 'QA WP09 ranger');
insert into _r select 'komplimen diaudit + tidak dianggap order', exists (select 1 from public.st_audit where action = 'cv.entitlement.comp' and entity_id = (select v from _v where k = 'entA'))
  and (select source from public.st_cv_entitlements where id = (select v::uuid from _v where k = 'entA')) = 'complimentary', '';

select pg_temp.as_user('00000000-0000-0000-0000-0000000e09a1');
insert into _r select 'template Premium butuh paket Premium', r like '%Premium%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_publish('learner-cv', 'premium', true)$$) r) q;
insert into _r select 'slug tidak valid ditolak', r like '%huruf kecil%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_publish('A!', 'core', true)$$) r) q;
insert into _r select 'publikasi dengan consent + hak aktif', public.st_cv_publish('learner-cv', 'core', true) = 'learner-cv', '';
insert into _r select 'consent tercatat', exists (select 1 from public.st_consents where person_id = auth.uid() and purpose = 'cv_public' and choice), '';
insert into public.st_talent_profiles (alias, skills, opt_in) values ('Learner CV', array['excel'], true);

-- ===== anon membaca halaman publik =====
reset role;
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
insert into _r select 'halaman publik terbaca anon', p ->> 'headline' = 'Admin operasional · otomasi laporan' and p ->> 'slug' = 'learner-cv', coalesce(p::text, 'null')
  from (select public.st_cv_public('learner-cv') p) q;
insert into _r select 'V4-CV-015 publik: tanpa telepon private / lokasi hiring', not (p ? 'phone') and not (p ? 'location'), p::text from (select public.st_cv_public('learner-cv') p) q;
insert into _r select 'V4-CV-002 riwayat kerja publik berlabel self_reported', p -> 'work' -> 0 ->> 'source' = 'self_reported', (p -> 'work')::text from (select public.st_cv_public('learner-cv') p) q;
insert into _r select 'V4-CV-003 bukti rekam EDU dapat dibuka', (public.st_cv_proof('learner-cv', '00000000-0000-0000-0000-0000000e09f3') ->> 'kind') = 'attendance', '';
insert into _r select 'V4-CV-003 bukti id palsu → null', public.st_cv_proof('learner-cv', '00000000-0000-0000-0000-0000000e09f6') is null, '';
insert into _r select 'learner opt-in → CTA hiring', (public.st_cv_public('learner-cv') ->> 'hiring_cta')::boolean, '';
insert into _r select 'V4-CV-005 slug orang tanpa publikasi → 404', public.st_cv_public('learner-dua') is null, '';
insert into _r select 'anon tidak bisa baca tabel CV', r like '%permission denied%', r from (select pg_temp.expect_fail($$select count(*) from public.st_cv_profiles$$) r) q;
insert into _r select 'anon tidak bisa memanggil compose', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_compose('00000000-0000-0000-0000-0000000e09a1', 'hiring')$$) r) q;
reset role;

-- ===== V4-CV-006 Ranger aktif =====
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09a3');
insert into public.st_cv_profiles (headline) values ('Ranger yang punya CV');
select public.st_cv_publish('ranger-cv', 'core', true);
reset role;
set local role anon;
insert into _r select 'V4-CV-006 Ranger aktif: tanpa CTA hiring', not (public.st_cv_public('ranger-cv') ->> 'hiring_cta')::boolean, '';
reset role;
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09a5');
insert into _r select 'V4-CV-006 perusahaan: CV Ranger tidak terbuka', public.st_cv_for_company('00000000-0000-0000-0000-0000000e09a3') is null, '';
insert into _r select 'perusahaan: CV learner opt-in level hiring (lokasi ya, kontak tidak)', p ->> 'location' = 'Bandung' and not (p ? 'email') and not (p ? 'phone'), p::text
  from (select public.st_cv_for_company('00000000-0000-0000-0000-0000000e09a1') p) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09a2');
insert into _r select 'learner bukan perusahaan tak bisa baca CV level hiring', r like '%perusahaan terverifikasi%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_for_company('00000000-0000-0000-0000-0000000e09a1')$$) r) q;

-- ===== ganti slug + tombstone =====
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09a1');
select public.st_cv_publish('learner-cv-baru', 'core', true);
reset role;
set local role anon;
insert into _r select 'slug lama → 404 setelah ganti', public.st_cv_public('learner-cv') is null and public.st_cv_public('learner-cv-baru') is not null, '';
reset role;
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09a2');
insert into public.st_cv_profiles (headline) values ('Learner kedua');
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09c1', 'aal2');
select public.st_cv_grant_comp('00000000-0000-0000-0000-0000000e09a2', 'core', 1, 'QA tombstone');
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09a2');
insert into _r select 'anti hijack: slug pensiun tak bisa diklaim akun lain', r like '%sudah dipakai%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_publish('learner-cv', 'core', true)$$) r) q;
insert into _r select 'anti hijack: slug aktif milik orang lain ditolak', r like '%sudah dipakai%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_publish('learner-cv-baru', 'core', true)$$) r) q;

-- ===== export PDF idempoten (V4-CV-014) =====
reset role;
insert into _r select 'lulus asesmen tanpa entitlement program tidak dihitung', count(*) = 0, count(*)::text from public.st_cv_edu_records('00000000-0000-0000-0000-0000000e09a2');
insert into _v select 'x1', public.st_cv_export_claim('00000000-0000-0000-0000-0000000e09a1') ->> 'export_id';
insert into _v select 'x2', public.st_cv_export_claim('00000000-0000-0000-0000-0000000e09a1') ->> 'export_id';
insert into _r select 'V4-CV-014 retry export → job sama', (select v from _v where k = 'x1') = (select v from _v where k = 'x2'), '';
insert into _r select 'V4-CV-015 payload PDF tanpa field private', not ((public.st_cv_export_claim('00000000-0000-0000-0000-0000000e09a1') -> 'cv') ? 'phone'), '';
update public.st_cv_profiles set summary = 'Ringkasan diperbarui.' where person_id = '00000000-0000-0000-0000-0000000e09a1';
insert into _r select 'V4-CV-014 versi baru → job baru', public.st_cv_export_claim('00000000-0000-0000-0000-0000000e09a1') ->> 'export_id' <> (select v from _v where k = 'x1'), '';
insert into _r select 'export tanpa hak CV ditolak', r like '%paket Profil & CV aktif%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_export_claim('00000000-0000-0000-0000-0000000e09a5')$$) r) q;
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09a1');
insert into _r select 'klien tidak bisa memanggil export_claim', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_export_claim(auth.uid())$$) r) q;

-- ===== V4-CV-013 revoke =====
select public.st_cv_revoke();
reset role;
set local role anon;
insert into _r select 'V4-CV-013 dicabut → 404 + bukti tertutup', public.st_cv_public('learner-cv-baru') is null
  and public.st_cv_proof('learner-cv-baru', '00000000-0000-0000-0000-0000000e09f3') is null, '';
reset role;

-- ===== V4-CV-016 kedaluwarsa: pengingat, tanpa autocharge; halaman tutup =====
update public.st_cv_entitlements set expires_at = now() + interval '5 days' where person_id = '00000000-0000-0000-0000-0000000e09a3';
insert into _v select 'sweep1', public.st_cv_expiry_sweep()::text;
insert into _r select 'V4-CV-016 pengingat dikirim', (select v::int from _v where k = 'sweep1') >= 1 and exists (select 1 from public.st_notifications
  where recipient_id = '00000000-0000-0000-0000-0000000e09a3' and kind = 'learn.cv.expiring'), '';
select public.st_cv_expiry_sweep();
insert into _r select 'V4-CV-016 sweep kedua tidak menggandakan', count(*) = 1, count(*)::text from public.st_notifications
  where recipient_id = '00000000-0000-0000-0000-0000000e09a3' and kind = 'learn.cv.expiring';
update public.st_cv_entitlements set expires_at = now() - interval '1 minute' where person_id = '00000000-0000-0000-0000-0000000e09a3';
set local role anon;
insert into _r select 'V4-CV-016 hak habis → halaman tutup', public.st_cv_public('ranger-cv') is null, '';
reset role;
select public.st_cv_expiry_sweep();
insert into _r select 'publikasi kedaluwarsa ditandai expired', (select status from public.st_cv_publications where slug = 'ranger-cv') = 'expired', '';

-- ===== Commander: daftar, cabut paket, export_done =====
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09c1', 'aal2');
set local role authenticated;
insert into _r select 'admin list memuat profil', count(*) >= 3, count(*)::text from public.st_cv_admin_list() where person_id::text like '00000000-0000-0000-0000-0000000e09%';
select public.st_cv_revoke_ent((select id from public.st_cv_entitlements where person_id = '00000000-0000-0000-0000-0000000e09a2'), 'QA cabut paket');
insert into _r select 'cabut paket diaudit', exists (select 1 from public.st_audit where action = 'cv.entitlement.revoke'), '';
reset role;
select public.st_cv_export_done((select v::uuid from _v where k = 'x1'), 'x/cv.pdf', null);
insert into _r select 'export_done → ready', (select status from public.st_cv_exports where id = (select v::uuid from _v where k = 'x1')) = 'ready', '';

-- ===== V4-CV-011 harga = config, checkout OFF =====
insert into _r select 'V4-CV-011 paid_cv_checkout OFF + harga config', not enabled and (config ->> 'core_price_idr')::int = 49000 and (config ->> 'premium_price_idr')::int = 79000 and not (config ->> 'hpp_confirmed')::boolean, ''
  from public.st_flags where key = 'paid_cv_checkout';

-- ===== MFA untuk komplimen =====
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09c1', 'aal2');
update public.st_flags set enabled = true where key = 'commander_mfa_required';
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e09c1');
insert into _r select 'komplimen tanpa MFA ditolak', r like '%MFA%', r from (select pg_temp.expect_fail(
  $$select public.st_cv_grant_comp('00000000-0000-0000-0000-0000000e09a2', 'core', 12, 'tanpa mfa')$$) r) q;
reset role;

select count(*) filter (where ok) || '/' || count(*) as hasil from _r;
select t, info from _r where ok is not true;
rollback;
