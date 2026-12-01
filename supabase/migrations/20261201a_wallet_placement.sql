-- v4 WP10 — Wallet dua role (Learner + Contributor) + Promoted Placement. Redemption tetap OFF (PRD v4 §07.2–07.7, QA V4-TV-004..017).
--  * Ledger token append-only: kredit (AWARDED/AVAILABLE), hold (RESERVED → SPENT/RELEASED), EXPIRED & REVERSED sebagai baris kompensasi.
--    Kolom delta/orang/wallet/idem tidak bisa diubah; transisi state hanya RESERVED→SPENT|RELEASED dan AWARDED→AVAILABLE.
--  * Saldo dihitung FIFO per lot (kedaluwarsa paling awal dipakai dulu). Hold dikunci per (orang, wallet) — dua tab tidak bisa membuat saldo negatif.
--  * Batas pakai (cap) dari edu_policy: EDU 20%/Rp50k, CV 20% + gate HPP, 1-on-1 10%/Rp100k (belum ada jadwal → 0),
--    Services Contributor 10%/Rp100k + Rp250k/30 hari, placement 20% fee, AI Tools tidak bisa sama sekali.
--  * Semua jalur pakai token (st_token_reserve) menolak selama token_redemption_enabled OFF. Tidak ada RPC klien untuk menerbitkan token.
--  * Penjualan EDU yang dibayar sebagian token mengkredit wallet Contributor T/10 token (idempoten per order); refund membalik keduanya.
--  * st_promoted_placements: inventori "Promosi" terpisah dari rekomendasi personal (V4-TV-010/011). Pengajuan butuh flag paid_placement_enabled (OFF)
--    + harga dari Finance. Status live hanya lewat fungsi service role (menunggu pembayaran terverifikasi) — Commander tidak bisa menandai "dibayar".
-- Rollback: drop table st_promoted_placements; drop function st_token_* / st_my_wallet / st_placement_* / edu_promotions;
--           alter table st_token_ledger drop column ref, program_id, policy_version, parent_id, settled_at, reminded_at; cron.unschedule('st-token-expiry').

-- ============ kebijakan ============
update public.st_flags set config = config || '{"version":"edu-policy-v1.1","cv_token_max_pct":20,"placement_token_max_pct":20,"edu_min_cash_pct":80,"service_min_cash_pct":90,"token_expiry_reminder_days":30}'::jsonb
 where key = 'edu_policy';
insert into public.st_flags (key, label, description, enabled, locked, config) values
  ('paid_placement_enabled', 'Penempatan berbayar (Promosi)', 'OFF sampai harga slot, terms, dan checkout placement disetujui Finance + Legal. Placement selalu berlabel "Promosi" dan terpisah dari rekomendasi personal.', false, false,
   '{"slots":{"edu_home":{"label":"Promosi · Beranda EDU","capacity":2},"edu_programs":{"label":"Promosi · Katalog program","capacity":3}},"fee_per_week_idr":null,"max_weeks":4}')
on conflict (key) do nothing;

-- ============ ledger ============
alter table public.st_token_ledger
  add column if not exists ref text,
  add column if not exists program_id uuid references public.edu_programs(id) on delete set null,
  add column if not exists policy_version text,
  add column if not exists parent_id uuid references public.st_token_ledger(id) on delete restrict,
  add column if not exists settled_at timestamptz,
  add column if not exists reminded_at timestamptz;
alter table public.st_token_ledger drop constraint if exists st_token_ledger_delta_sign;
alter table public.st_token_ledger add constraint st_token_ledger_delta_sign check (
  (state in ('AWARDED','AVAILABLE') and delta > 0) or (state in ('RESERVED','SPENT','RELEASED','EXPIRED') and delta < 0) or (state = 'REVERSED' and delta <> 0));
create index if not exists st_token_ledger_owner on public.st_token_ledger (person_id, wallet, created_at desc);
create index if not exists st_token_ledger_ref on public.st_token_ledger (ref) where ref is not null;
create index if not exists st_token_ledger_parent on public.st_token_ledger (parent_id) where parent_id is not null;

