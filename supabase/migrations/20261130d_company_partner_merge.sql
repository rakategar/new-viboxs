-- v4 WP08 — konsolidasi role business_partner + collaborator → COMPANY_PARTNER (v4 §03.1, §03.5, §09.4).
-- Prinsip: tanpa auto-grant. Hanya pemilik perusahaan VERIFIED/ACTIVE yang dipetakan; sisanya masuk antrean Commander.
-- Grant lama di-suspend dengan catatan (tidak dihapus). Arsip st_orgs/st_requests/st_workspaces tetap milik tenant lama.
-- VIBOXS Connect (B2B) hanya terbuka untuk grant fitur B2B_COLLABORATION, dan flag b2b_connect_enabled dimatikan sampai QA.
-- Rollback: public.st_role_migration_rollback('v4-wp08') (service role) memulihkan dari st_role_migration_log.

-- 1) Log snapshot migrasi peran
create table public.st_role_migration_log (
  id uuid primary key default gen_random_uuid(),
  batch text not null,
  grant_id uuid references public.st_role_grants(id),
  invite_id uuid references public.st_invites(id),
  person_id uuid,
  old_role text not null,
  old_status text not null,
  old_note text,
  old_active_role text,
  action text not null check (action in ('mapped_company_partner', 'needs_org_verification', 'invite_review')),
  reason text,
  new_grant_id uuid references public.st_role_grants(id),
  new_grant_created boolean not null default false,
  feature_grant_id uuid,
  review_status text not null default 'open' check (review_status in ('open', 'resolved', 'rolled_back')),
  review_note text,
  reviewed_by uuid,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);
create index st_role_migration_log_person on public.st_role_migration_log (person_id);
alter table public.st_role_migration_log enable row level security;
create policy "migrasi peran: commander" on public.st_role_migration_log for select to authenticated using ((select public.st_is_commander()));

-- 2) Grant fitur per orang (B2B_COLLABORATION). Diberikan Commander; tidak pernah otomatis untuk akun baru.
create table public.st_feature_grants (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.st_profiles(id) on delete cascade,
  feature text not null check (feature in ('B2B_COLLABORATION')),
  status text not null default 'active' check (status in ('active', 'suspended', 'revoked')),
  granted_by uuid,
  note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (person_id, feature)
);
alter table public.st_feature_grants enable row level security;
create policy "grant fitur: milik sendiri" on public.st_feature_grants for select to authenticated using (person_id = (select auth.uid()));
create policy "grant fitur: commander" on public.st_feature_grants for select to authenticated using ((select public.st_is_commander()));

create or replace function public.st_has_feature(f text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.st_feature_grants g where g.person_id = auth.uid() and g.feature = f and g.status = 'active')
$$;

-- 3) Konteks B2B: Commander, atau (flag ON + peran aktif yang sah + grant B2B_COLLABORATION). Peran lama tidak lagi dikenali.
create or replace function public.st_business_ctx() returns boolean
language sql stable security definer set search_path = '' as $$
  select public.st_is_commander() or (
    coalesce((select f.enabled from public.st_flags f where f.key = 'b2b_connect_enabled'), false)
    and public.st_has_feature('B2B_COLLABORATION')
    and not public.st_ranger_active(auth.uid())
    and exists (
      select 1 from public.st_profiles p join public.st_role_grants g on g.person_id = p.id and g.role = p.active_role and g.status = 'active'
      where p.id = auth.uid() and p.active_role in ('company_partner', 'opc_founder', 'trainer')))
$$;

