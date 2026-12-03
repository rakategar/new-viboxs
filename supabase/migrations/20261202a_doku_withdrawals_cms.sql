-- v4.1 (2 Des 2026)
-- 1) Gateway pembayaran EDU: Midtrans → DOKU Checkout, kanal QRIS saja. Status bayar tetap hanya dari server (webhook DOKU
--    bertanda tangan HMAC + Check Status API). Secret: DOKU_CLIENT_ID, DOKU_SECRET_KEY, DOKU_IS_PRODUCTION.
-- 2) Payout otomatis (Iris) dimatikan. Ranger/Contributor MENGAJUKAN pencairan saldo honor; Commander mentransfer manual
--    dengan bukti bank. Biaya Rp10.000 per pencairan dipotong dari nominal; SLA 3 hari kerja (Senin–Jumat, WIB).
-- 3) CMS EDU (edu.viboxs.com/admin) bisa dipakai semua Commander aktif, bukan hanya akun app_metadata.role = admin;
--    unggah sampul ke edu-media/cms/.
-- 4) Daftar akun auth untuk manajemen user oleh Commander (blokir/reset lewat edge function st-admin-user).

-- ---------- 1. DOKU ----------
alter table public.edu_payment_events alter column provider set default 'doku';
do $$
declare d text := pg_get_functiondef('public.edu_create_order(text, text, text, text, uuid, text, text, boolean, text, jsonb, jsonb, boolean)'::regprocedure);
begin
  if position('else ''midtrans'' end, p_return_to' in d) = 0 then raise exception 'v4.1: pola gateway edu_create_order tidak ditemukan'; end if;
  execute replace(d, 'else ''midtrans'' end, p_return_to', 'else ''doku'' end, p_return_to');
end $$;
do $$
declare d text := pg_get_functiondef('public.edu_apply_payment(text, text, text, numeric, text, text, text, boolean, jsonb)'::regprocedure);
begin
  execute replace(d, '''Refund dari Midtrans''', '''Refund dari penyedia pembayaran''');
end $$;
update public.st_flags set label = 'Pembayaran EDU online (DOKU QRIS)',
  description = 'Nyalakan HANYA setelah uji sandbox DOKU lulus dan secret DOKU production terpasang. OFF = program berbayar menampilkan "Pembayaran online sedang disiapkan".'
 where key = 'edu_payments_enabled';

-- ---------- 2. Payout otomatis OFF ----------
update public.st_flags set enabled = false, label = 'Payout otomatis (nonaktif)',
  description = 'Dinonaktifkan v4.1 (2 Des 2026): honor dicairkan lewat pengajuan penerima dan ditransfer manual oleh Commander. Kerangka Iris disimpan untuk nanti; cron dispatcher dihapus.',
  config = config || '{"provider":"none"}'::jsonb
 where key = 'automatic_payouts';
do $$ begin
  if exists (select 1 from cron.job where jobname = 'st-payout-dispatch') then perform cron.unschedule('st-payout-dispatch'); end if;
end $$;

-- ---------- 3. Pengajuan pencairan ----------
insert into public.st_flags (key, label, description, enabled, locked, config) values
  ('payout_withdrawal', 'Pencairan honor (pengajuan)',
   'Ranger/Contributor mengajukan pencairan saldo honor yang sudah disetujui. Commander mentransfer manual dengan bukti bank dalam sla_workdays hari kerja. fee_idr dipotong per pencairan.',
   true, false, jsonb_build_object('fee_idr', 10000, 'min_idr', 50000, 'sla_workdays', 3))
on conflict (key) do nothing;

/** Tambah n hari kerja (Senin–Jumat, WIB); batas jam 17:00 WIB. Libur nasional belum dihitung. */
create or replace function public.st_add_workdays(p_from timestamptz, p_days int) returns timestamptz
language plpgsql stable set search_path = '' as $$
declare d date := (p_from at time zone 'Asia/Jakarta')::date; n int := 0;
begin
  while n < p_days loop
    d := d + 1;
    if extract(isodow from d) < 6 then n := n + 1; end if;
  end loop;
  return (d + time '17:00') at time zone 'Asia/Jakarta';
