-- v4 WP05 — Company Directory & Showcase (V4-CS-001..007, V4-CP-006).
--  * st_showcase.kind tambah 'company' (satu baris per perusahaan) + kolom company_id, logo_path, industry, website,
--    display_order, brand_consent_at, consent_expiry.
--  * Hanya perusahaan terverifikasi (VERIFIED/COMPANY_INVITE_SENT/ACTIVE) + brand consent masih berlaku + logo_rights
--    yang bisa PUBLIC_APPROVED. Pengajuan & penarikan hanya oleh pemilik perusahaan lewat st_company_showcase_request.
--  * Logo publik = salinan di bucket edu-media/companies/<company_id>/ yang diunggah Commander saat menyetujui; tanpa
--    salinan itu persetujuan ditolak. Website disanitasi https saja. Tidak ada badge "Official Partner".
--  * EDU membaca lewat edu_showcase() (sumber yang sama dengan Ranger/OPC): perusahaan disuspend, consent kedaluwarsa,
--    atau ditarik langsung hilang dari home. Kosong → section disembunyikan.
-- Rollback: drop function st_company_showcase_request, st_showcase_unpublish, st_company_showcaseable; kembalikan
--   st_showcase_guard/edu_showcase dari 20261125e dan st_showcase_decide dari 20261127a; hapus kolom & policy baru.

-- ============ kolom ============
alter table public.st_showcase drop constraint if exists st_showcase_kind_check;
alter table public.st_showcase add constraint st_showcase_kind_check check (kind in ('ranger','opc','company'));
alter table public.st_showcase
  add column if not exists company_id uuid references public.st_companies(id) on delete cascade,
  add column if not exists logo_path text,
  add column if not exists industry text check (industry is null or length(industry) <= 80),
  add column if not exists website text check (website is null or website ~ '^https://[^\s/$.?#][^\s<>"'']*$'),
  add column if not exists display_order int not null default 100,
  add column if not exists brand_consent_at timestamptz,
  add column if not exists consent_expiry date;
alter table public.st_showcase drop constraint if exists st_showcase_company_shape;
alter table public.st_showcase add constraint st_showcase_company_shape check ((kind = 'company') = (company_id is not null));
create unique index if not exists st_showcase_company_uq on public.st_showcase (company_id) where company_id is not null;

-- Pemilik tidak bisa mengubah baris company langsung (hanya lewat RPC); Ranger/OPC tetap seperti v3.
drop policy if exists "showcase: pemilik ubah" on public.st_showcase;
create policy "showcase: pemilik ubah" on public.st_showcase for update to authenticated
  using (owner_id = (select auth.uid()) and kind <> 'company')
  with check (owner_id = (select auth.uid()) and kind <> 'company' and status in ('DRAFT','SUBMITTED','WITHDRAWN'));

-- ============ guard ============
create or replace function public.st_showcase_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.kind = 'company' and new.website is not null then
    new.website := nullif(trim(new.website), '');
    if new.website is not null and new.website !~ '^https://[^\s/$.?#][^\s<>"'']*$' then new.website := null; end if;
  end if;
  if auth.uid() is null or public.st_is_commander() then return new; end if;
  if new.kind = 'company' and coalesce(current_setting('viboxs.company_showcase', true), '') <> '1' then
    raise exception 'Profil perusahaan diubah lewat Company Workspace.' using errcode = '42501';
  end if;
  if new.income_amount is distinct from (case when tg_op = 'UPDATE' then old.income_amount end)
     or new.income_from is distinct from (case when tg_op = 'UPDATE' then old.income_from end)
     or new.approved_by is distinct from (case when tg_op = 'UPDATE' then old.approved_by end) then
    raise exception 'Nominal & persetujuan hanya diisi sistem.' using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' then
    if old.status = 'PUBLIC_APPROVED' and new.status = 'PUBLIC_APPROVED' then raise exception 'Profil tayang — tarik (withdraw) dulu untuk mengubah.'; end if;
    if new.status = 'SUBMITTED' and old.status <> 'SUBMITTED' then
      if new.consent_at is null then raise exception 'Setujui publikasi profil terlebih dulu.'; end if;
      if new.kind <> 'company' and (jsonb_typeof(new.evidence) <> 'array' or jsonb_array_length(new.evidence) = 0) then raise exception 'Lampirkan minimal satu bukti karya (tautan https).'; end if;
      if new.kind = 'opc' and new.product_status is null then raise exception 'Pilih status produk berdasarkan bukti.'; end if;
      perform public.st_notify(null, 'commander', 'showcase.submitted', 'Profil showcase menunggu review', new.display_name, '/command/showcase');
    end if;
    if not new.income_consent then new.income_amount := null; new.income_from := null; new.income_to := null; end if;
  end if;
  return new;
