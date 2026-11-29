import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { ORIGIN } from '@viboxs/shared/ecosystem';
import { aiAssist } from '../../lib/edu';
import { useAction, useLoad } from '../../lib/hooks';
import { PROG_PATH, PROG_TYPE, fmtDate, isDigital } from '../../lib/labels';
import { rpc, type AiDiscovery, type LearnerProfile, type MyPath, type PathSummary } from '../../lib/sb';
import { Area, Badge, Btn, Card, Empty, I, Loaded, PageHead, useToast } from '../../ui/kit';
import { PathBanner } from './Discover';
import { GOALS, fetchCatalog, recommend, type EduProgram } from './rules';

type Draft = PathSummary & { source: 'ai' | 'rules' };

/** LRN-03 + v4 WP06: ringkasan dari 6 narasi → learner meninjau, mengedit, menyetujui. Hanya program EDU yang tayang. */
export default function Recommendations() {
  const toast = useToast();
  const s = useLoad(async () => {
    const [path, cat] = await Promise.all([rpc<MyPath>('st_my_path'), fetchCatalog()]);
    return { path, cat };
  });
  const [edit, setEdit] = useState<Draft | null>(null);
  const [aiErr, setAiErr] = useState('');
  const { busy, run } = useAction();
  const d = s.data;
  const meta = (d?.path.meta ?? {}) as Partial<LearnerProfile>;
  const rules = d && d.path.state === 'OK' ? recommend({ goal: meta.goal ?? null, level: meta.level ?? null, hours: meta.hours ?? null, interests: meta.interests ?? [], formats: meta.formats ?? [] } as LearnerProfile, d.cat) : [];

  useEffect(() => {
    if (!d || d.path.state !== 'OK') return setEdit(null);
    const a = d.path.ai_summary;
    if (d.path.summary) setEdit(null);
    else if (a) setEdit({ source: 'ai', summary: a.summary, goal: a.goal, current_gap: a.current_gap, recommended: a.recommended });
  }, [d]);

  const fromRules = (): Draft => ({ source: 'rules', goal: GOALS.find((g) => g[0] === meta.goal)?.[1] ?? '', current_gap: '',
    recommended: rules.slice(0, 3).map(({ p, reasons }) => ({ slug: p.slug, title: p.title, reason: reasons.join(' · ') })) });
  const genAi = () => run('ai', () => aiAssist<AiDiscovery & { summary?: string }>({ action: 'discovery_summary' }),
    (r) => { if (r) { setAiErr(''); setEdit({ source: 'ai', summary: r.summary, goal: r.goal, current_gap: r.current_gap, recommended: r.recommended }); } },
    (e) => { setAiErr(e); setEdit(fromRules()); });
  const confirm = () => run('ok', () => rpc('st_discovery_confirm', { p_version: d!.path.version, p_summary: edit }),
    () => { toast('Ringkasan disetujui. Rekomendasi diperbarui.'); setEdit(null); s.reload(); }, (e) => toast(e, 'err'));

  return (
    <div className="st-page-in">
      <PageHead eyebrow="Discover My Path · rekomendasi" title="Arah & program yang cocok" desc="Diurutkan dari katalog edu.viboxs.com yang sedang tayang. Pembelian tetap di EDU; membeli ≠ menyelesaikan ≠ kualifikasi profesional.">
        <Link to="/learn/discover" className="st-btn st-btn--ghost st-btn--sm"><I.refresh size={14} />Perbarui jawaban</Link>
      </PageHead>
      <Loaded state={s}>
        {({ path, cat }) => (
          <>
            <PathBanner d={path} />
            {path.state === 'DISCOVERY_REQUIRED' ? (
              <Empty title="Tulis Discover My Path dulu" icon={I.compass}><Link to="/learn/discover" className="st-btn st-btn--primary st-btn--sm">Mulai Discover My Path</Link></Empty>
            ) : path.state === 'PATH_REFRESH_REQUIRED' ? (
              <Empty title="Perbarui Discover My Path" icon={I.compass}>
                <p>Apa yang berubah dalam pekerjaan, kemampuan, atau tujuanmu minggu ini? Tulis pembaruan singkat agar rekomendasi berikutnya tetap relevan.</p>
                <span className="st-row"><Link to="/learn/discover" className="st-btn st-btn--primary st-btn--sm">Perbarui sekarang</Link><Link to="/learn/my" className="st-btn st-btn--ghost st-btn--sm">Buka My Learning</Link></span>
              </Empty>
            ) : (
              <>
                {path.summary && !edit && <Approved s={path.summary} at={path.confirmed_at!} version={path.version!} onEdit={() => setEdit({ source: path.summary!.source ?? 'ai', ...path.summary! })} />}
                {!path.summary && !edit && (
                  <section className="st-ai">
                    <span className="st-stack--tight"><b className="st-small">Ringkasan kebutuhan belajar</b><span className="st-small st-muted">AI merangkum enam jawabanmu (data pribadi disamarkan), memetakan celah kemampuan, lalu memilih hanya dari program yang tayang. Kamu meninjau dan menyetujui sebelum dipakai.</span></span>
                    <span className="st-row">
                      <Btn size="sm" kind="primary" busy={busy === 'ai'} onClick={genAi}><I.spark size={14} />Buat ringkasan AI</Btn>
                      <Btn size="sm" onClick={() => setEdit(fromRules())}>Pakai aturan saja</Btn>
                    </span>
                  </section>
                )}
                {edit && <Review e={edit} set={setEdit} aiErr={aiErr} model={edit.source === 'ai' ? path.ai_model : null} busy={busy === 'ok'} onConfirm={confirm} onCancel={() => setEdit(null)} cat={cat} />}
                <Card title="Semua yang cocok (aturan rules-v1)" desc={`Tujuan: ${GOALS.find((g) => g[0] === meta.goal)?.[1] ?? '—'} · ${cat.length} program tayang diperiksa. Tanpa AI; alasan bisa dibaca.`}>
                  {!rules.length ? (
                    <Empty title="Belum ada kelas yang sesuai" icon={I.book}>
                      <p>Kami tidak mengarang kelas. Coba ubah kategori minat, atau jelajahi kategori umum: {Object.values(PROG_PATH).join(' · ')}.</p>
                      <a href={`${ORIGIN.edu}/programs`} className="st-btn st-btn--ghost st-btn--sm">Lihat semua program EDU<I.ext size={14} /></a>
                    </Empty>
                  ) : <Recs list={rules} />}
                </Card>
              </>
            )}
          </>
        )}
      </Loaded>
    </div>
  );
}

