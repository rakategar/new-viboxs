-- v4.1 (3 Des 2026): email akses EDU lewat st_outbox (satu template & satu worker st-notify, dengan retry/backoff).
-- Sebelumnya doku-webhook/edu-checkout mengirim langsung via SMTP: gagal sekali = tidak pernah dikirim ulang, dan order yang
-- lunas lewat "Periksa status" (edu-order refresh) tidak pernah dapat email sama sekali. Trigger ini menutup semua jalur.
-- Tautan akses (bertanda tangan) dibangun oleh st-notify saat kirim; tidak ada tautan/token yang disimpan di DB.

create or replace function public.edu_queue_access_mail() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'FULFILLED' and (tg_op = 'INSERT' or old.status is distinct from 'FULFILLED') then
    insert into public.st_outbox (topic, aggregate_id, channel, recipient, template, payload, created_by)
    values ('edu.access', new.id, 'email', new.email, case when new.cash_charged > 0 then 'edu_access_paid' else 'edu_access_free' end,
      jsonb_build_object('order_no', new.order_no, 'name', new.buyer_name, 'title', coalesce(new.product ->> 'title', 'Program VIBOXS EDU'),
        'type', new.product ->> 'type', 'amount', new.cash_charged, 'source', new.order_source, 'return_to', new.return_to), null)
    on conflict (topic, aggregate_id, channel) do nothing;
    new.access_email_status := 'queued';
  end if;
  return new;
end $$;
revoke all on function public.edu_queue_access_mail() from public, anon, authenticated;

drop trigger if exists q_edu_access_mail on public.edu_orders;
create trigger q_edu_access_mail before insert or update of status on public.edu_orders
  for each row execute function public.edu_queue_access_mail();

/** Commander: kirim ulang email akses (mis. setelah SMTP diperbaiki atau pembeli tidak menerima). */
create or replace function public.edu_resend_access_email(p_order_no text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare o record;
begin
  if not public.st_is_commander() then raise exception 'Hanya Commander.' using errcode = '42501'; end if;
  select * into o from public.edu_orders where order_no = p_order_no for update;
  if not found or o.status not in ('FULFILLED', 'COMPLETED') then raise exception 'Order ini belum/tidak lagi memberi akses.'; end if;
  insert into public.st_outbox (topic, aggregate_id, channel, recipient, template, payload)
  values ('edu.access', o.id, 'email', o.email, case when o.cash_charged > 0 then 'edu_access_paid' else 'edu_access_free' end,
    jsonb_build_object('order_no', o.order_no, 'name', o.buyer_name, 'title', coalesce(o.product ->> 'title', 'Program VIBOXS EDU'),
      'type', o.product ->> 'type', 'amount', o.cash_charged, 'source', o.order_source, 'return_to', o.return_to))
  on conflict (topic, aggregate_id, channel) do update
    set status = 'queued', attempts = 0, next_attempt_at = now(), last_error = null, recipient = excluded.recipient, payload = excluded.payload, updated_at = now();
  update public.edu_orders set access_email_status = 'queued' where id = o.id;
  insert into public.st_audit (actor_id, acting_as, action, entity, entity_id, detail)
  values (auth.uid(), 'commander', 'edu.access_email.resend', 'edu_orders', o.id::text, jsonb_build_object('order_no', o.order_no));
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.edu_resend_access_email(text) from public, anon;
grant execute on function public.edu_resend_access_email(text) to authenticated;
