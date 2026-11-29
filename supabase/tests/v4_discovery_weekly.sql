-- v4 WP06 — Discover My Path naratif mingguan + report (QA V4-DW-001..011, V4-SR-004/006, LEA-005). Satu transaksi lalu ROLLBACK.
-- Hasil 2026-11-29 (dry-run produksi: migrasi 20261129a + tes, rollback): 35/35.
begin;
create temp table _r (t text, ok boolean, info text) on commit drop;
grant all on _r to authenticated, anon;
create temp table _ids (k text primary key, v uuid) on commit drop;
grant all on _ids to authenticated, anon;
create or replace function pg_temp.expect_fail(q text) returns text language plpgsql as $$
begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $$;

insert into auth.users (id, email, aud, role, email_confirmed_at) values
 ('00000000-0000-0000-0000-0000000d6c01','cmddw@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000d6f01','trainerdw@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000d6b01','learnerdw@x.test','authenticated','authenticated', now()),
 ('00000000-0000-0000-0000-0000000d6b02','otherdw@x.test','authenticated','authenticated', now());
insert into public.st_profiles (id, email, display_name, active_role) values
 ('00000000-0000-0000-0000-0000000d6c01','cmddw@x.test','Reviewer DW','learner'),
 ('00000000-0000-0000-0000-0000000d6f01','trainerdw@x.test','Trainer DW','trainer'),
 ('00000000-0000-0000-0000-0000000d6b01','learnerdw@x.test','Learner DW','learner'),
 ('00000000-0000-0000-0000-0000000d6b02','otherdw@x.test','Other DW','learner')
on conflict (id) do nothing;
insert into public.st_role_grants (person_id, role) values ('00000000-0000-0000-0000-0000000d6f01','trainer'),
 ('00000000-0000-0000-0000-0000000d6b01','learner'), ('00000000-0000-0000-0000-0000000d6b02','learner');

-- program webinar tayang + order gratis + asesmen esai dirilis (fixture sama dengan edu_publish_learning_flow)
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6f01","email":"trainerdw@x.test","role":"authenticated"}';
with x as (insert into public.st_program_drafts (title, slug, type, pricing, summary, for_who, outcomes, rights_declared, schedule_at, status)
  values ('Uji Webinar DW', 'uji-webinar-dw-zz', 'webinar', 'free', 'Ringkasan cukup panjang untuk lolos validasi review program.', 'Tester', array['a','b'], true, now() + interval '3 day', 'draft') returning id)
insert into _ids select 'draft', id from x;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6c01","email":"cmddw@x.test","role":"authenticated","app_metadata":{"role":"admin"}}';
update public.st_program_drafts set status = 'approved' where id = (select v from _ids where k='draft');
select public.st_send_to_edu((select v from _ids where k='draft'));
reset role;
insert into _ids select 'prog', id from public.edu_programs where draft_id = (select v from _ids where k='draft');
update public.edu_programs set data = data || jsonb_build_object('status', 'OPEN') where id = (select v from _ids where k='prog');
insert into _ids select 'order', (public.edu_create_order('uji-webinar-dw-zz', 'learnerdw@x.test', 'Learner DW', null, null, 'EDU_PUBLIC_GUEST', 'idem-dw-0000000000001', false, null, '{}', '{}') ->> 'order_id')::uuid;
update public.edu_programs set data = data || jsonb_build_object('startsAt', to_char(now() - interval '1 day', 'YYYY-MM-DD"T"HH24:MI:SS"+00:00"')) where id = (select v from _ids where k='prog');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6b01","email":"learnerdw@x.test","role":"authenticated"}';
select public.edu_claim_orders();
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6f01","email":"trainerdw@x.test","role":"authenticated"}';
with x as (insert into public.st_assessments (program_id, kind, title, questions) values ((select v from _ids where k='prog'), 'webinar', 'Asesmen DW',
  '[{"type":"essay","prompt":"Jelaskan cara menyusun prompt kerja harian.","rubric":"Tujuan jelas 40, konteks 30, format keluaran 30.","source":"Modul 1"}]') returning id)
insert into _ids select 'asm', id from x;
select public.st_submit_summary((select v from _ids where k='prog'), 'Peserta mampu menulis prompt yang jelas untuk kerja harian.', 'Modul 1 struktur prompt, Modul 2 praktik merangkum dokumen.', null, null, array['prompt'], null);
update public.st_assessments set status = 'IN_REVIEW' where id = (select v from _ids where k='asm');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6c01","email":"cmddw@x.test","role":"authenticated","app_metadata":{"role":"admin"}}';
select public.st_assessment_decide((select v from _ids where k='asm'), true, 'Soal sesuai summary, rubrik jelas');

