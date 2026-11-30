-- v4 WP09 — Professional Profile / CV + halaman publik + PDF QR (v4 §06.5–06.7, §05.4). Checkout CV OFF.
-- Prinsip:
--   * Riwayat kerja/pendidikan/sertifikat selalu source='self_reported' — tidak pernah berlabel verified (V4-CV-002).
--   * Rekam EDU DITURUNKAN dari entitlement + attendance + asesmen lulus; tidak bisa diisi tangan (V4-CV-003).
--   * Privasi per field: private / hiring / public. Halaman publik & PDF hanya membaca field yang diizinkan (V4-CV-015).
--   * Publikasi butuh consent eksplisit (V4-CV-004) + entitlement CV aktif (V4-CV-009). Revoke/expired → 404 (V4-CV-005/013).
--   * Slug lama di-tombstone; akun lain tidak bisa mengklaimnya (anti hijack).
--   * Ranger aktif: tanpa CTA hiring dan tidak masuk talent search (V4-CV-006).
--   * Harga Core/Premium = config; flag paid_cv_checkout OFF sampai Finance mengonfirmasi HPP (V4-CV-011).
--   * Entitlement hanya dari order terverifikasi (diwire saat checkout dibuka) atau komplimen Commander yang diaudit — tidak ada status bayar palsu.

-- ============ flag + config ============
insert into public.st_flags (key, label, description, enabled, locked, config) values
  ('paid_cv_checkout', 'Checkout Profil & CV Premium', 'OFF sampai Finance mengonfirmasi HPP aktual (margin ≥20%). Selama OFF: halaman menampilkan "Segera hadir" + preview template tanpa tombol bayar.', false, false,
   jsonb_build_object('core_price_idr', 49000, 'premium_price_idr', 79000, 'period_months', 12, 'token_max_pct', 20, 'min_margin_pct', 20, 'hpp_confirmed', false))
on conflict (key) do nothing;

