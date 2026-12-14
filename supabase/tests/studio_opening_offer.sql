-- Uji penawaran fee awal Commander (migrasi 20261214a_commander_opening_offer).
-- Satu transaksi lalu ROLLBACK, tidak meninggalkan data. Pola aktor sama dengan studio_firewall.sql.
begin;
create temp table _r (t text, ok boolean, info text) on commit drop;
grant all on _r to authenticated;
update public.st_flags set enabled = false where key = 'commander_mfa_required';
insert into auth.users (id, email, aud, role) values
 ('00000000-0000-0000-0000-0000000000c1','cmd-test@x.test','authenticated','authenticated'),
 ('00000000-0000-0000-0000-0000000000a1','rangerA@x.test','authenticated','authenticated'),
 ('00000000-0000-0000-0000-0000000000b1','rangerB@x.test','authenticated','authenticated');
insert into public.st_profiles (id,email,display_name,active_role) values
 ('00000000-0000-0000-0000-0000000000a1','rangerA@x.test','A','ranger'),
 ('00000000-0000-0000-0000-0000000000b1','rangerB@x.test','B','ranger');
insert into public.st_role_grants (person_id, role) values
 ('00000000-0000-0000-0000-0000000000a1','ranger'),('00000000-0000-0000-0000-0000000000b1','ranger');

set local role authenticated;
-- Commander
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c1","email":"cmd-test@x.test","role":"authenticated","app_metadata":{"role":"admin"}}';
select public.st_bootstrap();
insert into public.st_missions (id,title,brief,offer_fee) values
 ('00000000-0000-0000-0000-0000000000e1','M1 offer','Brief sanitasi panjang untuk ranger tanpa kontak klien.',500000);
insert into public.st_missions (id,title,brief,offer_fee,negotiation_allowed) values
 ('00000000-0000-0000-0000-0000000000e2','M2 fixed','Brief sanitasi panjang untuk ranger tanpa kontak klien.',300000,false);
insert into public.st_missions (id,title,brief) values
 ('00000000-0000-0000-0000-0000000000e3','M3 legacy','Brief sanitasi panjang untuk ranger tanpa kontak klien.');
insert into public.st_missions (id,title,brief,offer_fee) values
 ('00000000-0000-0000-0000-0000000000e4','M4 counter','Brief sanitasi panjang untuk ranger tanpa kontak klien.',200000);
insert into public.st_mission_private (mission_id, client_quote, cost_ceiling) values ('00000000-0000-0000-0000-0000000000e1', 9000000, 600000);
select public.st_offer_mission(id, array['00000000-0000-0000-0000-0000000000a1'::uuid,'00000000-0000-0000-0000-0000000000b1'::uuid])
  from public.st_missions where id in ('00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2','00000000-0000-0000-0000-0000000000e3','00000000-0000-0000-0000-0000000000e4');

-- Ranger A
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1","email":"rangerA@x.test","role":"authenticated"}';
insert into _r select 'A melihat offer_fee', offer_fee = 500000, offer_fee::text from public.st_missions where id = '00000000-0000-0000-0000-0000000000e1';
insert into _r select 'A tetap tidak melihat data privat', count(*) = 0, count(*)::text from public.st_mission_private;
do $$ begin
  insert into public.st_bids (mission_id, ranger_id, kind, amount) values ('00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000a1','bid',400000);
  insert into _r values ('bid di bawah offer ditolak', false, 'lolos');
exception when others then insert into _r values ('bid di bawah offer ditolak', sqlerrm like '%lebih tinggi%', sqlerrm); end $$;
do $$ begin
  insert into public.st_bids (mission_id, ranger_id, kind, amount) values ('00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000a1','bid',500000);
  insert into _r values ('bid sama dengan offer ditolak', false, 'lolos');
exception when others then insert into _r values ('bid sama dengan offer ditolak', sqlerrm like '%lebih tinggi%', sqlerrm); end $$;
insert into public.st_bids (mission_id, ranger_id, kind, amount) values ('00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000a1','bid',600000);
insert into _r select 'bid lebih tinggi diterima', count(*) = 1, '' from public.st_bids where mission_id = '00000000-0000-0000-0000-0000000000e1' and kind = 'bid';
do $$ begin
  insert into public.st_bids (mission_id, ranger_id, kind, amount) values ('00000000-0000-0000-0000-0000000000e2','00000000-0000-0000-0000-0000000000a1','bid',400000);
  insert into _r values ('misi fee tetap menolak bid', false, 'lolos');
exception when others then insert into _r values ('misi fee tetap menolak bid', sqlerrm like '%tetap%', sqlerrm); end $$;
do $$ begin
  perform public.st_ranger_deal('00000000-0000-0000-0000-0000000000e3', 100000, true);
  insert into _r values ('deal tanpa offer ditolak', false, 'lolos');
exception when others then insert into _r values ('deal tanpa offer ditolak', sqlerrm like '%belum memasang%', sqlerrm); end $$;
insert into public.st_bids (mission_id, ranger_id, kind, amount) values ('00000000-0000-0000-0000-0000000000e3','00000000-0000-0000-0000-0000000000a1','bid',100);
insert into _r values ('alur lama tanpa offer tetap jalan', true, '');
insert into public.st_bids (mission_id, ranger_id, kind, amount) values ('00000000-0000-0000-0000-0000000000e4','00000000-0000-0000-0000-0000000000a1','bid',300000);

