// Worker outbox Studio (v4 WP01/WP02): kirim email antrean st_outbox lewat SMTP Mailspace.
// POST /functions/v1/st-notify  {}  — dipanggil Studio setelah aksi Commander dan oleh pg_cron tiap 5 menit.
// Aman dipanggil siapa pun: hanya memproses baris yang sudah diantre server; retry/backoff diatur st_outbox_done.
// Token undangan hanya ada di memori fungsi ini; tidak pernah ditulis ke log atau dikembalikan di respons.
// Link selalu dibangun dari STUDIO_ORIGIN konstan, bukan dari header request (anti host-header, V4-AT-009).
// v4.1: juga email akses EDU (topic edu.access, diantre trigger q_edu_access_mail); tautan bertanda tangan dibuat saat kirim.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
import nodemailer from 'npm:nodemailer@6.9.16';

const STUDIO_ORIGIN = 'https://studio.viboxs.com';
const ORIGINS = [STUDIO_ORIGIN, 'https://edu.viboxs.com'];
const LOCAL = /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/;
const cors = (o: string | null) => ({
  'Access-Control-Allow-Origin': o && (ORIGINS.includes(o) || LOCAL.test(o)) ? o : ORIGINS[0],
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'content-type, authorization, apikey, x-client-info',
  'Vary': 'Origin',
});
const json = (b: unknown, s: number, o: string | null) => new Response(JSON.stringify(b), { status: s, headers: { ...cors(o), 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));

type Row = { id: string; topic: string; aggregate_id: string; attempts: number; template: string; recipient: string; payload: Record<string, unknown>; secret: string | null };
type Mail = { subject: string; paras: string[]; cta?: { label: string; url: string }; note?: string; brand?: 'Studio' | 'EDU' };

const ROLE_LABEL: Record<string, string> = {
  trainer: 'EDU Contributor', ranger: 'Ranger', opc_founder: 'OPC Founder', business_partner: 'Business Partner',
  collaborator: 'Collaborator', operator: 'Operator', company_partner: 'Company Partner',
};
const EDU_ORIGIN = 'https://edu.viboxs.com';
const hex = (b: ArrayBuffer) => Array.from(new Uint8Array(b), (x) => x.toString(16).padStart(2, '0')).join('');
/** Sama persis dengan linkSig di edu-order (verifikasi) — tautan akses guest berlaku 30 hari sejak email dikirim. */
async function linkSig(orderNo: string, exp: number) {
  const secret = Deno.env.get('EDU_LINK_SECRET') ?? Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const k = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return hex(await crypto.subtle.sign('HMAC', k, new TextEncoder().encode(`${orderNo}.${exp}`))).slice(0, 40);
}
async function accessLink(p: Record<string, unknown>) {
  const no = String(p.order_no ?? '');
  const back = typeof p.return_to === 'string' ? p.return_to.replace(/\/$/, '') : '';
  if (p.source === 'STUDIO_MEMBER') return `${back === STUDIO_ORIGIN || LOCAL.test(back) ? back : STUDIO_ORIGIN}/learn/orders/${no}`;
  const exp = Math.floor(Date.now() / 1000) + 30 * 86400;
  return `${back === EDU_ORIGIN || LOCAL.test(back) ? back : EDU_ORIGIN}/order/${no}#s=${exp}.${await linkSig(no, exp)}`;
}
const wib = (iso: unknown) => new Date(String(iso)).toLocaleString('id-ID', { timeZone: 'Asia/Jakarta', dateStyle: 'long', timeStyle: 'short' }) + ' WIB';

/** Copy mengikuti PRD v4 §15. Tidak ada password/OTP di email mana pun. */
async function render(r: Row): Promise<Mail | null> {
  const p = r.payload ?? {};
  const name = typeof p.name === 'string' && p.name ? p.name : '';
  const hello = name ? `Halo ${esc(name)},` : 'Halo,';
  if (r.topic === 'invite.activation') {
    if (!r.secret) return null;
    const url = `${STUDIO_ORIGIN}/invite/${r.secret}`;
    const hours = Number(p.hours ?? 24);
    const life = `Tautan pribadi ini berlaku ${hours} jam (sampai ${wib(p.expires_at)}) dan hanya bisa digunakan sekali. Jangan bagikan tautan kepada siapa pun. Jika kedaluwarsa, buka tautan ini lalu pilih "Minta kirim ulang undangan".`;
    const has = p.has_account === true;
    const roles = Array.isArray(p.roles) ? (p.roles as string[]).map((x) => ROLE_LABEL[x] ?? x).join(', ') : '';
    if (r.template === 'contributor_approved') {
      return {
        subject: 'Pendaftaran Kontributor VIBOXS disetujui',
        paras: [hello, 'Pengajuan Anda telah disetujui.', `Username akun Anda adalah <b>${esc(String(p.email ?? r.recipient))}</b>.`,
          has ? 'Email ini sudah terdaftar di VIBOXS Studio. Masuk dengan akun Anda, lalu terima undangan untuk menambahkan peran EDU Contributor — tidak ada akun baru.'
              : 'Silakan aktifkan akses melalui tombol <b>Buat Password &amp; Aktifkan Akun</b>.', life],
        cta: { label: has ? 'Masuk & Aktifkan Peran' : 'Buat Password & Aktifkan Akun', url },
      };
    }
    return {
      subject: r.template === 'company_invite' ? 'Aktivasi Company Workspace VIBOXS' : 'Undangan akses VIBOXS Studio',
      paras: [hello, `Anda diundang ke VIBOXS Studio sebagai <b>${esc(roles)}</b>.`, `Username akun Anda adalah <b>${esc(String(p.email ?? r.recipient))}</b>.`,
        has ? 'Email ini sudah terdaftar. Masuk dengan akun Anda, lalu terima undangan.' : 'Aktifkan akses melalui tombol di bawah untuk membuat password Anda sendiri.', life],
      cta: { label: has ? 'Masuk & Terima Undangan' : 'Buat Password & Aktifkan Akun', url },
    };
  }
  if (r.topic === 'company.application') {
    const ref = esc(String(p.ref ?? ''));
    return {
      subject: 'Pengajuan Company Partner VIBOXS diterima',
      paras: [hello, `Pengajuan perusahaan Anda dengan nomor referensi <b>${ref}</b> sudah kami terima.`, 'Tim VIBOXS akan meninjau data yang dikirim. Status terbaru akan dikirim ke email ini.',
        'Anda belum memperoleh akses Talent Discovery sampai verifikasi selesai.'],
    };
  }
  if (r.topic === 'company.status') {
    const ref = esc(String(p.ref ?? ''));
    const st = String(p.status ?? '');
    const note = typeof p.note === 'string' && p.note ? `Catatan reviewer: ${esc(p.note)}` : '';
    const line: Record<string, string> = {
      REVIEW: 'Pengajuan Anda sedang ditinjau tim VIBOXS.',
      NEED_INFO: 'Kami membutuhkan informasi tambahan sebelum verifikasi dapat dilanjutkan. Balas email ini dengan data yang diminta.',
      REJECTED: 'Mohon maaf, pengajuan perusahaan Anda belum dapat kami setujui.',
      VERIFIED: 'Perusahaan Anda terverifikasi. Undangan aktivasi Company Workspace dikirim terpisah ke email PIC.',
      SUSPENDED: 'Akses Company Workspace perusahaan Anda ditangguhkan.',
    };
    if (!line[st]) return null;
    return { subject: `Status pengajuan Company Partner ${ref}`, paras: [hello, line[st], note].filter(Boolean) };
  }
  // v4 §08.3: email "Program tayang" hanya setelah EDU ACK (diantre trigger st_program_mail).
  if (r.topic === 'program.published') {
    const slug = typeof p.slug === 'string' && /^[a-z0-9-]+$/.test(p.slug) ? p.slug : '';
    const digital = p.type === 'ebook' || p.type === 'kit';
    return {
      subject: 'Program Anda sudah tayang di VIBOXS EDU',
      paras: [hello, `Program <b>${esc(String(p.title ?? ''))}</b> sudah disetujui dan kini tayang di katalog VIBOXS EDU.`,
        'Perubahan yang memengaruhi harga, jadwal, atau isi program perlu diajukan ulang untuk review.'],
      cta: slug ? { label: 'Lihat di EDU', url: `https://edu.viboxs.com/${digital ? 'digital-library' : 'programs'}/${slug}` } : { label: 'Buka Studio', url: `${STUDIO_ORIGIN}/creator/programs` },
    };
  }
  // v4 §15 "Pembayaran berhasil" — tanpa lampiran atau tautan bukti bank internal (V4-BP-008/009).
  if (r.topic === 'payout.paid') {
    const amt = Number(p.amount ?? 0).toLocaleString('id-ID');
    const day = new Date(String(p.paid_at)).toLocaleDateString('id-ID', { timeZone: 'Asia/Jakarta', dateStyle: 'long' });
    const link = typeof p.link === 'string' && p.link.startsWith('/') ? p.link : '/workspace';
    return {
      subject: p.partial === true ? 'Pembayaran sebagian berhasil' : 'Pembayaran berhasil',
      paras: [hello, `<b>${p.partial === true ? 'Pembayaran sebagian berhasil.' : 'Pembayaran berhasil.'}</b> Pembayaran untuk ${esc(String(p.category ?? 'honor VIBOXS'))} telah diproses dan dikonfirmasi pada ${esc(day)}.`,
        `Rincian: ${esc(String(p.label ?? ''))} · Rp${esc(amt)} · referensi ${esc(String(p.reference_masked ?? '••••'))}.`,
        'Rincian nominal dan histori tersedia di Studio. Bukti bank bersifat internal dan tidak dilampirkan.'],
      cta: { label: 'Lihat di Studio', url: `${STUDIO_ORIGIN}${link}` },
    };
  }
  // v4 §15 pengingat Discover My Path (hanya diantre bila flag discovery_reminder_email ON).
  if (r.topic === 'discovery.refresh') {
    return {
      subject: 'Saatnya memperbarui arah belajarmu',
      paras: [hello, '<b>Saatnya memperbarui arah belajarmu.</b> Apa yang berubah dalam pekerjaan, kemampuan, atau tujuanmu minggu ini?',
        'Tulis pembaruan singkat di Discover My Path agar rekomendasi berikutnya tetap relevan. Produk berbayar yang sudah kamu miliki tetap bisa diakses.'],
      cta: { label: 'Perbarui Discover My Path', url: `${STUDIO_ORIGIN}/learn/discover` },
    };
  }
  // v4 WP07 notifikasi keamanan: rekening payout ditambah/diubah. Hanya nomor tersamar; tanpa tautan login otomatis.
  if (r.topic === 'security.bank_changed') {
    const hold = typeof p.hold_until === 'string' ? new Date(p.hold_until).toLocaleString('id-ID', { timeZone: 'Asia/Jakarta', dateStyle: 'medium', timeStyle: 'short' }) : '';
    return {
      subject: p.first === true ? 'Rekening payout ditambahkan' : 'Rekening payout VIBOXS diubah',
      paras: [hello, `Rekening payout di akun VIBOXS Studio-mu ${p.first === true ? 'ditambahkan' : 'diubah'}: <b>${esc(String(p.bank ?? ''))} ${esc(String(p.masked ?? ''))}</b>.`,
        hold ? `Demi keamanan, payout ditahan sampai ${esc(hold)} WIB.` : '',
        'Bila bukan kamu yang mengubahnya, segera ganti kata sandi dan hubungi admin@viboxs.com. Tim VIBOXS tidak pernah meminta kata sandi atau kode OTP.'].filter(Boolean),
      cta: { label: 'Periksa rekening payout', url: `${STUDIO_ORIGIN}/settings/payout` },
    };
  }
  // Email akses EDU setelah order FULFILLED (berbayar: hanya setelah pembayaran diverifikasi server ke DOKU).
  if (r.topic === 'edu.access') {
    if (!/^EDU\d{6}-[A-F0-9]{8}$/.test(String(p.order_no ?? ''))) return null;
    const paid = r.template === 'edu_access_paid';
    const title = esc(String(p.title ?? 'Program VIBOXS EDU'));
    const amt = Number(p.amount ?? 0);
    return {
      brand: 'EDU',
      subject: paid ? `Pembayaran terverifikasi — ${String(p.title ?? 'Program VIBOXS EDU')}` : `Pendaftaran berhasil — ${String(p.title ?? 'Program VIBOXS EDU')}`,
      paras: [hello, paid ? `Pembayaran untuk <b>${title}</b> sudah kami terima dan terverifikasi. Akses Anda sudah aktif.` : `Pendaftaran Anda untuk <b>${title}</b> berhasil. Akses Anda sudah aktif.`,
        `Nomor order: <b>${esc(String(p.order_no))}</b>${paid && amt > 0 ? ` · Total dibayar: <b>Rp${esc(amt.toLocaleString('id-ID'))}</b>` : ''}`,
        p.type === 'ebook' || p.type === 'kit' ? 'Buka halaman akses untuk mengunduh materi Anda.' : 'Detail akses (tautan sesi, jadwal, dan materi) tersedia di halaman akses dan akan diperbarui bila ada perubahan.'],
      cta: { label: 'Buka Halaman Akses', url: await accessLink(p) },
      note: p.source === 'STUDIO_MEMBER' ? 'Masuk dengan akun VIBOXS Studio Anda untuk membuka halaman ini.' : 'Tautan ini bersifat pribadi dan berlaku 30 hari. Jangan teruskan email ini kepada orang lain.',
    };
  }
  return null;
}

function html(m: Mail) {
  const brand = m.brand === 'EDU' ? 'VIBOXS EDU' : 'VIBOXS Studio';
  const pre = esc(m.paras.slice(1).join(' ').replace(/<[^>]+>/g, '').replace(/&amp;/g, '&').slice(0, 140));
  const p = m.paras.map((x) => `<p style="margin:0 0 16px;font-size:15px;line-height:1.65;color:#1F2330">${x}</p>`).join('');
  const b = m.cta ? `<table role="presentation" cellpadding="0" cellspacing="0" style="margin:8px 0 24px"><tr><td style="border-radius:10px;background:#FF4A26"><a href="${esc(m.cta.url)}" style="display:inline-block;padding:13px 24px;font-size:15px;font-weight:700;color:#FFFFFF;text-decoration:none;border-radius:10px">${esc(m.cta.label)}</a></td></tr></table>
<p style="margin:0 0 16px;font-size:12px;line-height:1.6;color:#6B7080">Jika tombol tidak berfungsi, salin tautan berikut ke browser:<br><a href="${esc(m.cta.url)}" style="color:#6B7080;word-break:break-all">${esc(m.cta.url)}</a></p>` : '';
  const n = m.note ? `<p style="margin:0;padding:12px 14px;background:#F6F7F9;border-radius:8px;font-size:13px;line-height:1.6;color:#4A4F5C">${esc(m.note)}</p>` : '';
  return `<!doctype html><html lang="id"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light"><title>${esc(m.subject)}</title></head>
<body style="margin:0;padding:0;background:#F1F2F5;font-family:Arial,Helvetica,sans-serif">
<div style="display:none;max-height:0;overflow:hidden;opacity:0">${pre}</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#F1F2F5"><tr><td align="center" style="padding:32px 16px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px">
<tr><td style="background:#090B14;border-radius:14px 14px 0 0;padding:20px 28px"><span style="font-size:18px;font-weight:800;letter-spacing:.14em;color:#FFFFFF">VIBOXS</span><span style="font-size:13px;color:#FF4A26;font-weight:700;letter-spacing:.06em;margin-left:8px">${m.brand === 'EDU' ? 'EDU' : 'STUDIO'}</span></td></tr>
<tr><td style="background:#FFFFFF;padding:32px 28px 28px;border-radius:0 0 14px 14px">${p}${b}${n}</td></tr>
<tr><td style="padding:20px 8px 0;font-size:12px;line-height:1.6;color:#8A8F9C;text-align:center">Email ini dikirim otomatis oleh ${brand}. VIBOXS tidak pernah meminta password atau kode OTP melalui email, telepon, maupun WhatsApp.<br>Butuh bantuan? Balas email ini atau hubungi <a href="mailto:admin@viboxs.com" style="color:#8A8F9C">admin@viboxs.com</a>.<br>PT Ekosistem Pelosok Hub</td></tr>
</table></td></tr></table></body></html>`;
}
const plain = (x: string) => x.replace(/<[^>]+>/g, '').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&amp;/g, '&');
const text = (m: Mail) => [...m.paras.map(plain), m.cta ? `${m.cta.label}: ${m.cta.url}` : '', m.note ?? '',
  `—\n${m.brand === 'EDU' ? 'VIBOXS EDU' : 'VIBOXS Studio'} · PT Ekosistem Pelosok Hub · admin@viboxs.com\nVIBOXS tidak pernah meminta password atau kode OTP.`].filter(Boolean).join('\n\n');