-- ===== learner =====
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6b01","email":"learnerdw@x.test","role":"authenticated"}';
insert into _r select 'LEA-005 belum discovery → DISCOVERY_REQUIRED', public.st_my_path() ->> 'state' = 'DISCOVERY_REQUIRED', public.st_my_path() ->> 'state';
insert into _r select 'V4-DW-002 hanya dropdown ditolak', r like '%minimal 80 karakter%', r from (select pg_temp.expect_fail(
  $$select public.st_discovery_submit('{}', '{"goal":"ai_daily","interests":["ai"],"formats":["webinar"]}')$$) r) q;
select public.st_discovery_save_draft('{"current_state":"Saya admin operasional di perusahaan distribusi","obstacles":"pendek","hack":"x"}', '{"goal":"ai_daily"}');
insert into _r select 'V4-DW-003 teks pendek ditolak', r like '%Hambatan%minimal%', r from (select pg_temp.expect_fail(
  $$select public.st_discovery_submit('{"current_state":"Saya admin operasional di perusahaan distribusi barang konsumsi, mengurus laporan stok mingguan dan rekap order.","goal_1_3m":"Dalam tiga bulan saya ingin bisa membuat laporan stok otomatis dan ringkasan mingguan untuk atasan tanpa lembur.","obstacles":"pendek","skills_tools_examples":"Saya cukup lancar Excel (VLOOKUP, pivot) dan pernah mencoba ChatGPT untuk merapikan email, tapi hasilnya belum konsisten.","target_tasks":"Membuat dashboard stok harian dan template prompt untuk merangkum laporan penjualan dari tiga cabang setiap Senin.","resources_time_budget_prefs":"Sekitar 3 jam per minggu, malam hari, lebih suka praktik langsung."}')$$) r) q;
insert into _r select 'V4-DW-003 draft tetap tersimpan (tanpa kunci liar)', (public.st_my_path() -> 'draft' -> 'data' ->> 'current_state') like 'Saya admin%' and not (public.st_my_path() -> 'draft' -> 'data' ? 'hack'), '';
insert into _r select 'V4-DW-001 submit 6 narasi → versi', (public.st_discovery_submit('{"current_state":"Saya admin operasional di perusahaan distribusi barang konsumsi, mengurus laporan stok mingguan dan rekap order.","goal_1_3m":"Dalam tiga bulan saya ingin bisa membuat laporan stok otomatis dan ringkasan mingguan untuk atasan tanpa lembur.","obstacles":"Data dari tiga cabang formatnya berbeda, saya sering salah salin angka dan tidak tahu cara menyusun prompt yang konsisten.","skills_tools_examples":"Saya cukup lancar Excel (VLOOKUP, pivot) dan pernah mencoba ChatGPT untuk merapikan email, tapi hasilnya belum konsisten.","target_tasks":"Membuat dashboard stok harian dan template prompt untuk merangkum laporan penjualan dari tiga cabang setiap Senin.","resources_time_budget_prefs":"Sekitar 3 jam per minggu, malam hari, lebih suka praktik langsung."}', '{"goal":"data","interests":["spreadsheet","ai"],"formats":["webinar"]}') ->> 'version')::int >= 1, '';
insert into _r select 'state OK + jatuh tempo 7 hari', p ->> 'state' = 'OK' and (p ->> 'next_due_at')::timestamptz between now() + interval '6 day 23 hour' and now() + interval '7 day 1 hour' and p -> 'draft' = 'null'::jsonb,
  p ->> 'next_due_at' from (select public.st_my_path() p) q;
insert into _r select 'versi narasi tersimpan 6 kolom', count(*) = 1 and bool_and((select count(*) from jsonb_object_keys(data)) = 6), count(*)::text
  from public.st_discovery_versions where schema = 'narrative-v1';
insert into _r select 'learner tak bisa memundurkan jatuh tempo', r like '%permission denied%', r from (select pg_temp.expect_fail(
  $$update public.st_learner_profiles set next_due_at = now() + interval '1 year'$$) r) q;
insert into _r select 'learner tak bisa membaca draft orang lain', count(*) = 0, '' from public.st_discovery_drafts where person_id <> auth.uid();
insert into _r select 'input AI = versi terbaru', (public.st_discovery_ai_input() -> 'data' ? 'obstacles'), '';
insert into _r select 'V4-DW-009 konfirmasi versi lama ditolak', r like '%versi lama%', r from (select pg_temp.expect_fail(
  $$select public.st_discovery_confirm(999, '{"goal":"x"}')$$) r) q;
