import { useEffect, useRef, useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { useAction, useLoad } from '../../lib/hooks';
import { fmtDate } from '../../lib/labels';
import { rpc, type MyPath, type Narrative } from '../../lib/sb';
import { Badge, Btn, Card, Chips, I, Loaded, PageHead, Select, useToast } from '../../ui/kit';
import { FORMATS, GOALS, HOURS, INTERESTS, LEVELS } from './rules';

/** Enam kolom naratif v4 §06.2 — urutan, label, dan alasan pertanyaan. */
export const FIELDS: { k: keyof Narrative; label: string; q: string; why: string; ph: string }[] = [
  { k: 'current_state', label: 'Kondisi saat ini', q: 'Apa pekerjaan, usaha, atau kegiatanmu sekarang?', why: 'Supaya rekomendasi berangkat dari pekerjaanmu yang nyata, bukan asumsi.', ph: 'mis. Admin operasional di distributor; tiap minggu merekap stok tiga cabang di Excel.' },
  { k: 'goal_1_3m', label: 'Tujuan 1–3 bulan', q: 'Apa hasil yang ingin kamu capai dalam 1–3 bulan?', why: 'Tujuan jangka pendek membantu memilih urutan program yang realistis.', ph: 'mis. Laporan stok mingguan selesai dalam 1 jam, bukan setengah hari.' },
  { k: 'obstacles', label: 'Hambatan', q: 'Hambatan spesifik apa yang kamu alami?', why: 'Hambatan menunjukkan celah kemampuan yang perlu diisi lebih dulu.', ph: 'mis. Format data tiap cabang berbeda; hasil ChatGPT belum konsisten.' },
  { k: 'skills_tools_examples', label: 'Kemampuan & tools', q: 'Kemampuan dan tools apa yang sudah kamu kuasai? Beri contoh.', why: 'Agar kami tidak menyarankan materi yang sudah kamu kuasai.', ph: 'mis. Excel pivot & VLOOKUP; pernah membuat template email dengan AI.' },
  { k: 'target_tasks', label: 'Tugas nyata yang ingin diselesaikan', q: 'Proyek atau tugas nyata apa yang ingin bisa kamu selesaikan?', why: 'Tugas nyata dipakai sebagai patokan apakah sebuah program relevan.', ph: 'mis. Dashboard stok harian dan ringkasan penjualan otomatis tiap Senin.' },
  { k: 'resources_time_budget_prefs', label: 'Waktu, biaya & preferensi', q: 'Berapa waktu, batas biaya, dan cara belajar yang kamu sukai?', why: 'Supaya rekomendasi sesuai waktu luang dan anggaranmu.', ph: 'mis. 3 jam/minggu, malam hari, praktik langsung, maksimal Rp200 ribu/bulan.' },
];
const EMPTY: Narrative = { current_state: '', goal_1_3m: '', obstacles: '', skills_tools_examples: '', target_tasks: '', resources_time_budget_prefs: '' };
type Meta = { goal?: string; level?: string; hours?: string; interests: string[]; formats: string[] };

/** Discover My Path (v4 WP06): refleksi tertulis mingguan, autosave, lanjut nanti. Bukan tes bakat, bukan diagnosis. */
export default function Discover() {
  const nav = useNavigate();
  const toast = useToast();
  const s = useLoad(() => rpc<MyPath>('st_my_path'));
  const [n, setN] = useState<Narrative>(EMPTY);
  const [m, setM] = useState<Meta>({ interests: [], formats: [] });
  const [saved, setSaved] = useState<string | null>(null);
  const [touched, setTouched] = useState(false);
  const [tried, setTried] = useState(false);
  const { busy, run } = useAction();
  const timer = useRef<number>();

  useEffect(() => {
    const d = s.data;
    if (!d) return;
    const src = d.draft?.data ?? d.narrative ?? {};
    setN({ ...EMPTY, ...src });
    const mm = (d.draft?.meta ?? d.meta ?? {}) as Partial<Meta>;
    setM({ goal: mm.goal ?? '', level: mm.level ?? '', hours: mm.hours ?? '', interests: mm.interests ?? [], formats: mm.formats ?? [] });
    setSaved(d.draft?.updated_at ?? null);
  }, [s.data]);

  // Autosave 1,5 detik setelah berhenti mengetik.
  useEffect(() => {
    if (!touched) return;
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => { rpc<string>('st_discovery_save_draft', { p_data: n, p_meta: m }).then(setSaved).catch(() => setSaved(null)); }, 1500);
    return () => window.clearTimeout(timer.current);
  }, [n, m, touched]);

  const pol = s.data?.policy;
  const min = (k: keyof Narrative) => (k === 'resources_time_budget_prefs' ? pol?.min_chars_resources ?? 40 : pol?.min_chars ?? 80);
  const okCount = FIELDS.filter((f) => n[f.k].trim().length >= min(f.k)).length;
  const set = (k: keyof Narrative, v: string) => { setTouched(true); setN((x) => ({ ...x, [k]: v })); };
  const setMeta = (p: Partial<Meta>) => { setTouched(true); setM((x) => ({ ...x, ...p })); };

  const later = () => run('later', () => rpc<string>('st_discovery_save_draft', { p_data: n, p_meta: m }), (at) => { setSaved(at ?? null); toast('Tersimpan. Lanjutkan kapan saja dari menu Discover My Path.'); nav('/workspace'); }, (e) => toast(e, 'err'));
  const submit = () => {
    setTried(true);
    if (okCount < FIELDS.length) { toast('Lengkapi kolom yang masih kurang. Isianmu tetap tersimpan.', 'err'); return; }
    run('submit', () => rpc<{ version: number; next_due_at: string }>('st_discovery_submit', { p_data: n, p_meta: m }),
      (r) => { toast(`Versi ${r?.version} tersimpan. Check-in berikutnya ${r ? fmtDate(r.next_due_at, false) : ''}.`); nav('/learn/recommendations'); }, (e) => toast(e, 'err'));
  };

  return (
    <div className="st-page-in st-narrow">
      <PageHead eyebrow="EDU Learner · Discover My Path" title="Tulis arah belajarmu"
        desc="Enam pertanyaan terbuka tentang pekerjaan, tujuan, dan hambatanmu. Bukan tes bakat, bukan diagnosis, bukan seleksi kerja. Diperbarui tiap 7 hari agar rekomendasi tetap relevan." />
      <Loaded state={s}>
        {(d) => (
          <>
            <PathBanner d={d} />
            <div className="st-dprog" role="progressbar" aria-valuemin={0} aria-valuemax={FIELDS.length} aria-valuenow={okCount} aria-label="Kolom yang sudah cukup">
              <span style={{ ['--p' as string]: okCount / FIELDS.length }} /><small>{okCount}/{FIELDS.length} kolom cukup{saved ? ` · draf tersimpan ${fmtDate(saved)}` : touched ? ' · menyimpan…' : ''}</small>
            </div>
            {FIELDS.map((f, i) => {
              const len = n[f.k].trim().length, need = min(f.k), short = len < need;
              return (
                <section key={f.k} className="st-dq">
                  <label htmlFor={`dq-${f.k}`} className="st-dq__q"><span className="st-mono">{i + 1}</span><b>{f.q}</b></label>
                  <small className="st-muted">Kenapa ditanya: {f.why}</small>
                  <textarea id={`dq-${f.k}`} rows={4} value={n[f.k]} placeholder={f.ph} maxLength={pol?.max_chars ?? 4000} aria-invalid={(tried && short) || undefined}
                    aria-describedby={`dq-${f.k}-c`} onChange={(e) => set(f.k, e.target.value)} />
                  <small id={`dq-${f.k}-c`} className={tried && short ? 'st-ferr' : 'st-hint'}>{short ? `${len}/${need} karakter minimum — ceritakan lebih konkret.` : `${len} karakter ✓`}</small>
                </section>
              );
            })}
            <Card title="Kategori (opsional)" desc="Hanya metadata untuk penyaringan. Tidak menggantikan jawaban tertulis di atas.">
              <div className="st-form">
                <Select label="Arah utama" value={m.goal ?? ''} onChange={(v) => setMeta({ goal: v })} options={[['', '—'], ...GOALS.map(([v, l]) => [v, l] as [string, string])]} />
                <Select label="Pengalaman" value={m.level ?? ''} onChange={(v) => setMeta({ level: v })} options={[['', '—'], ...LEVELS]} />
                <Select label="Waktu belajar" value={m.hours ?? ''} onChange={(v) => setMeta({ hours: v })} options={[['', '—'], ...HOURS]} />
                <Chips label="Minat" options={INTERESTS} value={m.interests} onChange={(v) => setMeta({ interests: v })} />
                <Chips label="Format favorit" options={FORMATS} value={m.formats} onChange={(v) => setMeta({ formats: v })} />
              </div>
            </Card>
            <div className="st-form__act">
              <Btn onClick={later} busy={busy === 'later'}><I.clock size={16} />Simpan & lanjut nanti</Btn>
              <Btn kind="primary" onClick={submit} busy={busy === 'submit'}>Kirim & perbarui rekomendasi<I.arrow size={16} /></Btn>
            </div>
            <p className="st-hint">Jawaban tersimpan berversi dan bisa kamu unduh di <Link to="/settings/privacy">Profil &amp; privasi</Link>. Email, nomor HP, dan tautan pribadi disamarkan sebelum dirangkum AI.</p>
          </>
        )}
      </Loaded>
    </div>
  );
}

/** Status check-in: jatuh tempo, terlambat, atau belum pernah diisi. */
export function PathBanner({ d }: { d: MyPath }) {
  if (d.state === 'DISCOVERY_REQUIRED') return <div className="st-alert st-alert--info">Isi Discover My Path sekali dulu untuk membuka rekomendasi personal. Program yang sudah kamu miliki tetap bisa diakses.</div>;
  if (d.state === 'PATH_REFRESH_REQUIRED') return (
    <div className="st-alert st-alert--warn"><b>Perbarui Discover My Path.</b> Check-in mingguan terlewat sejak {fmtDate(d.next_due_at!, false)}. Rekomendasi personal baru dan pengiriman asesmen berikutnya tertahan sampai kamu memperbarui. E-book, rekaman, dan webinar yang sudah kamu bayar tetap bisa diakses.</div>
  );
  return (
    <div className="row-between st-small">
      <span>Versi {d.version} · dikirim {fmtDate(d.submitted_at!, false)}</span>
      <Badge tone="ok">Check-in berikutnya {fmtDate(d.next_due_at!, false)}</Badge>
    </div>
  );
}
