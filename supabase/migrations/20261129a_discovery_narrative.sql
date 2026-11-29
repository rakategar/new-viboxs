-- v4 WP06 — Discover My Path naratif mingguan + streak + report (V4-DW-001..011, V4-SR-001..006, LEA-005).
--  * Enam kolom naratif wajib (bukan dropdown); kategori hanya metadata opsional. Min. karakter = config `discovery_policy`.
--  * Draft autosave satu per orang; submit = versi baru di st_discovery_versions (schema 'narrative-v1').
--  * next_due_at = submit + refresh_days (7). Lewat jatuh tempo → PATH_REFRESH_REQUIRED:
--    ringkasan AI baru, konfirmasi rekomendasi personal, dan pengiriman jawaban asesmen ditolak server.
--    TIDAK ada gate pada entitlement, unduhan e-book, atau link webinar berbayar (V4-DW-006/007).
--  * Profil belajar kini hanya ditulis lewat RPC (learner tidak bisa memundurkan next_due_at sendiri).
--  * Pengingat harian dedupe per (orang, tanggal jatuh tempo); in-app selalu, email hanya bila flag `discovery_reminder_email` ON.
--  * Report: kolom langkah berikutnya dari reviewer + RPC st_my_report (versi asesmen, nama reviewer, model saran AI).
-- Rollback: drop function st_discovery_* / st_path_state / st_my_path / st_my_report / st_my_discovery_export;
--   cron.unschedule('st-discovery-reminders'); kembalikan policy "profil belajar sendiri" (for all) + trigger b_st_lp/c_st_lp.

insert into public.st_flags (key, label, description, enabled, locked, config) values
  ('discovery_policy', 'Discover My Path mingguan', 'Interval check-in dan minimal karakter per kolom naratif.', true, false,
   '{"refresh_days": 7, "min_chars": 80, "min_chars_resources": 40, "max_chars": 4000}'::jsonb),
  ('discovery_reminder_email', 'Email pengingat Discover My Path', 'Pengingat in-app selalu aktif. Email ke learner hanya dikirim bila ON.', false, false, '{}'::jsonb)
on conflict (key) do nothing;

alter table public.st_learner_profiles add column if not exists narrative jsonb,
  add column if not exists submitted_at timestamptz,
  add column if not exists next_due_at timestamptz;
create index if not exists st_lp_due on public.st_learner_profiles (next_due_at) where next_due_at is not null;

alter table public.st_discovery_versions add column if not exists schema text not null default 'rules-v1',
  add column if not exists meta jsonb not null default '{}'::jsonb,
  add column if not exists submitted_at timestamptz,
  add column if not exists ai_summary jsonb,
  add column if not exists ai_model text,
  add column if not exists learner_confirmed_at timestamptz,
  add column if not exists learner_edited_summary jsonb;

-- Tulis hanya lewat RPC: trigger versi lama (setiap update = versi) diganti st_discovery_submit.
drop trigger if exists b_st_lp on public.st_learner_profiles;
drop trigger if exists c_st_lp on public.st_learner_profiles;
drop policy if exists "profil belajar sendiri" on public.st_learner_profiles;
create policy "profil belajar: sendiri / commander" on public.st_learner_profiles for select to authenticated
  using (person_id = (select auth.uid()) or (select public.st_is_commander()));
revoke insert, update, delete on public.st_learner_profiles from authenticated;

create table if not exists public.st_discovery_drafts (
  person_id uuid primary key references public.st_profiles(id) on delete cascade,
  data jsonb not null default '{}'::jsonb check (jsonb_typeof(data) = 'object' and octet_length(data::text) <= 40000),
  meta jsonb not null default '{}'::jsonb check (jsonb_typeof(meta) = 'object' and octet_length(meta::text) <= 4000),
  updated_at timestamptz not null default now()
);
alter table public.st_discovery_drafts enable row level security;
revoke all on public.st_discovery_drafts from anon;
revoke insert, update, delete on public.st_discovery_drafts from authenticated;
create policy "draft discovery: sendiri" on public.st_discovery_drafts for select to authenticated using (person_id = (select auth.uid()));

