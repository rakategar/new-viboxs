import { useState } from 'react';
import { Link } from 'react-router-dom';
import { callEdge } from '@viboxs/shared/backend';
import { STUDIO_ORIGIN } from '@viboxs/shared/ecosystem';
import { useAuth } from '../../lib/auth';
import { useAction, useLoad } from '../../lib/hooks';
import { CV_VIS, WORKPREF, fmtDate, rupiah } from '../../lib/labels';
import { sb, must, rpc, type CvProfile, type MyCv } from '../../lib/sb';
import { Area, Badge, Btn, Card, Check, Copy, Empty, I, Loaded, PageHead, Select, TagInput, Text, useToast } from '../../ui/kit';
import { CvView } from '../../public/CvPublic';

type Vis = 'private' | 'hiring' | 'public';
const VIS_OPTS = Object.entries(CV_VIS).map(([k, v]) => [k, v] as [Vis, string]);
const defVis = (k: string): Vis => (k === 'email' || k === 'phone' ? 'private' : 'public');
const BLANK = { full_name: '', headline: '', field: '', summary: '', location: '', work_mode: 'any', industries: [] as string[], languages: [] as string[],
  links: [] as { label: string; url: string }[], contact_email: '', contact_phone: '', field_visibility: {} as Record<string, Vis> };

const SECTIONS = {
  st_cv_work: { title: 'Pengalaman kerja', vis: 'work', fields: [['title', 'Jabatan'], ['org', 'Organisasi'], ['start_on', 'Mulai (YYYY-MM-DD)'], ['end_on', 'Selesai (kosongkan bila masih)'], ['description', 'Uraian singkat']] },
  st_cv_education: { title: 'Pendidikan', vis: 'education', fields: [['school', 'Sekolah / kampus'], ['degree', 'Jurusan / gelar'], ['start_year', 'Tahun masuk'], ['end_year', 'Tahun lulus']] },
  st_cv_certs: { title: 'Sertifikat', vis: 'certs', fields: [['name', 'Nama sertifikat'], ['issuer', 'Penerbit'], ['year', 'Tahun'], ['url', 'Tautan bukti (https)']] },
  st_cv_portfolio: { title: 'Portofolio', vis: 'portfolio', fields: [['title', 'Judul'], ['url', 'Tautan (https)'], ['description', 'Keterangan']] },
} as const;
type SecKey = keyof typeof SECTIONS;
type Row = Record<string, string | number | null> & { id: string };