-- 4) Peran lama tidak bisa diberikan lagi (undangan, aplikasi, atau aktivasi manual)
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.st_issue_invite(text, text[], uuid, integer, boolean, text)'::regprocedure);
  n := replace(d, $q$array['ranger','trainer','opc_founder','business_partner','collaborator','operator','company_partner']$q$, $q$array['ranger','trainer','opc_founder','operator','company_partner']$q$);
  if n = d then raise exception 'patch st_issue_invite: pola tidak ditemukan'; end if;
  execute n;

  select pg_get_functiondef(p.oid) into d from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'public' and p.proname = 'st_apply';
  n := replace(d, $q$if p_type not in ('ranger','trainer','opc_founder','business_partner','collaborator') then raise exception 'Jenis aplikasi tidak dikenal.'; end if;$q$,
    $q$if p_type in ('business_partner','collaborator') then raise exception 'Jalur Business Partner/Collaborator sudah digabung ke Company Partner. Daftarkan perusahaan lewat menu Perusahaan.'; end if;
  if p_type not in ('ranger','trainer','opc_founder') then raise exception 'Jenis aplikasi tidak dikenal.'; end if;$q$);
  if n = d then raise exception 'patch st_apply: pola tidak ditemukan'; end if;
  execute n;

  d := pg_get_functiondef('public.st_set_grant(uuid, text, text, text)'::regprocedure);
  n := replace(d, $q$if p_role = 'company_partner' and p_status = 'active' then raise exception 'Peran perusahaan hanya lewat verifikasi perusahaan.'; end if;$q$,
    $q$if p_role = 'company_partner' and p_status = 'active' then raise exception 'Peran perusahaan hanya lewat verifikasi perusahaan.'; end if;
  if p_role in ('business_partner','collaborator') and p_status = 'active' then raise exception 'Peran lama sudah digabung ke Company Partner dan tidak bisa diaktifkan lagi.'; end if;$q$);
  if n = d then raise exception 'patch st_set_grant: pola tidak ditemukan'; end if;
  execute n;

  d := pg_get_functiondef('public.st_accept_invite_by_id(uuid)'::regprocedure);
  n := replace(d, $q$  insert into public.st_profiles (id, email, display_name)$q$,
    $q$  if i.roles && array['business_partner','collaborator'] then
    raise exception 'Undangan ini memakai peran lama yang sudah digabung ke Company Partner. Commander akan meninjau dan mengirim undangan baru bila sesuai.';
  end if;
  insert into public.st_profiles (id, email, display_name)$q$);
  if n = d then raise exception 'patch st_accept_invite_by_id: pola tidak ditemukan'; end if;
  execute n;
end $$;