end $$;

create table if not exists public.st_withdrawals (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  person_id uuid not null references public.st_profiles(id),
  beneficiary_id uuid not null references public.st_payment_beneficiaries(id),
  beneficiary_version int not null,
  amount numeric not null,
  fee numeric not null check (fee >= 0),
  net numeric generated always as (amount - fee) stored,
  status text not null default 'REQUESTED' check (status in ('REQUESTED', 'PROCESSING', 'PAID', 'REJECTED', 'CANCELLED')),
  due_at timestamptz not null,
  note text,
  reason text,
  reference text,
  paid_at date,
  proof_path text,
  proof_sha256 text,
  processed_by uuid references public.st_profiles(id),
  processed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (amount > fee)
);
create unique index if not exists st_withdrawals_one_open on public.st_withdrawals (person_id) where status in ('REQUESTED', 'PROCESSING');
create index if not exists st_withdrawals_status on public.st_withdrawals (status, due_at);
alter table public.st_withdrawals enable row level security;
revoke all on public.st_withdrawals from anon, authenticated;

create table if not exists public.st_withdrawal_items (
  withdrawal_id uuid not null references public.st_withdrawals(id) on delete cascade,
  payable_id uuid not null references public.st_payables(id),
  amount numeric not null check (amount > 0),
  payment_id uuid references public.st_payments(id),
  primary key (withdrawal_id, payable_id)
);
create index if not exists st_withdrawal_items_payable on public.st_withdrawal_items (payable_id);
alter table public.st_withdrawal_items enable row level security;
revoke all on public.st_withdrawal_items from anon, authenticated;

-- Sisa payable yang "sedang berjalan" kini juga mencakup pengajuan pencairan terbuka (kecuali yang sedang dilunasi),
-- sehingga st_record_payment / st_payout_request tidak bisa membayar ganda saldo yang sudah diajukan.
create or replace function public.st_payout_inflight(p_payable uuid, p_except uuid default null) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce((select sum(amount) from public.st_payouts
                    where payable_id = p_payable and status in ('QUEUED', 'PAYOUT_PROCESSING', 'MANUAL_PROCESSING') and id is distinct from p_except), 0)
       + coalesce((select sum(i.amount) from public.st_withdrawal_items i join public.st_withdrawals w on w.id = i.withdrawal_id
                    where i.payable_id = p_payable and w.status in ('REQUESTED', 'PROCESSING')
                      and w.id is distinct from nullif(current_setting('st.settling_withdrawal', true), '')::uuid), 0)
$$;
revoke all on function public.st_payout_inflight(uuid, uuid) from public, anon;

