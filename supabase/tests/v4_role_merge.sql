-- v4 WP08 — konsolidasi business_partner + collaborator → COMPANY_PARTNER (QA V4-RM-001..007, V4-MG-004).
-- Satu transaksi lalu ROLLBACK. Dijalankan setelah migrasi 20261130d. Data uji dipetakan dengan batch 't-wp08' lalu di-rollback dari log.
-- Dry-run 2026-11-30 (migrasi + tes dalam satu transaksi, rollback): 36/37; satu kasus salah panggil (st_issue_invite hanya service role) → tes diperbaiki.
-- Hasil 2026-11-30 di produksi setelah 20261130d (rollback): 37/37.
-- Data nyata saat dry-run: 0 dipetakan otomatis, 1 Business Partner → antrean verifikasi organisasi, 1 undangan collaborator → ditinjau Commander.
begin;
create temp table _r (t text, ok boolean, info text) on commit drop;
grant all on _r to authenticated, anon, service_role;
create temp table _v (k text primary key, v text) on commit drop;
grant all on _v to authenticated, anon, service_role;
create or replace function pg_temp.expect_fail(q text) returns text language plpgsql as $$
begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $$;
create or replace function pg_temp.as_user(p_sub text, p_aal text default 'aal1', p_email text default null) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_sub, 'role', 'authenticated', 'aal', p_aal, 'email', p_email,
    'amr', jsonb_build_array(jsonb_build_object('method', 'password', 'timestamp', extract(epoch from now())::bigint)))::text, true)
$$;

insert into auth.users (id, email, aud, role, email_confirmed_at) values
 ('00000000-0000-0000-0000-0000000e08c1','cmdrm@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e08a1','bpok@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e08a2','bpno@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e08a3','coltr@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e08a4','bprgr@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e08a5','cpnob@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e08a6','orgb@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e08a7','invold@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000e08a8','lrnrm@x.test','authenticated','authenticated', now());
insert into public.st_profiles (id, email, display_name, active_role) values
 ('00000000-0000-0000-0000-0000000e08c1','cmdrm@x.test','Commander RM','commander'),
 ('00000000-0000-0000-0000-0000000e08a1','bpok@x.test','BP Terverifikasi','business_partner'),
 ('00000000-0000-0000-0000-0000000e08a2','bpno@x.test','BP Tanpa Org','business_partner'),
 ('00000000-0000-0000-0000-0000000e08a3','coltr@x.test','Collab Trainer','collaborator'),
 ('00000000-0000-0000-0000-0000000e08a4','bprgr@x.test','BP Ranger','business_partner'),
 ('00000000-0000-0000-0000-0000000e08a5','cpnob@x.test','CP Tanpa B2B','company_partner'),
 ('00000000-0000-0000-0000-0000000e08a6','orgb@x.test','Trainer Org B','trainer'),
 ('00000000-0000-0000-0000-0000000e08a7','invold@x.test','Undangan Lama', null),
 ('00000000-0000-0000-0000-0000000e08a8','lrnrm@x.test','Learner RM','learner')
on conflict (id) do nothing;
insert into public.st_role_grants (person_id, role, note) values
 ('00000000-0000-0000-0000-0000000e08c1','commander', null),
 ('00000000-0000-0000-0000-0000000e08a1','business_partner','asli A1'),
 ('00000000-0000-0000-0000-0000000e08a2','business_partner','asli A2'),
 ('00000000-0000-0000-0000-0000000e08a3','collaborator','asli A3'), ('00000000-0000-0000-0000-0000000e08a3','trainer', null),
 ('00000000-0000-0000-0000-0000000e08a4','business_partner','asli A4'), ('00000000-0000-0000-0000-0000000e08a4','ranger', null),
 ('00000000-0000-0000-0000-0000000e08a5','company_partner', null),
 ('00000000-0000-0000-0000-0000000e08a6','trainer', null),
 ('00000000-0000-0000-0000-0000000e08a8','learner', null);
insert into public.st_companies (id, owner_id, legal_name, business_email, pic_name, pic_role, hiring_needs, authority_statement, terms_version, status, grants) values
 ('00000000-0000-0000-0000-0000000e0cc1','00000000-0000-0000-0000-0000000e08a1','PT Mitra Rm','hr@rm.test','HR Rm','HR','Rekrut admin operasional dua orang remote', true,'t','ACTIVE', array['HIRING_VIEW']),
 ('00000000-0000-0000-0000-0000000e0cc5','00000000-0000-0000-0000-0000000e08a5','PT Hiring Rm','hr5@rm.test','HR Lima','HR','Rekrut desainer grafis untuk tim pemasaran', true,'t','ACTIVE', array['HIRING_VIEW']);