-- 5) Pemetaan data (tercatat per batch; service role saja). Dipanggil sekali di bawah.
create or replace function public.st_role_migration_run(p_batch text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare g record; v_ok boolean; v_reason text; v_new uuid; v_created boolean; v_feat uuid; v_before int; v_after int; i record; n_map int := 0; n_rev int := 0; n_inv int := 0;
begin
  select count(*) into v_before from public.st_role_grants where status = 'active';
  for g in
    select rg.*, p.active_role from public.st_role_grants rg left join public.st_profiles p on p.id = rg.person_id
    where rg.role in ('business_partner', 'collaborator') and rg.status = 'active'
  loop
    v_ok := false; v_new := null; v_created := false; v_feat := null;
    if public.st_ranger_active(g.person_id) then
      v_reason := 'Ranger aktif — tidak boleh memegang Company Workspace.';
    elsif g.role = 'collaborator' and not exists (select 1 from public.st_companies c where c.owner_id = g.person_id and c.status in ('VERIFIED', 'ACTIVE')) then
      v_reason := 'Collaborator individu tanpa organisasi legal — tidak menjadi company. Tinjau: tetap trainer + grant B2B terpisah, atau verifikasi perusahaan.';
    elsif exists (select 1 from public.st_companies c where c.owner_id = g.person_id and c.status in ('VERIFIED', 'ACTIVE')) then
      v_ok := true;
    else
      v_reason := 'Belum ada perusahaan VERIFIED yang terhubung — perlu verifikasi organisasi.';
    end if;

    if v_ok then
      select id into v_new from public.st_role_grants where person_id = g.person_id and role = 'company_partner' and status = 'active' limit 1;
      if v_new is null then
        insert into public.st_role_grants (person_id, role, granted_by, note) values (g.person_id, 'company_partner', g.granted_by, 'Migrasi v4 WP08 dari ' || g.role)
        returning id into v_new;
        v_created := true;
      end if;
      insert into public.st_feature_grants (person_id, feature, granted_by, note) values (g.person_id, 'B2B_COLLABORATION', g.granted_by, 'Migrasi v4 WP08 dari ' || g.role)
      on conflict (person_id, feature) do nothing returning id into v_feat;
    end if;

    insert into public.st_role_migration_log (batch, grant_id, person_id, old_role, old_status, old_note, old_active_role, action, reason, new_grant_id, new_grant_created, feature_grant_id)
    values (p_batch, g.id, g.person_id, g.role, g.status, g.note, g.active_role,
      case when v_ok then 'mapped_company_partner' else 'needs_org_verification' end, v_reason, v_new, v_created, v_feat);
    if v_ok then n_map := n_map + 1; else n_rev := n_rev + 1; end if;

    update public.st_role_grants set status = 'suspended', note = 'Migrasi v4 WP08: digabung ke Company Partner' || case when v_ok then '' else ' (menunggu verifikasi organisasi)' end, updated_at = now()
     where id = g.id;
    if g.active_role = g.role then
      update public.st_profiles set active_role = case when v_ok then 'company_partner' else
        (select x.role from public.st_role_grants x where x.person_id = g.person_id and x.status = 'active' order by x.created_at limit 1) end
       where id = g.person_id;
    end if;
  end loop;

  for i in select * from public.st_invites iv where iv.status = 'pending' and iv.roles && array['business_partner', 'collaborator']
    and not exists (select 1 from public.st_role_migration_log x where x.invite_id = iv.id and x.review_status <> 'rolled_back') loop
    n_inv := n_inv + 1;
    insert into public.st_role_migration_log (batch, invite_id, old_role, old_status, action, reason)
    values (p_batch, i.id, array_to_string(i.roles, ','), 'pending', 'invite_review', 'Undangan peran lama belum diterima — tidak bisa dipakai. Commander: cabut, atau kirim ulang sebagai Company Partner setelah verifikasi perusahaan.');
  end loop;

  select count(*) into v_after from public.st_role_grants where status = 'active';
  return jsonb_build_object('mapped', n_map, 'review', n_rev, 'invites', n_inv, 'active_before', v_before, 'active_after', v_after);
end $$;
revoke all on function public.st_role_migration_run(text) from public, anon, authenticated;
grant execute on function public.st_role_migration_run(text) to service_role;
do $$ begin raise notice 'WP08: %', public.st_role_migration_run('v4-wp08'); end $$;

-- 6) VIBOXS Connect dimatikan sampai QA (v4 §09.4)
update public.st_flags set enabled = false, updated_at = now() where key = 'b2b_connect_enabled';

-- 7) RPC Commander
create or replace function public.st_role_migration_queue() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
    'id', l.id, 'action', l.action, 'reason', l.reason, 'old_role', l.old_role, 'review_status', l.review_status, 'review_note', l.review_note,
    'created_at', l.created_at, 'person_id', l.person_id,
    'name', coalesce(p.display_name, iv.email), 'email', coalesce(p.email, iv.email),
    'roles', (select coalesce(jsonb_agg(g.role order by g.role), '[]'::jsonb) from public.st_role_grants g where g.person_id = l.person_id and g.status = 'active'),
    'company_status', (select c.status from public.st_companies c where c.owner_id = l.person_id order by c.updated_at desc limit 1),
    'b2b', exists (select 1 from public.st_feature_grants f where f.person_id = l.person_id and f.feature = 'B2B_COLLABORATION' and f.status = 'active'),
    'invite_status', iv.status
  ) order by (l.review_status = 'open') desc, l.created_at)
  from public.st_role_migration_log l
  left join public.st_profiles p on p.id = l.person_id
  left join public.st_invites iv on iv.id = l.invite_id), '[]'::jsonb);
end $$;

create or replace function public.st_role_migration_resolve(p_id uuid, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Tulis catatan keputusan (min. 5 karakter).'; end if;
  update public.st_role_migration_log set review_status = 'resolved', review_note = trim(p_note), reviewed_by = auth.uid(), reviewed_at = now()
   where id = p_id and review_status = 'open';
  if not found then raise exception 'Item tidak ditemukan atau sudah diputuskan.'; end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail) values (auth.uid(), 'commander', 'role_migration.resolve', 'st_role_migration_log', p_id, jsonb_build_object('note', trim(p_note)));