/** Sisa tiap payable yang bisa dicairkan (disetujui, tidak ditahan, dikurangi pembayaran & pencairan berjalan). */
create or replace function public.st_withdrawable(p_person uuid) returns table (payable_id uuid, label text, remaining numeric, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select p.id, p.label, p.amount - coalesce((select sum(pm.amount) from public.st_payments pm where pm.payable_id = p.id), 0) - public.st_payout_inflight(p.id), p.created_at
    from public.st_payables p
   where p.beneficiary_id = p_person and p.status in ('approved', 'partially_paid') and p.hold_reason is null
$$;
revoke all on function public.st_withdrawable(uuid) from public, anon, authenticated;

create or replace function public.st_withdrawal_cfg() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('enabled', coalesce(f.enabled, false), 'fee', coalesce((f.config ->> 'fee_idr')::numeric, 10000),
    'min', greatest(coalesce((f.config ->> 'min_idr')::numeric, 0), coalesce((f.config ->> 'fee_idr')::numeric, 10000) + 1),
    'sla_workdays', coalesce((f.config ->> 'sla_workdays')::int, 3))
  from (select 1) x left join public.st_flags f on f.key = 'payout_withdrawal'
$$;

create or replace function public.st_withdrawal_request(p_amount numeric, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare cfg jsonb := public.st_withdrawal_cfg(); b record; r record; avail numeric; rest numeric; take numeric;
  v_id uuid := gen_random_uuid(); v_code text; v_due timestamptz; v_amount numeric := round(p_amount); who text;
begin
  if auth.uid() is null then raise exception 'Masuk dulu.' using errcode = '42501'; end if;
  if not (cfg ->> 'enabled')::boolean then raise exception 'Pencairan sedang ditutup sementara. Coba lagi nanti.'; end if;
  perform pg_advisory_xact_lock(hashtext('st_withdrawal:' || auth.uid()));
  if exists (select 1 from public.st_withdrawals where person_id = auth.uid() and status in ('REQUESTED', 'PROCESSING')) then
    raise exception 'Masih ada pengajuan pencairan yang berjalan. Tunggu selesai atau batalkan dulu.'; end if;
  select * into b from public.st_payment_beneficiaries where person_id = auth.uid();
  if not found then raise exception 'Isi rekening payout dulu di Pengaturan → Rekening & payout.'; end if;
  if b.verify_status = 'failed' then raise exception 'Rekening ditandai tidak valid. Perbaiki rekening dulu.'; end if;
  if b.hold_until > now() then
    raise exception 'Rekening baru diubah — pencairan bisa diajukan setelah % WIB.', to_char(b.hold_until at time zone 'Asia/Jakarta', 'DD-MM-YYYY HH24:MI'); end if;
  select coalesce(sum(w.remaining), 0) into avail from public.st_withdrawable(auth.uid()) w where w.remaining > 0;
  if v_amount is null or v_amount < (cfg ->> 'min')::numeric then
    raise exception 'Minimal pencairan Rp%.', to_char((cfg ->> 'min')::numeric, 'FM999G999G999G990'); end if;
  if v_amount > avail then raise exception 'Nominal melebihi saldo yang bisa dicairkan (Rp%).', to_char(avail, 'FM999G999G999G990'); end if;

  v_code := 'WD' || to_char(now() at time zone 'Asia/Jakarta', 'YYMMDD') || '-' || upper(substr(replace(v_id::text, '-', ''), 1, 6));
  v_due := public.st_add_workdays(now(), (cfg ->> 'sla_workdays')::int);
  insert into public.st_withdrawals (id, code, person_id, beneficiary_id, beneficiary_version, amount, fee, due_at, note)
  values (v_id, v_code, auth.uid(), b.id, b.version, v_amount, (cfg ->> 'fee')::numeric, v_due, nullif(left(trim(coalesce(p_note, '')), 300), ''));
  rest := v_amount;
  for r in select * from public.st_withdrawable(auth.uid()) w where w.remaining > 0 order by w.created_at loop
    exit when rest <= 0;
    take := least(rest, r.remaining);
    insert into public.st_withdrawal_items (withdrawal_id, payable_id, amount) values (v_id, r.payable_id, take);
    rest := rest - take;
  end loop;
  select coalesce(nullif(display_name, ''), email) into who from public.st_profiles where id = auth.uid();
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), (select active_role from public.st_profiles where id = auth.uid()), 'withdrawal.request', 'st_withdrawals', v_id::text,
    jsonb_build_object('code', v_code, 'amount', v_amount, 'fee', cfg -> 'fee'));
  perform public.st_notify(null, 'commander', 'withdrawal.requested', 'Pengajuan pencairan ' || v_code,
    who || ' · Rp' || to_char(v_amount, 'FM999G999G999G990') || ' · selesaikan paling lambat ' || to_char(v_due at time zone 'Asia/Jakarta', 'DD-MM-YYYY'), '/command/payouts');
  return jsonb_build_object('id', v_id, 'code', v_code, 'amount', v_amount, 'fee', (cfg ->> 'fee')::numeric, 'net', v_amount - (cfg ->> 'fee')::numeric, 'due_at', v_due);
