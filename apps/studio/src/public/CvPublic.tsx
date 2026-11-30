import { useEffect, useState } from 'react';
import { Link, useParams } from 'react-router-dom';
import { applySeo } from '@viboxs/shared/seo';
import { STUDIO_ORIGIN } from '@viboxs/shared/ecosystem';
import { fmtDate } from '../lib/labels';
import { rpc } from '../lib/sb';
import { Badge, ThemeToggle } from '../ui/kit';

/* eslint-disable @typescript-eslint/no-explicit-any */
type Cv = Record<string, any>;
const MODE: Record<string, string> = { remote: 'Remote', hybrid: 'Hybrid', onsite: 'Di kantor', any: 'Fleksibel' };
const ym = (d?: string | null) => (d ? new Intl.DateTimeFormat('id-ID', { month: 'short', year: 'numeric', timeZone: 'Asia/Jakarta' }).format(new Date(d)) : '');

/** Isi CV terfilter (hanya field yang server izinkan). Dipakai halaman publik dan pratinjau pemilik. */
export function CvView({ cv, preview }: { cv: Cv; preview?: boolean }) {
  const slug = cv.slug as string | undefined;
  const meta = [cv.field, cv.location, cv.work_mode ? MODE[cv.work_mode] : null].filter(Boolean).join(' · ');
  return (
    <article className={`cvp cvp--${cv.template ?? 'core'}`}>
      <header className="cvp__head">
        <h1>{cv.full_name}</h1>
        {cv.headline && <p className="cvp__headline">{cv.headline}</p>}
        {meta && <p className="cvp__meta">{meta}</p>}
        {(cv.email || cv.phone || cv.links?.length > 0) && (
          <p className="cvp__meta">
            {[cv.email && <a key="e" href={`mailto:${cv.email}`}>{cv.email}</a>, cv.phone && <span key="p">{cv.phone}</span>,
              ...(cv.links ?? []).map((l: { label: string; url: string }) => <a key={l.url} href={l.url} target="_blank" rel="noopener nofollow">{l.label}</a>)]
              .filter(Boolean).reduce((a: JSX.Element[], x: JSX.Element, i: number) => (i ? [...a, <span key={`s${i}`} aria-hidden="true"> · </span>, x] : [x]), [])}
          </p>
        )}
      </header>
      {cv.summary && <section><h2>Ringkasan</h2><p>{cv.summary}</p></section>}
      {cv.edu_records?.length > 0 && (
        <section>
          <h2>VIBOXS Verified Learning Record</h2>
          <ul className="cvp__list">{cv.edu_records.map((r: Cv) => (
            <li key={r.id}>
              <b>{r.title}</b>
              <span>{r.detail} · {fmtDate(r.verified_at, false)}</span>
              {slug && !preview ? <Link to={`/p/${slug}/bukti/${r.id}`}><Badge tone="ok">Terverifikasi VIBOXS · lihat bukti</Badge></Link> : <Badge tone="ok">Terverifikasi VIBOXS</Badge>}
            </li>
          ))}</ul>
        </section>
      )}
      {cv.work?.length > 0 && (
        <section>
          <h2>Pengalaman kerja</h2>
          <ul className="cvp__list">{cv.work.map((w: Cv, i: number) => (
            <li key={i}><b>{w.title} · {w.org}</b><span>{ym(w.start_on) || '—'} – {w.end_on ? ym(w.end_on) : 'sekarang'}</span>{w.description && <p>{w.description}</p>}<small className="cvp__self">Dilaporkan sendiri</small></li>
          ))}</ul>
        </section>
      )}
      {cv.education?.length > 0 && (
        <section>
          <h2>Pendidikan</h2>
          <ul className="cvp__list">{cv.education.map((e: Cv, i: number) => (
            <li key={i}><b>{e.school}</b><span>{[e.degree, [e.start_year, e.end_year].filter(Boolean).join('–')].filter(Boolean).join(' · ')}</span><small className="cvp__self">Dilaporkan sendiri</small></li>
          ))}</ul>
        </section>
      )}
      {cv.certs?.length > 0 && (
        <section>
          <h2>Sertifikat</h2>
          <ul className="cvp__list">{cv.certs.map((c: Cv, i: number) => (
            <li key={i}><b>{c.url ? <a href={c.url} target="_blank" rel="noopener nofollow">{c.name}</a> : c.name}</b><span>{[c.issuer, c.year].filter(Boolean).join(' · ')}</span><small className="cvp__self">Dilaporkan sendiri</small></li>
          ))}</ul>
        </section>
      )}
      {cv.portfolio?.length > 0 && (
        <section>
          <h2>Portofolio</h2>
          <ul className="cvp__list">{cv.portfolio.map((p: Cv, i: number) => (
            <li key={i}><b>{p.url ? <a href={p.url} target="_blank" rel="noopener nofollow">{p.title}</a> : p.title}</b>{p.description && <p>{p.description}</p>}</li>
          ))}</ul>
        </section>
      )}
      {(cv.industries?.length > 0 || cv.languages?.length > 0) && (
        <section>
          <h2>Lainnya</h2>
          {cv.industries?.length > 0 && <p>Industri: {cv.industries.join(', ')}</p>}
          {cv.languages?.length > 0 && <p>Bahasa: {cv.languages.join(', ')}</p>}
        </section>
      )}
    </article>
  );
}