-- ============ profil ============
create table public.st_cv_profiles (
  person_id uuid primary key default auth.uid() references public.st_profiles(id) on delete cascade,
  full_name text check (full_name is null or length(full_name) <= 120),
  headline text check (headline is null or length(headline) <= 160),
  field text check (field is null or length(field) <= 80),
  summary text check (summary is null or length(summary) <= 2000),
  location text check (location is null or length(location) <= 80),
  work_mode text check (work_mode is null or work_mode in ('remote','hybrid','onsite','any')),
  industries text[] not null default '{}',
  languages text[] not null default '{}',
  links jsonb not null default '[]'::jsonb check (jsonb_typeof(links) = 'array' and jsonb_array_length(links) <= 6),
  contact_email text check (contact_email is null or contact_email = '' or contact_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  contact_phone text check (contact_phone is null or contact_phone = '' or contact_phone ~ '^\+?[0-9 ()-]{6,20}$'),
  field_visibility jsonb not null default '{}'::jsonb check (jsonb_typeof(field_visibility) = 'object'),
  version int not null default 1,
  updated_at timestamptz not null default now()
);

create table public.st_cv_work (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null default auth.uid() references public.st_profiles(id) on delete cascade,
  title text not null check (length(trim(title)) between 2 and 120),
  org text not null check (length(trim(org)) between 1 and 120),
  start_on date,
  end_on date,
  description text check (description is null or length(description) <= 1500),
  source text not null default 'self_reported' check (source = 'self_reported'),
  sort int not null default 0,
  created_at timestamptz not null default now(),
  check (end_on is null or start_on is null or end_on >= start_on)
);
create table public.st_cv_education (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null default auth.uid() references public.st_profiles(id) on delete cascade,
  school text not null check (length(trim(school)) between 2 and 120),
  degree text check (degree is null or length(degree) <= 120),
  start_year int check (start_year is null or start_year between 1950 and 2100),
  end_year int check (end_year is null or end_year between 1950 and 2100),
  source text not null default 'self_reported' check (source = 'self_reported'),
  sort int not null default 0,
  created_at timestamptz not null default now()
);
create table public.st_cv_certs (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null default auth.uid() references public.st_profiles(id) on delete cascade,
  name text not null check (length(trim(name)) between 2 and 160),
  issuer text check (issuer is null or length(issuer) <= 120),
  year int check (year is null or year between 1950 and 2100),
  url text check (url is null or url = '' or url ~ '^https://'),
  source text not null default 'self_reported' check (source = 'self_reported'),
  sort int not null default 0,
  created_at timestamptz not null default now()
);
create table public.st_cv_portfolio (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null default auth.uid() references public.st_profiles(id) on delete cascade,
  title text not null check (length(trim(title)) between 2 and 120),
  url text check (url is null or url = '' or url ~ '^https://'),
  description text check (description is null or length(description) <= 600),
  sort int not null default 0,
  created_at timestamptz not null default now()
);
create index st_cv_work_person on public.st_cv_work (person_id);
create index st_cv_education_person on public.st_cv_education (person_id);
create index st_cv_certs_person on public.st_cv_certs (person_id);
create index st_cv_portfolio_person on public.st_cv_portfolio (person_id);

-- RLS: pemilik mengelola miliknya; Commander baca. Klien tidak pernah membaca CV orang lain langsung (lewat RPC terfilter).
do $$ declare t text; begin
  foreach t in array array['st_cv_profiles','st_cv_work','st_cv_education','st_cv_certs','st_cv_portfolio'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('create policy "cv: sendiri" on public.%I for all to authenticated using (person_id = (select auth.uid())) with check (person_id = (select auth.uid()))', t);
    execute format('create policy "cv: commander baca" on public.%I for select to authenticated using ((select public.st_is_commander()))', t);
  end loop;
end $$;

-- Visibilitas default: kontak private; sisanya public (tetap tidak tampil sebelum publikasi + consent).
create or replace function public.st_cv_vis(v jsonb, k text) returns text language sql immutable set search_path = '' as $$
  select coalesce(nullif(v ->> k, ''), case when k in ('email','phone') then 'private' else 'public' end)
$$;

-- Versi profil naik pada setiap perubahan konten (dasar idempotensi export PDF, V4-CV-014).
create or replace function public.st_cv_touch() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_person uuid := coalesce(new.person_id, old.person_id);
begin
  if tg_table_name = 'st_cv_profiles' then
    new.field_visibility := coalesce(new.field_visibility, '{}'::jsonb);
    if exists (select 1 from jsonb_each_text(new.field_visibility) e where e.value not in ('private','hiring','public')) then
      raise exception 'Visibilitas field hanya private, hiring, atau public.';
    end if;
    if tg_op = 'UPDATE' then new.version := old.version + 1; else new.version := 1; end if;
    new.updated_at := now();
    return new;
  end if;
  update public.st_cv_profiles set updated_at = now() where person_id = v_person;
  return coalesce(new, old);
end $$;
create trigger g_st_cv_profiles before insert or update on public.st_cv_profiles for each row execute function public.st_cv_touch();
create trigger g_st_cv_work after insert or update or delete on public.st_cv_work for each row execute function public.st_cv_touch();
create trigger g_st_cv_education after insert or update or delete on public.st_cv_education for each row execute function public.st_cv_touch();
create trigger g_st_cv_certs after insert or update or delete on public.st_cv_certs for each row execute function public.st_cv_touch();
create trigger g_st_cv_portfolio after insert or update or delete on public.st_cv_portfolio for each row execute function public.st_cv_touch();

-- ============ entitlement, publikasi, export ============
create table public.st_cv_entitlements (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.st_profiles(id) on delete cascade,
  tier text not null check (tier in ('core','premium')),
  source text not null check (source in ('order','complimentary')),
  order_id uuid unique references public.edu_orders(id) on delete restrict,
  starts_at timestamptz not null default now(),
  expires_at timestamptz not null,
  granted_by uuid,
  note text,
  revoked_at timestamptz,
  revoke_reason text,
  reminded jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  check ((source = 'order') = (order_id is not null)),
  check (source <> 'complimentary' or (granted_by is not null and length(coalesce(note, '')) >= 5))
);
create index st_cv_entitlements_person on public.st_cv_entitlements (person_id, expires_at desc) where revoked_at is null;
alter table public.st_cv_entitlements enable row level security;
revoke all on public.st_cv_entitlements from anon;
revoke insert, update, delete on public.st_cv_entitlements from authenticated;
create policy "cv hak: sendiri / commander" on public.st_cv_entitlements for select to authenticated
  using (person_id = (select auth.uid()) or (select public.st_is_commander()));

create table public.st_cv_publications (
  person_id uuid primary key references public.st_profiles(id) on delete cascade,
  slug text not null unique check (slug ~ '^[a-z0-9](?:[a-z0-9-]{1,38}[a-z0-9])$'),
  status text not null default 'draft' check (status in ('draft','public','revoked','expired')),
  template text not null default 'core' check (template in ('core','premium')),
  consent_at timestamptz,
  consent_version text,
  published_at timestamptz,
  revoked_at timestamptz,
  expires_at timestamptz,
  updated_at timestamptz not null default now(),
  check (status <> 'public' or (consent_at is not null and expires_at is not null))
);
alter table public.st_cv_publications enable row level security;
revoke all on public.st_cv_publications from anon;
revoke insert, update, delete on public.st_cv_publications from authenticated;
create policy "cv publikasi: sendiri / commander" on public.st_cv_publications for select to authenticated
  using (person_id = (select auth.uid()) or (select public.st_is_commander()));

-- Slug pensiun: tetap dicadangkan untuk pemilik lamanya (anti hijack).
create table public.st_cv_slug_tombstones (
  slug text primary key,
  person_id uuid not null references public.st_profiles(id) on delete cascade,
  retired_at timestamptz not null default now()
);
alter table public.st_cv_slug_tombstones enable row level security;
revoke all on public.st_cv_slug_tombstones from anon, authenticated;

create table public.st_cv_exports (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.st_profiles(id) on delete cascade,
  version int not null,
  template text not null check (template in ('core','premium')),
  status text not null default 'queued' check (status in ('queued','rendering','ready','failed')),
  pdf_path text,
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (person_id, version, template)
);
alter table public.st_cv_exports enable row level security;
revoke all on public.st_cv_exports from anon;
revoke insert, update, delete on public.st_cv_exports from authenticated;
create policy "cv export: sendiri / commander" on public.st_cv_exports for select to authenticated
  using (person_id = (select auth.uid()) or (select public.st_is_commander()));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('cv-exports', 'cv-exports', false, 5242880, array['application/pdf']) on conflict (id) do nothing;

-- ============ helper ============
create or replace function public.st_cv_active_ent(p uuid) returns public.st_cv_entitlements
language sql stable security definer set search_path = '' as $$
  select e.* from public.st_cv_entitlements e
  where e.person_id = p and e.revoked_at is null and e.starts_at <= now() and e.expires_at > now()
  order by (e.tier = 'premium') desc, e.expires_at desc limit 1
$$;

/** Rekam EDU terverifikasi — diturunkan, tidak bisa diisi tangan (V4-CV-003). */
create or replace function public.st_cv_edu_records(p uuid) returns table (id uuid, kind text, title text, detail text, verified_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select a.id, 'attendance', coalesce(pr.data ->> 'title', e.program_slug), 'Hadir di sesi (kehadiran diverifikasi tim VIBOXS)', a.created_at
  from public.edu_attendance a join public.edu_entitlements e on e.id = a.entitlement_id join public.edu_programs pr on pr.id = a.program_id
  where e.buyer_id = p and e.revoked_at is null
  union all
  select t.id, 'assessment', s.title || ' · ' || coalesce(pr.data ->> 'title', ''), 'Lulus asesmen (skor ' || trim(to_char(t.score, 'FM990.##')) || ' / batas ' || s.pass_score || ')',
    coalesce(t.reviewed_at, t.created_at)
  from public.st_assessment_attempts t join public.st_assessments s on s.id = t.assessment_id join public.edu_programs pr on pr.id = s.program_id
  where t.person_id = p and t.status in ('SCORED','REVIEWED') and t.score is not null and t.score >= s.pass_score
    and exists (select 1 from public.edu_entitlements e where e.program_id = s.program_id and e.buyer_id = p and e.revoked_at is null)
  order by 5 desc
$$;
revoke all on function public.st_cv_edu_records(uuid) from public, anon, authenticated;

/** Susun CV terfilter. p_level: 'public' (halaman/PDF) atau 'hiring' (perusahaan terverifikasi). Field private tidak pernah ikut. */
create or replace function public.st_cv_compose(p uuid, p_level text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare c record; v jsonb; ok text[] := case when p_level = 'hiring' then array['hiring','public'] else array['public'] end; r jsonb;
begin
  select * into c from public.st_cv_profiles where person_id = p;
  if not found then return null; end if;
  v := c.field_visibility;
  r := jsonb_build_object('full_name', coalesce(nullif(trim(c.full_name), ''), (select display_name from public.st_profiles where id = p)),
                          'headline', c.headline, 'field', c.field, 'version', c.version, 'updated_at', c.updated_at);
  if public.st_cv_vis(v, 'summary') = any(ok) then r := r || jsonb_build_object('summary', c.summary); end if;
  if public.st_cv_vis(v, 'location') = any(ok) then r := r || jsonb_build_object('location', c.location); end if;
  if public.st_cv_vis(v, 'work_mode') = any(ok) then r := r || jsonb_build_object('work_mode', c.work_mode); end if;
  if public.st_cv_vis(v, 'industries') = any(ok) then r := r || jsonb_build_object('industries', to_jsonb(c.industries)); end if;
  if public.st_cv_vis(v, 'languages') = any(ok) then r := r || jsonb_build_object('languages', to_jsonb(c.languages)); end if;
  if public.st_cv_vis(v, 'links') = any(ok) then r := r || jsonb_build_object('links', c.links); end if;
  if public.st_cv_vis(v, 'email') = any(ok) and nullif(c.contact_email, '') is not null then r := r || jsonb_build_object('email', c.contact_email); end if;
  if public.st_cv_vis(v, 'phone') = any(ok) and nullif(c.contact_phone, '') is not null then r := r || jsonb_build_object('phone', c.contact_phone); end if;
  if public.st_cv_vis(v, 'work') = any(ok) then
    r := r || jsonb_build_object('work', coalesce((select jsonb_agg(jsonb_build_object('title', w.title, 'org', w.org, 'start_on', w.start_on, 'end_on', w.end_on,
      'description', w.description, 'source', w.source) order by w.sort, w.start_on desc nulls last) from public.st_cv_work w where w.person_id = p), '[]'::jsonb));
  end if;
  if public.st_cv_vis(v, 'education') = any(ok) then
    r := r || jsonb_build_object('education', coalesce((select jsonb_agg(jsonb_build_object('school', e.school, 'degree', e.degree, 'start_year', e.start_year,
      'end_year', e.end_year, 'source', e.source) order by e.sort, e.end_year desc nulls first) from public.st_cv_education e where e.person_id = p), '[]'::jsonb));
  end if;
  if public.st_cv_vis(v, 'certs') = any(ok) then
    r := r || jsonb_build_object('certs', coalesce((select jsonb_agg(jsonb_build_object('name', x.name, 'issuer', x.issuer, 'year', x.year, 'url', nullif(x.url, ''),
      'source', x.source) order by x.sort, x.year desc nulls last) from public.st_cv_certs x where x.person_id = p), '[]'::jsonb));
  end if;
  if public.st_cv_vis(v, 'portfolio') = any(ok) then
    r := r || jsonb_build_object('portfolio', coalesce((select jsonb_agg(jsonb_build_object('title', x.title, 'url', nullif(x.url, ''), 'description', x.description)
      order by x.sort, x.created_at) from public.st_cv_portfolio x where x.person_id = p), '[]'::jsonb));
  end if;
  if public.st_cv_vis(v, 'edu_record') = any(ok) then
    r := r || jsonb_build_object('edu_records', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'title', x.title, 'detail', x.detail,
      'verified_at', x.verified_at)) from public.st_cv_edu_records(p) x), '[]'::jsonb));
  end if;
  return r;