create or replace function public.st_token_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.person_id <> old.person_id or new.wallet <> old.wallet or new.delta <> old.delta or new.idem_key <> old.idem_key or new.source <> old.source
     or new.ref is distinct from old.ref or new.parent_id is distinct from old.parent_id or new.created_at <> old.created_at or new.expires_at is distinct from old.expires_at then
    raise exception 'Ledger token append-only: buat baris kompensasi, jangan ubah histori.' using errcode = '42501';
  end if;
  if new.state <> old.state and not ((old.state = 'RESERVED' and new.state in ('SPENT','RELEASED')) or (old.state = 'AWARDED' and new.state = 'AVAILABLE')) then
    raise exception 'Transisi token % → % tidak diizinkan.', old.state, new.state using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists g_st_token_guard on public.st_token_ledger;
create trigger g_st_token_guard before update on public.st_token_ledger for each row execute function public.st_token_guard();

-- ============ saldo ============
/** Lot kredit FIFO: sisa tiap kredit setelah hold/pakai/pembalikan; kredit yang sudah EXPIRED dihitung habis pada saat kedaluwarsa. */
create or replace function public.st_token_lots(p_person uuid, p_wallet text)
returns table (credit_id uuid, amount int, remaining int, expires_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
declare d bigint; c record; e int; used int;
begin
  select greatest(0, coalesce(-sum(l.delta), 0)) into d from public.st_token_ledger l
   where l.person_id = p_person and l.wallet = p_wallet and l.state in ('RESERVED','SPENT','REVERSED');
  for c in select l.id, l.delta, l.expires_at from public.st_token_ledger l
            where l.person_id = p_person and l.wallet = p_wallet and l.state = 'AVAILABLE'
            order by l.expires_at nulls last, l.created_at, l.id loop
    select coalesce(-sum(x.delta), 0) into e from public.st_token_ledger x where x.parent_id = c.id and x.state = 'EXPIRED';
    used := case when e > 0 then c.delta - e else least(c.delta, d)::int end;
    d := greatest(0, d - used);
    credit_id := c.id; amount := c.delta; remaining := c.delta - used - e; expires_at := c.expires_at;
    return next;
  end loop;
end $$;

create or replace function public.st_token_balance(p_person uuid, p_wallet text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare raw bigint; stale bigint; res bigint; pend bigint; soon bigint; nxt timestamptz; days int := coalesce((public.edu_policy() ->> 'token_expiry_reminder_days')::int, 30);
begin
  select coalesce(sum(delta) filter (where state in ('AVAILABLE','RESERVED','SPENT','EXPIRED','REVERSED')), 0),
         coalesce(-sum(delta) filter (where state = 'RESERVED'), 0),
         coalesce(sum(delta) filter (where state = 'AWARDED'), 0)
    into raw, res, pend from public.st_token_ledger where person_id = p_person and wallet = p_wallet;
  select coalesce(sum(remaining) filter (where expires_at <= now()), 0),
         coalesce(sum(remaining) filter (where expires_at > now() and expires_at <= now() + make_interval(days => days)), 0),
         min(expires_at) filter (where remaining > 0 and expires_at > now())
    into stale, soon, nxt from public.st_token_lots(p_person, p_wallet);
  return jsonb_build_object('available', raw - stale, 'reserved', res, 'pending', pend, 'expiring_soon', soon, 'expiring_days', days, 'next_expiry', nxt);
end $$;

-- ============ batas pakai ============
create or replace function public.st_token_cap(p_person uuid, p_wallet text, p_use text, p_price numeric) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare pol jsonb := public.edu_policy(); tv int := coalesce((pol ->> 'token_value_idr')::int, 10); pct numeric; lim numeric; w text; why text;
  used30 numeric := 0; val numeric; bal bigint;
begin
  if p_use = 'tools' then raise exception 'Professional/AI Tools belum bisa memakai token (Coming Soon).' using errcode = '42501'; end if;
  case p_use
    when 'edu' then w := 'learner'; pct := (pol ->> 'edu_token_max_pct')::numeric; lim := (pol ->> 'edu_token_max_value_idr')::numeric;
    when 'cv' then w := 'learner'; pct := (pol ->> 'cv_token_max_pct')::numeric;
      if not coalesce((select (config ->> 'hpp_confirmed')::boolean from public.st_flags where key = 'paid_cv_checkout'), false) then
        why := 'HPP CV belum dikonfirmasi Finance (margin ≥20% wajib).'; end if;
    when 'service_learner' then w := 'learner'; pct := (pol ->> 'service_token_max_pct')::numeric; lim := (pol ->> 'service_token_max_value_idr')::numeric;
      why := 'Belum ada jadwal 1-on-1 aktif.';
    when 'service_contributor' then w := 'contributor'; pct := (pol ->> 'service_token_max_pct')::numeric; lim := (pol ->> 'service_token_max_value_idr')::numeric;
      select coalesce(-sum(delta), 0) * tv into used30 from public.st_token_ledger
       where person_id = p_person and wallet = 'contributor' and source = 'service_contributor' and state in ('RESERVED','SPENT') and created_at > now() - interval '30 days';
      lim := least(lim, greatest(0, (pol ->> 'service_token_30d_limit_idr')::numeric - used30));
    when 'placement' then w := 'contributor'; pct := (pol ->> 'placement_token_max_pct')::numeric;
    else raise exception 'Penggunaan token tidak dikenal.';
  end case;
  if p_wallet <> w then raise exception 'Wallet % tidak bisa dipakai untuk %.', p_wallet, p_use; end if;
  if coalesce(p_price, 0) <= 0 then raise exception 'Harga harus lebih dari 0 (token tidak bisa menutup transaksi gratis).'; end if;
  bal := greatest(0, (public.st_token_balance(p_person, p_wallet) ->> 'available')::bigint);
  val := case when why is not null then 0 else least(floor(p_price * pct / 100), coalesce(lim, p_price), bal * tv) end;
  return jsonb_build_object('use', p_use, 'max_tokens', floor(val / tv)::int, 'max_value_idr', floor(val / tv) * tv, 'available', bal,
    'pct', pct, 'limit_idr', lim, 'used_30d_idr', used30, 'reason', why);
end $$;

-- ============ pakai / lepas / balik (semua internal; dipanggil checkout di server) ============
create or replace function public.st_token_reserve(p_person uuid, p_wallet text, p_use text, p_price numeric, p_tokens int, p_ref text, p_idem text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; cap jsonb;
begin
  if not coalesce((select enabled from public.st_flags where key = 'token_redemption_enabled'), false) then
    raise exception 'Penukaran token belum aktif — menunggu persetujuan Legal & Finance.' using errcode = '42501';
  end if;
  select id into v_id from public.st_token_ledger where idem_key = p_idem;
  if found then return v_id; end if;
  if coalesce(p_tokens, 0) <= 0 then raise exception 'Jumlah token harus positif.'; end if;
  perform pg_advisory_xact_lock(hashtextextended('st_token:' || p_person::text || ':' || p_wallet, 0));
  cap := public.st_token_cap(p_person, p_wallet, p_use, p_price);
  if p_tokens > (cap ->> 'max_tokens')::int then
    raise exception 'Melebihi batas token: maks % token (%).', cap ->> 'max_tokens', coalesce(cap ->> 'reason', 'cap kebijakan atau saldo') using errcode = '22023';
  end if;
  insert into public.st_token_ledger (person_id, wallet, delta, state, source, idem_key, ref, policy_version)
  values (p_person, p_wallet, -p_tokens, 'RESERVED', p_use, p_idem, p_ref, public.edu_policy() ->> 'version') returning id into v_id;
  return v_id;
end $$;

create or replace function public.st_token_settle(p_ref text, p_spend boolean) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  update public.st_token_ledger set state = case when p_spend then 'SPENT' else 'RELEASED' end, settled_at = now()
   where ref = p_ref and state = 'RESERVED';
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.st_token_award(p_person uuid, p_wallet text, p_tokens int, p_source text, p_idem text,
  p_expires_at timestamptz default null, p_ref text default null, p_program uuid default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if coalesce(p_tokens, 0) <= 0 then raise exception 'Jumlah token harus positif.'; end if;
  insert into public.st_token_ledger (person_id, wallet, delta, state, source, idem_key, expires_at, ref, program_id, policy_version)
  values (p_person, p_wallet, p_tokens, 'AVAILABLE', p_source, p_idem, p_expires_at, p_ref, p_program, public.edu_policy() ->> 'version')
  on conflict (idem_key) do nothing returning id into v_id;
  if v_id is null then select id into v_id from public.st_token_ledger where idem_key = p_idem; end if;
  return v_id;
end $$;

/** Refund/chargeback: hold dilepas, pemakaian dan kredit dari transaksi itu dibalik dengan baris kompensasi (idempoten per baris asal). */
create or replace function public.st_token_reverse_ref(p_ref text) returns int
language plpgsql security definer set search_path = '' as $$
declare r record; n int := 0;
begin
  perform public.st_token_settle(p_ref, false);
  for r in select * from public.st_token_ledger where ref = p_ref and state in ('SPENT','AVAILABLE') loop
    insert into public.st_token_ledger (person_id, wallet, delta, state, source, idem_key, ref, program_id, parent_id, policy_version)
    values (r.person_id, r.wallet, -r.delta, 'REVERSED', 'refund', 'rev:' || r.id, p_ref, r.program_id, r.id, public.edu_policy() ->> 'version')
    on conflict (idem_key) do nothing;
    if found then n := n + 1; end if;
  end loop;
  return n;
end $$;

/** Order EDU dibayar sebagian token (T rupiah): Contributor menerima T/10 token di wallet Contributor (PRD §07.5). */
create or replace function public.st_token_sale_credit() returns trigger language plpgsql security definer set search_path = '' as $$
declare tv int := coalesce((public.edu_policy() ->> 'token_value_idr')::int, 10);
begin
  if new.kind = 'sale' and new.token_value > 0 and new.contributor_id is not null and floor(new.token_value / tv) > 0 then
    perform public.st_token_award(new.contributor_id, 'contributor', floor(new.token_value / tv)::int, 'sale_token', 'sale:' || new.order_id,
      null, 'order:' || new.order_id, new.program_id);
  end if;
  return new;
end $$;
drop trigger if exists t_st_token_sale_credit on public.edu_order_splits;
create trigger t_st_token_sale_credit after insert on public.edu_order_splits for each row execute function public.st_token_sale_credit();

/** Harian: catat EXPIRED untuk sisa lot yang lewat tanggal; pengingat sekali per lot N hari sebelumnya (V4-TV-017). */
create or replace function public.st_token_expiry_sweep() returns int
language plpgsql security definer set search_path = '' as $$
declare o record; l record; n int := 0; days int := coalesce((public.edu_policy() ->> 'token_expiry_reminder_days')::int, 30);
begin
  for o in select distinct person_id, wallet from public.st_token_ledger where state = 'AVAILABLE' and expires_at is not null loop
    for l in select * from public.st_token_lots(o.person_id, o.wallet) where expires_at is not null and remaining > 0 loop
      if l.expires_at <= now() then
        insert into public.st_token_ledger (person_id, wallet, delta, state, source, idem_key, parent_id, policy_version)
        values (o.person_id, o.wallet, -l.remaining, 'EXPIRED', 'expiry', 'exp:' || l.credit_id, l.credit_id, public.edu_policy() ->> 'version')
        on conflict (idem_key) do nothing;
        n := n + 1;
      elsif l.expires_at <= now() + make_interval(days => days)
            and (select reminded_at from public.st_token_ledger where id = l.credit_id) is null then
        perform public.st_notify(o.person_id, null, 'wallet.token.expiring', l.remaining || ' token akan kedaluwarsa',
          'Token ini berlaku sampai ' || to_char(l.expires_at at time zone 'Asia/Jakarta', 'DD Mon YYYY') || '. Token adalah nilai manfaat, bukan uang tunai.',
          case when o.wallet = 'contributor' then '/creator/wallet' else '/learn/tokens' end);
        update public.st_token_ledger set reminded_at = now() where id = l.credit_id;
        n := n + 1;
      end if;
    end loop;
  end loop;
  return n;
end $$;

-- ============ promoted placement ============
create table public.st_promoted_placements (
  id uuid primary key default gen_random_uuid(),
  program_id uuid not null references public.edu_programs(id) on delete restrict,
  contributor_id uuid not null references public.st_profiles(id) on delete restrict,
  slot text not null check (slot in ('edu_home','edu_programs')),
  starts_on date not null,
  ends_on date not null,
  fee_cash numeric(14,2) not null default 0 check (fee_cash >= 0),
  fee_token int not null default 0 check (fee_token >= 0),
  label text not null default 'Promosi' check (label = 'Promosi'),
  status text not null default 'review' check (status in ('draft','review','approved','live','ended','rejected')),
  note text,
  review_note text,
  approved_by uuid references public.st_profiles(id) on delete set null,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ends_on >= starts_on)
);
create index st_promoted_live on public.st_promoted_placements (slot, starts_on, ends_on) where status = 'live';
alter table public.st_promoted_placements enable row level security;
revoke all on public.st_promoted_placements from anon;
revoke insert, update, delete on public.st_promoted_placements from authenticated;
create policy "placement: pemilik / commander" on public.st_promoted_placements for select to authenticated
  using (contributor_id = (select auth.uid()) or (select public.st_is_commander()));

create or replace function public.st_placement_request(p_program uuid, p_slot text, p_starts date, p_weeks int, p_note text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare f record; v_id uuid; fee numeric;
begin
  select enabled, config into f from public.st_flags where key = 'paid_placement_enabled';
  if not coalesce(f.enabled, false) then raise exception 'Penempatan berbayar belum dibuka — harga dan terms menunggu Finance & Legal.' using errcode = '42501'; end if;
  if not public.st_has_role('trainer') then raise exception 'Hanya Contributor EDU.' using errcode = '42501'; end if;
  if not exists (select 1 from public.edu_programs where id = p_program and contributor_id = auth.uid() and published) then
    raise exception 'Hanya program milikmu yang sudah tayang yang bisa dipromosikan.' using errcode = '42501';
  end if;
  if f.config -> 'slots' -> p_slot is null then raise exception 'Slot promosi tidak dikenal.'; end if;
  if coalesce(p_weeks, 0) not between 1 and coalesce((f.config ->> 'max_weeks')::int, 4) then raise exception 'Durasi 1–% minggu.', coalesce((f.config ->> 'max_weeks')::int, 4); end if;
  if p_starts is null or p_starts < (now() at time zone 'Asia/Jakarta')::date + 2 then raise exception 'Mulai paling cepat H+2 (butuh review).'; end if;
  fee := (f.config ->> 'fee_per_week_idr')::numeric;
  if fee is null or fee <= 0 then raise exception 'Harga slot belum ditetapkan Finance.'; end if;
  insert into public.st_promoted_placements (program_id, contributor_id, slot, starts_on, ends_on, fee_cash, note)
  values (p_program, auth.uid(), p_slot, p_starts, p_starts + p_weeks * 7 - 1, fee * p_weeks, nullif(trim(coalesce(p_note, '')), '')) returning id into v_id;
  perform public.st_notify(null, 'commander', 'command.placement.review', 'Pengajuan Promosi baru', 'Review relevansi & kualitas sebelum disetujui.', '/command/placements');
  return v_id;
end $$;

create or replace function public.st_placement_decide(p_id uuid, p_approve boolean, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare p public.st_promoted_placements;
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  perform public.st_require_mfa();
  select * into p from public.st_promoted_placements where id = p_id for update;
  if not found then raise exception 'Pengajuan tidak ditemukan.'; end if;
  if p_approve and p.status <> 'review' then raise exception 'Hanya pengajuan berstatus review yang bisa disetujui.'; end if;
  if not p_approve and p.status not in ('review','approved','live') then raise exception 'Status % tidak bisa dihentikan.', p.status; end if;
  if length(trim(coalesce(p_note, ''))) < 5 then raise exception 'Tulis catatan review (min. 5 karakter).'; end if;
  update public.st_promoted_placements set
    status = case when p_approve then 'approved' when p.status = 'live' then 'ended' else 'rejected' end,
    review_note = trim(p_note), approved_by = case when p_approve then auth.uid() else approved_by end,
    approved_at = case when p_approve then now() else approved_at end, updated_at = now()
   where id = p_id;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), 'commander', case when p_approve then 'placement.approve' else 'placement.stop' end, 'st_promoted_placements', p_id::text,
    jsonb_build_object('from', p.status, 'note', trim(p_note)));
  perform public.st_notify(p.contributor_id, null, 'creator.placement', case when p_approve then 'Promosi disetujui' else 'Promosi tidak dilanjutkan' end,
    case when p_approve then 'Tayang setelah pembayaran terverifikasi. ' else '' end || trim(p_note), '/creator/wallet');
end $$;

/** Service role saja: tayang setelah pembayaran placement terverifikasi provider (belum ada checkout placement). */
create or replace function public.st_placement_activate(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not coalesce((select enabled from public.st_flags where key = 'paid_placement_enabled'), false) then
    raise exception 'Penempatan berbayar belum dibuka.' using errcode = '42501';
  end if;
  update public.st_promoted_placements set status = 'live', updated_at = now() where id = p_id and status = 'approved';
  if not found then raise exception 'Hanya placement yang sudah disetujui yang bisa tayang.'; end if;
end $$;

create or replace function public.st_placement_sweep() returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  update public.st_promoted_placements set status = 'ended', updated_at = now()
   where status = 'live' and ends_on < (now() at time zone 'Asia/Jakarta')::date;
  get diagnostics n = row_count;
  return n;
end $$;

/** Publik: hanya inventori "Promosi" yang tayang. Terpisah dari rekomendasi personal dan selalu membawa label. */
create or replace function public.edu_promotions(p_slot text) returns table (slug text, title text, type text, label text, ends_on date)
language sql stable security definer set search_path = '' as $$
  select pg.slug, pg.data ->> 'title', pg.data ->> 'type', pp.label, pp.ends_on
  from public.st_promoted_placements pp join public.edu_programs pg on pg.id = pp.program_id and pg.published
  where pp.slot = p_slot and pp.status = 'live' and coalesce((select enabled from public.st_flags where key = 'paid_placement_enabled'), false)
    and (now() at time zone 'Asia/Jakarta')::date between pp.starts_on and pp.ends_on
  order by pp.starts_on, pp.id
  limit coalesce((select (config -> 'slots' -> p_slot ->> 'capacity')::int from public.st_flags where key = 'paid_placement_enabled'), 0)
$$;

create or replace function public.st_placement_admin_list() returns table (id uuid, program_title text, program_slug text, contributor text, slot text,
  starts_on date, ends_on date, fee_cash numeric, fee_token int, status text, note text, review_note text, created_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  return query select pp.id, pg.data ->> 'title', pg.slug, pr.display_name, pp.slot, pp.starts_on, pp.ends_on, pp.fee_cash, pp.fee_token, pp.status, pp.note, pp.review_note, pp.created_at
    from public.st_promoted_placements pp join public.edu_programs pg on pg.id = pp.program_id join public.st_profiles pr on pr.id = pp.contributor_id
    order by pp.created_at desc limit 200;
end $$;

-- ============ wallet milik sendiri ============
create or replace function public.st_my_wallet() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare uid uuid := auth.uid(); pol jsonb := public.edu_policy(); is_l boolean; is_c boolean; res jsonb;
begin
  if uid is null then raise exception 'Masuk dulu.' using errcode = '42501'; end if;
  is_l := public.st_has_role('learner'); is_c := public.st_has_role('trainer');
  res := jsonb_build_object(
    'roles', jsonb_build_object('learner', is_l, 'contributor', is_c),
    'redemption_enabled', coalesce((select enabled from public.st_flags where key = 'token_redemption_enabled'), false),
    'placement_enabled', coalesce((select enabled from public.st_flags where key = 'paid_placement_enabled'), false),
    'cv_checkout_enabled', coalesce((select enabled from public.st_flags where key = 'paid_cv_checkout'), false),
    'one_on_one_available', false,
    'policy', jsonb_build_object('version', pol ->> 'version', 'token_value_idr', pol -> 'token_value_idr',
      'edu_pct', pol -> 'edu_token_max_pct', 'edu_max_idr', pol -> 'edu_token_max_value_idr', 'cv_pct', pol -> 'cv_token_max_pct',
      'service_pct', pol -> 'service_token_max_pct', 'service_max_idr', pol -> 'service_token_max_value_idr',
      'service_30d_idr', pol -> 'service_token_30d_limit_idr', 'placement_pct', pol -> 'placement_token_max_pct'));
  if is_l or exists (select 1 from public.st_token_ledger where person_id = uid and wallet = 'learner') then
    res := res || jsonb_build_object('learner', public.st_token_balance(uid, 'learner') || jsonb_build_object('history',
      coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'delta', l.delta, 'state', l.state, 'source', l.source, 'expires_at', l.expires_at, 'created_at', l.created_at) order by l.created_at desc)
        from (select * from public.st_token_ledger where person_id = uid and wallet = 'learner' order by created_at desc limit 100) l), '[]'::jsonb)));
  end if;
  if is_c then
    res := res || jsonb_build_object('contributor', public.st_token_balance(uid, 'contributor') || jsonb_build_object(
      'sales', (select jsonb_build_object('orders', count(distinct order_id) filter (where kind = 'sale'), 'cash_share', coalesce(sum(contributor_cash), 0), 'token_value', coalesce(sum(token_value), 0))
                from public.edu_order_splits where contributor_id = uid),
      'history', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'delta', l.delta, 'state', l.state, 'source', l.source, 'expires_at', l.expires_at, 'created_at', l.created_at) order by l.created_at desc)
        from (select * from public.st_token_ledger where person_id = uid and wallet = 'contributor' order by created_at desc limit 100) l), '[]'::jsonb),
      'placements', coalesce((select jsonb_agg(jsonb_build_object('id', pp.id, 'title', pg.data ->> 'title', 'slot', pp.slot, 'starts_on', pp.starts_on, 'ends_on', pp.ends_on,
          'fee_cash', pp.fee_cash, 'status', pp.status, 'review_note', pp.review_note) order by pp.created_at desc)
        from public.st_promoted_placements pp join public.edu_programs pg on pg.id = pp.program_id where pp.contributor_id = uid), '[]'::jsonb),
      'programs', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'title', data ->> 'title')) from public.edu_programs where contributor_id = uid and published), '[]'::jsonb)));
  end if;
  return res;