function Frame({ children }: { children: React.ReactNode }) {
  return (
    <div className="cvp-wrap">
      <nav className="cvp-bar"><a href={STUDIO_ORIGIN} className="cvp-bar__brand">VIBOXS <span>Studio</span></a><ThemeToggle /></nav>
      <main className="cvp-main">{children}</main>
      <footer className="cvp-foot">Halaman ini dipublikasikan pemiliknya dan bisa dicabut kapan saja. Riwayat kerja, pendidikan, dan sertifikat dilaporkan sendiri; hanya rekam berlabel “Terverifikasi VIBOXS” yang diperiksa VIBOXS.</footer>
    </div>
  );
}

function NotFound() {
  return <Frame><div className="cvp cvp--empty"><h1>Profil tidak ditemukan</h1><p>Halaman ini tidak ada, belum dipublikasikan, sudah dicabut pemiliknya, atau masa berlakunya habis.</p></div></Frame>;
}

/** /p/:slug — CV publik (v4 ADR-5). noindex kecuali profil aktif; dicabut/expired → 404 + noindex (V4-CV-005/013). */
export default function CvPublic() {
  const { slug = '', rid } = useParams();
  const [cv, setCv] = useState<Cv | null | undefined>(undefined);
  const [proof, setProof] = useState<Cv | null | undefined>(undefined);
  useEffect(() => {
    applySeo({ origin: STUDIO_ORIGIN, path: `/p/${slug}`, title: 'Profil profesional · VIBOXS', noindex: true });
    let off = false;
    rpc<Cv | null>('st_cv_public', { p_slug: slug }).then((d) => { if (!off) setCv(d); }).catch(() => !off && setCv(null));
    if (rid) rpc<Cv | null>('st_cv_proof', { p_slug: slug, p_record: rid }).then((d) => { if (!off) setProof(d); }).catch(() => !off && setProof(null));
    return () => { off = true; };
  }, [slug, rid]);
  useEffect(() => {
    if (cv && !rid) applySeo({ origin: STUDIO_ORIGIN, path: `/p/${cv.slug}`, title: `${cv.full_name}${cv.headline ? ` — ${cv.headline}` : ''} · VIBOXS`, description: cv.headline ?? undefined, noindex: false });
  }, [cv, rid]);

  if (cv === undefined || (rid && proof === undefined)) return <div className="st-boot"><span className="st-boot__orb" />Memuat profil…</div>;
  if (!cv) return <NotFound />;
  if (rid) {
    return (
      <Frame>
        <div className="cvp cvp--proof">
          {!proof ? <><h1>Bukti tidak ditemukan</h1><p>Rekam ini tidak ada atau tidak lagi ditampilkan pemiliknya.</p></> : (
            <>
              <Badge tone="ok">Terverifikasi VIBOXS</Badge>
              <h1>{proof.title}</h1>
              <dl className="st-kvs">
                <dt>Atas nama</dt><dd>{proof.full_name}</dd>
                <dt>Jenis</dt><dd>{proof.kind === 'attendance' ? 'Kehadiran sesi' : 'Asesmen lulus'}</dd>
                <dt>Keterangan</dt><dd>{proof.detail}</dd>
                <dt>Diverifikasi</dt><dd>{fmtDate(proof.verified_at, false)}</dd>
                <dt>Dicek ulang</dt><dd>{fmtDate(proof.checked_at)} langsung dari catatan VIBOXS</dd>
              </dl>
            </>
          )}
          <Link to={`/p/${slug}`}>← Kembali ke profil</Link>
        </div>
      </Frame>
    );
  }
  return (
    <Frame>
      <CvView cv={cv} />
      {cv.hiring_cta && <div className="cvp cvp--cta"><b>Perusahaan ingin merekrut?</b><p>Perusahaan terverifikasi dapat menemukan dan mengundang kandidat ini lewat VIBOXS Studio. Kontak hanya dibuka bila kandidat menerima undangan.</p><a className="st-btn st-btn--primary st-btn--sm" href={`${STUDIO_ORIGIN}/company`}>Masuk sebagai perusahaan</a></div>}
    </Frame>
  );
}