end $$;
revoke all on function public.st_cv_compose(uuid, text) from public, anon, authenticated;

-- ============ RPC pemilik ============
create or replace function public.st_my_cv() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := auth.uid(); e public.st_cv_entitlements; f record;
begin
  if v_me is null then raise exception 'Masuk dulu.' using errcode = '42501'; end if;
  e := public.st_cv_active_ent(v_me);
  select enabled, config into f from public.st_flags where key = 'paid_cv_checkout';
  return jsonb_build_object(
    'edu_records', coalesce((select jsonb_agg(to_jsonb(x)) from public.st_cv_edu_records(v_me) x), '[]'::jsonb),
    'publication', (select to_jsonb(p) from public.st_cv_publications p where p.person_id = v_me),
    'entitlement', case when e.id is not null then jsonb_build_object('tier', e.tier, 'source', e.source, 'expires_at', e.expires_at) end,
    'checkout', jsonb_build_object('enabled', coalesce(f.enabled, false), 'core_price_idr', f.config -> 'core_price_idr',
      'premium_price_idr', f.config -> 'premium_price_idr', 'period_months', f.config -> 'period_months'),
    'ranger_active', public.st_ranger_active(v_me),
    'exports', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'version', x.version, 'template', x.template, 'status', x.status, 'created_at', x.created_at)
      order by x.created_at desc) from (select * from public.st_cv_exports where person_id = v_me order by created_at desc limit 5) x), '[]'::jsonb));