select public.st_discovery_confirm((public.st_my_path() ->> 'version')::int, '{"source":"ai","goal":"Laporan stok otomatis","current_gap":"Prompt konsisten","recommended":[{"slug":"kelas-karangan-ai","reason":"x"},{"slug":"uji-webinar-dw-zz","reason":"Prompt kerja harian"}]}');
insert into _r select 'V4-DW-009 hanya produk katalog aktif tersimpan', jsonb_array_length(p -> 'summary' -> 'recommended') = 1 and p -> 'summary' -> 'recommended' -> 0 ->> 'slug' = 'uji-webinar-dw-zz' and p ->> 'confirmed_at' is not null,
  p -> 'summary' ->> 'recommended' from (select public.st_my_path() p) q;

-- ===== day 8 tanpa update =====
reset role;
update public.st_learner_profiles set next_due_at = now() - interval '1 hour' where person_id = '00000000-0000-0000-0000-0000000d6b01';
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6b01","email":"learnerdw@x.test","role":"authenticated"}';
insert into _r select 'V4-DW-005 hari ke-8 → PATH_REFRESH_REQUIRED', p ->> 'state' = 'PATH_REFRESH_REQUIRED' and p -> 'summary' = 'null'::jsonb and p -> 'ai_summary' = 'null'::jsonb, p ->> 'state' from (select public.st_my_path() p) q;
insert into _r select 'V4-DW-005 ringkasan AI baru ditolak', r like 'PATH_REFRESH_REQUIRED%', r from (select pg_temp.expect_fail($$select public.st_discovery_ai_input()$$) r) q;
insert into _r select 'V4-DW-005 konfirmasi rekomendasi ditolak', r like 'PATH_REFRESH_REQUIRED%', r from (select pg_temp.expect_fail(
  $$select public.st_discovery_confirm((public.st_my_path() ->> 'version')::int, '{"goal":"x"}')$$) r) q;
insert into _r select 'V4-DW-005 kirim asesmen berikutnya ditolak', r like 'PATH_REFRESH_REQUIRED%', r from (select pg_temp.expect_fail(
  $$select public.st_submit_attempt((select v from _ids where k='asm'), '["Mulai dari tujuan, beri konteks data cabang, lalu minta format tabel ringkas."]')$$) r) q;
insert into _r select 'V4-DW-006/007 entitlement tetap aktif', public.st_entitled((select v from _ids where k='prog')), '';
insert into _r select 'V4-DW-006/007 soal tetap bisa dibuka', (public.st_assessment_paper((select v from _ids where k='asm')) ->> 'id') is not null, '';
reset role;
insert into _r select 'V4-DW-006/007 akses order (link/unduhan) tetap', public.edu_order_view((select order_no from public.edu_orders where id = (select v from _ids where k='order')), null,
  '00000000-0000-0000-0000-0000000d6b01', false) -> 'access' is not null and public.edu_order_view((select order_no from public.edu_orders where id = (select v from _ids where k='order')), null,
  '00000000-0000-0000-0000-0000000d6b01', false) -> 'access' <> 'null'::jsonb, '';
insert into _r select 'V4-DW-006 fungsi akses tidak memeriksa discovery', not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace
  and proname in ('edu_order_view','st_entitled','edu_claim_orders') and prosrc like '%st_path_state%'), '';

-- ===== pengingat (dedupe) =====
insert into _r select 'V4-DW-010 pengingat pertama', public.st_discovery_reminders() >= 1, '';
insert into _r select 'V4-DW-010 jalan ulang tidak duplikat', (select count(*) from public.st_outbox where topic = 'discovery.refresh' and subject_id = '00000000-0000-0000-0000-0000000d6b01') = 1
  and (select count(*) from public.st_notifications where recipient_id = '00000000-0000-0000-0000-0000000d6b01' and kind = 'learn.discovery.refresh') = 1
  and public.st_discovery_reminders() >= 0
  and (select count(*) from public.st_notifications where recipient_id = '00000000-0000-0000-0000-0000000d6b01' and kind = 'learn.discovery.refresh') = 1, '';
insert into _r select 'email pengingat OFF → skipped (in-app saja)', status = 'skipped_provider_off', status from public.st_outbox where topic = 'discovery.refresh' and subject_id = '00000000-0000-0000-0000-0000000d6b01';
insert into _r select 'cron harian terjadwal', count(*) = 1, '' from cron.job where jobname = 'st-discovery-reminders';