-- Commander: counter A di M1 & M4, ubah offer M3
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c1","email":"cmd-test@x.test","role":"authenticated","app_metadata":{"role":"admin"}}';
insert into public.st_bids (mission_id, ranger_id, kind, amount) values ('00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000a1','counter',550000);
insert into public.st_bids (mission_id, ranger_id, kind, amount) values ('00000000-0000-0000-0000-0000000000e4','00000000-0000-0000-0000-0000000000a1','counter',250000);
update public.st_missions set offer_fee = 100000 where id = '00000000-0000-0000-0000-0000000000e3';

-- Ranger A
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1","email":"rangerA@x.test","role":"authenticated"}';
insert into _r select 'A dapat notifikasi offer fee berubah', count(*) = 1, count(*)::text from public.st_notifications where kind = 'mission.offer_fee' and recipient_id = '00000000-0000-0000-0000-0000000000a1';
do $$ begin
  insert into public.st_bids (mission_id, ranger_id, kind, amount) values ('00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000a1','bid',540000);
  insert into _r values ('bid di bawah counter ditolak', false, 'lolos');
exception when others then insert into _r values ('bid di bawah counter ditolak', sqlerrm like '%lebih tinggi%', sqlerrm); end $$;
do $$ begin
  perform public.st_ranger_deal('00000000-0000-0000-0000-0000000000e1', 500000, true);
  insert into _r values ('deal dengan harga basi ditolak', false, 'lolos');
exception when others then insert into _r values ('deal dengan harga basi ditolak', sqlerrm like '%berubah%', sqlerrm); end $$;
select public.st_ranger_deal('00000000-0000-0000-0000-0000000000e4', 250000, true);
insert into _r select 'deal counter → fee counter, executed', agreed_fee = 250000 and agreement_state = 'executed', agreed_fee::text || ' ' || agreement_state
  from public.st_assignments where mission_id = '00000000-0000-0000-0000-0000000000e4';
insert into _r select 'deal counter tercatat accept_counter', count(*) = 1, '' from public.st_bids where mission_id = '00000000-0000-0000-0000-0000000000e4' and kind = 'accept_counter';

-- Ranger B deal di fee awal M1
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000b1","email":"rangerB@x.test","role":"authenticated"}';
do $$ begin
  perform public.st_ranger_deal('00000000-0000-0000-0000-0000000000e1', 500000, false);
  insert into _r values ('deal tanpa centang ketentuan ditolak', false, 'lolos');
exception when others then insert into _r values ('deal tanpa centang ketentuan ditolak', sqlerrm like '%persetujuan%', sqlerrm); end $$;
insert into _r select 'B tidak melihat counter untuk A', count(*) = 0, count(*)::text from public.st_bids where kind = 'counter';
select public.st_ranger_deal('00000000-0000-0000-0000-0000000000e1', 500000, true);
insert into _r select 'B assignment executed di 500k', agreed_fee = 500000 and agreement_state = 'executed' and accepted_at is not null, agreed_fee::text
  from public.st_assignments where mission_id = '00000000-0000-0000-0000-0000000000e1';
insert into _r select 'misi → in_progress', status = 'in_progress', status from public.st_missions where id = '00000000-0000-0000-0000-0000000000e1';
insert into _r select 'riwayat accept_offer tercatat', count(*) = 1, '' from public.st_bids where mission_id = '00000000-0000-0000-0000-0000000000e1' and kind = 'accept_offer';

-- Ranger A: misi sudah diambil B
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000a1","email":"rangerA@x.test","role":"authenticated"}';
do $$ begin
  perform public.st_ranger_deal('00000000-0000-0000-0000-0000000000e1', 550000, true);
  insert into _r values ('deal kedua ditolak', false, 'lolos');
exception when others then insert into _r values ('deal kedua ditolak', sqlerrm like '%ditutup%' or sqlerrm like '%ditugaskan%', sqlerrm); end $$;

-- Commander: offer terkunci, notifikasi deal
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c1","email":"cmd-test@x.test","role":"authenticated","app_metadata":{"role":"admin"}}';
do $$ begin
  update public.st_missions set offer_fee = 1 where id = '00000000-0000-0000-0000-0000000000e1';
  insert into _r values ('offer fee terkunci setelah deal', false, 'lolos');
exception when others then insert into _r values ('offer fee terkunci setelah deal', sqlerrm like '%dikunci%', sqlerrm); end $$;
insert into _r select 'Commander dapat notifikasi deal', count(*) = 2, count(*)::text from public.st_notifications
  where kind = 'mission.deal' and link in ('/command/missions/00000000-0000-0000-0000-0000000000e1','/command/missions/00000000-0000-0000-0000-0000000000e4');
insert into _r select 'tidak ada notifikasi "tidak dilanjutkan" palsu', count(*) = 0, count(*)::text from public.st_notifications
  where kind in ('bid.accept_offer','bid.accept_counter') and created_at >= now() - interval '1 minute' and link like '%00000000-0000-0000-0000-0000000000e%';
reset role;
select count(*) filter (where ok) || '/' || count(*) as hasil, json_agg(_r) filter (where not ok) as gagal from _r;
rollback;