end $$;

create or replace function public.st_cv_preview() returns jsonb language sql stable security definer set search_path = '' as $$
  select public.st_cv_compose(auth.uid(), 'public')
$$;

/** Publikasi: consent eksplisit + entitlement aktif + slug bebas (atau slug lama sendiri). */
create or replace function public.st_cv_publish(p_slug text, p_template text, p_consent boolean, p_consent_version text default 'cv-public-consent-draft-2026-11')
returns text language plpgsql security definer set search_path = '' as $$
declare v_me uuid := auth.uid(); v_slug text := lower(trim(coalesce(p_slug, ''))); e public.st_cv_entitlements; old record;
begin
  if v_me is null then raise exception 'Masuk dulu.' using errcode = '42501'; end if;
  if not coalesce(p_consent, false) then
    raise exception 'Publikasi butuh persetujuanmu. Tinjau pilihan privasi per bagian, lalu centang persetujuan.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.st_cv_profiles where person_id = v_me and length(trim(coalesce(headline, ''))) >= 3) then
    raise exception 'Isi headline profil sebelum mempublikasikan.';
  end if;
  if v_slug !~ '^[a-z0-9](?:[a-z0-9-]{1,38}[a-z0-9])$' then raise exception 'Alamat hanya huruf kecil, angka, dan tanda hubung (3–40 karakter).'; end if;
  if v_slug in ('admin','api','commander','studio','viboxs','login','daftar','p','cv','support','help') then raise exception 'Alamat ini dicadangkan.'; end if;
  e := public.st_cv_active_ent(v_me);
  if e.id is null then raise exception 'Halaman publik CV butuh paket Profil & CV aktif. Pembelian belum dibuka (segera hadir).' using errcode = '42501'; end if;
  if coalesce(p_template, 'core') not in ('core','premium') then raise exception 'Template tidak dikenal.'; end if;
  if p_template = 'premium' and e.tier <> 'premium' then raise exception 'Template Premium butuh paket Premium aktif.' using errcode = '42501'; end if;
  if exists (select 1 from public.st_cv_publications where slug = v_slug and person_id <> v_me)
     or exists (select 1 from public.st_cv_slug_tombstones where slug = v_slug and person_id <> v_me) then
    raise exception 'Alamat sudah dipakai. Pilih alamat lain.';
  end if;
  select * into old from public.st_cv_publications where person_id = v_me;
  if found and old.slug <> v_slug then
    insert into public.st_cv_slug_tombstones (slug, person_id) values (old.slug, v_me) on conflict (slug) do nothing;
  end if;
  delete from public.st_cv_slug_tombstones where slug = v_slug and person_id = v_me;
  insert into public.st_cv_publications as p (person_id, slug, status, template, consent_at, consent_version, published_at, revoked_at, expires_at, updated_at)
  values (v_me, v_slug, 'public', p_template, now(), p_consent_version, now(), null, e.expires_at, now())
  on conflict (person_id) do update set slug = excluded.slug, status = 'public', template = excluded.template, consent_at = now(),
    consent_version = excluded.consent_version, published_at = coalesce(p.published_at, now()), revoked_at = null, expires_at = excluded.expires_at, updated_at = now();
  insert into public.st_consents (person_id, purpose, version, choice) values (v_me, 'cv_public', p_consent_version, true);
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (v_me, 'learner', 'cv.publish', 'st_cv_publications', v_me::text, jsonb_build_object('slug', v_slug, 'template', p_template));
  return v_slug;
