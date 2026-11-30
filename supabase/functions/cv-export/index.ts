// Export PDF CV (v4 WP09, ADR-4) — pdf-lib deterministik + QR ke URL kanonik studio.viboxs.com/p/{slug}.
// POST /functions/v1/cv-export (JWT pemilik). Hanya field yang visibilitasnya 'public' (st_cv_compose) yang dirender (V4-CV-015).
// Idempoten per (orang, versi profil, template): retry mengembalikan file yang sama tanpa render ulang (V4-CV-014).
// Butuh paket Profil & CV aktif + halaman publik (st_cv_export_claim menolak bila tidak).
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
import { PDFDocument, StandardFonts, rgb, type PDFFont, type PDFPage } from 'npm:pdf-lib@1.17.1';
import QRCode from 'npm:qrcode@1.5.4';

const ORIGINS = ['https://studio.viboxs.com'];
const LOCAL = /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/;
const STUDIO = 'https://studio.viboxs.com';
const cors = (o: string | null) => ({
  'Access-Control-Allow-Origin': o && (ORIGINS.includes(o) || LOCAL.test(o)) ? o : ORIGINS[0],
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'content-type, authorization, apikey, x-client-info',
  'Vary': 'Origin',
});
const json = (b: unknown, s: number, o: string | null) => new Response(JSON.stringify(b), { status: s, headers: { ...cors(o), 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });

type Cv = Record<string, any>;
const WORK_MODE: Record<string, string> = { remote: 'Remote', hybrid: 'Hybrid', onsite: 'Di kantor', any: 'Fleksibel' };
// Font standar PDF hanya WinAnsi: ganti karakter di luar itu agar render tidak gagal.
const safe = (s: unknown) => String(s ?? '').replace(/[‘’]/g, "'").replace(/[“”]/g, '"').replace(/[–—]/g, '-').replace(/·/g, '-').replace(/[^\x20-\x7E -ÿ\n]/g, '');
const ym = (d?: string | null) => (d ? d.slice(0, 7) : '');

async function render(cv: Cv, slug: string, template: string): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  // Deterministik: metadata tetap, tanpa tanggal render.
  doc.setTitle(safe(`CV ${cv.full_name}`));
  doc.setProducer('VIBOXS Studio');
  doc.setCreator('VIBOXS Studio');
  doc.setCreationDate(new Date(cv.updated_at ?? 0));
  doc.setModificationDate(new Date(cv.updated_at ?? 0));
  const reg = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const accent = template === 'premium' ? rgb(1, 0.29, 0.15) : rgb(0.09, 0.09, 0.09);
  const muted = rgb(0.42, 0.42, 0.42);
  const W = 595.28, H = 841.89, M = 48;
  let page: PDFPage = doc.addPage([W, H]);
  let y = H - M;

  const wrap = (text: string, font: PDFFont, size: number, width: number) => {
    const out: string[] = [];
    for (const para of safe(text).split('\n')) {
      let line = '';
      for (const w of para.split(/\s+/)) {
        const t = line ? `${line} ${w}` : w;
        if (font.widthOfTextAtSize(t, size) > width && line) { out.push(line); line = w; } else line = t;
      }
      out.push(line);
    }
    return out;
  };
  const need = (h: number) => { if (y - h < M + 20) { page = doc.addPage([W, H]); y = H - M; } };
  const text = (s: string, o: { font?: PDFFont; size?: number; color?: ReturnType<typeof rgb>; x?: number; width?: number; gap?: number } = {}) => {
    const size = o.size ?? 10, font = o.font ?? reg, x = o.x ?? M, width = o.width ?? W - M * 2 - (x - M);
    for (const l of wrap(s, font, size, width)) { need(size + 4); page.drawText(l, { x, y: y - size, size, font, color: o.color ?? rgb(0.09, 0.09, 0.09) }); y -= size + (o.gap ?? 4); }
  };
  const section = (title: string) => {
    need(36); y -= 10;
    page.drawText(safe(title.toUpperCase()), { x: M, y: y - 9, size: 9, font: bold, color: accent });
    y -= 14; page.drawLine({ start: { x: M, y }, end: { x: W - M, y }, thickness: 0.6, color: rgb(0.85, 0.85, 0.85) }); y -= 8;
  };

  // QR ke URL kanonik (V4-CV-012) di pojok kanan atas.
  const url = `${STUDIO}/p/${slug}`;
  const qr = await QRCode.toBuffer(url, { type: 'png', margin: 1, width: 240, errorCorrectionLevel: 'M' });
  const qrImg = await doc.embedPng(qr);
  page.drawImage(qrImg, { x: W - M - 78, y: H - M - 78, width: 78, height: 78 });
  page.drawText('Pindai untuk versi terkini', { x: W - M - 78, y: H - M - 90, size: 6.5, font: reg, color: muted });

  const head = W - M * 2 - 96;
  text(cv.full_name ?? '', { font: bold, size: 20, width: head, gap: 6 });
  if (cv.headline) text(cv.headline, { size: 11.5, width: head, color: accent });
  const meta = [cv.field, cv.location, cv.work_mode ? WORK_MODE[cv.work_mode] : null].filter(Boolean).join('  |  ');
  if (meta) text(meta, { size: 9, color: muted, width: head });
  const contact = [cv.email, cv.phone].filter(Boolean).join('  |  ');
  if (contact) text(contact, { size: 9, color: muted, width: head });
  y = Math.min(y, H - M - 100);
  if (cv.summary) { section('Ringkasan'); text(cv.summary); }

  if (cv.edu_records?.length) {
    section('VIBOXS Verified Learning Record');
    for (const r of cv.edu_records) {
      text(r.title, { font: bold, size: 10, gap: 2 });
      text(`${r.detail} - diverifikasi ${String(r.verified_at).slice(0, 10)}`, { size: 8.5, color: muted, gap: 6 });
    }
    text(`Bukti tiap rekam dapat dicek di ${url}`, { size: 7.5, color: muted });
  }
  if (cv.work?.length) {
    section('Pengalaman kerja (dilaporkan sendiri)');
    for (const w of cv.work) {
      text(`${w.title} - ${w.org}`, { font: bold, size: 10, gap: 2 });
      text(`${ym(w.start_on) || '?'} s.d. ${ym(w.end_on) || 'sekarang'}`, { size: 8.5, color: muted, gap: 3 });
      if (w.description) text(w.description, { size: 9.5, gap: 6 });
    }
  }
  if (cv.education?.length) {
    section('Pendidikan (dilaporkan sendiri)');
    for (const e of cv.education) text(`${e.school}${e.degree ? ` - ${e.degree}` : ''}${e.end_year ? ` (${e.start_year ? `${e.start_year}-` : ''}${e.end_year})` : ''}`, { gap: 5 });
  }
  if (cv.certs?.length) {
    section('Sertifikat (dilaporkan sendiri)');
    for (const c of cv.certs) text(`${c.name}${c.issuer ? ` - ${c.issuer}` : ''}${c.year ? ` (${c.year})` : ''}`, { gap: 5 });
  }
  if (cv.portfolio?.length) {
    section('Portofolio');
    for (const p of cv.portfolio) { text(p.title, { font: bold, size: 10, gap: 2 }); if (p.url) text(p.url, { size: 8.5, color: muted, gap: 2 }); if (p.description) text(p.description, { size: 9.5, gap: 6 }); }
  }
  const extra = [cv.industries?.length ? `Industri: ${cv.industries.join(', ')}` : '', cv.languages?.length ? `Bahasa: ${cv.languages.join(', ')}` : ''].filter(Boolean);
  if (extra.length || cv.links?.length) {
    section('Lainnya');
    for (const e of extra) text(e, { gap: 4 });
    for (const l of cv.links ?? []) text(`${l.label ?? 'Tautan'}: ${l.url}`, { size: 9, gap: 4 });
  }

  for (const [i, p] of doc.getPages().entries()) {
    p.drawText(safe(`VIBOXS Studio - ${url} - versi profil ${cv.version} - hal ${i + 1}/${doc.getPageCount()}`), { x: M, y: 26, size: 7, font: reg, color: muted });
  }
  return await doc.save({ useObjectStreams: false });
}

