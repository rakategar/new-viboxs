-- v4 WP11 — In-house Training Coming Soon (V4-IH-001..006).
--  * Perusahaan terverifikasi mengirim MINAT (bukan booking): tersimpan di st_leads source='inhouse_training' → Commander.
--  * Tidak ada jadwal, kuotasi, slot trainer, atau matching. Status lead = catatan prospek biasa.
--  * V4-IH-006: lead training tidak bisa dikonversi menjadi mission/program EDU (fee 95/4/1); butuh perjanjian training terpisah.
--  * Perbaikan: lead dari perusahaan kini punya source_ref (<ref perusahaan>/<acak>) agar policy Commander
--    (source='manual' or source_ref is not null) tidak menolak update status. Lead company lama di-backfill.
-- Rollback: drop function st_company_training_interest, st_inhouse_lead_guard, st_inhouse_mission_guard + triggernya;
--   kembalikan st_leads_source_check ke ('services','manual','company').

alter table public.st_leads drop constraint if exists st_leads_source_check;
alter table public.st_leads add constraint st_leads_source_check check (source in ('services','manual','company','inhouse_training'));
update public.st_leads l set source_ref = coalesce(c.ref, 'CMP') || '/' || l.ref from public.st_companies c
 where l.source = 'company' and l.source_ref is null and c.id = l.company_id;
update public.st_leads set source_ref = 'CMP/' || ref where source = 'company' and source_ref is null;

do $$
declare def text;
begin
  def := pg_get_functiondef('public.st_company_lead(text,text,text)'::regprocedure);
  if position('substr(md5' in def) > 0 then return; end if;
  if position($o$values ('company', null,$o$ in def) = 0 then raise exception 'st_company_lead berubah; patch source_ref gagal.'; end if;
  def := replace(def, $o$values ('company', null,$o$, $o$values ('company', c.ref || '/' || substr(md5(gen_random_uuid()::text), 1, 10),$o$);
  execute def;
end $$;

create or replace function public.st_company_training_interest(p jsonb) returns text language plpgsql security definer set search_path = '' as $$
declare v_cmp uuid := public.st_my_company(null); c record; v_ref text; v_n int; v_mode text := p ->> 'mode'; v_people int;
begin
  if v_cmp is null then raise exception 'Hanya perusahaan terverifikasi.' using errcode = '42501'; end if;
  if length(trim(coalesce(p ->> 'goal', ''))) < 40 then raise exception 'Jelaskan tujuan training (min. 40 karakter).'; end if;
  if v_mode is null or v_mode not in ('onsite','remote','hybrid') then raise exception 'Pilih format: onsite, remote, atau hybrid.'; end if;
  v_people := nullif(p ->> 'participants', '')::int;
  if v_people is null or v_people < 1 or v_people > 5000 then raise exception 'Isi perkiraan jumlah peserta (1–5000).'; end if;
  select count(*) into v_n from public.st_leads where company_id = v_cmp and source = 'inhouse_training' and status in ('new','contacted','negotiating');
  if v_n >= 3 then raise exception 'Masih ada 3 minat training yang sedang ditinjau. Tim kami akan menghubungi Anda.'; end if;
  select * into c from public.st_companies where id = v_cmp;
  insert into public.st_leads (source, source_ref, name, contact, company, summary, payload, company_id)
  values ('inhouse_training', c.ref || '/' || substr(md5(gen_random_uuid()::text), 1, 10), c.pic_name, c.business_email, c.legal_name, left('In-house: ' || trim(p ->> 'goal'), 300),
    jsonb_build_object('goal', trim(p ->> 'goal'), 'participants', v_people, 'level', nullif(trim(coalesce(p ->> 'level', '')), ''),
      'skills', nullif(trim(coalesce(p ->> 'skills', '')), ''), 'mode', v_mode, 'location', nullif(trim(coalesce(p ->> 'location', '')), ''),
      'timeframe', nullif(trim(coalesce(p ->> 'timeframe', '')), ''), 'budget', nullif(trim(coalesce(p ->> 'budget', '')), ''),
      'company_ref', c.ref, 'kind', 'interest_only'), v_cmp)
  returning ref into v_ref;
  perform public.st_notify(null, 'commander', 'inhouse.lead', 'Minat In-house Training', c.legal_name, '/command/leads');
  return v_ref;
end $$;

create or replace function public.st_company_training_leads() returns table (ref text, summary text, status text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select l.ref, l.summary, l.status, l.created_at from public.st_leads l
  where l.company_id = public.st_my_company(null) and l.source = 'inhouse_training' order by l.created_at desc
$$;

-- Daftar brief Services perusahaan tidak ikut menampilkan minat training.
create or replace function public.st_company_leads() returns table (ref text, summary text, status text, created_at timestamptz) language sql stable security definer set search_path = '' as $$
  select l.ref, l.summary, case l.status when 'converted' then 'won' else l.status end, l.created_at from public.st_leads l
  where l.company_id = public.st_my_company(null) and l.source <> 'inhouse_training' order by l.created_at desc
$$;

/** V4-IH-006: lead training tidak boleh ditandai "converted" (= jadi mission dengan skema fee EDU/Ranger). */
create or replace function public.st_inhouse_lead_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.source = 'inhouse_training' and new.status = 'converted' then
    raise exception 'Lead In-house Training tidak dikonversi otomatis. Butuh perjanjian training perusahaan terpisah (bukan fee EDU 95/4/1).';
  end if;
  return new;
end $$;
drop trigger if exists g_st_lead_inhouse on public.st_leads;
create trigger g_st_lead_inhouse before insert or update on public.st_leads for each row execute function public.st_inhouse_lead_guard();

create or replace function public.st_inhouse_mission_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.lead_id is not null and exists (select 1 from public.st_leads l where l.id = new.lead_id and l.source = 'inhouse_training') then
    raise exception 'Lead In-house Training tidak bisa dijadikan mission. Butuh perjanjian training perusahaan terpisah.';
  end if;
  return new;
end $$;
drop trigger if exists g_st_mission_inhouse on public.st_mission_private;
create trigger g_st_mission_inhouse before insert or update of lead_id on public.st_mission_private for each row execute function public.st_inhouse_mission_guard();

revoke execute on function public.st_inhouse_lead_guard(), public.st_inhouse_mission_guard() from public, anon, authenticated;
revoke execute on function public.st_company_training_interest(jsonb), public.st_company_training_leads() from public, anon;
grant execute on function public.st_company_training_interest(jsonb), public.st_company_training_leads() to authenticated;