insert into public.st_orgs (id, owner_id, name, kind, visibility) values
 ('00000000-0000-0000-0000-0000000e0f02', '00000000-0000-0000-0000-0000000e08a2', 'Arsip BP Lama', 'partner', 'network'),
 ('00000000-0000-0000-0000-0000000e0f06', '00000000-0000-0000-0000-0000000e08a6', 'Org B Privat', 'trainer', 'private'),
 ('00000000-0000-0000-0000-0000000e0f16', '00000000-0000-0000-0000-0000000e08a6', 'Org B Jaringan', 'trainer', 'network');
insert into public.st_requests (id, from_org, to_org, intent, message, status, created_by) values
 ('00000000-0000-0000-0000-0000000e0e01', '00000000-0000-0000-0000-0000000e0f02', '00000000-0000-0000-0000-0000000e0f16', 'OTHER_B2B', 'Arsip permintaan lama', 'requested', '00000000-0000-0000-0000-0000000e08a2');
insert into public.st_invites (id, token_hash, email, roles, status, expires_at) values
 ('00000000-0000-0000-0000-0000000e0d07', 'rm-test-hash', 'invold@x.test', array['collaborator'], 'pending', now() + interval '2 days');

-- ===== Pemetaan (batch uji) =====
insert into _v select 'run', public.st_role_migration_run('t-wp08')::text;
insert into _r select 'hitungan pemetaan', (v::jsonb ->> 'mapped')::int >= 1 and (v::jsonb ->> 'review')::int >= 3 and (v::jsonb ->> 'invites')::int >= 1, v from _v where k = 'run';

insert into _r select 'V4-RM-001 BP + perusahaan ACTIVE → company_partner', exists (select 1 from public.st_role_grants where person_id = '00000000-0000-0000-0000-0000000e08a1' and role = 'company_partner' and status = 'active')
  and exists (select 1 from public.st_feature_grants where person_id = '00000000-0000-0000-0000-0000000e08a1' and feature = 'B2B_COLLABORATION' and status = 'active')
  and (select active_role from public.st_profiles where id = '00000000-0000-0000-0000-0000000e08a1') = 'company_partner', '';
insert into _r select 'V4-RM-001 grant lama disuspend, tidak dihapus', status = 'suspended' and note like 'Migrasi v4 WP08%', status || ' ' || note
  from public.st_role_grants where person_id = '00000000-0000-0000-0000-0000000e08a1' and role = 'business_partner';
insert into _r select 'V4-RM-002 BP tanpa organisasi tidak otomatis', not exists (select 1 from public.st_role_grants where person_id = '00000000-0000-0000-0000-0000000e08a2' and role = 'company_partner')
  and exists (select 1 from public.st_role_migration_log where person_id = '00000000-0000-0000-0000-0000000e08a2' and action = 'needs_org_verification' and review_status = 'open')
  and (select active_role from public.st_profiles where id = '00000000-0000-0000-0000-0000000e08a2') is null, '';
insert into _r select 'V4-RM-002 Collaborator individu tetap trainer', not exists (select 1 from public.st_role_grants where person_id = '00000000-0000-0000-0000-0000000e08a3' and role = 'company_partner')
  and (select active_role from public.st_profiles where id = '00000000-0000-0000-0000-0000000e08a3') = 'trainer'
  and not exists (select 1 from public.st_feature_grants where person_id = '00000000-0000-0000-0000-0000000e08a3'), '';
insert into _r select 'Ranger aktif tidak dipetakan ke company', not exists (select 1 from public.st_role_grants where person_id = '00000000-0000-0000-0000-0000000e08a4' and role = 'company_partner')
  and (select reason from public.st_role_migration_log where person_id = '00000000-0000-0000-0000-0000000e08a4' and batch = 't-wp08') like 'Ranger aktif%', '';
