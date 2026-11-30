-- v4 WP07 — rekening bank terenkripsi + kerangka payout otomatis (Midtrans Iris), flag OFF.
-- ADR-2: nomor rekening & NPWP dienkripsi pgcrypto (pgp_sym) memakai kunci acak di Supabase Vault (`st_beneficiary_key`).
--   Klien tidak pernah membaca tabel; pemilik melihat versi tersamar, Commander/Finance membuka lewat st_beneficiary_reveal (aal2 + audit).
-- Edit rekening wajib step-up (aal2 atau login ulang ≤15 menit), memicu notifikasi keamanan, dan menahan payout 24 jam.
-- Payout: QUEUED → PAYOUT_PROCESSING → PAID | PAYOUT_FAILED | MANUAL_PROCESSING (+ CANCELLED). Dual control Commander + Finance (orang berbeda).
-- Tujuh gate server; satu gagal → MANUAL_PROCESSING dengan alasan jujur. PAID hanya dari settlement provider (webhook/polling)
-- atau transfer manual yang disertai bukti bank. Duplikat/out-of-order aman; mismatch → freeze + alert.

-- ---------- Flag & konfigurasi ----------
insert into public.st_flags (key, label, description, enabled, locked, config) values
  ('automatic_payouts', 'Payout otomatis (Midtrans Iris)',
   'Kirim honor otomatis setelah 7 gate lolos. OFF sampai kontrak Iris, KYB, saldo, dan uji sandbox selesai. Diatur dari Commander → Payable & payout → Pengaturan.',
   false, false,
   jsonb_build_object('provider', 'none', 'env', 'sandbox', 'daily_budget', 0, 'max_per_payout', 5000000, 'max_attempts', 3,
     'hold_hours', 24, 'auto_validate', true, 'frozen', false, 'frozen_reason', null))
on conflict (key) do nothing;
update public.st_flags set locked = true, description = 'Digantikan flag automatic_payouts (v4 WP07). Tidak dipakai lagi.'
 where key = 'automatic_contributor_payouts';

alter table public.st_staff_permissions drop constraint if exists st_staff_permissions_permission_check;
alter table public.st_staff_permissions add constraint st_staff_permissions_permission_check check (permission in ('FINANCE_EVIDENCE', 'FINANCE_APPROVE'));

alter table public.st_payables add column if not exists hold_reason text;
do $$
declare d text := pg_get_functiondef('public.st_set_staff_permission(uuid, text, boolean, text)'::regprocedure);
begin
  if position('p_permission not in (''FINANCE_EVIDENCE'')' in d) = 0 then raise exception 'WP07: pola st_set_staff_permission tidak ditemukan'; end if;
  execute replace(d, 'p_permission not in (''FINANCE_EVIDENCE'')', 'p_permission not in (''FINANCE_EVIDENCE'', ''FINANCE_APPROVE'')');
end $$;

-- Kunci enkripsi: dibuat sekali di Vault, tidak pernah keluar dari database.
do $$ begin
  if not exists (select 1 from vault.secrets where name = 'st_beneficiary_key') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'st_beneficiary_key', 'v4 WP07: kunci enkripsi rekening penerima');
  end if;
end $$;

create or replace function public.st_bkey() returns text language sql stable security definer set search_path = '' as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'st_beneficiary_key' limit 1
$$;
revoke all on function public.st_bkey() from public, anon, authenticated;

-- ---------- Tabel ----------
create table if not exists public.st_payment_beneficiaries (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null unique references public.st_profiles(id) on delete cascade,
  holder_name text not null check (length(holder_name) between 3 and 120),
  bank_code text not null check (bank_code ~ '^[a-z0-9_]{2,30}$'),
  bank_name text not null check (length(bank_name) between 2 and 80),
  account_enc bytea not null,
  account_last4 text not null check (account_last4 ~ '^[0-9]{4}$'),
  account_hash text not null,
  kind text not null default 'personal' check (kind in ('personal', 'organization')),
  tax_id_enc bytea,
  verify_status text not null default 'pending' check (verify_status in ('unverified', 'pending', 'verified', 'failed')),
  verify_source text check (verify_source in ('provider', 'manual')),
  provider_account_name text,
  verify_note text,
  verified_by uuid references public.st_profiles(id),
  verified_at timestamptz,
  hold_until timestamptz,
  changed_at timestamptz not null default now(),
  version int not null default 1,
  created_at timestamptz not null default now()
);
alter table public.st_payment_beneficiaries enable row level security;
revoke all on public.st_payment_beneficiaries from anon, authenticated;
create index if not exists st_pb_hash on public.st_payment_beneficiaries (account_hash);