end $$;

create or replace function public.st_feature_grant_set(p_person uuid, p_feature text, p_active boolean, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  if p_feature <> 'B2B_COLLABORATION' then raise exception 'Fitur tidak dikenal.'; end if;
  if length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Tulis alasan (min. 5 karakter).'; end if;
  if p_active then
    if public.st_ranger_active(p_person) then raise exception 'Ranger aktif tidak bisa diberi kolaborasi B2B.' using errcode = '42501'; end if;
    if not exists (select 1 from public.st_role_grants g where g.person_id = p_person and g.status = 'active' and g.role in ('company_partner', 'opc_founder', 'trainer')) then
      raise exception 'Grant B2B hanya untuk Company Partner, OPC Founder, atau EDU Contributor aktif.';
    end if;
    insert into public.st_feature_grants (person_id, feature, granted_by, note) values (p_person, p_feature, auth.uid(), trim(p_note))
    on conflict (person_id, feature) do update set status = 'active', granted_by = auth.uid(), note = trim(p_note), updated_at = now();
  else
    update public.st_feature_grants set status = 'suspended', note = trim(p_note), updated_at = now() where person_id = p_person and feature = p_feature;
  end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail) values (auth.uid(), 'commander', 'feature_grant.' || case when p_active then 'active' else 'suspended' end, 'st_profiles', p_person, jsonb_build_object('feature', p_feature, 'note', trim(p_note)));
  perform public.st_notify(p_person, null, 'feature.' || case when p_active then 'active' else 'suspended' end,
    case when p_active then 'Kolaborasi bisnis dibuka untuk akun Anda' else 'Kolaborasi bisnis ditangguhkan' end, trim(p_note), '/workspace');
end $$;

-- Untuk halaman "tanpa peran": beri tahu pemilik akun bahwa peran lamanya sedang ditinjau (tanpa membuka data lain).
create or replace function public.st_my_role_migration() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('old_role', l.old_role, 'action', l.action, 'review_status', l.review_status)
  from public.st_role_migration_log l where l.person_id = auth.uid() and l.review_status <> 'rolled_back' order by l.created_at desc limit 1
$$;

-- 8) Rollback dari log (service role saja; V4-MG-004)
create or replace function public.st_role_migration_rollback(p_batch text) returns int
language plpgsql security definer set search_path = '' as $$
declare l record; n int := 0;
begin
  for l in select * from public.st_role_migration_log where batch = p_batch and review_status <> 'rolled_back' loop
    if l.grant_id is not null then
      update public.st_role_grants set status = l.old_status, note = l.old_note, updated_at = now() where id = l.grant_id;
      if l.new_grant_created then update public.st_role_grants set status = 'suspended', note = 'Rollback v4 WP08', updated_at = now() where id = l.new_grant_id; end if;
      if l.feature_grant_id is not null then update public.st_feature_grants set status = 'revoked', note = 'Rollback v4 WP08', updated_at = now() where id = l.feature_grant_id; end if;
      if l.old_active_role is not null then update public.st_profiles set active_role = l.old_active_role where id = l.person_id; end if;
    end if;
    update public.st_role_migration_log set review_status = 'rolled_back', reviewed_at = now() where id = l.id;
    n := n + 1;
  end loop;
  return n;
end $$;

revoke all on function public.st_role_migration_rollback(text) from public, anon, authenticated;
grant execute on function public.st_role_migration_rollback(text) to service_role;
revoke all on function public.st_role_migration_queue() from public, anon;
revoke all on function public.st_role_migration_resolve(uuid, text) from public, anon;
revoke all on function public.st_feature_grant_set(uuid, text, boolean, text) from public, anon;
revoke all on function public.st_my_role_migration() from public, anon;
revoke all on function public.st_has_feature(text) from public, anon;
grant execute on function public.st_role_migration_queue(), public.st_role_migration_resolve(uuid, text), public.st_feature_grant_set(uuid, text, boolean, text),
  public.st_my_role_migration(), public.st_has_feature(text) to authenticated;
