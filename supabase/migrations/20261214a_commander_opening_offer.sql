-- 2026-12-14 · Penawaran fee awal dari Commander (opening offer).
--
-- Alur lama: fee hanya ada di st_mission_private (Commander saja); Ranger wajib mengajukan angka lebih dulu,
-- lalu Commander menunjuk (st_appoint) dan Ranger menerima perjanjian.
--
-- Alur baru (opsional per misi): Commander memasang fee penawaran awal yang TERLIHAT oleh Ranger yang ditargetkan.
-- Ranger punya dua pilihan:
--   1. Deal langsung di fee Commander (atau di counteroffer terakhir Commander) → st_ranger_deal:
--      assignment dibuat langsung dengan perjanjian diterima (executed), misi → in_progress.
--   2. Mengajukan fee LEBIH TINGGI (st_bids kind 'bid') → negosiasi lama (counter / tunjuk) tetap berlaku.
-- Misi tanpa fee penawaran awal tetap memakai alur lama.
-- Data komersial klien (client_quote, cost_ceiling, internal_notes) tetap hanya di st_mission_private.

alter table public.st_missions
  add column if not exists offer_fee numeric(14,2) check (offer_fee is null or offer_fee > 0),
  add column if not exists offer_schedule text not null default 'on_acceptance'
    check (offer_schedule in ('on_acceptance','milestone','monthly_accumulated','custom_terms')),
  add column if not exists offer_terms text;

comment on column public.st_missions.offer_fee is 'Fee penawaran awal Commander. Terlihat Ranger yang ditargetkan. Null = Ranger yang mengajukan angka pertama.';

alter table public.st_bids drop constraint if exists st_bids_kind_check;
alter table public.st_bids add constraint st_bids_kind_check
  check (kind in ('bid','counter','accept_counter','accept_offer','decline','withdraw'));

/** Harga Commander yang sedang berlaku untuk satu Ranger: counteroffer terakhir bila ada, selain itu fee penawaran awal. */
create or replace function public.st_commander_price(p_mission uuid, p_ranger uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select b.amount from public.st_bids b where b.mission_id = p_mission and b.ranger_id = p_ranger and b.kind = 'counter'
      and not exists (select 1 from public.st_bids x where x.mission_id = b.mission_id and x.ranger_id = b.ranger_id
                        and x.created_at > b.created_at and x.kind in ('decline'))
      order by b.created_at desc limit 1),
    (select m.offer_fee from public.st_missions m where m.id = p_mission))
$$;
revoke execute on function public.st_commander_price(uuid, uuid) from public, anon;
grant execute on function public.st_commander_price(uuid, uuid) to authenticated;

/** Tawaran Ranger harus di atas harga Commander yang berlaku (bila ada). */
create or replace function public.st_bid_before() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_price numeric; v_neg boolean;
begin
  if new.kind = 'bid' then
    select negotiation_allowed into v_neg from public.st_missions where id = new.mission_id;
    v_price := public.st_commander_price(new.mission_id, new.ranger_id);
    if v_price is not null then
      if not v_neg then raise exception 'Fee misi ini tetap. Pilih deal di fee Commander.'; end if;
      if new.amount is null or new.amount <= v_price then
        raise exception 'Tawaran harus lebih tinggi dari penawaran Commander (Rp %).', replace(to_char(v_price, 'FM999,999,999,990'), ',', '.');
      end if;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists b_st_bid on public.st_bids;
create trigger b_st_bid before insert on public.st_bids for each row execute function public.st_bid_before();

/** Notifikasi bid: accept_offer dinotifikasi oleh st_ranger_deal; accept_counter lama hanya bila belum ada assignment. */
create or replace function public.st_bid_after() returns trigger language plpgsql security definer set search_path = '' as $$
declare m record;
begin
  select id, ref, title, status into m from public.st_missions where id = new.mission_id;
  if new.kind = 'bid' and m.status = 'offered' then update public.st_missions set status = 'bidding' where id = m.id; end if;
  if new.kind = 'counter' and m.status in ('offered','bidding') then update public.st_missions set status = 'negotiation' where id = m.id; end if;
  if new.kind = 'accept_offer'
     or (new.kind = 'accept_counter' and exists (select 1 from public.st_assignments a where a.mission_id = new.mission_id and a.ranger_id = new.ranger_id)) then
    return new;
  end if;
  if new.kind in ('bid','accept_counter','withdraw') then
    perform public.st_notify(null, 'commander', 'bid.' || new.kind,
      case new.kind when 'bid' then 'Tawaran baru: ' when 'accept_counter' then 'Counteroffer diterima: ' else 'Tawaran ditarik: ' end || m.ref,
      m.title, '/command/missions/' || m.id);
  else
    perform public.st_notify(new.ranger_id, null, 'bid.' || new.kind,
      case new.kind when 'counter' then 'Counteroffer dari Commander: ' else 'Tawaran Anda tidak dilanjutkan: ' end || m.ref, m.title, '/missions/' || m.id);
  end if;
  return new;
end $$;