end $$;

create or replace function public.st_withdrawal_cancel(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.st_withdrawals set status = 'CANCELLED', reason = 'Dibatalkan pemohon', updated_at = now()
   where id = p_id and person_id = auth.uid() and status = 'REQUESTED';
  if not found then raise exception 'Pengajuan ini sudah diproses dan tidak bisa dibatalkan.'; end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), (select active_role from public.st_profiles where id = auth.uid()), 'withdrawal.cancel', 'st_withdrawals', p_id::text, '{}'::jsonb);
end $$;

/** Commander menandai sedang ditransfer (opsional) — penerima melihat "Sedang diproses". */
create or replace function public.st_withdrawal_start(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare w record;
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  update public.st_withdrawals set status = 'PROCESSING', processed_by = auth.uid(), updated_at = now() where id = p_id and status = 'REQUESTED' returning * into w;
  if not found then raise exception 'Hanya pengajuan baru yang bisa ditandai diproses.'; end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail) values (auth.uid(), 'commander', 'withdrawal.start', 'st_withdrawals', p_id::text, '{}'::jsonb);
  perform public.st_notify(w.person_id, null, 'withdrawal.status', 'Pencairan sedang diproses', w.code || ' · Rp' || to_char(w.net, 'FM999G999G999G990') || ' ke rekeningmu.', '/settings/payout');
end $$;

create or replace function public.st_withdrawal_reject(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare w record;
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'Tulis alasan penolakan (min. 5 karakter).'; end if;
  update public.st_withdrawals set status = 'REJECTED', reason = trim(p_reason), processed_by = auth.uid(), processed_at = now(), updated_at = now()
   where id = p_id and status in ('REQUESTED', 'PROCESSING') returning * into w;
  if not found then raise exception 'Pengajuan ini sudah selesai.'; end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail) values (auth.uid(), 'commander', 'withdrawal.reject', 'st_withdrawals', p_id::text, jsonb_build_object('reason', trim(p_reason)));
  perform public.st_notify(w.person_id, null, 'withdrawal.status', 'Pengajuan pencairan ditolak', w.code || ' · Alasan: ' || trim(p_reason) || ' Saldo kembali tersedia.', '/settings/payout');
end $$;