create table if not exists public.st_payouts (
  id uuid primary key default gen_random_uuid(),
  payable_id uuid not null references public.st_payables(id),
  person_id uuid not null references public.st_profiles(id),
  beneficiary_id uuid references public.st_payment_beneficiaries(id),
  beneficiary_version int,
  amount numeric not null check (amount > 0),
  status text not null default 'QUEUED' check (status in ('QUEUED', 'PAYOUT_PROCESSING', 'PAID', 'PAYOUT_FAILED', 'MANUAL_PROCESSING', 'CANCELLED')),
  provider text not null default 'none',
  provider_ref text unique,
  provider_status text,
  idem_key text not null unique,
  attempts int not null default 0,
  last_error text,
  manual_reason text,
  note text,
  frozen boolean not null default false,
  approved_by_commander uuid references public.st_profiles(id),
  commander_approved_at timestamptz,
  approved_by_finance uuid references public.st_profiles(id),
  finance_approved_at timestamptz,
  dispatched_at timestamptz,
  settled_at timestamptz,
  payment_id uuid references public.st_payments(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.st_payouts enable row level security;
revoke insert, update, delete on public.st_payouts from anon, authenticated;
drop policy if exists "payout: commander / finance" on public.st_payouts;
create policy "payout: commander / finance" on public.st_payouts for select to authenticated
  using (public.st_is_commander() or public.st_can_finance_evidence());
create index if not exists st_payouts_payable on public.st_payouts (payable_id);
create index if not exists st_payouts_status on public.st_payouts (status);

create table if not exists public.st_payout_events (
  id bigint generated always as identity primary key,
  payout_id uuid references public.st_payouts(id),
  provider text not null,
  provider_ref text,
  event_key text not null unique,
  status text,
  amount numeric,
  source text not null check (source in ('webhook', 'poll', 'dispatch')),
  signature_valid boolean not null,
  result text,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table public.st_payout_events enable row level security;
revoke all on public.st_payout_events from anon, authenticated;
grant select on public.st_payout_events to authenticated;
drop policy if exists "payout event: commander" on public.st_payout_events;
create policy "payout event: commander" on public.st_payout_events for select to authenticated using (public.st_is_commander());

-- ---------- Helper ----------
create or replace function public.st_payout_cfg() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce((select config || jsonb_build_object('enabled', enabled) from public.st_flags where key = 'automatic_payouts'), '{"enabled":false,"provider":"none"}'::jsonb)
$$;
revoke all on function public.st_payout_cfg() from public, anon;

-- Finance approver: operator ber-izin FINANCE_APPROVE, atau Commander lain (dual control tetap butuh dua orang berbeda).
create or replace function public.st_can_finance_approve() returns boolean language sql stable security definer set search_path = '' as $$
  select public.st_is_commander() or exists (
    select 1 from public.st_staff_permissions sp
    join public.st_role_grants g on g.person_id = sp.person_id and g.role = 'operator' and g.status = 'active'
    where sp.person_id = auth.uid() and sp.permission = 'FINANCE_APPROVE' and sp.status = 'active')
$$;

-- Step-up: TOTP (aal2) atau metode login apa pun dalam N menit terakhir (claim amr Supabase).
create or replace function public.st_recent_auth(p_minutes int default 15) returns boolean language sql stable set search_path = '' as $$
  select coalesce(auth.jwt() ->> 'aal', '') = 'aal2' or exists (
    select 1 from jsonb_array_elements(case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end) a
    where (a ->> 'timestamp') ~ '^[0-9]+$' and (a ->> 'timestamp')::bigint >= extract(epoch from now())::bigint - p_minutes * 60)
$$;

create or replace function public.st_mask_account(p_last4 text) returns text language sql immutable set search_path = '' as $$
  select '•••• ' || coalesce(p_last4, '????')
$$;

create or replace function public.st_notify_finance(p_kind text, p_title text, p_body text, p_link text) returns void
language sql security definer set search_path = '' as $$
  insert into public.st_notifications (recipient_id, audience, kind, title, body, link)
  select distinct g.person_id, null, p_kind, p_title, p_body, p_link from public.st_role_grants g
   where g.status = 'active' and (g.role = 'commander' or (g.role = 'operator' and exists (
     select 1 from public.st_staff_permissions sp where sp.person_id = g.person_id and sp.status = 'active' and sp.permission in ('FINANCE_APPROVE', 'FINANCE_EVIDENCE'))))
$$;
revoke all on function public.st_notify_finance(text, text, text, text) from public, anon, authenticated;

-- ---------- Rekening: pemilik ----------
create or replace function public.st_beneficiary_save(p_holder text, p_bank_code text, p_bank_name text, p_account text,
  p_kind text default 'personal', p_tax_id text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); acc text; tax text; k text := public.st_bkey(); old record; cfg jsonb := public.st_payout_cfg();
  v_id uuid; v_ver int; v_hold timestamptz; pr record;
begin
  if uid is null then raise exception 'Masuk dulu.' using errcode = '42501'; end if;
  if not exists (select 1 from public.st_role_grants where person_id = uid and status = 'active' and role in ('ranger', 'trainer', 'opc_founder'))
     and not exists (select 1 from public.st_payables where beneficiary_id = uid) then
    raise exception 'Rekening payout hanya untuk Ranger dan Kontributor.' using errcode = '42501';
  end if;
  if not public.st_recent_auth(15) then
    raise exception 'STEP_UP_REQUIRED: Demi keamanan, konfirmasi ulang identitas (masuk ulang atau kode autentikator) sebelum mengubah rekening.' using errcode = '42501';
  end if;
  acc := regexp_replace(coalesce(p_account, ''), '[\s.-]', '', 'g');
  if acc !~ '^[0-9]{6,20}$' then raise exception 'Nomor rekening harus 6–20 digit angka.'; end if;
  if length(trim(coalesce(p_holder, ''))) < 3 then raise exception 'Isi nama pemilik rekening sesuai buku tabungan.'; end if;
  if coalesce(p_kind, 'personal') not in ('personal', 'organization') then raise exception 'Jenis rekening tidak dikenal.'; end if;
  tax := nullif(regexp_replace(coalesce(p_tax_id, ''), '[\s.-]', '', 'g'), '');
  if tax is not null and tax !~ '^[0-9]{15,16}$' then raise exception 'NPWP/NIK harus 15–16 digit.'; end if;

  select * into old from public.st_payment_beneficiaries where person_id = uid for update;
  v_hold := case when old.id is null then null else now() + make_interval(hours => coalesce((cfg ->> 'hold_hours')::int, 24)) end;
  insert into public.st_payment_beneficiaries as b (person_id, holder_name, bank_code, bank_name, account_enc, account_last4, account_hash, kind, tax_id_enc,
    verify_status, verify_source, provider_account_name, verify_note, verified_by, verified_at, hold_until, changed_at, version)
  values (uid, trim(p_holder), lower(trim(p_bank_code)), trim(p_bank_name), extensions.pgp_sym_encrypt(acc, k), right(acc, 4),
    encode(extensions.digest(k || ':' || lower(trim(p_bank_code)) || ':' || acc, 'sha256'), 'hex'), coalesce(p_kind, 'personal'),
    case when tax is null then null else extensions.pgp_sym_encrypt(tax, k) end, 'pending', null, null, null, null, null, v_hold, now(), 1)
  on conflict (person_id) do update set holder_name = excluded.holder_name, bank_code = excluded.bank_code, bank_name = excluded.bank_name,
    account_enc = excluded.account_enc, account_last4 = excluded.account_last4, account_hash = excluded.account_hash, kind = excluded.kind,
    tax_id_enc = excluded.tax_id_enc, verify_status = 'pending', verify_source = null, provider_account_name = null, verify_note = null,
    verified_by = null, verified_at = null, hold_until = excluded.hold_until, changed_at = now(), version = b.version + 1
  returning id, version into v_id, v_ver;

  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (uid, (select active_role from public.st_profiles where id = uid), case when old.id is null then 'beneficiary.create' else 'beneficiary.change' end,
    'st_payment_beneficiaries', v_id::text, jsonb_build_object('version', v_ver, 'bank', lower(trim(p_bank_code)), 'last4', right(acc, 4),
      'prev_last4', old.account_last4, 'aal', auth.jwt() ->> 'aal'));
  perform public.st_notify(uid, null, 'security.bank_changed', case when old.id is null then 'Rekening payout ditambahkan' else 'Rekening payout diubah' end,
    'Rekening ' || trim(p_bank_name) || ' ' || public.st_mask_account(right(acc, 4)) || ' tersimpan. Bila bukan kamu, segera hubungi admin@viboxs.com.'
      || case when v_hold is null then '' else ' Payout ditahan sampai ' || to_char(v_hold at time zone 'Asia/Jakarta', 'DD-MM-YYYY HH24:MI') || ' WIB.' end,
    '/settings/payout');
  select email, display_name, is_demo into pr from public.st_profiles where id = uid;
  if pr.email is not null and not coalesce(pr.is_demo, false) then
    insert into public.st_outbox (topic, aggregate_id, subject_id, channel, recipient, template, payload)
    values ('security.bank_changed', md5(v_id::text || ':' || v_ver)::uuid, uid, 'email', pr.email, 'security_bank_changed', jsonb_build_object(
      'name', pr.display_name, 'bank', trim(p_bank_name), 'masked', public.st_mask_account(right(acc, 4)), 'first', old.id is null,
      'hold_until', v_hold, 'link', '/settings/payout'))
    on conflict (topic, aggregate_id, channel) do nothing;
  end if;
  perform public.st_notify_finance('finance.beneficiary', 'Rekening penerima perlu verifikasi', coalesce(pr.display_name, 'Penerima') || ' · ' || trim(p_bank_name) || ' ' || public.st_mask_account(right(acc, 4)), '/command/payouts');
  return jsonb_build_object('id', v_id, 'version', v_ver, 'hold_until', v_hold, 'verify_status', 'pending');
end $$;

create or replace function public.st_my_beneficiary() returns jsonb language sql stable security definer set search_path = '' as $$
  select case when b.id is null then null else jsonb_build_object('id', b.id, 'holder_name', b.holder_name, 'bank_code', b.bank_code, 'bank_name', b.bank_name,
    'account_masked', public.st_mask_account(b.account_last4), 'kind', b.kind, 'has_tax_id', b.tax_id_enc is not null, 'verify_status', b.verify_status,
    'verify_source', b.verify_source, 'provider_account_name', b.provider_account_name, 'verify_note', b.verify_note, 'verified_at', b.verified_at,
    'hold_until', case when b.hold_until > now() then b.hold_until end, 'changed_at', b.changed_at, 'version', b.version) end
  from (select 1) x left join public.st_payment_beneficiaries b on b.person_id = auth.uid()
$$;

-- ---------- Rekening: Commander / Finance ----------
create or replace function public.st_beneficiaries_admin() returns table (id uuid, person_id uuid, name text, email text, holder_name text, bank_code text,
  bank_name text, account_masked text, kind text, verify_status text, verify_source text, provider_account_name text, verify_note text, verified_at timestamptz,
  hold_until timestamptz, changed_at timestamptz, version int, shared_with int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (public.st_is_commander() or public.st_can_finance_evidence() or public.st_can_finance_approve()) then raise exception 'Hanya Commander/Finance.' using errcode = '42501'; end if;
  return query select b.id, b.person_id, p.display_name, p.email, b.holder_name, b.bank_code, b.bank_name, public.st_mask_account(b.account_last4), b.kind,
    b.verify_status, b.verify_source, b.provider_account_name, b.verify_note, b.verified_at, case when b.hold_until > now() then b.hold_until end, b.changed_at, b.version,
    (select count(*)::int from public.st_payment_beneficiaries o where o.account_hash = b.account_hash and o.id <> b.id)
  from public.st_payment_beneficiaries b join public.st_profiles p on p.id = b.person_id
  order by (b.verify_status = 'verified'), b.changed_at desc;
end $$;

create or replace function public.st_beneficiary_reveal(p_id uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare b record; k text := public.st_bkey();
begin
  if not (public.st_is_commander() or public.st_can_finance_evidence()) then raise exception 'Hanya Commander/Finance.' using errcode = '42501'; end if;
  if coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then raise exception 'MFA_REQUIRED: Buka nomor rekening lengkap butuh verifikasi autentikator (aal2).' using errcode = '42501'; end if;
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Tulis alasan membuka nomor rekening.'; end if;
  select * into b from public.st_payment_beneficiaries where id = p_id;
  if not found then raise exception 'Rekening tidak ditemukan.'; end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), (select active_role from public.st_profiles where id = auth.uid()), 'beneficiary.reveal', 'st_payment_beneficiaries', p_id::text,
    jsonb_build_object('reason', trim(p_reason), 'version', b.version));
  return jsonb_build_object('account', extensions.pgp_sym_decrypt(b.account_enc, k), 'tax_id', case when b.tax_id_enc is null then null else extensions.pgp_sym_decrypt(b.tax_id_enc, k) end,
    'holder_name', b.holder_name, 'bank_name', b.bank_name);
end $$;

create or replace function public.st_beneficiary_verify(p_id uuid, p_approve boolean, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare b record;
begin
  perform public.st_require_mfa();
  if not (public.st_is_commander() or public.st_can_finance_approve()) then raise exception 'Hanya Commander/Finance.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Tulis dasar verifikasi (mis. hasil cek nama di bank / transfer uji).'; end if;
  select * into b from public.st_payment_beneficiaries where id = p_id for update;
  if not found then raise exception 'Rekening tidak ditemukan.'; end if;
  if b.person_id = auth.uid() then raise exception 'Tidak boleh memverifikasi rekening sendiri.' using errcode = '42501'; end if;
  update public.st_payment_beneficiaries set verify_status = case when p_approve then 'verified' else 'failed' end, verify_source = 'manual',
    verify_note = trim(p_note), verified_by = auth.uid(), verified_at = now() where id = p_id;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), (select active_role from public.st_profiles where id = auth.uid()), case when p_approve then 'beneficiary.verify' else 'beneficiary.reject' end,
    'st_payment_beneficiaries', p_id::text, jsonb_build_object('version', b.version, 'note', trim(p_note)));
  perform public.st_notify(b.person_id, null, 'security.bank_verified', case when p_approve then 'Rekening payout terverifikasi' else 'Rekening payout perlu diperbaiki' end,
    case when p_approve then b.bank_name || ' ' || public.st_mask_account(b.account_last4) || ' siap menerima payout.' else 'Alasan: ' || trim(p_note) end, '/settings/payout');
end $$;

-- Dipakai edge function (service role) saja.
create or replace function public.st_beneficiary_secret(p_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', b.id, 'person_id', b.person_id, 'version', b.version, 'bank_code', b.bank_code, 'holder_name', b.holder_name,
    'account', extensions.pgp_sym_decrypt(b.account_enc, public.st_bkey()))
  from public.st_payment_beneficiaries b where b.id = p_id
$$;

create or replace function public.st_beneficiary_set_verification(p_id uuid, p_version int, p_status text, p_provider_name text, p_note text) returns text
language plpgsql security definer set search_path = '' as $$
declare b record;
begin
  if p_status not in ('verified', 'pending', 'failed') then raise exception 'status tidak dikenal'; end if;
  select * into b from public.st_payment_beneficiaries where id = p_id for update;
  if not found or b.version <> p_version then return 'stale'; end if;
  if b.verify_source = 'manual' then return 'manual_kept'; end if;
  update public.st_payment_beneficiaries set verify_status = p_status, verify_source = 'provider', provider_account_name = left(p_provider_name, 120),
    verify_note = left(p_note, 300), verified_at = case when p_status = 'verified' then now() end, verified_by = null where id = p_id;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (null, 'system', 'beneficiary.provider_check', 'st_payment_beneficiaries', p_id::text, jsonb_build_object('version', b.version, 'status', p_status, 'note', left(p_note, 300)));
  if p_status <> 'pending' then
    perform public.st_notify(b.person_id, null, 'security.bank_verified', case when p_status = 'verified' then 'Rekening payout terverifikasi' else 'Rekening payout tidak valid' end,
      case when p_status = 'verified' then b.bank_name || ' ' || public.st_mask_account(b.account_last4) || ' cocok dengan data bank.' else coalesce(p_note, 'Periksa kembali bank & nomor rekening.') end, '/settings/payout');
  end if;
  return p_status;
end $$;

-- ---------- Pengaturan payout (Commander) ----------
create or replace function public.st_payout_settings_set(p_enabled boolean, p_config jsonb, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare cur jsonb := public.st_payout_cfg(); nx jsonb;
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  nx := (cur - 'enabled') || jsonb_strip_nulls(jsonb_build_object(
    'provider', p_config ->> 'provider', 'env', p_config ->> 'env', 'daily_budget', (p_config ->> 'daily_budget')::numeric,
    'max_per_payout', (p_config ->> 'max_per_payout')::numeric, 'max_attempts', (p_config ->> 'max_attempts')::int,
    'hold_hours', (p_config ->> 'hold_hours')::int, 'auto_validate', (p_config ->> 'auto_validate')::boolean));
  if nx ->> 'provider' not in ('none', 'midtrans_iris') then raise exception 'Provider tidak dikenal.'; end if;
  if nx ->> 'env' not in ('sandbox', 'production') then raise exception 'Lingkungan harus sandbox atau production.'; end if;
  if (nx ->> 'daily_budget')::numeric < 0 or (nx ->> 'max_per_payout')::numeric <= 0 then raise exception 'Budget/batas tidak valid.'; end if;
  if (nx ->> 'max_attempts')::int not between 1 and 5 or (nx ->> 'hold_hours')::int not between 0 and 168 then raise exception 'Batas percobaan 1–5, masa tahan 0–168 jam.'; end if;
  if p_config ? 'frozen' and not (p_config ->> 'frozen')::boolean and coalesce((cur ->> 'frozen')::boolean, false) then
    if length(trim(coalesce(p_note, ''))) < 10 then raise exception 'Tulis hasil rekonsiliasi sebelum mencabut freeze.'; end if;
    nx := nx || '{"frozen":false,"frozen_reason":null}'::jsonb;
  end if;
  if p_enabled and nx ->> 'provider' = 'none' then raise exception 'Pilih provider sebelum menyalakan payout otomatis.'; end if;
  if p_enabled and coalesce((nx ->> 'frozen')::boolean, false) then raise exception 'Payout otomatis sedang di-freeze karena rekonsiliasi tidak cocok.'; end if;
  update public.st_flags set enabled = coalesce(p_enabled, false), config = nx, updated_by = auth.uid(), updated_at = now() where key = 'automatic_payouts';
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), 'commander', 'payout.settings', 'st_flags', 'automatic_payouts', jsonb_build_object('enabled', p_enabled, 'config', nx, 'note', p_note));
  return public.st_payout_cfg();
end $$;

-- ---------- Payout: antrean & gate ----------
create or replace function public.st_payout_inflight(p_payable uuid, p_except uuid default null) returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce(sum(amount), 0) from public.st_payouts
   where payable_id = p_payable and status in ('QUEUED', 'PAYOUT_PROCESSING', 'MANUAL_PROCESSING') and id is distinct from p_except
$$;
revoke all on function public.st_payout_inflight(uuid, uuid) from public, anon;

create or replace function public.st_payout_gate(p_id uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare o record; p record; b record; cfg jsonb := public.st_payout_cfg(); paid numeric; today numeric; g jsonb := '[]'::jsonb;
begin
  if not (public.st_is_commander() or public.st_can_finance_approve() or coalesce(auth.role(), '') = 'service_role') then
    raise exception 'Hanya Commander/Finance.' using errcode = '42501'; end if;
  select * into o from public.st_payouts where id = p_id;
  if not found then raise exception 'Payout tidak ditemukan.'; end if;
  select * into p from public.st_payables where id = o.payable_id;
  select * into b from public.st_payment_beneficiaries where person_id = o.person_id;
  select coalesce(sum(amount), 0) into paid from public.st_payments where payable_id = o.payable_id;
  select coalesce(sum(amount), 0) into today from public.st_payouts
   where provider <> 'manual' and status in ('PAYOUT_PROCESSING', 'PAID') and id <> o.id and (dispatched_at at time zone 'Asia/Jakarta')::date = (now() at time zone 'Asia/Jakarta')::date;
  g := g || jsonb_build_object('gate', 'fulfillment', 'label', 'Deliverable/QC diterima & payable disetujui', 'ok', p.status in ('approved', 'partially_paid') and paid + o.amount <= p.amount,
    'note', case when p.status not in ('approved', 'partially_paid') then 'Status payable: ' || p.status when paid + o.amount > p.amount then 'Nominal melebihi sisa payable' end);
  g := g || jsonb_build_object('gate', 'dual_control', 'label', 'Disetujui Commander & Finance (dua orang)', 'ok',
    o.approved_by_commander is not null and o.approved_by_finance is not null and o.approved_by_commander <> o.approved_by_finance,
    'note', case when o.approved_by_finance is null then 'Menunggu persetujuan Finance' end);
  g := g || jsonb_build_object('gate', 'beneficiary', 'label', 'Rekening terverifikasi & tidak dalam masa tahan', 'ok',
    b.id is not null and b.verify_status = 'verified' and b.version = o.beneficiary_version and (b.hold_until is null or b.hold_until <= now()),
    'note', case when b.id is null then 'Penerima belum mengisi rekening' when b.verify_status <> 'verified' then 'Rekening ' || b.verify_status
      when b.version <> o.beneficiary_version then 'Rekening berubah setelah payout dibuat' when b.hold_until > now() then 'Masa tahan sampai ' || to_char(b.hold_until at time zone 'Asia/Jakarta', 'DD-MM HH24:MI') || ' WIB' end);
  g := g || jsonb_build_object('gate', 'no_hold', 'label', 'Tidak ada hold refund/fraud/rekonsiliasi', 'ok',
    p.hold_reason is null and not o.frozen and not coalesce((cfg ->> 'frozen')::boolean, false), 'note', coalesce(p.hold_reason, case when o.frozen or (cfg ->> 'frozen')::boolean then 'Freeze rekonsiliasi' end));
  g := g || jsonb_build_object('gate', 'budget', 'label', 'Dalam budget harian & batas per payout', 'ok',
    o.amount <= coalesce((cfg ->> 'max_per_payout')::numeric, 0) and today + o.amount <= coalesce((cfg ->> 'daily_budget')::numeric, 0),
    'note', 'Terpakai hari ini ' || today || ' dari ' || coalesce(cfg ->> 'daily_budget', '0'));
  g := g || jsonb_build_object('gate', 'flag', 'label', 'Flag automatic_payouts ON', 'ok', coalesce((cfg ->> 'enabled')::boolean, false));
  g := g || jsonb_build_object('gate', 'provider', 'label', 'Provider payout aktif', 'ok', coalesce(cfg ->> 'provider', 'none') <> 'none', 'note', cfg ->> 'provider');
  return g;
end $$;

create or replace function public.st_payout_gate_ok(p_id uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select not exists (select 1 from jsonb_array_elements(public.st_payout_gate(p_id)) x where not (x ->> 'ok')::boolean)
$$;
create or replace function public.st_payout_gate_fail(p_id uuid) returns text language sql stable security definer set search_path = '' as $$
  select string_agg(coalesce(x ->> 'label', '') || coalesce(' (' || (x ->> 'note') || ')', ''), '; ') from jsonb_array_elements(public.st_payout_gate(p_id)) x where not (x ->> 'ok')::boolean
$$;
revoke all on function public.st_payout_gate_ok(uuid), public.st_payout_gate_fail(uuid) from public, anon;

create or replace function public.st_payout_request(p_payable uuid, p_amount numeric, p_note text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare p record; b record; paid numeric; v_id uuid := gen_random_uuid();
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  select * into p from public.st_payables where id = p_payable for update;
  if not found then raise exception 'Payable tidak ditemukan.'; end if;
  if p.status not in ('approved', 'partially_paid') then raise exception 'Payable harus disetujui dulu.'; end if;
  if p.hold_reason is not null then raise exception 'Payable ditahan: %', p.hold_reason; end if;
  select coalesce(sum(amount), 0) into paid from public.st_payments where payable_id = p_payable;
  if p_amount is null or p_amount <= 0 or paid + public.st_payout_inflight(p_payable) + p_amount > p.amount then
    raise exception 'Nominal melebihi sisa payable (sisa %).', p.amount - paid - public.st_payout_inflight(p_payable); end if;
  select * into b from public.st_payment_beneficiaries where person_id = p.beneficiary_id;
  insert into public.st_payouts (id, payable_id, person_id, beneficiary_id, beneficiary_version, amount, idem_key, note, approved_by_commander, commander_approved_at)
  values (v_id, p_payable, p.beneficiary_id, b.id, b.version, p_amount, 'VBXPO' || upper(substr(replace(v_id::text, '-', ''), 1, 20)), nullif(trim(coalesce(p_note, '')), ''), auth.uid(), now());
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), 'commander', 'payout.request', 'st_payouts', v_id::text, jsonb_build_object('payable', p_payable, 'amount', p_amount));
  perform public.st_notify_finance('finance.payout', 'Payout menunggu persetujuan Finance', p.label || ' · ' || to_char(p_amount, 'FM999G999G999G990') || ' IDR', '/command/payouts');
  return v_id;
end $$;

-- Finance menyetujui (orang berbeda dari Commander yang mengajukan). Setelah disetujui gate dievaluasi:
-- semua lolos → tetap QUEUED untuk dispatcher; ada yang gagal → MANUAL_PROCESSING dengan alasan (V4-FA-009).
create or replace function public.st_payout_finance_decide(p_id uuid, p_approve boolean, p_note text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare o record; why text;
begin
  perform public.st_require_mfa();
  if not public.st_can_finance_approve() then raise exception 'Hanya Finance.' using errcode = '42501'; end if;
  select * into o from public.st_payouts where id = p_id for update;
  if not found then raise exception 'Payout tidak ditemukan.'; end if;
  if o.status <> 'QUEUED' or o.approved_by_finance is not null then raise exception 'Payout ini sudah diputuskan.'; end if;
  if o.approved_by_commander = auth.uid() then raise exception 'Dual control: persetujuan Finance harus dari orang selain pengaju.' using errcode = '42501'; end if;
  if o.person_id = auth.uid() then raise exception 'Tidak boleh menyetujui payout untuk diri sendiri.' using errcode = '42501'; end if;
  if not p_approve then
    if length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Alasan penolakan wajib diisi.'; end if;
    update public.st_payouts set status = 'CANCELLED', last_error = 'Ditolak Finance: ' || trim(p_note), updated_at = now() where id = p_id;
    insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail) values (auth.uid(), 'finance', 'payout.finance_reject', 'st_payouts', p_id::text, jsonb_build_object('note', p_note));
    return 'CANCELLED';
  end if;
  update public.st_payouts set approved_by_finance = auth.uid(), finance_approved_at = now(), updated_at = now() where id = p_id;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail) values (auth.uid(), 'finance', 'payout.finance_approve', 'st_payouts', p_id::text, '{}'::jsonb);
  if not public.st_payout_gate_ok(p_id) then
    why := public.st_payout_gate_fail(p_id);
    update public.st_payouts set status = 'MANUAL_PROCESSING', manual_reason = why, updated_at = now() where id = p_id;
    return 'MANUAL_PROCESSING';
  end if;
  return 'QUEUED';
end $$;

create or replace function public.st_payout_mark_manual(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Tulis alasan proses manual.'; end if;
  update public.st_payouts set status = 'MANUAL_PROCESSING', manual_reason = trim(p_reason), updated_at = now() where id = p_id and status = 'QUEUED';
  if not found then raise exception 'Hanya payout berstatus QUEUED yang bisa dialihkan ke manual.'; end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail) values (auth.uid(), 'commander', 'payout.manual', 'st_payouts', p_id::text, jsonb_build_object('reason', p_reason));
end $$;

create or replace function public.st_payout_cancel(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Tulis alasan pembatalan.'; end if;
  update public.st_payouts set status = 'CANCELLED', last_error = 'Dibatalkan: ' || trim(p_reason), updated_at = now() where id = p_id and status in ('QUEUED', 'MANUAL_PROCESSING');
  if not found then raise exception 'Payout yang sedang diproses provider tidak bisa dibatalkan dari sini.'; end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail) values (auth.uid(), 'commander', 'payout.cancel', 'st_payouts', p_id::text, jsonb_build_object('reason', p_reason));
end $$;

-- Transfer manual: hanya dengan bukti bank (V4-FA-009). Memakai st_record_payment agar catatan & notifikasi sama.
create or replace function public.st_payout_manual_settle(p_id uuid, p_reference text, p_paid_at date, p_method text, p_proof_path text, p_proof_sha256 text) returns text
language plpgsql security definer set search_path = '' as $$
declare o record; st text; v_pay uuid;
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  select * into o from public.st_payouts where id = p_id for update;
  if not found then raise exception 'Payout tidak ditemukan.'; end if;
  if o.status not in ('MANUAL_PROCESSING', 'PAYOUT_FAILED') then raise exception 'Hanya payout Manual Processing / gagal yang bisa dicatat manual.'; end if;
  if o.frozen then raise exception 'Payout di-freeze; selesaikan rekonsiliasi dulu.'; end if;
  if p_proof_path is null then raise exception 'Transfer manual wajib melampirkan bukti bank.'; end if;
  perform set_config('st.settling_payout', p_id::text, true);
  st := public.st_record_payment(o.payable_id, o.amount, p_reference, p_paid_at, coalesce(p_method, 'bank_transfer'), p_proof_path, p_proof_sha256);
  perform set_config('st.settling_payout', '', true);
  select id into v_pay from public.st_payments where payable_id = o.payable_id and proof_path = p_proof_path;
  update public.st_payouts set status = 'PAID', provider = 'manual', payment_id = v_pay, settled_at = now(), updated_at = now() where id = p_id;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail) values (auth.uid(), 'commander', 'payout.manual_settle', 'st_payouts', p_id::text, jsonb_build_object('payment', v_pay));
  return st;