alter table public.st_assessment_attempts add column if not exists next_step text;

-- ============ helper ============
create or replace function public.st_discovery_cfg() returns jsonb language sql stable security definer set search_path = '' as $$
  select '{"refresh_days": 7, "min_chars": 80, "min_chars_resources": 40, "max_chars": 4000}'::jsonb
    || coalesce((select config from public.st_flags where key = 'discovery_policy'), '{}'::jsonb)
$$;

create or replace function public.st_discovery_fields() returns text[] language sql immutable set search_path = '' as $$
  select array['current_state','goal_1_3m','obstacles','skills_tools_examples','target_tasks','resources_time_budget_prefs']
$$;

/** Bersihkan metadata kategori opsional (bukan pengganti narasi). */
create or replace function public.st_discovery_meta(p jsonb) returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'goal', left(nullif(trim(coalesce(p ->> 'goal', '')), ''), 40),
    'level', left(nullif(trim(coalesce(p ->> 'level', '')), ''), 40),
    'hours', left(nullif(trim(coalesce(p ->> 'hours', '')), ''), 40),
    'interests', (select coalesce(jsonb_agg(left(x, 40)), '[]'::jsonb) from (select jsonb_array_elements_text(case when jsonb_typeof(p -> 'interests') = 'array' then p -> 'interests' else '[]'::jsonb end) x limit 12) s),
    'formats', (select coalesce(jsonb_agg(left(x, 40)), '[]'::jsonb) from (select jsonb_array_elements_text(case when jsonb_typeof(p -> 'formats') = 'array' then p -> 'formats' else '[]'::jsonb end) x limit 6) s)))
$$;

/** OK | PATH_REFRESH_REQUIRED | DISCOVERY_REQUIRED (belum pernah submit narasi). */
create or replace function public.st_path_state(p_uid uuid) returns text language plpgsql stable security definer set search_path = '' as $$
declare lp record;
begin
  if auth.uid() is not null and p_uid is distinct from auth.uid() and not public.st_is_commander() then
    raise exception 'Tidak berhak.' using errcode = '42501';
  end if;
  select submitted_at, next_due_at into lp from public.st_learner_profiles where person_id = p_uid;
  if lp.submitted_at is null then return 'DISCOVERY_REQUIRED'; end if;
  if lp.next_due_at <= now() then return 'PATH_REFRESH_REQUIRED'; end if;
  return 'OK';
end $$;

-- ============ draft & submit ============
create or replace function public.st_discovery_save_draft(p_data jsonb, p_meta jsonb default '{}'::jsonb) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare v jsonb := '{}'::jsonb; f text; v_max int := (public.st_discovery_cfg() ->> 'max_chars')::int; v_at timestamptz := now();
begin
  if auth.uid() is null or not public.st_acting('learner') then raise exception 'Hanya EDU Learner.' using errcode = '42501'; end if;
  foreach f in array public.st_discovery_fields() loop
    if coalesce(p_data ->> f, '') <> '' then v := v || jsonb_build_object(f, left(p_data ->> f, v_max)); end if;
  end loop;
  insert into public.st_discovery_drafts (person_id, data, meta, updated_at) values (auth.uid(), v, public.st_discovery_meta(coalesce(p_meta, '{}'::jsonb)), v_at)
  on conflict (person_id) do update set data = excluded.data, meta = excluded.meta, updated_at = excluded.updated_at;
  return v_at;
end $$;