insert into _r select 'undangan lama ditandai untuk ditinjau', exists (select 1 from public.st_role_migration_log where invite_id = '00000000-0000-0000-0000-0000000e0d07' and action = 'invite_review'), '';
insert into _r select 'V4-RM-004 arsip org & permintaan tetap milik tenant lama',
  (select owner_id from public.st_orgs where id = '00000000-0000-0000-0000-0000000e0f02') = '00000000-0000-0000-0000-0000000e08a2'
  and (select from_org from public.st_requests where id = '00000000-0000-0000-0000-0000000e0e01') = '00000000-0000-0000-0000-0000000e0f02', '';
insert into _r select 'run kedua tidak menggandakan', (public.st_role_migration_run('t-wp08b') ->> 'mapped')::int = 0
  and (select count(*) from public.st_role_migration_log where invite_id = '00000000-0000-0000-0000-0000000e0d07') = 1, '';
insert into _r select 'flag b2b_connect_enabled OFF', not enabled, '' from public.st_flags where key = 'b2b_connect_enabled';

set local role authenticated;
-- ===== V4-RM-005: flag OFF → semua non-Commander tertutup =====
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08a1');
insert into _r select 'V4-RM-005 flag OFF: Company + B2B tetap tertutup', not public.st_business_ctx() and (select count(*) from public.st_orgs) = 0, '';
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08a6');
insert into _r select 'flag OFF: trainer tanpa grant tak lihat org sendiri', not public.st_business_ctx() and (select count(*) from public.st_orgs) = 0, '';
reset role;
update public.st_flags set enabled = true where key = 'b2b_connect_enabled';
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08a5');
insert into _r select 'V4-RM-005 Company hiring tanpa grant B2B ditolak', not public.st_business_ctx() and (select count(*) from public.st_orgs) = 0, '';
insert into _r select 'V4-RM-005 tanpa grant B2B tak bisa buat org', r like '%row-level security%', r from (select pg_temp.expect_fail(
  $$insert into public.st_orgs (owner_id, name, kind) values ('00000000-0000-0000-0000-0000000e08a5', 'Coba', 'partner')$$) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08a1');
insert into _r select 'Company + grant B2B + flag ON terbuka', public.st_business_ctx(), '';
insert into _r select 'V4-RM-006 org privat tenant lain tak terlihat', not exists (select 1 from public.st_orgs where id = '00000000-0000-0000-0000-0000000e0f06')
  and exists (select 1 from public.st_orgs where id = '00000000-0000-0000-0000-0000000e0f16'), '';
insert into _r select 'V4-RM-006 permintaan tenant lain tak terlihat', (select count(*) from public.st_requests where id = '00000000-0000-0000-0000-0000000e0e01') = 0, '';
-- ===== V4-RM-007: token peran lama tidak memberi hak =====
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08a2');
reset role;
update public.st_profiles set active_role = 'business_partner' where id = '00000000-0000-0000-0000-0000000e08a2';
set local role authenticated;
insert into _r select 'V4-RM-007 active_role lama (grant suspended) ditolak', not public.st_business_ctx() and not public.st_acting('business_partner') and (select count(*) from public.st_orgs) = 0, '';
insert into _r select 'V4-RM-007 aplikasi peran lama ditolak', r like '%digabung ke Company Partner%', r from (select pg_temp.expect_fail(
  $$select public.st_apply('business_partner', '{"experience":"pengalaman kerja sama B2B lebih dari dua puluh karakter"}'::jsonb)$$) r) q;
insert into _r select 'pemilik melihat status migrasinya', (public.st_my_role_migration() ->> 'action') = 'needs_org_verification', public.st_my_role_migration()::text;
insert into _r select 'non-Commander tak bisa lihat antrean', r like '%Hanya Commander%', r from (select pg_temp.expect_fail($$select public.st_role_migration_queue()$$) r) q;
insert into _r select 'non-Commander tak bisa lihat log', (select count(*) from public.st_role_migration_log) = 0, '';
insert into _r select 'klien tak bisa menjalankan migrasi', r like '%permission denied%', r from (select pg_temp.expect_fail($$select public.st_role_migration_run('x')$$) r) q;
insert into _r select 'klien tak bisa rollback', r like '%permission denied%', r from (select pg_temp.expect_fail($$select public.st_role_migration_rollback('t-wp08')$$) r) q;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08a7', 'aal1', 'invold@x.test');
insert into _r select 'undangan peran lama tak bisa diterima', r like '%peran lama%', r from (select pg_temp.expect_fail(
  $$select public.st_accept_invite_by_id('00000000-0000-0000-0000-0000000e0d07')$$) r) q;

-- ===== Commander =====
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08c1', 'aal2');
insert into _r select 'V4-RM-007 Commander tak bisa aktifkan peran lama', r like '%tidak bisa diaktifkan lagi%', r from (select pg_temp.expect_fail(
  $$select public.st_set_grant('00000000-0000-0000-0000-0000000e08a2', 'business_partner', 'active', 'coba aktifkan')$$) r) q;
reset role; -- st_issue_invite hanya dipanggil server (edge function, service role)
insert into _r select 'undangan baru peran lama ditolak', r like '%peran profesional yang valid%', r from (select pg_temp.expect_fail(
  $$select public.st_issue_invite('baru@x.test', array['collaborator'], null, 24, false, 'Baru')$$) r) q;
set local role authenticated;
insert into _r select 'antrean Commander berisi item uji', (select count(*) from jsonb_array_elements(public.st_role_migration_queue()) e where e ->> 'email' in ('bpno@x.test', 'coltr@x.test', 'bprgr@x.test', 'invold@x.test')) = 4, '';
insert into _r select 'grant B2B ke Ranger ditolak', r like '%Ranger aktif%', r from (select pg_temp.expect_fail(
  $$select public.st_feature_grant_set('00000000-0000-0000-0000-0000000e08a4', 'B2B_COLLABORATION', true, 'uji ranger')$$) r) q;
insert into _r select 'grant B2B ke learner ditolak', r like '%hanya untuk%', r from (select pg_temp.expect_fail(
  $$select public.st_feature_grant_set('00000000-0000-0000-0000-0000000e08a8', 'B2B_COLLABORATION', true, 'uji learner')$$) r) q;
select public.st_feature_grant_set('00000000-0000-0000-0000-0000000e08a3', 'B2B_COLLABORATION', true, 'Trainer independen disetujui B2B');
select public.st_role_migration_resolve((select id from public.st_role_migration_log where person_id = '00000000-0000-0000-0000-0000000e08a3' and batch = 't-wp08'), 'Tetap trainer + grant B2B');
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08a3');
insert into _r select 'trainer independen + grant B2B terbuka', public.st_business_ctx(), '';
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08c1', 'aal2');
insert into _r select 'item diputuskan tercatat', (select review_status from public.st_role_migration_log where person_id = '00000000-0000-0000-0000-0000000e08a3' and batch = 't-wp08') = 'resolved', '';
reset role;
update public.st_flags set enabled = true where key = 'commander_mfa_required';
set local role authenticated;
select pg_temp.as_user('00000000-0000-0000-0000-0000000e08c1');
insert into _r select 'tanpa MFA grant B2B ditolak', r like '%MFA%', r from (select pg_temp.expect_fail(
  $$select public.st_feature_grant_set('00000000-0000-0000-0000-0000000e08a6', 'B2B_COLLABORATION', true, 'tanpa mfa')$$) r) q;
reset role;

-- ===== V4-MG-004: rollback dari log =====
insert into _r select 'V4-MG-004 rollback memproses batch', public.st_role_migration_rollback('t-wp08') >= 5, '';
insert into _r select 'V4-MG-004 grant lama pulih', (select string_agg(status || ':' || coalesce(note, ''), ',' order by person_id) from public.st_role_grants
  where person_id in ('00000000-0000-0000-0000-0000000e08a1','00000000-0000-0000-0000-0000000e08a2','00000000-0000-0000-0000-0000000e08a3') and role in ('business_partner','collaborator'))
  = 'active:asli A1,active:asli A2,active:asli A3', '';
insert into _r select 'V4-MG-004 grant hasil migrasi dicabut', (select status from public.st_role_grants where person_id = '00000000-0000-0000-0000-0000000e08a1' and role = 'company_partner') = 'suspended'
  and (select status from public.st_feature_grants where person_id = '00000000-0000-0000-0000-0000000e08a1') = 'revoked', '';
insert into _r select 'V4-MG-004 peran aktif pulih', (select active_role from public.st_profiles where id = '00000000-0000-0000-0000-0000000e08a1') = 'business_partner'
  and (select active_role from public.st_profiles where id = '00000000-0000-0000-0000-0000000e08a3') = 'collaborator', '';

select count(*) filter (where ok) || '/' || count(*) as hasil from _r;
select t, info from _r where ok is not true;
rollback;