end $$;

-- st_record_payment: sisa payable juga dikurangi payout yang sedang berjalan (kecuali payout yang sedang dilunasi manual).
do $$
declare d text := pg_get_functiondef('public.st_record_payment(uuid, numeric, text, date, text, text, text)'::regprocedure);
  a text := 'if p_amount is null or p_amount <= 0 or v_total + p_amount > p.amount then raise exception ''Nominal melebihi sisa payable (sisa %).'', p.amount - v_total; end if;';
  b text := 'if p_amount is null or p_amount <= 0 or v_total + public.st_payout_inflight(p_payable, nullif(current_setting(''st.settling_payout'', true), '''')::uuid) + p_amount > p.amount then raise exception ''Nominal melebihi sisa payable (sisa %, termasuk payout yang sedang berjalan).'', p.amount - v_total - public.st_payout_inflight(p_payable, nullif(current_setting(''st.settling_payout'', true), '''')::uuid); end if;';
begin
  if position(a in d) = 0 then raise exception 'WP07: pola st_record_payment tidak ditemukan'; end if;
  execute replace(d, a, b);
end $$;

-- ---------- Dispatcher (service role) ----------
-- Klaim payout QUEUED yang sudah dual-approved. Gate dicek ulang; gagal → MANUAL_PROCESSING. Lolos → PAYOUT_PROCESSING sebelum
-- memanggil provider sehingga dua dispatcher tidak bisa mengirim payout yang sama.
create or replace function public.st_payout_claim(p_limit int default 10) returns jsonb language plpgsql security definer set search_path = '' as $$
declare o record; out jsonb := '[]'::jsonb; cfg jsonb := public.st_payout_cfg(); s jsonb; pr record;
begin
  for o in select * from public.st_payouts where status = 'QUEUED' and approved_by_finance is not null order by finance_approved_at limit p_limit for update skip locked loop
    if not public.st_payout_gate_ok(o.id) then
      update public.st_payouts set status = 'MANUAL_PROCESSING', manual_reason = public.st_payout_gate_fail(o.id), updated_at = now() where id = o.id;
      continue;
    end if;
    s := public.st_beneficiary_secret(o.beneficiary_id);
    select email, display_name into pr from public.st_profiles where id = o.person_id;
    update public.st_payouts set status = 'PAYOUT_PROCESSING', provider = cfg ->> 'provider', attempts = attempts + 1, dispatched_at = now(), updated_at = now() where id = o.id;
    out := out || jsonb_build_object('id', o.id, 'idem_key', o.idem_key, 'amount', o.amount, 'bank', s ->> 'bank_code', 'account', s ->> 'account',
      'holder', s ->> 'holder_name', 'email', pr.email, 'notes', left('VIBOXS ' || (select label from public.st_payables where id = o.payable_id), 100));
  end loop;
  return out;