create or replace function public.st_discovery_submit(p_data jsonb, p_meta jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  c jsonb := public.st_discovery_cfg(); f text; t text; v jsonb := '{}'::jsonb; m jsonb := public.st_discovery_meta(coalesce(p_meta, '{}'::jsonb));
  v_min int; v_max int := (c ->> 'max_chars')::int; v_ver int; v_due timestamptz;
  labels jsonb := '{"current_state":"Kondisi saat ini","goal_1_3m":"Tujuan 1–3 bulan","obstacles":"Hambatan","skills_tools_examples":"Kemampuan & tools","target_tasks":"Tugas nyata yang ingin diselesaikan","resources_time_budget_prefs":"Waktu, biaya & preferensi"}';
begin
  if auth.uid() is null or not public.st_acting('learner') then raise exception 'Hanya EDU Learner.' using errcode = '42501'; end if;
  foreach f in array public.st_discovery_fields() loop
    t := trim(coalesce(p_data ->> f, ''));
    v_min := case when f = 'resources_time_budget_prefs' then (c ->> 'min_chars_resources')::int else (c ->> 'min_chars')::int end;
    if length(t) < v_min then raise exception 'Kolom "%" minimal % karakter (sekarang %).', labels ->> f, v_min, length(t) using errcode = '22023'; end if;
    if length(t) > v_max then raise exception 'Kolom "%" maksimal % karakter.', labels ->> f, v_max using errcode = '22023'; end if;
    v := v || jsonb_build_object(f, t);
  end loop;
  v_due := now() + make_interval(days => (c ->> 'refresh_days')::int);
  insert into public.st_learner_profiles as lp (person_id, narrative, submitted_at, next_due_at, goal, level, hours, interests, formats, answers, rules_version, version, updated_at)
  values (auth.uid(), v, now(), v_due, m ->> 'goal', m ->> 'level', m ->> 'hours',
    array(select jsonb_array_elements_text(coalesce(m -> 'interests', '[]'))), array(select jsonb_array_elements_text(coalesce(m -> 'formats', '[]'))), m, 'narrative-v1', 1, now())
  on conflict (person_id) do update set narrative = excluded.narrative, submitted_at = excluded.submitted_at, next_due_at = excluded.next_due_at,
    goal = excluded.goal, level = excluded.level, hours = excluded.hours, interests = excluded.interests, formats = excluded.formats, answers = excluded.answers,
    rules_version = excluded.rules_version, version = lp.version + 1, updated_at = now()
  returning version into v_ver;
  -- versi lama (rules-v1) bisa memakai nomor yang sama; ambil nomor berikutnya yang bebas.
  v_ver := greatest(v_ver, coalesce((select max(version) + 1 from public.st_discovery_versions where person_id = auth.uid()), 1));
  update public.st_learner_profiles set version = v_ver where person_id = auth.uid();
  insert into public.st_discovery_versions (person_id, version, data, schema, meta, submitted_at) values (auth.uid(), v_ver, v, 'narrative-v1', m, now());
  delete from public.st_discovery_drafts where person_id = auth.uid();
  return jsonb_build_object('version', v_ver, 'next_due_at', v_due, 'state', 'OK');
end $$;

/** Input untuk ringkasan AI (edge function st-ai, atas nama learner). Ditolak bila perlu refresh. */
create or replace function public.st_discovery_ai_input() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s text := public.st_path_state(auth.uid()); d record;
begin
  if s = 'DISCOVERY_REQUIRED' then raise exception 'Isi Discover My Path dulu.' using errcode = 'P0001'; end if;
  if s = 'PATH_REFRESH_REQUIRED' then raise exception 'PATH_REFRESH_REQUIRED: perbarui Discover My Path dulu agar rekomendasi tetap relevan.' using errcode = 'P0001'; end if;
  select version, data, meta into d from public.st_discovery_versions where person_id = auth.uid() and schema = 'narrative-v1' order by version desc limit 1;
  return jsonb_build_object('version', d.version, 'data', d.data, 'meta', d.meta);
end $$;

/** Learner meninjau, mengedit, lalu menyetujui ringkasan (AI atau rules). Produk disaring ulang ke katalog aktif (V4-DW-009). */
create or replace function public.st_discovery_confirm(p_version int, p_summary jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare d record; v_rec jsonb; v_src text := coalesce(p_summary ->> 'source', 'ai');
begin
  if public.st_path_state(auth.uid()) <> 'OK' then raise exception 'PATH_REFRESH_REQUIRED: perbarui Discover My Path dulu.' using errcode = 'P0001'; end if;
  select * into d from public.st_discovery_versions where person_id = auth.uid() and schema = 'narrative-v1' order by version desc limit 1;
  if d.version is distinct from p_version then raise exception 'Ringkasan ini untuk versi lama. Muat ulang halaman.'; end if;
  if v_src not in ('ai','rules') then raise exception 'Sumber ringkasan tidak dikenal.'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('slug', p.slug, 'title', p.data ->> 'title', 'reason', left(coalesce(x ->> 'reason', ''), 300))), '[]'::jsonb) into v_rec
  from (select x, ord from jsonb_array_elements(case when jsonb_typeof(p_summary -> 'recommended') = 'array' then p_summary -> 'recommended' else '[]'::jsonb end) with ordinality as e(x, ord) limit 5) r
  join public.edu_programs p on p.slug = r.x ->> 'slug' and p.published and coalesce(p.data ->> 'qa', 'false') <> 'true'
    and p.data ->> 'status' in ('OPEN','ANNOUNCED','AVAILABLE','RESCHEDULED');
  update public.st_discovery_versions set learner_confirmed_at = now(), learner_edited_summary = jsonb_build_object(
    'source', v_src, 'goal', left(trim(coalesce(p_summary ->> 'goal', '')), 300), 'current_gap', left(trim(coalesce(p_summary ->> 'current_gap', '')), 600), 'recommended', v_rec)
  where id = d.id;