/** Profil Profesional / CV (v4 WP09). Basic gratis; halaman publik + PDF butuh paket CV — checkout masih OFF. */
export default function CvPage() {
  const { me } = useAuth();
  const toast = useToast();
  const [f, setF] = useState<typeof BLANK | null>(null);
  const { busy, run } = useAction();
  const s = useLoad(async () => {
    const [p, cv, rows] = await Promise.all([
      must(sb.from('st_cv_profiles').select('*').eq('person_id', me!.profile.id).maybeSingle()) as Promise<CvProfile | null>,
      rpc<MyCv>('st_my_cv'),
      Promise.all((Object.keys(SECTIONS) as SecKey[]).map((t) => must(sb.from(t).select('*').eq('person_id', me!.profile.id).order('sort').order('created_at')) as Promise<Row[]>)),
    ]);
    setF(p ? { ...BLANK, ...Object.fromEntries(Object.entries(p).map(([k, v]) => [k, v ?? (BLANK as Record<string, unknown>)[k]])) } as typeof BLANK : { ...BLANK, full_name: me!.profile.display_name });
    return { p, cv, rows: Object.fromEntries((Object.keys(SECTIONS) as SecKey[]).map((t, i) => [t, rows[i]])) as Record<SecKey, Row[]> };
  });
  const set = <K extends keyof typeof BLANK>(k: K, v: (typeof BLANK)[K]) => setF((x) => ({ ...x!, [k]: v }));
  const vis = (k: string) => f?.field_visibility[k] ?? defVis(k);
  const setVis = (k: string, v: Vis) => setF((x) => ({ ...x!, field_visibility: { ...x!.field_visibility, [k]: v } }));
  const VisSel = ({ k, label }: { k: string; label: string }) => <Select label={`Visibilitas · ${label}`} value={vis(k)} onChange={(v) => setVis(k, v)} options={VIS_OPTS} />;

  const save = () => run('save', async () => {
    const { links, ...rest } = f!;
    await must(sb.from('st_cv_profiles').upsert({ person_id: me!.profile.id, ...rest, links: links.filter((l) => l.url.trim()) }));
  }, () => { toast('Profil disimpan.'); s.reload(); }, (e) => toast(e, 'err'));

  return (
    <div className="st-page-in">
      <PageHead eyebrow="EDU Learner" title="Profil Profesional / CV" desc="Profil dasar gratis dan privat. Kamu memilih per bagian siapa yang boleh melihat: hanya kamu, perusahaan terverifikasi (bila kamu opt-in di Karier), atau publik." />
      <Loaded state={s}>
        {(d) => f && (
          <>
            {d.cv.ranger_active && <div className="st-alert st-alert--warn">Kamu Ranger aktif: halaman CV tidak menampilkan ajakan rekrut dan profilmu tidak muncul di pencarian talenta perusahaan.</div>}
            <Card title="Identitas & ringkasan" actions={<Btn kind="primary" size="sm" busy={busy === 'save'} onClick={save}>Simpan</Btn>}>
              <div className="st-form">
                <Text label="Nama di CV" value={f.full_name} onChange={(v) => set('full_name', v)} hint="Selalu tampil bila CV dipublikasikan." />
                <Text label="Headline" value={f.headline} onChange={(v) => set('headline', v)} placeholder="mis. Admin operasional · otomasi laporan" hint="Selalu tampil bila CV dipublikasikan." />
                <Text label="Bidang" value={f.field} onChange={(v) => set('field', v)} placeholder="mis. Operasional, Pemasaran" />
                <Area label="Ringkasan" value={f.summary} onChange={(v) => set('summary', v)} rows={4} />
                <VisSel k="summary" label="ringkasan" />
                <Text label="Lokasi umum" value={f.location} onChange={(v) => set('location', v)} placeholder="Kota saja, bukan alamat" />
                <VisSel k="location" label="lokasi" />
                <Select label="Mode kerja" value={f.work_mode} onChange={(v) => set('work_mode', v)} options={Object.entries(WORKPREF)} />
                <VisSel k="work_mode" label="mode kerja" />
                <TagInput label="Industri" value={f.industries} onChange={(v) => set('industries', v)} hint="Pisahkan dengan koma." />
                <VisSel k="industries" label="industri" />
                <TagInput label="Bahasa" value={f.languages} onChange={(v) => set('languages', v)} hint="mis. Indonesia, Inggris (dasar)" />
                <VisSel k="languages" label="bahasa" />
              </div>
            </Card>

            <Card title="Kontak & tautan" desc="Kontak default Privat. Perusahaan tidak pernah menerima email/telepon dari profil — kontak dibuka lewat undangan rekrutmen yang kamu terima.">
              <div className="st-form">
                <Text label="Email kontak" value={f.contact_email} onChange={(v) => set('contact_email', v)} type="email" />
                <VisSel k="email" label="email" />
                <Text label="Telepon" value={f.contact_phone} onChange={(v) => set('contact_phone', v)} inputMode="tel" />
                <VisSel k="phone" label="telepon" />
                {[0, 1, 2].map((i) => (
                  <Text key={i} label={`Tautan profesional ${i + 1} (https)`} value={f.links[i]?.url ?? ''} placeholder="https://linkedin.com/in/…"
                    onChange={(v) => { const l = [...f.links]; l[i] = { label: (() => { try { return new URL(v).hostname.replace(/^www\./, ''); } catch { return 'Tautan'; } })(), url: v }; set('links', l); }} />
                ))}
                <VisSel k="links" label="tautan" />
                <div className="st-form__act"><Btn kind="primary" busy={busy === 'save'} onClick={save}>Simpan</Btn></div>
              </div>
            </Card>

            <Card title="VIBOXS Verified Learning Record" desc="Diturunkan otomatis dari program yang kamu miliki: kehadiran yang diverifikasi tim dan asesmen yang lulus. Tidak bisa diubah manual.">
              {!d.cv.edu_records.length ? <Empty title="Belum ada rekam terverifikasi" icon={I.star}>Ikuti program EDU dan selesaikan asesmennya. <Link to="/learn/catalog">Cari program</Link></Empty> : (
                <ul className="st-list">{d.cv.edu_records.map((r) => (
                  <li key={r.id}><span><b>{r.title}</b><small>{r.detail} · {fmtDate(r.verified_at, false)}</small></span><Badge tone="ok">Terverifikasi VIBOXS</Badge></li>
                ))}</ul>
              )}
              <div className="st-form"><VisSel k="edu_record" label="rekam EDU" /></div>
            </Card>

            {(Object.keys(SECTIONS) as SecKey[]).map((t) => (
              <Section key={t} table={t} rows={d.rows[t]} vis={<VisSel k={SECTIONS[t].vis} label={SECTIONS[t].title.toLowerCase()} />} onChange={s.reload} />
            ))}
            <p className="st-small st-muted">Visibilitas bagian di atas tersimpan saat kamu menekan Simpan pada kartu Identitas atau Kontak.</p>

            <Publish cv={d.cv} hasHeadline={(d.p?.headline ?? '').trim().length >= 3} onChange={s.reload} />
          </>
        )}
      </Loaded>
    </div>
  );
}

