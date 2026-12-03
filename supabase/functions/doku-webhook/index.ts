// Notifikasi HTTP DOKU (Checkout · QRIS) → status order EDU.
// 1) verifikasi header Signature (non-SNAP): HMACSHA256=base64(HMAC-SHA256(DOKU_SECRET_KEY, Client-Id/Request-Id/Request-Timestamp/Request-Target/Digest))
//    Request-Target = path notifikasi yang terdaftar di DOKU (/functions/v1/doku-webhook). Client-Id wajib sama dengan DOKU_CLIENT_ID.
// 2) ambil ulang status lewat Check Status API (GET /orders/v1/status/{invoice}); bila API gagal, pakai isi notifikasi yang sudah terverifikasi
// 3) edu_apply_payment: transisi idempoten (notifikasi ganda = satu PAID, satu entitlement); nominal wajib sama dengan order
// 4) PAID pertama kali → order FULFILLED; email akses diantre trigger DB (st_outbox) lalu worker st-notify dibangunkan
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const b64 = (b: ArrayBuffer) => btoa(String.fromCharCode(...new Uint8Array(b)));
const enc = (t: string) => new TextEncoder().encode(t);
const ok = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { 'Content-Type': 'application/json' } });
const PATHS = ['/functions/v1/doku-webhook', '/doku-webhook'];

function safeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

async function sign(secret: string, lines: string[]) {
  const k = await crypto.subtle.importKey('raw', enc(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return 'HMACSHA256=' + b64(await crypto.subtle.sign('HMAC', k, enc(lines.join('\n'))));
}

async function dokuStatus(invoice: string) {
  const id = (Deno.env.get('DOKU_CLIENT_ID') ?? '').trim(), secret = (Deno.env.get('DOKU_SECRET_KEY') ?? '').trim();
  const base = Deno.env.get('DOKU_IS_PRODUCTION') === 'true' ? 'https://api.doku.com' : 'https://api-sandbox.doku.com';
  const target = `/orders/v1/status/${encodeURIComponent(invoice)}`;
  const rid = crypto.randomUUID(), ts = new Date().toISOString().slice(0, 19) + 'Z';
  const sig = await sign(secret, [`Client-Id:${id}`, `Request-Id:${rid}`, `Request-Timestamp:${ts}`, `Request-Target:${target}`]);
  const r = await fetch(base + target, { headers: { 'Client-Id': id, 'Request-Id': rid, 'Request-Timestamp': ts, Signature: sig }, signal: AbortSignal.timeout(12000) });
  const j = await r.json().catch(() => ({}));
  if (!r.ok || !j?.transaction?.status) throw new Error(`status ${r.status}`);
  return j as Record<string, Record<string, string>>;
}

/** Status DOKU → kosakata edu_apply_payment (sama dengan versi Midtrans agar transisi DB tidak berubah). */
const mapStatus = (s: string) => ({ SUCCESS: 'settlement', PENDING: 'pending', EXPIRED: 'expire', TIMEOUT: 'expire', FAILED: 'failure', REFUND: 'refund', REFUNDED: 'refund' } as Record<string, string>)[s.toUpperCase()] ?? s.toLowerCase();

/** Email akses diantre DB (trigger q_edu_access_mail → st_outbox); di sini hanya membangunkan worker st-notify agar terkirim segera. */
const kickMail = () => fetch(`${Deno.env.get('SUPABASE_URL')}/functions/v1/st-notify`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}', signal: AbortSignal.timeout(20000) })
  .then((r) => r.body?.cancel()).catch((e) => console.error('st-notify', e));

Deno.serve(async (req) => {
  if (req.method !== 'POST') return ok({ error: 'method' }, 405);
  const clientId = (Deno.env.get('DOKU_CLIENT_ID') ?? '').trim(), secret = (Deno.env.get('DOKU_SECRET_KEY') ?? '').trim();
  if (!clientId || !secret) return ok({ error: 'not configured' }, 503);
  const production = Deno.env.get('DOKU_IS_PRODUCTION') === 'true';
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });

  const raw = await req.text();
  const h = (k: string) => req.headers.get(k) ?? '';
  const digest = b64(await crypto.subtle.digest('SHA-256', enc(raw)));
  const paths = [...new Set([...PATHS, new URL(req.url).pathname])];
  let valid = false;
  if (h('client-id') === clientId && h('signature')) {
    for (const path of paths) {
      const expected = await sign(secret, [`Client-Id:${clientId}`, `Request-Id:${h('request-id')}`, `Request-Timestamp:${h('request-timestamp')}`, `Request-Target:${path}`, `Digest:${digest}`]);
      if (safeEqual(expected, h('signature'))) valid = true;
    }
  }
  let n: Record<string, Record<string, unknown>> = {};
  try { n = JSON.parse(raw); } catch { /* ditolak di bawah */ }
  const invoice = String(n.order?.invoice_number ?? '');
  if (!invoice || !valid) {
    await sb.from('edu_payment_events').insert({ order_no: invoice.slice(0, 60) || null, source: 'webhook', transaction_status: String(n.transaction?.status ?? '').slice(0, 40),
      signature_valid: false, verified: false, transition: 'rejected_signature', payload: { request_id: h('request-id').slice(0, 80), client_match: h('client-id') === clientId } });
    return ok({ error: 'invalid signature' }, 401);
  }
  if (!/^EDU\d{6}-[A-F0-9]{8}$/.test(invoice)) return ok({ ignored: true }); // notifikasi uji dari dashboard / produk lain

  // Sumber kebenaran: Check Status API. Bila gagal, isi notifikasi sudah terautentikasi HMAC.
  let status = String(n.transaction?.status ?? ''), amount = Number(n.order?.amount);
  try {
    const s = await dokuStatus(invoice);
    status = String(s.transaction.status); amount = Number(s.order?.amount ?? amount);
  } catch (e) { console.error('status check', e); }

  const { data, error } = await sb.rpc('edu_apply_payment', {
    p_order_no: invoice, p_txn_status: mapStatus(status), p_fraud: null, p_gross: Number.isFinite(amount) ? amount : null,
    p_txn_id: String(n.transaction?.original_request_id ?? h('request-id')).slice(0, 80) || null, p_payment_type: String(n.channel?.id ?? 'QRIS').slice(0, 40),
    p_source: 'webhook', p_signature_valid: true,
    p_payload: { provider: 'doku', doku_status: status, transaction_date: n.transaction?.date ?? null, acquirer: n.acquirer?.id ?? null, env: production ? 'production' : 'sandbox' },
  });
  if (error) { console.error('apply', error); return ok({ error: 'apply failed' }, 500); }

  if (data?.transition === 'paid') await kickMail();
  return ok({ ok: true, transition: data?.transition });
});