end $$;

/** Satu panggilan untuk halaman Discover/Rekomendasi. Rekomendasi tersetujui hanya dikembalikan bila state OK. */
create or replace function public.st_my_path() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare uid uuid := auth.uid(); s text; lp record; d record; dr record; c jsonb := public.st_discovery_cfg(); v_streak int := 0;
begin
  if uid is null then raise exception 'Masuk dulu.' using errcode = '42501'; end if;
  s := public.st_path_state(uid);
  select * into lp from public.st_learner_profiles where person_id = uid;
  select * into d from public.st_discovery_versions where person_id = uid and schema = 'narrative-v1' order by version desc limit 1;
  select * into dr from public.st_discovery_drafts where person_id = uid;
  if s = 'OK' then
    with v as (select submitted_at, lag(submitted_at) over (order by submitted_at desc) newer
               from public.st_discovery_versions where person_id = uid and schema = 'narrative-v1' and submitted_at is not null),
         b as (select submitted_at, sum(case when newer is null or newer - submitted_at <= make_interval(days => (c ->> 'refresh_days')::int) then 0 else 1 end)
                 over (order by submitted_at desc rows unbounded preceding) brk from v)
    select count(distinct date_trunc('week', submitted_at at time zone 'Asia/Jakarta')) into v_streak from b where brk = 0;
  end if;
  return jsonb_build_object('state', s, 'policy', c, 'submitted_at', lp.submitted_at, 'next_due_at', lp.next_due_at, 'version', d.version,
    'narrative', coalesce(d.data, lp.narrative), 'meta', coalesce(d.meta, case when lp.person_id is not null then jsonb_build_object('goal', lp.goal, 'level', lp.level, 'hours', lp.hours, 'interests', to_jsonb(lp.interests), 'formats', to_jsonb(lp.formats)) end),
    'draft', case when dr.person_id is null then null else jsonb_build_object('data', dr.data, 'meta', dr.meta, 'updated_at', dr.updated_at) end,
    'ai_summary', case when s = 'OK' then d.ai_summary end, 'ai_model', d.ai_model,
    'confirmed_at', d.learner_confirmed_at, 'summary', case when s = 'OK' then d.learner_edited_summary end,
    'streak_weeks', v_streak, 'versions', (select count(*) from public.st_discovery_versions where person_id = uid and schema = 'narrative-v1'));