function Section({ table, rows, vis, onChange }: { table: SecKey; rows: Row[]; vis: JSX.Element; onChange: () => void }) {
  const toast = useToast();
  const cfg = SECTIONS[table];
  const [add, setAdd] = useState<Record<string, string> | null>(null);
  const { busy, run } = useAction();
  const selfReported = table !== 'st_cv_portfolio';
  const create = () => run('add', async () => {
    const row = Object.fromEntries(Object.entries(add!).map(([k, v]) => [k, v.trim() === '' ? null : v.trim()]));
    await must(sb.from(table).insert({ ...row, sort: rows.length }));
  }, () => { setAdd(null); onChange(); }, (e) => toast(e, 'err'));
  const remove = (id: string) => run(id, () => must(sb.from(table).delete().eq('id', id)), onChange, (e) => toast(e, 'err'));
  return (
    <Card title={cfg.title} desc={selfReported ? 'Dilaporkan sendiri — selalu ditampilkan tanpa label terverifikasi.' : undefined}
      actions={!add && <Btn size="sm" onClick={() => setAdd(Object.fromEntries(cfg.fields.map(([k]) => [k, ''])))}>Tambah</Btn>}>
      {!rows.length && !add ? <p className="st-muted st-small">Belum ada.</p> : (
        <ul className="st-list">{rows.map((r) => (
          <li key={r.id}>
            <span><b>{String(r[cfg.fields[0][0]] ?? '')}</b><small>{cfg.fields.slice(1).map(([k]) => r[k]).filter(Boolean).join(' · ')}</small></span>
            {selfReported && <Badge tone="muted">Dilaporkan sendiri</Badge>}
            <Btn size="sm" kind="quiet" busy={busy === r.id} onClick={() => remove(r.id)}>Hapus</Btn>
          </li>
        ))}</ul>
      )}
      {add && (
        <div className="st-form">
          {cfg.fields.map(([k, label]) => k === 'description'
            ? <Area key={k} label={label} value={add[k]} onChange={(v) => setAdd({ ...add, [k]: v })} rows={3} />
            : <Text key={k} label={label} value={add[k]} onChange={(v) => setAdd({ ...add, [k]: v })} />)}
          <div className="st-form__act"><Btn onClick={() => setAdd(null)}>Batal</Btn><Btn kind="primary" busy={busy === 'add'} onClick={create}>Simpan entri</Btn></div>
        </div>
      )}
      <div className="st-form">{vis}</div>
    </Card>
  );
}