end $$;

create or replace function public.st_cv_revoke() returns void language plpgsql security definer set search_path = '' as $$
declare v_me uuid := auth.uid();
begin
  update public.st_cv_publications set status = 'revoked', revoked_at = now(), updated_at = now() where person_id = v_me and status = 'public';
  if not found then raise exception 'Tidak ada halaman CV publik untuk dicabut.'; end if;
  insert into public.st_consents (person_id, purpose, version, choice) values (v_me, 'cv_public', 'revoke', false);
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (v_me, 'learner', 'cv.revoke', 'st_cv_publications', v_me::text, '{}'::jsonb);
end $$;

-- ============ halaman publik (anon) ============
/** null = 404 (tidak ada, draft, dicabut, kedaluwarsa, tanpa consent, atau hak CV habis). */
create or replace function public.st_cv_public(p_slug text) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare pub record; e public.st_cv_entitlements; r jsonb;
begin
  select * into pub from public.st_cv_publications where slug = lower(trim(coalesce(p_slug, '')));
  if not found or pub.status <> 'public' or pub.consent_at is null or pub.expires_at <= now() then return null; end if;
  e := public.st_cv_active_ent(pub.person_id);
  if e.id is null then return null; end if;
  r := public.st_cv_compose(pub.person_id, 'public');
  if r is null then return null; end if;
  return r || jsonb_build_object('slug', pub.slug, 'template', case when e.tier = 'premium' then pub.template else 'core' end,
    'published_at', pub.published_at,
    -- V4-CV-006: Ranger aktif tidak menampilkan CTA hiring; CTA hanya untuk learner yang opt-in talent.
    'hiring_cta', (not public.st_ranger_active(pub.person_id)) and exists (select 1 from public.st_talent_profiles t where t.person_id = pub.person_id and t.opt_in));