end $$;

create or replace function public.st_payout_dispatch_result(p_id uuid, p_ok boolean, p_ref text, p_status text, p_error text, p_ambiguous boolean default false) returns void
language plpgsql security definer set search_path = '' as $$
declare o record; cfg jsonb := public.st_payout_cfg();
begin
  select * into o from public.st_payouts where id = p_id for update;
  if not found or o.status <> 'PAYOUT_PROCESSING' then return; end if;
  insert into public.st_payout_events (payout_id, provider, provider_ref, event_key, status, amount, source, signature_valid, result, payload)
  values (p_id, o.provider, p_ref, 'dispatch:' || p_id || ':' || o.attempts, p_status, o.amount, 'dispatch', true, case when p_ok then 'accepted' else 'error' end,
    jsonb_build_object('error', left(p_error, 500), 'ambiguous', p_ambiguous)) on conflict (event_key) do nothing;
  if p_ok then
    update public.st_payouts set provider_ref = p_ref, provider_status = p_status, last_error = null, updated_at = now() where id = p_id;
  elsif p_ambiguous then
    -- Hasil tidak pasti (timeout): jangan kirim ulang. Freeze sampai dicek di dashboard provider.
    update public.st_payouts set frozen = true, last_error = 'Hasil kirim tidak pasti: ' || left(p_error, 300), updated_at = now() where id = p_id;
    perform public.st_notify_finance('finance.payout_alert', 'Payout perlu dicek manual', 'Respons provider tidak pasti untuk ' || o.idem_key || '. Cek dashboard Iris sebelum tindakan lain.', '/command/payouts');
  elsif o.attempts < coalesce((cfg ->> 'max_attempts')::int, 3) then
    update public.st_payouts set status = 'QUEUED', last_error = left(p_error, 500), updated_at = now() where id = p_id;
  else
    update public.st_payouts set status = 'PAYOUT_FAILED', last_error = left(p_error, 500), updated_at = now() where id = p_id;
    perform public.st_notify_finance('finance.payout_alert', 'Payout gagal dikirim', o.idem_key || ': ' || left(p_error, 200), '/command/payouts');
  end if;
