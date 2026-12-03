-- Uji 2026-12-03: 8/8.
-- Uji email akses EDU via outbox (20261203a). Satu transaksi → ROLLBACK.
begin;
create temp table _r (t text, ok boolean, info text) on commit drop;
grant all on _r to authenticated;
create or replace function pg_temp.expect_fail(q text) returns text language plpgsql as $$
begin execute q; return 'NO ERROR'; exception when others then return sqlerrm; end $$;
insert into edu_orders (order_no, order_source, email, email_hash, buyer_name, program_id, program_slug, product, list_price, cash_charged, status, idempotency_key, access_token_hash)
select v.no, v.src, v.em, v.h, v.nm, pr.id, pr.slug, v.prod, v.price, v.price, v.st, v.k, v.h
from (select id, slug from edu_programs limit 1) pr, (values
  ('EDU991203-AAAA0001', 'EDU_PUBLIC_GUEST', 'b1@x.test', 'h1', 'Budi', '{"title":"Kelas Uji","type":"webinar"}'::jsonb, 50000, 'PAYMENT_PENDING', 'k-mail-1'),
  ('EDU991203-AAAA0002', 'STUDIO_MEMBER', 'b2@x.test', 'h2', 'Sari', '{"title":"Gratis Uji"}'::jsonb, 0, 'FULFILLED', 'k-mail-2')) v(no, src, em, h, nm, prod, price, st, k);
insert into _r select 'pending → tidak diantre', not exists (select 1 from st_outbox o join edu_orders e on e.id = o.aggregate_id where e.order_no = 'EDU991203-AAAA0001'), '';
insert into _r select 'insert FULFILLED (gratis) → diantre edu_access_free', exists (select 1 from st_outbox o join edu_orders e on e.id = o.aggregate_id where e.order_no = 'EDU991203-AAAA0002' and o.topic = 'edu.access' and o.template = 'edu_access_free' and e.access_email_status = 'queued'), '';
update edu_orders set status = 'FULFILLED' where order_no = 'EDU991203-AAAA0001';
insert into _r select 'PENDING→FULFILLED → diantre edu_access_paid + payload', exists (select 1 from st_outbox o join edu_orders e on e.id = o.aggregate_id where e.order_no = 'EDU991203-AAAA0001' and o.template = 'edu_access_paid' and o.recipient = 'b1@x.test' and o.payload ->> 'title' = 'Kelas Uji' and o.status = 'queued'), '';
update edu_orders set status = 'COMPLETED' where order_no = 'EDU991203-AAAA0001';
update edu_orders set status = 'FULFILLED' where order_no = 'EDU991203-AAAA0001';
insert into _r select 'transisi ulang tidak menggandakan email', (select count(*) from st_outbox o join edu_orders e on e.id = o.aggregate_id where e.order_no = 'EDU991203-AAAA0001') = 1, '';
update st_outbox o set status = 'failed', attempts = 5 from edu_orders e where e.id = o.aggregate_id and e.order_no = 'EDU991203-AAAA0001';
insert into auth.users (id, email, aud, role, email_confirmed_at) values ('00000000-0000-0000-0000-0000000000d1','cmdm@x.test','authenticated','authenticated', now()), ('00000000-0000-0000-0000-0000000000d2','usr@x.test','authenticated','authenticated', now());
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d2","email":"usr@x.test","role":"authenticated","aal":"aal1"}';
insert into _r select 'non-Commander tidak bisa kirim ulang', r like '%Hanya Commander%', r from (select pg_temp.expect_fail($$select public.edu_resend_access_email('EDU991203-AAAA0001')$$) r) q;
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000d1","email":"cmdm@x.test","role":"authenticated","aal":"aal1","app_metadata":{"role":"admin"}}';
select public.st_bootstrap();
select public.edu_resend_access_email('EDU991203-AAAA0001');
reset role;
insert into _r select 'Commander kirim ulang → queued, attempts 0', exists (select 1 from st_outbox o join edu_orders e on e.id = o.aggregate_id where e.order_no = 'EDU991203-AAAA0001' and o.status = 'queued' and o.attempts = 0 and e.access_email_status = 'queued'), '';
insert into _r select 'kirim ulang diaudit', exists (select 1 from st_audit where action = 'edu.access_email.resend'), '';
insert into _r select 'anon tidak bisa eksekusi resend', not has_function_privilege('anon', 'public.edu_resend_access_email(text)', 'execute'), '';
select * from _r;
rollback;
