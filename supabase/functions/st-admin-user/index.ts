// Manajemen akun oleh Commander (v4.1): blokir/buka blokir login dan kirim tautan atur ulang password.
// POST /functions/v1/st-admin-user  { action: 'ban' | 'unban' | 'reset', user_id, reason? }   (Authorization: JWT Commander)
// Password tidak pernah dibuat, dilihat, atau dikirim oleh Commander — pemilik akun membuatnya sendiri lewat tautan reset.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const STUDIO = 'https://studio.viboxs.com';
const LOCAL = /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/;
const cors = (o: string | null) => ({
  'Access-Control-Allow-Origin': o && (o === STUDIO || LOCAL.test(o)) ? o : STUDIO,
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'content-type, authorization, apikey, x-client-info',
  'Vary': 'Origin',
});
const json = (b: unknown, s: number, o: string | null) => new Response(JSON.stringify(b), { status: s, headers: { ...cors(o), 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  const origin = req.headers.get('origin');
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors(origin) });
  if (req.method !== 'POST') return json({ error: 'method' }, 405, origin);
  let p: Record<string, unknown>;
  try { p = await req.json(); } catch { return json({ error: 'json' }, 400, origin); }

  const url = Deno.env.get('SUPABASE_URL')!;
  const jwt = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '');
  // Peran dicek dengan JWT pemanggil sendiri (RLS/RPC yang sama dengan Studio), bukan dari body.
  const caller = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, { global: { headers: { Authorization: `Bearer ${jwt}` } }, auth: { persistSession: false } });
  const { data: me } = await caller.auth.getUser(jwt);
  const { data: isCmd } = await caller.rpc('st_is_commander');
  if (!me.user || isCmd !== true) return json({ error: 'Hanya Commander.' }, 403, origin);

  const action = String(p.action ?? ''), target = String(p.user_id ?? ''), reason = String(p.reason ?? '').trim().slice(0, 300);
  if (!['ban', 'unban', 'reset'].includes(action) || !/^[0-9a-f-]{36}$/.test(target)) return json({ error: 'Permintaan tidak valid.' }, 400, origin);
  if (target === me.user.id && action !== 'reset') return json({ error: 'Tidak bisa memblokir akun sendiri.' }, 409, origin);
  if (action === 'ban' && reason.length < 5) return json({ error: 'Tulis alasan blokir (min. 5 karakter).' }, 422, origin);

  const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const { data: t } = await admin.auth.admin.getUserById(target);
  if (!t.user) return json({ error: 'Akun tidak ditemukan.' }, 404, origin);
  if (action === 'ban') {
    const { data: g } = await admin.from('st_role_grants').select('id').eq('person_id', target).eq('role', 'commander').eq('status', 'active').limit(1);
    if (g?.length || t.user.app_metadata?.role === 'admin') return json({ error: 'Akun Commander tidak bisa diblokir dari sini.' }, 409, origin);
  }

  let error: { message: string } | null = null;
  if (action === 'reset') {
    if (!t.user.email) return json({ error: 'Akun tanpa email.' }, 409, origin);
    ({ error } = await admin.auth.resetPasswordForEmail(t.user.email, { redirectTo: `${STUDIO}/reset` }));
  } else {
    ({ error } = await admin.auth.admin.updateUserById(target, { ban_duration: action === 'ban' ? '876000h' : 'none' }));
  }
  if (error) { console.error(action, error.message); return json({ error: 'Gagal memproses. Coba lagi.' }, 502, origin); }

  await admin.from('st_audit').insert({ actor_id: me.user.id, acting_as: 'commander', action: `account.${action}`, entity: 'auth.users', entity_id: target,
    detail: { email: t.user.email, reason: reason || null } });
  return json({ ok: true }, 200, origin);
});
