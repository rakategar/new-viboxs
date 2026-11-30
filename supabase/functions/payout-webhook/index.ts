// v4 WP07 — notifikasi status payout Midtrans Iris → st_payout_apply_event.
// Pasang di Iris Dashboard → Settings → Callback URL: https://<project>.supabase.co/functions/v1/payout-webhook
// 1) verifikasi header Iris-Signature = SHA512(raw body + IRIS_MERCHANT_KEY). Tanpa secret / tidak cocok → dicatat sebagai invalid, tidak diproses.
// 2) bila IRIS_CREATOR_KEY ada: ambil ulang status & nominal dari API Iris (payload webhook tidak dipercaya sendirian).
// 3) database yang memutuskan: idempoten per (ref, status), out-of-order aman, mismatch → freeze + alert. PAID hanya di sini/polling.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const hex = (b: ArrayBuffer) => Array.from(new Uint8Array(b), (x) => x.toString(16).padStart(2, '0')).join('');
const ok = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { 'Content-Type': 'application/json' } });
function safeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return ok({ error: 'method' }, 405);
  const raw = await req.text();
  let b: Record<string, unknown>;
  try { b = JSON.parse(raw); } catch { return ok({ error: 'json' }, 400); }
  const ref = String(b.reference_no ?? '');
  if (!ref) return ok({ error: 'reference_no' }, 400);

  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const { data: flag } = await admin.from('st_flags').select('config').eq('key', 'automatic_payouts').maybeSingle();
  const env = (flag?.config as { env?: string } | null)?.env === 'production' ? 'production' : 'sandbox';

  const keys = (Deno.env.get('IRIS_MERCHANT_KEY') ?? '').split(',').map((k) => k.trim()).filter(Boolean);
  const got = (req.headers.get('iris-signature') ?? '').toLowerCase();
  let valid = false;
  for (const k of keys) {
    const want = hex(await crypto.subtle.digest('SHA-512', new TextEncoder().encode(raw + k)));
    if (got && safeEqual(got, want)) { valid = true; break; }
  }

  let status = String(b.status ?? ''), amount: number | null = b.amount != null ? Number(b.amount) : null;
  const creator = Deno.env.get('IRIS_CREATOR_KEY') ?? '';
  if (valid && creator) {
    const base = env === 'production' ? 'https://app.midtrans.com/iris/api/v1' : 'https://app.sandbox.midtrans.com/iris/api/v1';
    const r = await fetch(`${base}/payouts/${encodeURIComponent(ref)}`, { headers: { Accept: 'application/json', Authorization: `Basic ${btoa(`${creator}:`)}` } }).catch(() => null);
    const g = r?.ok ? await r.json().catch(() => null) : null;
    if (g?.status) { status = String(g.status); amount = g.amount != null ? Number(g.amount) : amount; }
  }

  const { data, error } = await admin.rpc('st_payout_apply_event', {
    p_provider: 'midtrans_iris', p_ref: ref, p_status: status, p_amount: amount, p_source: 'webhook', p_signature_valid: valid,
    p_payload: b, p_error: typeof b.error_message === 'string' ? b.error_message : null,
  });
  if (error) return ok({ error: 'apply_failed' }, 500);
  return ok({ result: data }, valid ? 200 : 401);
});