-- Lunas hanya dengan bukti bank (V4-FA-009). Satu transfer = satu bukti; dicatat sebagai st_payments per payable.
create or replace function public.st_withdrawal_settle(p_id uuid, p_reference text, p_paid_at date, p_proof_path text, p_proof_sha256 text) returns void
language plpgsql security definer set search_path = '' as $$
declare w record; b record; it record; p record; v_total numeric; v_pay uuid; v_first boolean := true; v_st text; pr record;
begin
  perform public.st_require_mfa();
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  select * into w from public.st_withdrawals where id = p_id for update;
  if not found then raise exception 'Pengajuan tidak ditemukan.'; end if;
  if w.status not in ('REQUESTED', 'PROCESSING') then raise exception 'Pengajuan ini sudah selesai.'; end if;
  if w.person_id = auth.uid() then raise exception 'Tidak boleh memproses pencairan sendiri.' using errcode = '42501'; end if;
  if length(trim(coalesce(p_reference, ''))) < 4 then raise exception 'Isi referensi transfer bank.'; end if;
  if p_proof_path is null then raise exception 'Lampirkan bukti transfer bank.'; end if;
  if p_proof_path not like 'payments/withdrawals/' || p_id || '/%' or p_proof_path like '%..%' then raise exception 'Lokasi bukti transfer tidak sah.'; end if;
  if coalesce(p_proof_sha256, '') !~ '^[0-9a-f]{64}$' then raise exception 'Hash bukti transfer tidak valid.'; end if;
  if exists (select 1 from public.st_payment_proofs where path = p_proof_path) then raise exception 'File bukti ini sudah dipakai.'; end if;
  select * into b from public.st_payment_beneficiaries where id = w.beneficiary_id;
  if b.version <> w.beneficiary_version then raise exception 'Rekening penerima berubah setelah pengajuan. Tolak pengajuan ini agar penerima mengajukan ulang.'; end if;
  if b.verify_status = 'failed' then raise exception 'Rekening penerima ditandai tidak valid.'; end if;

  perform set_config('st.settling_withdrawal', p_id::text, true);
  for it in select * from public.st_withdrawal_items where withdrawal_id = p_id order by amount desc loop
    select * into p from public.st_payables where id = it.payable_id for update;
    if p.status not in ('approved', 'partially_paid') or p.hold_reason is not null then
      raise exception 'Payable "%" tidak lagi bisa dibayar (%). Tolak pengajuan ini.', p.label, coalesce(p.hold_reason, p.status); end if;
    select coalesce(sum(amount), 0) into v_total from public.st_payments where payable_id = p.id;
    if v_total + public.st_payout_inflight(p.id) + it.amount > p.amount then raise exception 'Saldo payable "%" berubah. Tolak pengajuan ini.', p.label; end if;
    insert into public.st_payments (payable_id, amount, reference, paid_at, recorded_by, method, proof_path, proof_sha256, verified_by, proof_version, proof_uploaded_by, proof_uploaded_at)
    values (p.id, it.amount, trim(p_reference) || ' · ' || w.code, coalesce(p_paid_at, current_date), auth.uid(), 'withdrawal', p_proof_path, p_proof_sha256, auth.uid(), 1, auth.uid(), now())
    returning id into v_pay;
    if v_first then
      insert into public.st_payment_proofs (payment_id, version, path, sha256, uploaded_by) values (v_pay, 1, p_proof_path, p_proof_sha256, auth.uid());
      v_first := false;
    end if;
    update public.st_withdrawal_items set payment_id = v_pay where withdrawal_id = p_id and payable_id = p.id;
    v_st := case when v_total + it.amount >= p.amount then 'paid' else 'partially_paid' end;
    update public.st_payables set status = v_st where id = p.id;
    if v_st = 'paid' and p.source_type = 'mission' then update public.st_missions set status = 'paid' where id = p.source_id; end if;
  end loop;
  perform set_config('st.settling_withdrawal', '', true);

  update public.st_withdrawals set status = 'PAID', reference = trim(p_reference), paid_at = coalesce(p_paid_at, current_date), proof_path = p_proof_path,
    proof_sha256 = p_proof_sha256, processed_by = auth.uid(), processed_at = now(), updated_at = now() where id = p_id;
  -- Transfer berhasil ke rekening ini = rekening terbukti valid.
  if b.verify_status <> 'verified' then
    update public.st_payment_beneficiaries set verify_status = 'verified', verify_source = 'manual', verify_note = 'Transfer pencairan ' || w.code || ' berhasil',
      verified_by = auth.uid(), verified_at = now() where id = b.id;
  end if;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), 'commander', 'withdrawal.settle', 'st_withdrawals', p_id::text, jsonb_build_object('code', w.code, 'amount', w.amount, 'fee', w.fee, 'net', w.net));
  perform public.st_notify(w.person_id, null, 'payout.status', 'Pencairan berhasil',
    w.code || ' · Rp' || to_char(w.net, 'FM999G999G999G990') || ' ditransfer (biaya Rp' || to_char(w.fee, 'FM999G999G990') || ').', '/settings/payout');
  select email, display_name, is_demo into pr from public.st_profiles where id = w.person_id;
  if pr.email is not null and not coalesce(pr.is_demo, false) then
    insert into public.st_outbox (topic, aggregate_id, subject_id, channel, recipient, template, payload)
    values ('payout.paid', w.id, w.id, 'email', pr.email, 'payout_paid', jsonb_build_object(
      'name', pr.display_name, 'category', 'pencairan saldo honor',
      'label', w.code || ' (diajukan Rp' || to_char(w.amount, 'FM999G999G999G990') || ', biaya admin Rp' || to_char(w.fee, 'FM999G999G990') || ')',
      'amount', w.net, 'paid_at', coalesce(p_paid_at, current_date), 'partial', false,
      'reference_masked', case when length(trim(p_reference)) > 4 then repeat('•', 4) || right(trim(p_reference), 4) else '••••' end, 'link', '/settings/payout'))
    on conflict (topic, aggregate_id, channel) do nothing;
  end if;