end $$;

-- ============ gate asesmen (V4-DW-005) ============
do $$
declare def text; needle text := $n$if exists (select 1 from public.st_assessment_attempts where assessment_id = p_id and person_id = auth.uid()) then raise exception 'Jawaban sudah dikirim.$n$;
begin
  def := pg_get_functiondef('public.st_submit_attempt(uuid,jsonb)'::regprocedure);
  if position('PATH_REFRESH_REQUIRED' in def) > 0 then return; end if;
  if position(needle in def) = 0 then raise exception 'st_submit_attempt berubah; patch gate discovery gagal.'; end if;
  def := replace(def, needle, $g$if public.st_path_state(auth.uid()) = 'PATH_REFRESH_REQUIRED' then raise exception 'PATH_REFRESH_REQUIRED: perbarui Discover My Path dulu sebelum mengirim asesmen berikutnya. Akses program yang sudah kamu miliki tetap berjalan.' using errcode = 'P0001'; end if;
  $g$ || needle);
  execute def;
end $$;

-- ============ review: langkah berikutnya + report learner ============
drop function if exists public.st_review_attempt(uuid, numeric, text);
create or replace function public.st_review_attempt(p_attempt uuid, p_score numeric, p_feedback text, p_next_step text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t record;
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya reviewer (Commander).' using errcode = '42501'; end if;
  select * into t from public.st_assessment_attempts where id = p_attempt for update;
  if t.status <> 'NEEDS_REVIEW' then raise exception 'Jawaban ini tidak menunggu review.'; end if;
  if p_score is null or p_score < 0 or p_score > 100 then raise exception 'Skor 0–100.'; end if;
  if length(trim(coalesce(p_feedback, ''))) < 15 then raise exception 'Tulis umpan balik yang menjelaskan skor (min. 15 karakter).'; end if;
  update public.st_assessment_attempts set status = 'REVIEWED', score = greatest(coalesce(t.score, 0), p_score) , feedback = trim(p_feedback), reviewer_id = auth.uid(), reviewed_at = now(),
    next_step = left(nullif(trim(coalesce(p_next_step, '')), ''), 600),
    history = history || jsonb_build_array(jsonb_build_object('event', 'review', 'score', p_score, 'prev_score', t.score, 'reviewer', auth.uid(), 'at', now())) where id = t.id;
  perform public.st_attempt_star(t.id);
  perform public.st_notify(t.person_id, null, 'learn.assessment.reviewed', 'Hasil asesmen tersedia', 'Skor ' || p_score::text, '/learn/report');
end $$;

create or replace function public.st_my_report() returns table (id uuid, assessment_id uuid, title text, program_title text, kind text, assessment_version int, status text,
  score numeric, pass_score int, verified boolean, mcq_correct int, mcq_total int, feedback text, next_step text, reviewer text, reviewed_at timestamptz,
  ai_model text, appeals int, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select t.id, a.id, a.title, p.data ->> 'title', a.kind, t.assessment_version, t.status, t.score, a.pass_score,
    t.status in ('SCORED','REVIEWED') and t.score is not null and t.score >= a.pass_score, t.mcq_correct, t.mcq_total, t.feedback, t.next_step,
    (select display_name from public.st_profiles where id = t.reviewer_id), t.reviewed_at,
    (select s.suggestion ->> 'model' from public.st_attempt_ai_suggestions s where s.attempt_id = t.id),
    (select count(*)::int from jsonb_array_elements(t.history) h where h ->> 'event' = 'appeal'), t.created_at
  from public.st_assessment_attempts t join public.st_assessments a on a.id = t.assessment_id join public.edu_programs p on p.id = a.program_id
  where t.person_id = auth.uid() order by t.created_at desc
$$;

-- ============ pengingat mingguan (V4-DW-010) ============
create or replace function public.st_discovery_reminders() returns int language plpgsql security definer set search_path = '' as $$
declare r record; v_id uuid; n int := 0; v_email boolean := coalesce((select enabled from public.st_flags where key = 'discovery_reminder_email'), false); v_due date;
begin
  for r in select lp.person_id, lp.next_due_at, p.email, p.display_name, coalesce(p.is_demo, false) is_demo
           from public.st_learner_profiles lp join public.st_profiles p on p.id = lp.person_id
           where lp.submitted_at is not null and lp.next_due_at <= now() loop
    v_due := (r.next_due_at at time zone 'Asia/Jakarta')::date;
    v_id := null;
    insert into public.st_outbox (topic, aggregate_id, subject_id, channel, recipient, template, payload, status, last_error)
    values ('discovery.refresh', md5(r.person_id::text || ':' || v_due::text)::uuid, r.person_id, 'email', coalesce(r.email, '-'), 'discovery_refresh',
      jsonb_build_object('name', r.display_name, 'due', v_due),
      case when v_email and not r.is_demo and r.email is not null then 'queued' else 'skipped_provider_off' end,
      case when v_email and not r.is_demo and r.email is not null then null when r.is_demo then 'akun demo' else 'email pengingat OFF (in-app saja)' end)
    on conflict (topic, aggregate_id, channel) do nothing returning id into v_id;
    if v_id is not null then
      perform public.st_notify(r.person_id, null, 'learn.discovery.refresh', 'Saatnya memperbarui arah belajarmu',
        'Apa yang berubah dalam pekerjaan, kemampuan, atau tujuanmu minggu ini? Produk berbayar yang sudah kamu miliki tetap bisa diakses.', '/learn/discover');
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

do $$ begin
  if exists (select 1 from cron.job where jobname = 'st-discovery-reminders') then perform cron.unschedule('st-discovery-reminders'); end if;
  perform cron.schedule('st-discovery-reminders', '0 1 * * *', 'select public.st_discovery_reminders()');
end $$;

-- ============ ekspor data pribadi (V4-DW-011) ============
create or replace function public.st_my_discovery_export() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'exported_at', now(), 'format', 'viboxs-discovery-export-v1',
    'account', (select jsonb_build_object('email', email, 'display_name', display_name) from public.st_profiles where id = auth.uid()),
    'profile', (select to_jsonb(lp) - 'person_id' from public.st_learner_profiles lp where lp.person_id = auth.uid()),
    'versions', (select coalesce(jsonb_agg(to_jsonb(v) - 'person_id' - 'id' order by v.version), '[]'::jsonb) from public.st_discovery_versions v where v.person_id = auth.uid()),
    'draft', (select to_jsonb(d) - 'person_id' from public.st_discovery_drafts d where d.person_id = auth.uid()),
    'ai_runs', (select coalesce(jsonb_agg(jsonb_build_object('purpose', purpose, 'model', model, 'prompt_version', prompt_version, 'status', status, 'at', created_at) order by created_at), '[]'::jsonb)
                from public.st_ai_runs where person_id = auth.uid() and purpose = 'discovery_summary'))
  where auth.uid() is not null
$$;

revoke execute on function public.st_discovery_cfg(), public.st_discovery_fields(), public.st_discovery_meta(jsonb), public.st_discovery_reminders() from public, anon, authenticated;
revoke execute on function public.st_path_state(uuid), public.st_discovery_save_draft(jsonb, jsonb), public.st_discovery_submit(jsonb, jsonb), public.st_discovery_ai_input(),
  public.st_discovery_confirm(int, jsonb), public.st_my_path(), public.st_review_attempt(uuid, numeric, text, text), public.st_my_report(), public.st_my_discovery_export() from public, anon;
grant execute on function public.st_path_state(uuid), public.st_discovery_save_draft(jsonb, jsonb), public.st_discovery_submit(jsonb, jsonb), public.st_discovery_ai_input(),
  public.st_discovery_confirm(int, jsonb), public.st_my_path(), public.st_review_attempt(uuid, numeric, text, text), public.st_my_report(), public.st_my_discovery_export() to authenticated;