function Approved({ s, at, version, onEdit }: { s: PathSummary; at: string; version: number; onEdit: () => void }) {
  return (
    <Card title="Ringkasan yang kamu setujui" desc={`Versi ${version} · disetujui ${fmtDate(at)} · sumber ${s.source === 'rules' ? 'aturan (tanpa AI)' : 'AI, ditinjau olehmu'}`}
      actions={<Btn size="sm" kind="quiet" onClick={onEdit}>Koreksi</Btn>}>
      <div className="st-stack--tight">
        {s.goal && <p className="st-small"><b>Arah:</b> {s.goal}</p>}
        {s.current_gap && <p className="st-small"><b>Yang perlu dikuatkan:</b> {s.current_gap}</p>}
        {s.recommended.length ? <ol className="st-reasons">{s.recommended.map((r) => <li key={r.slug}><I.check size={12} /><a href={`${ORIGIN.edu}/programs/${r.slug}`} target="_blank" rel="noopener noreferrer">{r.title}</a>{r.reason && ` — ${r.reason}`}</li>)}</ol>
          : <p className="st-small st-muted">Belum ada program yang sesuai. Kami tidak mengarang kelas.</p>}
      </div>
    </Card>
  );
}

function Review({ e, set, aiErr, model, busy, onConfirm, onCancel, cat }: { e: Draft; set: (d: Draft) => void; aiErr: string; model: string | null; busy: boolean; onConfirm: () => void; onCancel: () => void; cat: EduProgram[] }) {
  const live = new Set(cat.map((c) => c.slug));
  return (
    <Card title="Tinjau sebelum dipakai" desc={e.source === 'ai' ? `Ringkasan AI${model ? ` · ${model}` : ''} — dapat keliru. Ubah bagian yang kurang tepat, hapus program yang tidak relevan.` : 'Rekomendasi berbasis aturan (tanpa AI). Tulis arah dan celah dengan kata-katamu sendiri bila perlu.'}>
      {aiErr && <div className="st-alert st-alert--info">AI belum tersedia: {aiErr} Ditampilkan rekomendasi berbasis aturan — tidak ada program yang dikarang.</div>}
      {e.summary && <p className="st-small st-muted">{e.summary}</p>}
      <div className="st-form">
        <Area label="Arah belajar" value={e.goal} onChange={(v) => set({ ...e, goal: v })} rows={2} />
        <Area label="Yang perlu dikuatkan" value={e.current_gap} onChange={(v) => set({ ...e, current_gap: v })} rows={3} />
      </div>
      {e.recommended.length ? (
        <ol className="st-list">{e.recommended.filter((r) => live.has(r.slug)).map((r) => (
          <li key={r.slug}><span><b>{r.title}</b><small>{r.reason}{r.prerequisite ? ` · Prasyarat: ${r.prerequisite}` : ''}</small></span>
            <Btn size="sm" kind="quiet" onClick={() => set({ ...e, recommended: e.recommended.filter((x) => x.slug !== r.slug) })}><I.x size={14} />Hapus</Btn></li>
        ))}</ol>
      ) : <p className="st-small st-muted">Belum ada program yang sesuai dari katalog tayang.</p>}
      <div className="st-form__act"><Btn onClick={onCancel}>Batal</Btn><Btn kind="primary" busy={busy} onClick={onConfirm}><I.check size={16} />Setujui ringkasan</Btn></div>
    </Card>
  );
}

function Recs({ list }: { list: ReturnType<typeof recommend> }) {
  return (
    <div className="st-recs">
      {list.map(({ p, reasons, score }, i) => (
        <article key={p.slug} className="st-rec" style={{ ['--i' as string]: i }}>
          <div className="row-between"><span className="st-mono">{PROG_TYPE[p.type] ?? p.type} · {PROG_PATH[p.path] ?? p.path}</span><span className="st-match" style={{ ['--m' as string]: Math.min(1, score / 8) }}><i />cocok</span></div>
          <b className="st-rec__t">{p.title}</b>
          <p className="st-small st-muted st-clamp">{p.summary}</p>
          <ul className="st-reasons">{reasons.map((r) => <li key={r}><I.check size={12} />{r}</li>)}</ul>
          <div className="row-between">
            <span className="st-small">{p.date ?? (isDigital(p.type) ? 'Akses mandiri' : 'Tanggal menyusul')}{p.free && <Badge tone="ok">Gratis</Badge>}</span>
            <a href={`${ORIGIN.edu}/programs/${p.slug}`} target="_blank" rel="noopener noreferrer" className="st-btn st-btn--ghost st-btn--sm">Lihat di EDU<I.ext size={14} /></a>
          </div>
        </article>
      ))}
    </div>
  );
}