-- ===== update hari ke-7: versi baru + streak =====
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6b01","email":"learnerdw@x.test","role":"authenticated"}';
select public.st_discovery_submit('{"current_state":"Masih admin operasional; minggu ini mulai memegang rekap retur juga, jadi laporan mingguan bertambah satu.","goal_1_3m":"Dalam tiga bulan saya ingin bisa membuat laporan stok otomatis dan ringkasan mingguan untuk atasan tanpa lembur.","obstacles":"Format data cabang sudah saya samakan, sekarang kendalanya menulis prompt yang konsisten untuk ringkasan retur.","skills_tools_examples":"Excel pivot lancar, sudah membuat dua template prompt ringkasan penjualan yang dipakai tiap Senin di kantor.","target_tasks":"Menyusun ringkasan retur mingguan otomatis dari tiga cabang dan menggabungkannya ke laporan stok yang sudah ada.","resources_time_budget_prefs":"Sekitar 3 jam per minggu, malam hari, praktik langsung."}', '{"goal":"data"}');
insert into _r select 'V4-DW-004 versi baru, state OK lagi', p ->> 'state' = 'OK' and (p ->> 'versions')::int = 2 and p -> 'summary' = 'null'::jsonb, p::text from (select public.st_my_path() p) q;
reset role;
update public.st_discovery_versions set submitted_at = now() - interval '7 day' where person_id = '00000000-0000-0000-0000-0000000d6b01' and schema = 'narrative-v1'
  and version = (select min(version) from public.st_discovery_versions where person_id = '00000000-0000-0000-0000-0000000d6b01' and schema = 'narrative-v1');
insert into public.st_discovery_versions (person_id, version, data, schema, submitted_at) values ('00000000-0000-0000-0000-0000000d6b01', 900, '{}', 'narrative-v1', now() - interval '21 day');
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6b01","email":"learnerdw@x.test","role":"authenticated"}';
insert into _r select 'streak = minggu berturut-turut tepat waktu (jeda >7 hari memutus)', (public.st_my_path() ->> 'streak_weeks')::int = 2, public.st_my_path() ->> 'streak_weeks';
insert into _r select 'streak tidak menambah Star (anti-farm)', count(*) = 0, count(*)::text from public.st_star_events where person_id = auth.uid();
insert into _r select 'asesmen bisa dikirim lagi setelah refresh', (public.st_submit_attempt((select v from _ids where k='asm'), '["Mulai dari tujuan, beri konteks data cabang, lalu minta format tabel ringkas."]') ->> 'status') = 'NEEDS_REVIEW', '';
insert into _r select 'V4-DW-011 ekspor berisi versi & riwayat', jsonb_array_length(e -> 'versions') >= 3 and e -> 'account' ->> 'email' = 'learnerdw@x.test' and e ? 'ai_runs', '' from (select public.st_my_discovery_export() e) q;

-- learner lain tidak bisa membaca state orang lain
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6b02","email":"otherdw@x.test","role":"authenticated"}';
insert into _r select 'state orang lain ditolak', r like '%Tidak berhak%', r from (select pg_temp.expect_fail($$select public.st_path_state('00000000-0000-0000-0000-0000000d6b01')$$) r) q;
insert into _r select 'ekspor hanya data sendiri', jsonb_array_length(public.st_my_discovery_export() -> 'versions') = 0, '';
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6f01","email":"trainerdw@x.test","role":"authenticated"}';
insert into _r select 'non-learner aktif tak bisa submit', r like '%Hanya EDU Learner%', r from (select pg_temp.expect_fail(
  $$select public.st_discovery_save_draft('{}')$$) r) q;

-- ===== report: reviewer + langkah berikutnya =====
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6c01","email":"cmddw@x.test","role":"authenticated","app_metadata":{"role":"admin"}}';
select public.st_review_attempt((select id from public.st_assessment_attempts where assessment_id = (select v from _ids where k='asm')), 82, 'Tujuan dan konteks jelas, format keluaran sudah diminta.', 'Lanjut ke e-book otomasi laporan Excel.');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000d6b01","email":"learnerdw@x.test","role":"authenticated"}';
insert into _r select 'report: versi, reviewer, langkah berikutnya, verified', count(*) = 1 and bool_and(reviewer = 'Reviewer DW' and next_step like 'Lanjut%' and verified and assessment_version = 1), count(*)::text from public.st_my_report();
insert into _r select 'V4-SR-004 pembelian/hadir tanpa asesmen ≠ verified (star hanya +60 lulus)', coalesce(sum(units), 0) = 60, coalesce(sum(units), 0)::text from public.st_star_events where person_id = auth.uid();

set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
insert into _r select 'anon tak bisa membaca path', r like '%permission denied%', r from (select pg_temp.expect_fail($$select public.st_my_path()$$) r) q;

reset role;
select count(*) filter (where ok) pass, count(*) total, jsonb_agg(jsonb_build_object('t', t, 'info', info)) filter (where ok is not true) fails from _r;
rollback;