end $$;

-- Event provider (webhook bertanda tangan atau polling API). Idempoten per (ref, status); out-of-order aman; PAID sekali.
create or replace function public.st_payout_apply_event(p_provider text, p_ref text, p_status text, p_amount numeric, p_source text, p_signature_valid boolean,
  p_payload jsonb default '{}'::jsonb, p_error text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare o record; p record; ev bigint; paid numeric; v_pay uuid; st text; res text; s text := lower(coalesce(p_status, ''));
begin
  insert into public.st_payout_events (provider, provider_ref, event_key, status, amount, source, signature_valid, payload)
  values (p_provider, p_ref, p_provider || ':' || coalesce(p_ref, '?') || ':' || s || case when p_signature_valid then '' else ':invalid:' || md5(coalesce(p_payload::text, '')) end,
    s, p_amount, p_source, p_signature_valid, coalesce(p_payload, '{}'::jsonb))
  on conflict (event_key) do nothing returning id into ev;
  if ev is null then return 'duplicate'; end if;
  if not p_signature_valid then update public.st_payout_events set result = 'invalid_signature' where id = ev; return 'invalid_signature'; end if;
  select * into o from public.st_payouts where provider_ref = p_ref and provider = p_provider for update;
  if not found then update public.st_payout_events set result = 'unknown_ref' where id = ev; return 'unknown_ref'; end if;
  update public.st_payout_events set payout_id = o.id where id = ev;

  if s = 'completed' then
    if o.status = 'PAID' then res := 'already_paid';
    else
      select * into p from public.st_payables where id = o.payable_id for update;
      select coalesce(sum(amount), 0) into paid from public.st_payments where payable_id = o.payable_id;
      if o.status <> 'PAYOUT_PROCESSING' or (p_amount is not null and p_amount <> o.amount) or paid + o.amount > p.amount then
        -- V4-FA-012: tidak cocok → freeze payout, payable, dan seluruh payout otomatis; alert Finance/Commander.
        update public.st_payouts set frozen = true, provider_status = s, last_error = 'Rekonsiliasi tidak cocok: status ' || o.status || ', nominal provider ' || coalesce(p_amount::text, '?') || ' vs ' || o.amount, updated_at = now() where id = o.id;
        update public.st_payables set hold_reason = 'Rekonsiliasi payout tidak cocok (' || o.idem_key || ')' where id = o.payable_id;
        update public.st_flags set enabled = false, config = config || jsonb_build_object('frozen', true, 'frozen_reason', 'Mismatch ' || o.idem_key), updated_at = now() where key = 'automatic_payouts';
        perform public.st_notify_finance('finance.payout_alert', 'FREEZE: rekonsiliasi payout tidak cocok', o.idem_key || ' — payout otomatis dimatikan sampai dicek.', '/command/payouts');
        res := 'mismatch';
      else
        insert into public.st_payments (payable_id, amount, reference, paid_at, recorded_by, method)
        values (o.payable_id, o.amount, p_ref, (now() at time zone 'Asia/Jakarta')::date, null, p_provider) returning id into v_pay;
        st := case when paid + o.amount >= p.amount then 'paid' else 'partially_paid' end;
        update public.st_payables set status = st where id = o.payable_id;
        if st = 'paid' and p.source_type = 'mission' then update public.st_missions set status = 'paid' where id = p.source_id; end if;
        update public.st_payouts set status = 'PAID', provider_status = s, payment_id = v_pay, settled_at = now(), last_error = null, updated_at = now() where id = o.id;
        perform public.st_notify(o.person_id, null, 'payout.status', case when st = 'paid' then 'Pembayaran berhasil' else 'Pembayaran sebagian berhasil' end,
          p.label || ' · ' || to_char(o.amount, 'FM999G999G999G990') || ' IDR · ' || to_char(now() at time zone 'Asia/Jakarta', 'DD-MM-YYYY'),
          case when p.source_type = 'program' then '/creator/earnings' else '/missions/earnings' end);
        perform public.st_payment_mail(v_pay);
        res := 'paid';
      end if;
    end if;
  elsif s in ('failed', 'rejected') then
    if o.status = 'PAID' then
      update public.st_payouts set frozen = true, last_error = 'Provider melaporkan ' || s || ' setelah PAID', updated_at = now() where id = o.id;
      update public.st_flags set enabled = false, config = config || jsonb_build_object('frozen', true, 'frozen_reason', 'Status mundur ' || o.idem_key), updated_at = now() where key = 'automatic_payouts';
      perform public.st_notify_finance('finance.payout_alert', 'FREEZE: status payout mundur', o.idem_key || ' dilaporkan ' || s || ' setelah lunas.', '/command/payouts');
      res := 'mismatch';
    elsif o.status = 'PAYOUT_PROCESSING' then
      update public.st_payouts set status = 'PAYOUT_FAILED', provider_status = s, last_error = coalesce(left(p_error, 500), 'Ditolak/gagal di provider'), updated_at = now() where id = o.id;
      perform public.st_notify_finance('finance.payout_alert', 'Payout gagal di provider', o.idem_key || ': ' || coalesce(left(p_error, 200), s), '/command/payouts');
      res := 'failed';
    else res := 'ignored';
    end if;
  else
    -- queued / approved / processed: masih berjalan. Tidak pernah menurunkan status final.
    if o.status = 'PAYOUT_PROCESSING' then update public.st_payouts set provider_status = s, updated_at = now() where id = o.id; end if;
    res := 'pending';
  end if;
  update public.st_payout_events set result = res where id = ev;
  return res;
end $$;

create or replace function public.st_payout_poll_list() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'provider', provider, 'ref', provider_ref)), '[]'::jsonb) from public.st_payouts
   where status = 'PAYOUT_PROCESSING' and provider_ref is not null and not frozen and updated_at < now() - interval '10 minutes'