Deno.serve(async (req) => {
  const origin = req.headers.get('origin');
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors(origin) });
  if (req.method !== 'POST') return json({ error: 'method' }, 405, origin);

  const host = Deno.env.get('SMTP_HOST'), user = Deno.env.get('SMTP_USER'), pass = Deno.env.get('SMTP_PASS');
  if (!host || !user || !pass) return json({ error: 'SMTP belum dikonfigurasi.' }, 503, origin);
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const { data, error } = await sb.rpc('st_outbox_claim', { p_limit: 10 });
  if (error) { console.error('claim', error.message); return json({ error: 'outbox' }, 500, origin); }
  const rows = (data ?? []) as Row[];
  if (!rows.length) return json({ processed: 0 }, 200, origin);

  const port = Number(Deno.env.get('SMTP_PORT') ?? 465);
  const t = nodemailer.createTransport({ host, port, secure: port === 465, auth: { user, pass } });
  let sent = 0, failed = 0;
  for (const r of rows) {
    let ok = false, err = '';
    try {
      const m = await render(r);
      if (!m) err = r.topic === 'invite.activation' ? 'TOKEN_EXPIRED: undangan kedaluwarsa atau sudah diganti — kirim ulang dari Commander' : `template tidak dikenal: ${r.template}`;
      else { await t.sendMail({ from: `${m.brand === 'EDU' ? 'VIBOXS EDU' : 'VIBOXS'} <${user}>`, to: r.recipient, replyTo: 'admin@viboxs.com', subject: m.subject, text: text(m), html: html(m) }); ok = true; }
    } catch (e) { err = String((e as Error)?.message ?? e).slice(0, 200); }
    await sb.rpc('st_outbox_done', { p_id: r.id, p_ok: ok, p_error: ok ? null : err });
    if (r.topic === 'edu.access') await sb.from('edu_orders').update({ access_email_status: ok ? 'sent_smtp' : `${r.attempts >= 5 || err.startsWith('template') ? 'failed' : 'retry'}: ${err.slice(0, 120)}` }).eq('id', r.aggregate_id);
    if (ok) sent++; else { failed++; console.error('outbox', r.id, r.template, err.startsWith('TOKEN_EXPIRED') ? 'TOKEN_EXPIRED' : err); }
  }
  return json({ processed: rows.length, sent, failed }, 200, origin);
});