end $$;

/** Bukti rekam EDU: diturunkan ulang dari sumber pada saat dibuka, hanya bila CV publik & bagian rekam EDU publik. */
create or replace function public.st_cv_proof(p_slug text, p_record uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare pub record; c record; x record;
begin
  select * into pub from public.st_cv_publications where slug = lower(trim(coalesce(p_slug, '')));
  if not found or pub.status <> 'public' or pub.expires_at <= now() or (public.st_cv_active_ent(pub.person_id)).id is null then return null; end if;
  select * into c from public.st_cv_profiles where person_id = pub.person_id;
  if public.st_cv_vis(c.field_visibility, 'edu_record') <> 'public' then return null; end if;
  select * into x from public.st_cv_edu_records(pub.person_id) r where r.id = p_record;
  if not found then return null; end if;
  return jsonb_build_object('slug', pub.slug, 'full_name', coalesce(nullif(trim(c.full_name), ''), (select display_name from public.st_profiles where id = pub.person_id)),
    'kind', x.kind, 'title', x.title, 'detail', x.detail, 'verified_at', x.verified_at, 'checked_at', now());
end $$;

-- ============ perusahaan (level hiring) ============
create or replace function public.st_cv_for_company(p_candidate uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_cmp uuid := public.st_my_company('HIRING_VIEW');
begin
  if v_cmp is null then raise exception 'Hanya perusahaan terverifikasi dengan akses hiring.' using errcode = '42501'; end if;
  if not exists (select 1 from public.st_talent_profiles t where t.person_id = p_candidate and t.opt_in)
     or public.st_ranger_active(p_candidate)
     or exists (select 1 from public.st_talent_blocks b where b.person_id = p_candidate and b.company_id = v_cmp) then
    return null;
  end if;
  return public.st_cv_compose(p_candidate, 'hiring') - 'email' - 'phone';
end $$;

-- ============ Commander ============
/** Komplimen (mis. QA/beasiswa): bukan pembayaran, ditandai 'complimentary', wajib catatan + audit. */
create or replace function public.st_cv_grant_comp(p_person uuid, p_tier text, p_months int, p_note text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  perform public.st_require_mfa();
  if p_tier not in ('core','premium') then raise exception 'Tier tidak dikenal.'; end if;
  if coalesce(p_months, 0) not between 1 and 12 then raise exception 'Masa berlaku 1–12 bulan.'; end if;
  if length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Tulis alasan komplimen (min. 5 karakter).'; end if;
  if not exists (select 1 from public.st_profiles where id = p_person) then raise exception 'Orang tidak ditemukan.'; end if;
  insert into public.st_cv_entitlements (person_id, tier, source, expires_at, granted_by, note)
  values (p_person, p_tier, 'complimentary', now() + make_interval(months => p_months), auth.uid(), trim(p_note)) returning id into v_id;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), 'commander', 'cv.entitlement.comp', 'st_cv_entitlements', v_id::text, jsonb_build_object('person', p_person, 'tier', p_tier, 'months', p_months, 'note', trim(p_note)));
  perform public.st_notify(p_person, null, 'learn.cv.entitlement', 'Paket Profil & CV aktif',
    'Tim VIBOXS mengaktifkan paket ' || initcap(p_tier) || ' tanpa biaya selama ' || p_months || ' bulan. Tidak ada perpanjangan otomatis.', '/learn/cv');
  return v_id;
end $$;

create or replace function public.st_cv_revoke_ent(p_id uuid, p_reason text) returns void language plpgsql security definer set search_path = '' as $$
declare v_person uuid;
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  perform public.st_require_mfa();
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Tulis alasan (min. 5 karakter).'; end if;
  update public.st_cv_entitlements set revoked_at = now(), revoke_reason = trim(p_reason) where id = p_id and revoked_at is null returning person_id into v_person;
  if v_person is null then raise exception 'Hak tidak ditemukan atau sudah dicabut.'; end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), 'commander', 'cv.entitlement.revoke', 'st_cv_entitlements', p_id::text, jsonb_build_object('person', v_person, 'reason', trim(p_reason)));