function Publish({ cv, hasHeadline, onChange }: { cv: MyCv; hasHeadline: boolean; onChange: () => void }) {
  const { me } = useAuth();
  const toast = useToast();
  const pub = cv.publication;
  const ent = cv.entitlement;
  const [slug, setSlug] = useState(pub?.slug ?? me!.profile.display_name.toLowerCase().normalize('NFKD').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40));
  const [tpl, setTpl] = useState<'core' | 'premium'>(pub?.template ?? 'core');
  const [consent, setConsent] = useState(false);
  const [preview, setPreview] = useState<Record<string, unknown> | null>(null);
  const { busy, run } = useAction();
  const live = pub?.status === 'public';
  const url = pub ? `${STUDIO_ORIGIN}/p/${pub.slug}` : '';

  const showPreview = () => run('pv', () => rpc<Record<string, unknown>>('st_cv_preview'), (p) => setPreview(p ?? {}), (e) => toast(e, 'err'));
  const publish = () => run('pub', () => rpc<string>('st_cv_publish', { p_slug: slug, p_template: tpl, p_consent: consent }),
    () => { toast('Halaman CV publik aktif.'); setConsent(false); onChange(); }, (e) => toast(e, 'err'));
  const revoke = () => run('rev', () => rpc('st_cv_revoke'), () => { toast('Halaman CV dicabut. Tautan lama kini menampilkan "tidak ditemukan".'); onChange(); }, (e) => toast(e, 'err'));
  const pdf = () => run('pdf', async () => {
    const { data } = await sb.auth.getSession();
    const r = await callEdge<{ url?: string }>('cv-export', {}, data.session?.access_token, 60000);
    if (r.status !== 200 || !r.data.url) throw new Error(r.data.error || 'PDF gagal dibuat.');
    return r.data.url;
  }, (u) => { window.open(u, '_blank', 'noopener'); onChange(); }, (e) => toast(e, 'err'));

  return (
    <>
      <Card title="Halaman publik & PDF" desc="Halaman publik hanya menampilkan bagian berstatus Publik. Bisa dicabut kapan saja; tautan yang dicabut menampilkan 'tidak ditemukan' dan tidak diindeks mesin pencari."
        actions={live ? <Badge tone="ok">Publik</Badge> : pub?.status === 'revoked' ? <Badge tone="muted">Dicabut</Badge> : pub?.status === 'expired' ? <Badge tone="warn">Kedaluwarsa</Badge> : <Badge tone="muted">Belum dipublikasikan</Badge>}>
        <div className="st-stack">
          {ent ? (
            <p className="st-small">Paket <b>{ent.tier === 'premium' ? 'Premium' : 'Core'}</b> aktif sampai <b>{fmtDate(ent.expires_at, false)}</b>{ent.source === 'complimentary' ? ' (komplimen dari tim VIBOXS)' : ''}. Tidak ada perpanjangan otomatis — kamu akan diingatkan 30 dan 7 hari sebelum berakhir.</p>
          ) : (
            <div className="st-alert">
              <b>Profil & CV Premium — Segera hadir.</b> Halaman publik dan PDF ber-QR akan tersedia sebagai paket 12 bulan
              {cv.checkout.core_price_idr != null && <> (rencana harga: Core {rupiah(Number(cv.checkout.core_price_idr))}, Premium {rupiah(Number(cv.checkout.premium_price_idr))})</>}.
              Pembelian belum dibuka sampai biaya layanan final dikonfirmasi. Profil dasar di halaman ini tetap gratis.
            </div>
          )}
          {live && <div className="st-row"><a href={url} target="_blank" rel="noopener">{url}</a><Copy text={url} /></div>}
          {ent && (
            <div className="st-form">
              <Text label="Alamat halaman" value={slug} onChange={(v) => setSlug(v.toLowerCase())} hint={`${STUDIO_ORIGIN}/p/${slug || '…'} · huruf kecil, angka, tanda hubung. Alamat lama tetap dicadangkan untukmu.`} />
              <Select label="Template" value={tpl} onChange={setTpl} options={[['core', 'Core'], ['premium', ent.tier === 'premium' ? 'Premium' : 'Premium (butuh paket Premium)']]} />
              <div className="st-field st-field--wide">
                <Check checked={consent} onChange={setConsent} label="Saya sudah meninjau visibilitas per bagian dan setuju bagian berstatus Publik ditampilkan di internet." hint="Persetujuan dicatat. Cabut kapan saja." />
              </div>
              <div className="st-form__act">
                <Btn onClick={showPreview} busy={busy === 'pv'}>Pratinjau publik</Btn>
                <Btn kind="primary" busy={busy === 'pub'} disabled={!consent || !hasHeadline} onClick={publish}>{live ? 'Perbarui publikasi' : 'Publikasikan'}</Btn>
                {live && <Btn busy={busy === 'pdf'} onClick={pdf}><I.file size={14} />Unduh PDF ber-QR</Btn>}
                {live && <Btn kind="danger" busy={busy === 'rev'} onClick={revoke}>Cabut halaman</Btn>}
              </div>
              {!hasHeadline && <small className="st-muted">Simpan headline dulu sebelum mempublikasikan.</small>}
            </div>
          )}
          {!ent && <div><Btn onClick={showPreview} busy={busy === 'pv'}>Pratinjau template (tanpa publikasi)</Btn></div>}
        </div>
      </Card>
      {preview && (
        <Card title="Pratinjau — hanya bagian Publik" actions={<Btn size="sm" kind="quiet" onClick={() => setPreview(null)}>Tutup</Btn>}>
          {Object.keys(preview).length ? <CvView cv={preview} preview /> : <p className="st-muted st-small">Simpan profil dulu.</p>}
        </Card>
      )}
    </>
  );
}