end $$;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('st-token-expiry', '45 1 * * *', 'select public.st_token_expiry_sweep(); select public.st_placement_sweep();');
  end if;
end $$;

-- ============ grants ============
revoke all on function public.st_token_guard(), public.st_token_lots(uuid, text), public.st_token_balance(uuid, text), public.st_token_cap(uuid, text, text, numeric),
  public.st_token_reserve(uuid, text, text, numeric, int, text, text), public.st_token_settle(text, boolean),
  public.st_token_award(uuid, text, int, text, text, timestamptz, text, uuid), public.st_token_reverse_ref(text), public.st_token_sale_credit(),
  public.st_token_expiry_sweep(), public.st_placement_request(uuid, text, date, int, text), public.st_placement_decide(uuid, boolean, text),
  public.st_placement_activate(uuid), public.st_placement_sweep(), public.edu_promotions(text), public.st_placement_admin_list(), public.st_my_wallet()
  from public, anon, authenticated;
grant execute on function public.st_my_wallet(), public.st_placement_request(uuid, text, date, int, text), public.st_placement_decide(uuid, boolean, text),
  public.st_placement_admin_list() to authenticated;
grant execute on function public.edu_promotions(text) to anon, authenticated;
grant execute on function public.st_token_lots(uuid, text), public.st_token_balance(uuid, text), public.st_token_cap(uuid, text, text, numeric),
  public.st_token_reserve(uuid, text, text, numeric, int, text, text), public.st_token_settle(text, boolean),
  public.st_token_award(uuid, text, int, text, text, timestamptz, text, uuid), public.st_token_reverse_ref(text),
  public.st_token_expiry_sweep(), public.st_placement_activate(uuid), public.st_placement_sweep() to service_role;