end $$;

create or replace function public.st_cv_admin_list() returns table (person_id uuid, display_name text, email text, headline text, slug text, pub_status text,
  tier text, ent_source text, ent_id uuid, expires_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  return query
  select pr.id, pr.display_name, pr.email, c.headline, p.slug, p.status, e.tier, e.source, e.id, e.expires_at
  from public.st_profiles pr
  left join public.st_cv_profiles c on c.person_id = pr.id
  left join public.st_cv_publications p on p.person_id = pr.id
  left join lateral (select x.* from public.st_cv_entitlements x where x.person_id = pr.id and x.revoked_at is null and x.expires_at > now()
                     order by x.expires_at desc limit 1) e on true
  where c.person_id is not null or e.id is not null
  order by coalesce(c.updated_at, e.created_at) desc
  limit 200;
end $$;

-- ============ export PDF (dipanggil edge function cv-export dengan service role) ============
/** Idempoten per (orang, versi profil, template): retry mengembalikan job yang sama (V4-CV-014). */
create or replace function public.st_cv_export_claim(p_person uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
declare e public.st_cv_entitlements; pub record; c record; x public.st_cv_exports; v_tpl text;
begin
  e := public.st_cv_active_ent(p_person);
  if e.id is null then raise exception 'PDF CV butuh paket Profil & CV aktif.' using errcode = '42501'; end if;
  select * into pub from public.st_cv_publications where person_id = p_person and status = 'public' and expires_at > now();
  if not found then raise exception 'Publikasikan halaman CV dulu — QR pada PDF menuju alamat publik itu.'; end if;
  select * into c from public.st_cv_profiles where person_id = p_person;
  v_tpl := case when e.tier = 'premium' then pub.template else 'core' end;
  insert into public.st_cv_exports (person_id, version, template) values (p_person, c.version, v_tpl)
  on conflict (person_id, version, template) do update set updated_at = now(),
    status = case when public.st_cv_exports.status = 'failed' then 'queued' else public.st_cv_exports.status end
  returning * into x;
  return jsonb_build_object('export_id', x.id, 'status', x.status, 'pdf_path', x.pdf_path, 'version', x.version, 'template', x.template,
    'slug', pub.slug, 'cv', public.st_cv_compose(p_person, 'public'));
end $$;

create or replace function public.st_cv_export_done(p_id uuid, p_path text, p_error text) returns void language sql security definer set search_path = '' as $$
  update public.st_cv_exports set status = case when p_error is null then 'ready' else 'failed' end, pdf_path = coalesce(p_path, pdf_path), error = p_error, updated_at = now()
  where id = p_id
$$;

-- ============ pengingat kedaluwarsa (V4-CV-016): tanpa autocharge ============
create or replace function public.st_cv_expiry_sweep() returns int language plpgsql security definer set search_path = '' as $$
declare r record; n int := 0; k text;
begin
  update public.st_cv_publications set status = 'expired', updated_at = now()
    where status = 'public' and (expires_at <= now() or (public.st_cv_active_ent(person_id)).id is null);
  for r in select * from public.st_cv_entitlements where revoked_at is null and expires_at > now() and expires_at <= now() + interval '30 days' loop
    k := case when r.expires_at <= now() + interval '7 days' then 'd7' else 'd30' end;
    if not (r.reminded ? k) then
      perform public.st_notify(r.person_id, null, 'learn.cv.expiring', 'Paket Profil & CV akan berakhir',
        'Berakhir ' || to_char(r.expires_at at time zone 'Asia/Jakarta', 'DD Mon YYYY') || '. Tidak ada perpanjangan otomatis — halaman publik akan tertutup bila tidak diperpanjang.', '/learn/cv');
      update public.st_cv_entitlements set reminded = reminded || jsonb_build_object(k, now()) where id = r.id;
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('st-cv-expiry', '30 1 * * *', 'select public.st_cv_expiry_sweep()');
  end if;
end $$;

-- ============ grants ============
revoke all on function public.st_cv_vis(jsonb, text), public.st_cv_touch(), public.st_cv_active_ent(uuid), public.st_my_cv(), public.st_cv_preview(),
  public.st_cv_publish(text, text, boolean, text), public.st_cv_revoke(), public.st_cv_public(text), public.st_cv_proof(text, uuid),
  public.st_cv_for_company(uuid), public.st_cv_grant_comp(uuid, text, int, text), public.st_cv_revoke_ent(uuid, text), public.st_cv_admin_list(),
  public.st_cv_export_claim(uuid), public.st_cv_export_done(uuid, text, text), public.st_cv_expiry_sweep() from public, anon, authenticated;
grant execute on function public.st_cv_vis(jsonb, text) to authenticated;
grant execute on function public.st_my_cv(), public.st_cv_preview(), public.st_cv_publish(text, text, boolean, text), public.st_cv_revoke(),
  public.st_cv_for_company(uuid), public.st_cv_grant_comp(uuid, text, int, text), public.st_cv_revoke_ent(uuid, text), public.st_cv_admin_list() to authenticated;
grant execute on function public.st_cv_public(text), public.st_cv_proof(text, uuid) to anon, authenticated;
grant execute on function public.st_cv_export_claim(uuid), public.st_cv_export_done(uuid, text, text), public.st_cv_expiry_sweep() to service_role;