end $$;

-- ============ pengajuan / penarikan oleh perusahaan ============
/**
 * Pemilik perusahaan terverifikasi mengajukan (p_consent=true) atau menarik (false) logo & nama perusahaan di home EDU.
 * p_logo_path opsional: logo baru di st-company/companies/<company_id>/ (diunggah pemilik) + pernyataan hak logo.
 */
create or replace function public.st_company_showcase_request(p_consent boolean, p_logo_path text default null, p_logo_rights boolean default false)
returns text language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); c record; s record; v_mime text;
begin
  if uid is null then raise exception 'Masuk terlebih dulu.' using errcode = '42501'; end if;
  select * into c from public.st_companies where owner_id = uid and status in ('VERIFIED','COMPANY_INVITE_SENT','ACTIVE') order by created_at desc limit 1 for update;
  if c.id is null then raise exception 'Hanya perusahaan terverifikasi yang bisa tampil di EDU.' using errcode = '42501'; end if;
  perform set_config('viboxs.company_showcase', '1', true);
  select * into s from public.st_showcase where company_id = c.id for update;

  if not p_consent then
    if s.id is null then return 'NONE'; end if;
    update public.st_showcase set status = 'WITHDRAWN', brand_consent_at = null, consent_expiry = null where id = s.id;
    perform public.st_notify(null, 'commander', 'showcase.withdrawn', 'Perusahaan menarik logo dari EDU', c.legal_name, '/command/showcase');
    return 'WITHDRAWN';
  end if;

  if p_logo_path is not null then
    if p_logo_path !~ ('^companies/' || c.id::text || '/[A-Za-z0-9._-]+$') then raise exception 'Lokasi logo tidak valid.'; end if;
    select o.metadata ->> 'mimetype' into v_mime from storage.objects o where o.bucket_id = 'st-company' and o.name = p_logo_path;
    if v_mime is null then raise exception 'Logo belum terunggah.'; end if;
    if v_mime not in ('image/png','image/jpeg','image/webp') then raise exception 'Format logo harus PNG, JPG, atau WebP.'; end if;
    if not coalesce(p_logo_rights, false) then raise exception 'Nyatakan bahwa perusahaan berhak memakai logo ini.'; end if;
    update public.st_companies set logo_path = p_logo_path, logo_rights = true where id = c.id;
    c.logo_path := p_logo_path; c.logo_rights := true;
  end if;
  if c.logo_path is null or not c.logo_rights then raise exception 'Unggah logo resmi dan nyatakan hak penggunaannya terlebih dulu.'; end if;
  if s.status = 'PUBLIC_APPROVED' then raise exception 'Logo perusahaan sudah tayang. Tarik dulu untuk mengganti.'; end if;
  if s.status = 'SUBMITTED' then return 'SUBMITTED'; end if;

  if s.id is null then
    insert into public.st_showcase (kind, owner_id, company_id, display_name, specialization, industry, website, consent_version, consent_at, brand_consent_at, consent_expiry, status)
    values ('company', uid, c.id, left(c.legal_name, 60), coalesce(nullif(left(c.industry, 80), ''), 'Perusahaan'), nullif(left(c.industry, 80), ''), c.website,
      'company-brand-2026-11', now(), now(), current_date + 365, 'DRAFT') returning * into s;
  end if;
  update public.st_showcase set display_name = left(c.legal_name, 60), specialization = coalesce(nullif(left(c.industry, 80), ''), 'Perusahaan'),
    industry = nullif(left(c.industry, 80), ''), website = c.website, logo_path = null, consent_version = 'company-brand-2026-11', consent_at = now(),
    brand_consent_at = now(), consent_expiry = current_date + 365, review_note = null, status = 'SUBMITTED'
  where id = s.id;
  return 'SUBMITTED';