$$;

-- ---------- Ringkasan untuk penerima ----------
create or replace function public.st_my_payout_summary() returns jsonb language sql stable security definer set search_path = '' as $$
  with pb as (select * from public.st_payables where beneficiary_id = auth.uid()),
  pm as (select pm.* from public.st_payments pm join pb on pb.id = pm.payable_id),
  po as (select o.* from public.st_payouts o where o.person_id = auth.uid())
  select jsonb_build_object(
    'agreed', (select coalesce(sum(amount), 0) from pb where status = 'pending_approval'),
    'earned', (select coalesce(sum(amount), 0) from pb where status in ('approved', 'partially_paid', 'paid')),
    'payable', greatest(0, (select coalesce(sum(amount), 0) from pb where status in ('approved', 'partially_paid'))
       - (select coalesce(sum(pm.amount), 0) from pm join pb on pb.id = pm.payable_id where pb.status in ('approved', 'partially_paid'))
       - (select coalesce(sum(amount), 0) from po where status in ('QUEUED', 'PAYOUT_PROCESSING', 'MANUAL_PROCESSING'))),
    'payout_pending', (select coalesce(sum(amount), 0) from po where status in ('QUEUED', 'PAYOUT_PROCESSING', 'MANUAL_PROCESSING')),
    'paid', (select coalesce(sum(amount), 0) from pm),
    'reversal', (select coalesce(sum(amount), 0) from pb where status = 'rejected'),
    'payouts', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'label', pb.label, 'amount', o.amount, 'created_at', o.created_at, 'settled_at', o.settled_at,
        'status', case o.status when 'QUEUED' then 'QUEUED' when 'PAYOUT_PROCESSING' then 'PROCESSING' when 'MANUAL_PROCESSING' then 'MANUAL' when 'PAID' then 'PAID'
          when 'PAYOUT_FAILED' then 'DELAYED' else 'CANCELLED' end) order by o.created_at desc), '[]'::jsonb)
      from po o join pb on pb.id = o.payable_id where o.status <> 'CANCELLED'))