end $$;

create or replace function public.st_withdrawals_admin() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (public.st_is_commander() or public.st_can_finance_evidence()) then raise exception 'Hanya Commander/Finance.' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(x order by x.open desc, x.due_at, x.created_at desc) from (
    select w.id, w.code, w.person_id, coalesce(nullif(pr.display_name, ''), pr.email) as name, pr.email, w.amount, w.fee, w.net, w.status,
      w.status in ('REQUESTED', 'PROCESSING') as open, w.due_at, w.status in ('REQUESTED', 'PROCESSING') and w.due_at < now() as overdue,
      w.created_at, w.note, w.reason, w.reference, w.paid_at, w.processed_at, w.proof_path,
      jsonb_build_object('id', b.id, 'bank_name', b.bank_name, 'bank_code', b.bank_code, 'account_masked', public.st_mask_account(b.account_last4),
        'holder_name', b.holder_name, 'verify_status', b.verify_status, 'changed', b.version <> w.beneficiary_version) as beneficiary,
      (select jsonb_agg(jsonb_build_object('label', p.label, 'amount', i.amount)) from public.st_withdrawal_items i join public.st_payables p on p.id = i.payable_id
        where i.withdrawal_id = w.id) as items
    from public.st_withdrawals w join public.st_profiles pr on pr.id = w.person_id
    join public.st_payment_beneficiaries b on b.id = w.beneficiary_id
    order by w.created_at desc limit 300) x), '[]'::jsonb);
end $$;

-- Ringkasan penerima (menggantikan versi WP07): saldo bisa dicairkan + riwayat pengajuan.
create or replace function public.st_my_payout_summary() returns jsonb language sql stable security definer set search_path = '' as $$
  with pb as (select * from public.st_payables where beneficiary_id = auth.uid()),
  pm as (select pm.* from public.st_payments pm join pb on pb.id = pm.payable_id),
  po as (select o.* from public.st_payouts o where o.person_id = auth.uid()),
  wd as (select w.* from public.st_withdrawals w where w.person_id = auth.uid())
  select jsonb_build_object(
    'agreed', (select coalesce(sum(amount), 0) from pb where status = 'pending_approval'),
    'earned', (select coalesce(sum(amount), 0) from pb where status in ('approved', 'partially_paid', 'paid')),
    'payable', (select coalesce(sum(remaining), 0) from public.st_withdrawable(auth.uid()) where remaining > 0),
    'on_hold', (select coalesce(sum(pb.amount - coalesce((select sum(amount) from pm where pm.payable_id = pb.id), 0)), 0) from pb
                 where status in ('approved', 'partially_paid') and hold_reason is not null),
    'payout_pending', (select coalesce(sum(amount), 0) from wd where status in ('REQUESTED', 'PROCESSING'))
      + (select coalesce(sum(amount), 0) from po where status in ('QUEUED', 'PAYOUT_PROCESSING', 'MANUAL_PROCESSING')),
    'paid', (select coalesce(sum(amount), 0) from pm),
    'reversal', (select coalesce(sum(amount), 0) from pb where status = 'rejected'),
    'withdraw', public.st_withdrawal_cfg(),
    'withdrawals', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'code', code, 'amount', amount, 'fee', fee, 'net', net, 'status', status,
        'due_at', due_at, 'created_at', created_at, 'paid_at', paid_at, 'reason', reason,
        'reference_masked', case when reference is null then null when length(reference) > 4 then repeat('•', 4) || right(reference, 4) else '••••' end)
        order by created_at desc), '[]'::jsonb) from wd),
    'payouts', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'label', pb.label, 'amount', o.amount, 'created_at', o.created_at, 'settled_at', o.settled_at,
        'status', case o.status when 'QUEUED' then 'QUEUED' when 'PAYOUT_PROCESSING' then 'PROCESSING' when 'MANUAL_PROCESSING' then 'MANUAL' when 'PAID' then 'PAID'
          when 'PAYOUT_FAILED' then 'DELAYED' else 'CANCELLED' end) order by o.created_at desc), '[]'::jsonb)
      from po o join pb on pb.id = o.payable_id where o.status <> 'CANCELLED'))