end $$;

-- Folder edu-media/companies/<company_id>/ hanya bisa diisi Commander untuk perusahaan yang sedang diajukan/tayang.
create or replace function public.st_company_showcaseable(p_folder text) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.st_is_commander() and exists (select 1 from public.st_showcase s where s.company_id::text = p_folder and s.status in ('SUBMITTED','PUBLIC_APPROVED'))
$$;
drop policy if exists "edu-media: commander unggah logo perusahaan" on storage.objects;
create policy "edu-media: commander unggah logo perusahaan" on storage.objects for insert to authenticated with check (
  bucket_id = 'edu-media' and (storage.foldername(name))[1] = 'companies' and public.st_company_showcaseable((storage.foldername(name))[2]));
-- Pemilik perusahaan terverifikasi mengunggah logo baru ke st-company/companies/<id>/brand-*.
drop policy if exists "st-company: pemilik unggah logo" on storage.objects;
create policy "st-company: pemilik unggah logo" on storage.objects for insert to authenticated with check (
  bucket_id = 'st-company' and (storage.foldername(name))[1] = 'companies' and storage.filename(name) like 'brand-%'
  and exists (select 1 from public.st_companies c where c.owner_id = (select auth.uid()) and c.id::text = (storage.foldername(name))[2]
    and c.status in ('VERIFIED','COMPANY_INVITE_SENT','ACTIVE')));

-- ============ keputusan Commander ============
do $$
declare def text; old_sql text := $o$  if length(trim(coalesce(p_note, ''))) < 10 then raise exception 'Catat hasil verifikasi identitas & bukti (min. 10 karakter).'; end if;$o$;
begin
  def := pg_get_functiondef('public.st_showcase_decide(uuid,boolean,text)'::regprocedure);
  if position('v_logo' in def) > 0 then return; end if;
  if position(old_sql in def) = 0 then raise exception 'Cek catatan tidak ditemukan di st_showcase_decide.'; end if;
  def := replace(def, 'declare s record;', 'declare s record; c record; v_logo text;');
  def := replace(def, old_sql, old_sql || $n$
  if p_approve and s.kind = 'company' then
    select * into c from public.st_companies where id = s.company_id;
    if c.status not in ('VERIFIED','COMPANY_INVITE_SENT','ACTIVE') then raise exception 'Perusahaan belum/tidak lagi terverifikasi.'; end if;
    if not c.logo_rights or c.logo_path is null then raise exception 'Hak penggunaan logo belum dinyatakan.'; end if;
    if s.brand_consent_at is null or s.consent_expiry < current_date then raise exception 'Persetujuan brand perusahaan tidak berlaku.'; end if;
    select o.name into v_logo from storage.objects o where o.bucket_id = 'edu-media' and o.name like 'companies/' || s.company_id::text || '/%'
      order by o.created_at desc limit 1;
    if v_logo is null then raise exception 'Logo belum tersalin ke media publik EDU.'; end if;
    update public.st_showcase set logo_path = v_logo where id = p_id;
  end if;$n$);
  def := replace(def, 'review_due = case when p_approve then current_date + 180 end where id = p_id;',
    'review_due = case when p_approve then least(current_date + 180, coalesce(s.consent_expiry, current_date + 180)) end where id = p_id;');
  if position('least(current_date + 180' in def) = 0 then raise exception 'Patch review_due gagal.'; end if;
  def := replace(def, $o$'showcase.decided', case when p_approve then 'Profil showcase tayang' else 'Profil showcase belum disetujui' end, p_note, '/showcase');$o$,
    $o$'showcase.decided', case when p_approve then 'Profil showcase tayang' else 'Profil showcase belum disetujui' end, p_note, case when s.kind = 'company' then '/company' else '/showcase' end);$o$);
  execute def;