$$;

-- ---------- Hak akses ----------
revoke all on function public.st_beneficiary_save(text, text, text, text, text, text), public.st_my_beneficiary(), public.st_beneficiaries_admin(),
  public.st_beneficiary_reveal(uuid, text), public.st_beneficiary_verify(uuid, boolean, text), public.st_payout_settings_set(boolean, jsonb, text),
  public.st_payout_request(uuid, numeric, text), public.st_payout_finance_decide(uuid, boolean, text), public.st_payout_mark_manual(uuid, text),
  public.st_payout_cancel(uuid, text), public.st_payout_manual_settle(uuid, text, date, text, text, text), public.st_payout_gate(uuid),
  public.st_my_payout_summary(), public.st_can_finance_approve(), public.st_recent_auth(int) from public, anon;
grant execute on function public.st_beneficiary_save(text, text, text, text, text, text), public.st_my_beneficiary(), public.st_beneficiaries_admin(),
  public.st_beneficiary_reveal(uuid, text), public.st_beneficiary_verify(uuid, boolean, text), public.st_payout_settings_set(boolean, jsonb, text),
  public.st_payout_request(uuid, numeric, text), public.st_payout_finance_decide(uuid, boolean, text), public.st_payout_mark_manual(uuid, text),
  public.st_payout_cancel(uuid, text), public.st_payout_manual_settle(uuid, text, date, text, text, text), public.st_payout_gate(uuid),
  public.st_my_payout_summary(), public.st_can_finance_approve(), public.st_recent_auth(int) to authenticated;