$$;

revoke all on function public.st_add_workdays(timestamptz, int), public.st_withdrawal_cfg(), public.st_withdrawal_request(numeric, text),
  public.st_withdrawal_cancel(uuid), public.st_withdrawal_start(uuid), public.st_withdrawal_reject(uuid, text),
  public.st_withdrawal_settle(uuid, text, date, text, text), public.st_withdrawals_admin(), public.st_my_payout_summary() from public, anon;
grant execute on function public.st_withdrawal_cfg(), public.st_withdrawal_request(numeric, text), public.st_withdrawal_cancel(uuid),
  public.st_withdrawal_start(uuid), public.st_withdrawal_reject(uuid, text), public.st_withdrawal_settle(uuid, text, date, text, text),
  public.st_withdrawals_admin(), public.st_my_payout_summary() to authenticated;

-- ---------- 4. CMS EDU untuk Commander ----------
-- Sebelumnya hanya akun dengan app_metadata.role = admin. Commander aktif (st_role_grants) kini juga admin CMS.
create or replace function public.is_admin() returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((auth.jwt() -> 'app_metadata' ->> 'role') = 'admin', false)
    or exists (select 1 from public.st_role_grants g where g.person_id = auth.uid() and g.role = 'commander' and g.status = 'active')
$$;
revoke all on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

drop policy if exists "edu-media: cms unggah" on storage.objects;
create policy "edu-media: cms unggah" on storage.objects for insert to authenticated
  with check (bucket_id = 'edu-media' and (storage.foldername(name))[1] = 'cms' and (select public.is_admin()));

-- ---------- 5. Daftar akun (manajemen user) ----------
create or replace function public.st_admin_accounts() returns table (id uuid, email text, created_at timestamptz, last_sign_in_at timestamptz,
  email_confirmed boolean, banned_until timestamptz, is_admin boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  return query select u.id, u.email::text, u.created_at, u.last_sign_in_at, u.email_confirmed_at is not null,
    case when u.banned_until > now() then u.banned_until end, coalesce(u.raw_app_meta_data ->> 'role', '') = 'admin'
    from auth.users u order by u.created_at desc;
end $$;
revoke all on function public.st_admin_accounts() from public, anon;
grant execute on function public.st_admin_accounts() to authenticated;
-- Kebijakan "public read published programs" (anon) memanggil is_admin(); anon wajib tetap bisa mengeksekusinya (hasilnya false).
grant execute on function public.is_admin() to anon;

-- (20261203) Jendela uji bayar nyata (production) khusus fixture QA tak terbit. OFF; nyalakan dengan config.until (ISO) sebentar saja.
insert into public.st_flags (key, label, description, enabled, locked, config) values
  ('edu_qa_live_test', 'Uji bayar QA di production (sementara)',
   'Mengizinkan checkout fixture QA (data.qa, tidak terbit) memakai DOKU production sampai config.until. Program publik tidak terpengaruh. Matikan setelah uji.',
   false, false, '{"until": null}'::jsonb)
on conflict (key) do nothing;