Deno.serve(async (req) => {
  const origin = req.headers.get('origin');
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors(origin) });
  if (req.method !== 'POST') return json({ error: 'method' }, 405, origin);
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const jwt = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '');
  const { data: u } = jwt ? await sb.auth.getUser(jwt) : { data: { user: null } };
  const uid = u.user?.id;
  if (!uid) return json({ error: 'Masuk dulu.' }, 401, origin);

  const { data: claim, error } = await sb.rpc('st_cv_export_claim', { p_person: uid });
  if (error) return json({ error: error.message }, 403, origin);
  const c = claim as { export_id: string; status: string; pdf_path: string | null; version: number; template: string; slug: string; cv: Cv };
  let path = c.pdf_path;

  if (c.status !== 'ready' || !path) {
    path = `${uid}/cv-v${c.version}-${c.template}.pdf`;
    try {
      const bytes = await render(c.cv, c.slug, c.template);
      const up = await sb.storage.from('cv-exports').upload(path, bytes, { contentType: 'application/pdf', upsert: true });
      if (up.error) throw up.error;
      await sb.rpc('st_cv_export_done', { p_id: c.export_id, p_path: path, p_error: null });
    } catch (e) {
      await sb.rpc('st_cv_export_done', { p_id: c.export_id, p_path: null, p_error: String((e as Error).message ?? e).slice(0, 300) });
      return json({ error: 'PDF gagal dibuat. Coba lagi sebentar lagi.' }, 500, origin);
    }
  }
  const { data: signed } = await sb.storage.from('cv-exports').createSignedUrl(path, 600, { download: `CV-${c.slug}.pdf` });
  return json({ url: signed?.signedUrl, version: c.version, template: c.template }, 200, origin);
});