revoke all on function public.st_beneficiary_secret(uuid), public.st_beneficiary_set_verification(uuid, int, text, text, text), public.st_payout_claim(int),
  public.st_payout_dispatch_result(uuid, boolean, text, text, text, boolean), public.st_payout_apply_event(text, text, text, numeric, text, boolean, jsonb, text),
  public.st_payout_poll_list(), public.st_mask_account(text) from public, anon, authenticated;
grant execute on function public.st_beneficiary_secret(uuid), public.st_beneficiary_set_verification(uuid, int, text, text, text), public.st_payout_claim(int),
  public.st_payout_dispatch_result(uuid, boolean, text, text, text, boolean), public.st_payout_apply_event(text, text, text, numeric, text, boolean, jsonb, text),
  public.st_payout_poll_list() to service_role;

-- ---------- Cron: dispatcher hanya berjalan saat flag ON dan ada pekerjaan ----------
do $$ begin
  if exists (select 1 from cron.job where jobname = 'st-payout-dispatch') then perform cron.unschedule('st-payout-dispatch'); end if;
end $$;
select cron.schedule('st-payout-dispatch', '*/10 * * * *', $c$
  select net.http_post(url := 'https://lbouqcovrnuhahrcnpki.supabase.co/functions/v1/payout-dispatch',
    headers := '{"Content-Type":"application/json"}'::jsonb, body := '{"action":"run"}'::jsonb)
  where coalesce((select enabled from public.st_flags where key = 'automatic_payouts'), false)
    and exists (select 1 from public.st_payouts where (status = 'QUEUED' and approved_by_finance is not null) or (status = 'PAYOUT_PROCESSING' and provider_ref is not null and not frozen));
$c$);
