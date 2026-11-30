// v4 WP07 — dispatcher payout + validasi rekening (adapter provider).
// POST /functions/v1/payout-dispatch
//   { action: 'validate', beneficiary_id? }  JWT pemilik (rekening sendiri) atau Commander/Finance (beneficiary_id)
//   { action: 'status' }                    JWT Commander — apakah secret provider sudah terpasang (tanpa membocorkan nilainya)
//   { action: 'run' }                       cron/Commander — klaim payout QUEUED yang lolos 7 gate, kirim ke provider, polling status
// Semua keputusan uang ada di database (st_payout_claim / st_payout_apply_event). Fungsi ini hanya memanggil provider.
// Secret: IRIS_CREATOR_KEY (API key Creator Iris: buat payout + validasi rekening), IRIS_MERCHANT_KEY (verifikasi webhook, dipakai payout-webhook).
import { createClient, type SupabaseClient } from 'npm:@supabase/supabase-js@2.45.4';

const STUDIO = 'https://studio.viboxs.com';
const LOCAL = /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/;
const cors = (o: string | null) => ({
  'Access-Control-Allow-Origin': o && (o === STUDIO || LOCAL.test(o)) ? o : STUDIO,
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'content-type, authorization, apikey, x-client-info',
  'Vary': 'Origin',
});

type Cfg = { enabled: boolean; provider: 'none' | 'midtrans_iris'; env: 'sandbox' | 'production'; auto_validate?: boolean };
type Claimed = { id: string; idem_key: string; amount: number; bank: string; account: string; holder: string; email: string | null; notes: string };
type Created = { ok: true; ref: string; status: string } | { ok: false; error: string; ambiguous: boolean };

/** Kontrak adapter. `none` = tidak ada provider (default); payout jatuh ke Manual Processing oleh gate database. */
interface PayoutProvider {
  name: string;
  ready: boolean;
  validate(bank: string, account: string): Promise<{ found: boolean; name?: string; error?: string }>;
  create(p: Claimed): Promise<Created>;
  get(ref: string): Promise<{ status: string; amount: number | null; error?: string } | null>;
}

const none: PayoutProvider = {
  name: 'none', ready: false,
  validate: async () => ({ found: false, error: 'Provider payout belum aktif.' }),
  create: async () => ({ ok: false, error: 'Provider payout belum aktif.', ambiguous: false }),
  get: async () => null,
};

/** Midtrans Iris — https://docs.midtrans.com/reference (Iris: Create Payouts, Get Payout Details, Validate Bank Account). */
function iris(env: Cfg['env']): PayoutProvider {
  const key = Deno.env.get('IRIS_CREATOR_KEY') ?? '';
  const base = env === 'production' ? 'https://app.midtrans.com/iris/api/v1' : 'https://app.sandbox.midtrans.com/iris/api/v1';
  const h = { 'Content-Type': 'application/json', Accept: 'application/json', Authorization: `Basic ${btoa(`${key}:`)}` };
  const call = async (path: string, init: RequestInit = {}, ms = 20000) => {
    const ac = new AbortController();
    const t = setTimeout(() => ac.abort(), ms);
    try { return await fetch(base + path, { ...init, headers: { ...h, ...(init.headers ?? {}) }, signal: ac.signal }); } finally { clearTimeout(t); }
  };
  return {
    name: 'midtrans_iris', ready: key.length > 10,
    async validate(bank, account) {
      const r = await call(`/account_validation?bank=${encodeURIComponent(bank)}&account=${encodeURIComponent(account)}`);
      const b = await r.json().catch(() => ({}));
      if (r.ok && b.account_name) return { found: true, name: String(b.account_name) };
      return { found: false, error: String(b.error_message ?? b.errors?.account ?? `HTTP ${r.status}`) };
    },
    async create(p) {
      try {
        const r = await call('/payouts', {
          method: 'POST',
          headers: { 'X-Idempotency-Key': p.idem_key },
          body: JSON.stringify({ payouts: [{
            beneficiary_name: p.holder.slice(0, 100), beneficiary_account: p.account, beneficiary_bank: p.bank,
            ...(p.email ? { beneficiary_email: p.email } : {}), amount: Number(p.amount).toFixed(2),
            notes: `${p.idem_key} ${p.notes}`.replace(/[^A-Za-z0-9 .,-]/g, ' ').slice(0, 100),
          }] }),
        });
        const b = await r.json().catch(() => ({}));
        const row = b?.payouts?.[0];
        if (r.ok && row?.reference_no) return { ok: true, ref: String(row.reference_no), status: String(row.status ?? 'queued') };
        // 4xx = ditolak pasti (uang tidak bergerak); 5xx = tidak pasti → freeze, jangan kirim ulang.
        return { ok: false, error: `HTTP ${r.status}: ${JSON.stringify(b).slice(0, 300)}`, ambiguous: r.status >= 500 };
      } catch (e) {
        return { ok: false, error: `Jaringan/timeout: ${(e as Error).message}`, ambiguous: true };
      }
    },
    async get(ref) {
      const r = await call(`/payouts/${encodeURIComponent(ref)}`);
      if (!r.ok) return null;
      const b = await r.json().catch(() => null);
      return b ? { status: String(b.status ?? ''), amount: b.amount != null ? Number(b.amount) : null, error: b.error_message } : null;
    },
  };
}

async function config(admin: SupabaseClient): Promise<Cfg> {
  const { data } = await admin.from('st_flags').select('enabled, config').eq('key', 'automatic_payouts').maybeSingle();
  const c = (data?.config ?? {}) as Partial<Cfg>;
  return { enabled: !!data?.enabled, provider: c.provider === 'midtrans_iris' ? 'midtrans_iris' : 'none', env: c.env === 'production' ? 'production' : 'sandbox', auto_validate: c.auto_validate !== false };
}
const provider = (c: Cfg) => (c.provider === 'midtrans_iris' ? iris(c.env) : none);