end $$;

/** Commander menurunkan profil yang tayang (mis. permintaan perusahaan lewat email, sengketa merek). */
create or replace function public.st_showcase_unpublish(p_id uuid, p_note text) returns void language plpgsql security definer set search_path = '' as $$
declare s record;
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_note, ''))) < 10 then raise exception 'Tulis alasan penurunan (min. 10 karakter).'; end if;
  select * into s from public.st_showcase where id = p_id for update;
  if s.status <> 'PUBLIC_APPROVED' then raise exception 'Profil tidak sedang tayang.'; end if;
  update public.st_showcase set status = 'WITHDRAWN', review_note = trim(p_note) where id = p_id;
  perform public.st_notify(s.owner_id, null, 'showcase.decided', 'Profil showcase diturunkan dari EDU', p_note, case when s.kind = 'company' then '/company' else '/showcase' end);
end $$;

-- ============ API publik ============
drop function if exists public.edu_showcase();
create function public.edu_showcase() returns table (kind text, display_name text, specialization text, summary text, evidence jsonb, image_url text, link text,
  product_status text, income_amount numeric, income_period text, edu_graduate boolean, updated_at timestamptz, logo_url text, industry text, website text)
language sql stable security definer set search_path = '' as $$
  select x.kind, x.display_name, x.specialization, x.summary, x.evidence, x.image_url, x.link, x.product_status, x.income_amount, x.income_period, x.edu_graduate, x.updated_at,
    x.logo_url, x.industry, x.website from (
    select s.kind, s.display_name, s.specialization, s.summary,
      (select coalesce(jsonb_agg(jsonb_build_object('label', e ->> 'label', 'url', e ->> 'url')), '[]'::jsonb) from jsonb_array_elements(s.evidence) e where (e ->> 'url') ~ '^https://') as evidence,
      nullif(s.image_url, '') as image_url, nullif(s.link, '') as link, s.product_status,
      case when s.income_consent then s.income_amount end as income_amount,
      case when s.income_consent and s.income_amount is not null then to_char(s.income_from, 'Mon YYYY') || ' – ' || to_char(s.income_to, 'Mon YYYY') end as income_period,
      exists (select 1 from public.st_assessment_attempts a join public.st_assessments y on y.id = a.assessment_id
              where a.person_id = s.owner_id and a.status in ('SCORED','REVIEWED') and a.score >= y.pass_score) as edu_graduate,
      s.updated_at,
      case when s.kind = 'company' then (select f.config ->> 'base' from public.st_flags f where f.key = 'media_public_base') || s.logo_path end as logo_url,
      s.industry, case when s.kind = 'company' and s.website ~ '^https://' then s.website end as website,
      row_number() over (partition by s.kind order by s.display_order, s.approved_at) as rn
    from public.st_showcase s
    where s.status = 'PUBLIC_APPROVED' and s.review_due >= current_date and not public.st_is_demo(s.owner_id)
      and (s.kind <> 'ranger' or exists (select 1 from public.st_role_grants g where g.person_id = s.owner_id and g.role = 'ranger' and g.status = 'active'))
      and (s.kind <> 'company' or (s.logo_path is not null and s.consent_expiry >= current_date
        and exists (select 1 from public.st_companies c where c.id = s.company_id and c.logo_rights and c.status in ('VERIFIED','COMPANY_INVITE_SENT','ACTIVE'))))
  ) x where x.rn <= case when x.kind = 'company' then 12 else 5 end
$$;

revoke execute on function public.st_company_showcase_request(boolean, text, boolean), public.st_showcase_unpublish(uuid, text), public.st_company_showcaseable(text) from public, anon;
grant execute on function public.st_company_showcase_request(boolean, text, boolean), public.st_showcase_unpublish(uuid, text), public.st_company_showcaseable(text) to authenticated;
revoke execute on function public.edu_showcase() from public;
grant execute on function public.edu_showcase() to anon, authenticated;