/** Fee penawaran hanya bisa diubah selama tahap penawaran; Ranger yang ditargetkan diberi tahu bila berubah. */
create or replace function public.st_mission_offer_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (new.offer_fee, new.offer_schedule, new.offer_terms) is distinct from (old.offer_fee, old.offer_schedule, old.offer_terms)
     and old.status not in ('draft','offered','bidding','negotiation') then
    raise exception 'Penawaran fee dikunci setelah misi ditugaskan.';
  end if;
  return new;
end $$;
drop trigger if exists b_st_msn_offer on public.st_missions;
create trigger b_st_msn_offer before update on public.st_missions for each row execute function public.st_mission_offer_guard();

create or replace function public.st_mission_offer_notify() returns trigger language plpgsql security definer set search_path = '' as $$
declare r uuid;
begin
  if new.offer_fee is distinct from old.offer_fee and new.offer_fee is not null and new.status in ('offered','bidding','negotiation') then
    for r in select ranger_id from public.st_mission_targets where mission_id = new.id loop
      perform public.st_notify(r, null, 'mission.offer_fee', 'Penawaran fee diperbarui: ' || new.ref, new.title, '/missions/' || new.id);
    end loop;
  end if;
  return new;
end $$;
drop trigger if exists c_st_msn_offer on public.st_missions;
create trigger c_st_msn_offer after update of offer_fee on public.st_missions for each row execute function public.st_mission_offer_notify();

/** Ranger deal di harga Commander yang berlaku → assignment langsung executed, misi in_progress. */
create or replace function public.st_ranger_deal(p_mission uuid, p_fee numeric, p_accept_terms boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare m record; v_uid uuid := auth.uid(); v_price numeric; v_kind text; v_last text; v_id uuid; v_terms text;
begin
  if v_uid is null or not public.st_acting('ranger') then raise exception 'Masuk sebagai Ranger.' using errcode = '42501'; end if;
  select * into m from public.st_missions where id = p_mission for update;
  if not found or not exists (select 1 from public.st_mission_targets where mission_id = p_mission and ranger_id = v_uid) then
    raise exception 'Misi tidak tersedia untuk Anda.' using errcode = '42501';
  end if;
  if m.status not in ('offered','bidding','negotiation') then raise exception 'Penawaran misi ini sudah ditutup.'; end if;
  if m.offer_close_at is not null and m.offer_close_at <= now() then raise exception 'Batas waktu penawaran sudah lewat.'; end if;
  if exists (select 1 from public.st_assignments where mission_id = p_mission) then raise exception 'Misi ini sudah ditugaskan.'; end if;
  if not coalesce(p_accept_terms, false) then raise exception 'Centang persetujuan ketentuan misi untuk deal.'; end if;

  select kind into v_last from public.st_bids where mission_id = p_mission and ranger_id = v_uid order by created_at desc limit 1;
  if v_last = 'decline' then raise exception 'Commander tidak melanjutkan tawaran Anda untuk misi ini.'; end if;
  v_price := public.st_commander_price(p_mission, v_uid);
  if v_price is null then raise exception 'Commander belum memasang penawaran fee. Ajukan tawaran Anda.'; end if;
  if p_fee is null or p_fee <> v_price then raise exception 'Penawaran Commander berubah. Muat ulang halaman.'; end if;
  v_kind := case when v_price = m.offer_fee and not exists (select 1 from public.st_bids where mission_id = p_mission and ranger_id = v_uid and kind = 'counter')
                 then 'accept_offer' else 'accept_counter' end;

  v_terms := coalesce(nullif(trim(m.offer_terms), ''),
    'Lingkup: sesuai brief ' || m.ref || ' versi saat ini.' || E'\n' ||
    'Deliverable & kriteria penerimaan: sesuai brief.' || E'\n' ||
    'Revisi: ' || coalesce(m.revisions_included::text, 'sesuai kesepakatan') || ' kali dalam lingkup.' || E'\n' ||
    'Kerahasiaan: brief, aset, dan informasi proyek tidak dibagikan ke pihak lain.' || E'\n' ||
    'Hak kekayaan intelektual: beralih setelah pembayaran lunas.' || E'\n' ||
    'Pembayaran: sesuai jadwal di atas setelah deliverable diterima.');

  insert into public.st_assignments (mission_id, ranger_id, agreed_fee, payout_schedule, agreement_terms, agreement_state, accepted_at, created_by)
  values (p_mission, v_uid, v_price, m.offer_schedule, v_terms, 'executed', now(), v_uid)
  returning id into v_id;
  insert into public.st_bids (mission_id, ranger_id, kind, amount, created_by) values (p_mission, v_uid, v_kind, v_price, v_uid);
  update public.st_missions set status = 'in_progress' where id = p_mission;
  perform public.st_notify(null, 'commander', 'mission.deal',
    'Ranger deal di fee Anda: ' || m.ref, m.title || ' · Rp ' || replace(to_char(v_price, 'FM999,999,999,990'), ',', '.'), '/command/missions/' || p_mission);
  return v_id;
end $$;

revoke execute on function public.st_bid_before(), public.st_mission_offer_guard(), public.st_mission_offer_notify() from public, anon, authenticated;
revoke execute on function public.st_ranger_deal(uuid, numeric, boolean) from public, anon;
grant execute on function public.st_ranger_deal(uuid, numeric, boolean) to authenticated;