// Nama di bank vs nama yang diisi: cocok bila sama, salah satu memuat yang lain, atau ≥60% kata sama. Selain itu → tinjau manual.
const words = (s: string) => s.toUpperCase().replace(/[^A-Z ]/g, ' ').split(/\s+/).filter((w) => w.length > 1 && !['BIN', 'BINTI', 'PT', 'CV', 'TBK', 'SDR', 'IBU', 'BPK'].includes(w));
function sameName(a: string, b: string) {
  const x = words(a), y = words(b);
  if (!x.length || !y.length) return false;
  const jx = x.join(' '), jy = y.join(' ');
  if (jx === jy || jx.includes(jy) || jy.includes(jx)) return true;
  const hit = x.filter((w) => y.includes(w)).length;
  return hit / Math.max(x.length, y.length) >= 0.6;
}

Deno.serve(async (req) => {
  const origin = req.headers.get('origin');
  const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors(origin), 'Content-Type': 'application/json' } });
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors(origin) });
  if (req.method !== 'POST') return json({ error: 'method' }, 405);

  const url = Deno.env.get('SUPABASE_URL')!;
  const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { body = {}; }
  const action = String(body.action ?? '');
  const cfg = await config(admin);
  const prov = provider(cfg);

  const jwt = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '');
  const { data: u } = jwt && jwt.split('.').length === 3 ? await admin.auth.getUser(jwt) : { data: { user: null } };
  const as = jwt ? createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, { auth: { persistSession: false }, global: { headers: { Authorization: `Bearer ${jwt}` } } }) : null;
  const isStaff = async () => !!as && !(await as.rpc('st_beneficiaries_admin').limit(1)).error;

  if (action === 'status') {
    if (!u?.user || !(await isStaff())) return json({ error: 'Hanya Commander/Finance.' }, 403);
    return json({ provider: cfg.provider, env: cfg.env, enabled: cfg.enabled, creator_key: prov.ready, merchant_key: (Deno.env.get('IRIS_MERCHANT_KEY') ?? '').length > 10,
      webhook_url: `${url}/functions/v1/payout-webhook` });
  }

  if (action === 'validate') {
    if (!u?.user || !as) return json({ error: 'Sesi berakhir. Masuk lagi.' }, 401);
    let id = typeof body.beneficiary_id === 'string' ? body.beneficiary_id : '';
    if (id) { if (!(await isStaff())) return json({ error: 'Hanya Commander/Finance.' }, 403); }
    else { const { data } = await as.rpc('st_my_beneficiary'); id = (data as { id?: string } | null)?.id ?? ''; }
    if (!id) return json({ error: 'Rekening belum diisi.' }, 404);
    if (!prov.ready || cfg.auto_validate === false) return json({ status: 'pending', provider: prov.name, note: 'Validasi otomatis belum aktif; rekening akan diverifikasi manual oleh Finance.' });
    const { data: s, error } = await admin.rpc('st_beneficiary_secret', { p_id: id });
    if (error || !s) return json({ error: 'Rekening tidak ditemukan.' }, 404);
    const sec = s as { version: number; bank_code: string; account: string; holder_name: string };
    const v = await prov.validate(sec.bank_code, sec.account).catch((e) => ({ found: false, error: (e as Error).message }));
    const status = !v.found ? (/not\s*found|invalid|tidak/i.test(v.error ?? '') ? 'failed' : 'pending') : sameName(v.name!, sec.holder_name) ? 'verified' : 'pending';
    const note = !v.found ? `Validasi bank: ${v.error ?? 'gagal'}` : status === 'verified' ? 'Nama pemilik cocok dengan data bank.' : `Nama di bank "${v.name}" berbeda dari isian — perlu ditinjau Finance.`;
    await admin.rpc('st_beneficiary_set_verification', { p_id: id, p_version: sec.version, p_status: status, p_provider_name: v.found ? v.name : null, p_note: note });
    return json({ status, note });
  }

  if (action === 'run') {
    if (!cfg.enabled || !prov.ready) return json({ skipped: !cfg.enabled ? 'flag_off' : 'provider_not_ready' });
    const out = { sent: 0, failed: 0, polled: 0 };
    const { data: claimed } = await admin.rpc('st_payout_claim', { p_limit: 10 });
    for (const p of (claimed ?? []) as Claimed[]) {
      const r = await prov.create(p);
      await admin.rpc('st_payout_dispatch_result', r.ok
        ? { p_id: p.id, p_ok: true, p_ref: r.ref, p_status: r.status, p_error: null, p_ambiguous: false }
        : { p_id: p.id, p_ok: false, p_ref: null, p_status: null, p_error: r.error, p_ambiguous: r.ambiguous });
      if (r.ok) out.sent++; else out.failed++;
    }
    // Polling: webhook bisa telat/hilang. Status final hanya dari API provider (server-ke-server).
    const { data: poll } = await admin.rpc('st_payout_poll_list');
    for (const x of (poll ?? []) as { provider: string; ref: string }[]) {
      if (x.provider !== prov.name) continue;
      const g = await prov.get(x.ref).catch(() => null);
      if (!g) continue;
      await admin.rpc('st_payout_apply_event', { p_provider: prov.name, p_ref: x.ref, p_status: g.status, p_amount: g.amount, p_source: 'poll', p_signature_valid: true, p_payload: {}, p_error: g.error ?? null });
      out.polled++;
    }
    return json(out);
  }

  return json({ error: 'Aksi tidak dikenal.' }, 400);
});
