import { useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { useAuth } from '../../lib/auth';
import { useAction, useLoad } from '../../lib/hooks';
import { ATTEMPT_STATUS, AVAIL, CONTRACT, HIRE_STAGE, HIRE_STATUS, STAR_CODE, STAR_LEVELS, WORKPREF, fmtDate, starLevel } from '../../lib/labels';
import { sb, must, rpc, type HiringRow, type MyPath, type ReportRow, type StarEvent, type Talent, type TokenRow, type VacancyBrief } from '../../lib/sb';
import { Area, Badge, Btn, Card, Dialog, Empty, I, KV, Loaded, PageHead, Select, StatusBadge, TagInput, Text, Toggle, useToast } from '../../ui/kit';
import Thread from '../Thread';

interface MyAsm { id: string; program_id: string; program_title: string; kind: 'webinar' | 'ebook'; title: string; pass_score: number; questions: number; attempt_status: string | null; score: number | null; feedback: string | null }

/** Assessment & Report (PRD §06.3–06.5): hanya asesmen yang dirilis reviewer untuk program yang Anda miliki. */
export function Report() {
  const toast = useToast();
  const [appeal, setAppeal] = useState<ReportRow | null>(null);
  const s = useLoad(async () => {
    const [list, attempts, path] = await Promise.all([rpc<MyAsm[]>('st_my_assessments'), rpc<ReportRow[]>('st_my_report'), rpc<MyPath>('st_my_path')]);
    return { list, attempts, path };
  });
  return (
    <div className="st-page-in">
      <PageHead eyebrow="EDU Learner" title="Asesmen & laporan" desc="Kompetensi dan Star Ranking dipisah. Skor esai selalu ditinjau manusia; hasil asesmen tidak otomatis menentukan kelayakan kerja atau Ranger." />
      <Loaded state={s}>
        {(d) => (
          <>
            {d.path.state === 'PATH_REFRESH_REQUIRED' && <div className="st-alert st-alert--warn"><b>Perbarui Discover My Path</b> sebelum mengirim asesmen berikutnya. Hasil yang sudah ada dan program yang kamu miliki tetap bisa diakses. <Link to="/learn/discover">Perbarui sekarang</Link></div>}
            <Card title="Asesmen tersedia">
              {!d.list.length ? <Empty title="Belum ada asesmen" icon={I.compass}>Asesmen muncul setelah program yang Anda ikuti punya summary kontributor dan soal yang sudah ditinjau reviewer.</Empty> : (
                <ul className="st-list">{d.list.map((a) => (
                  <li key={a.id}>
                    <span><b>{a.title}</b><small>{a.program_title} · {a.questions} soal · lulus ≥ {a.pass_score}{a.feedback ? ` · Umpan balik: ${a.feedback}` : ''}</small></span>
                    {a.attempt_status ? <span className="st-row"><StatusBadge map={ATTEMPT_STATUS} value={a.attempt_status} />{a.score != null && <b className="st-mono">{a.score}</b>}</span>
                      : <Link to={`/learn/assessments/${a.id}`} className="st-btn st-btn--primary st-btn--sm">Kerjakan</Link>}
                  </li>
                ))}</ul>
              )}
            </Card>
            <Card title="Verified Competency Report" desc="Materi, skor, umpan balik, versi asesmen, reviewer, dan langkah berikutnya. Hanya hasil berlabel Terverifikasi yang boleh dipakai sebagai referensi; ditampilkan ke perusahaan hanya bila kamu mengizinkannya di Karier.">
              {!d.attempts.length ? <p className="st-muted st-small">Belum ada hasil.</p> : (
                <ul className="st-report">{d.attempts.map((t) => (
                  <li key={t.id}>
                    <div className="row-between">
                      <span className="st-stack--tight"><b>{t.title}</b><small className="st-muted">{t.program_title} · {t.kind === 'ebook' ? 'esai e-book' : 'webinar'} · versi asesmen {t.assessment_version} · dikirim {fmtDate(t.created_at, false)}</small></span>
                      <span className="st-row">{t.verified ? <Badge tone="ok">Terverifikasi</Badge> : <StatusBadge map={ATTEMPT_STATUS} value={t.status} />}<b className="st-mono">{t.score ?? '—'}</b><small className="st-muted">/ lulus ≥ {t.pass_score}</small></span>
                    </div>
                    {t.status === 'NEEDS_REVIEW' ? <small className="st-muted">Jawabanmu sudah diterima dan sedang ditinjau. Hasil akan muncul setelah proses penilaian selesai.</small> : (
                      <dl className="st-kvs">
                        {t.mcq_total > 0 && <><dt>Pilihan ganda</dt><dd>{t.mcq_correct}/{t.mcq_total} benar (dinilai mesin)</dd></>}
                        {t.feedback && <><dt>Umpan balik</dt><dd>{t.feedback}</dd></>}
                        {t.next_step && <><dt>Langkah berikutnya</dt><dd>{t.next_step}</dd></>}
                        <dt>Ditinjau</dt><dd>{t.reviewed_at ? `${t.reviewer ?? 'Reviewer VIBOXS'} · ${fmtDate(t.reviewed_at, false)}` : 'Dinilai otomatis (pilihan ganda)'}{t.ai_model ? ` · saran AI ${t.ai_model}, keputusan reviewer` : ''}</dd>
                        {t.appeals > 0 && <><dt>Peninjauan ulang</dt><dd>{t.appeals}× diajukan · skor lama tetap tercatat</dd></>}
                      </dl>
                    )}
                    {!t.verified && t.status !== 'NEEDS_REVIEW' && <small className="st-muted">Belum terverifikasi — tidak ditampilkan sebagai kredensial.</small>}
                    {t.status !== 'NEEDS_REVIEW' && <span><Btn size="sm" kind="quiet" onClick={() => setAppeal(t)}>Ajukan peninjauan ulang</Btn></span>}
                  </li>
                ))}</ul>
              )}
            </Card>
          </>
        )}
      </Loaded>
      {appeal && <Appeal t={appeal} onClose={() => setAppeal(null)} onDone={() => { setAppeal(null); toast('Permintaan peninjauan ulang dikirim ke reviewer. Skor lama tetap tercatat.'); s.reload(); }} />}
    </div>
  );
}

function Appeal({ t, onClose, onDone }: { t: ReportRow; onClose: () => void; onDone: () => void }) {
  const toast = useToast();
  const [why, setWhy] = useState('');
  const { busy, run } = useAction();
  return (
    <Dialog open onClose={onClose} title="Ajukan peninjauan ulang">
      <div className="st-stack">
        <Area label="Alasan" value={why} onChange={setWhy} rows={4} hint="Jelaskan bagian mana yang menurut Anda keliru dinilai. Reviewer melihat jawaban, rubrik, dan riwayat skor." />
        <div className="st-dlg__foot"><Btn kind="primary" busy={busy === 'a'} onClick={() => run('a', () => rpc('st_appeal_attempt', { p_attempt: t.id, p_reason: why }), onDone, (e) => toast(e, 'err'))}>Kirim permintaan</Btn></div>
      </div>
    </Dialog>
  );
}

interface Paper { id: string; title: string; kind: string; pass_score: number; questions: { type: 'mcq' | 'essay'; prompt: string; options?: string[]; source: string }[] }

export function TakeAssessment() {
  const { id = '' } = useParams();
  const nav = useNavigate();
  const toast = useToast();
  const s = useLoad(() => rpc<Paper>('st_assessment_paper', { p_id: id }), [id]);
  const [ans, setAns] = useState<(number | string | null)[]>([]);
  const { busy, run } = useAction();
  const submit = (p: Paper) => run('s', async () => {
    const a = p.questions.map((q, i) => (q.type === 'mcq' ? (typeof ans[i] === 'number' ? ans[i] : null) : String(ans[i] ?? '').trim()));
    if (a.some((x) => x === null || x === '')) throw new Error('Jawab semua soal.');
    return rpc<{ status: string; score: number | null }>('st_submit_attempt', { p_id: p.id, p_answers: a });
  }, (r) => { toast(r?.status === 'NEEDS_REVIEW' ? 'Jawabanmu sudah diterima dan sedang ditinjau. Hasil akan muncul setelah proses penilaian selesai.' : `Skor Anda: ${r?.score}.`); nav('/learn/report'); }, (e) => toast(e, 'err'));
  return (
    <div className="st-page-in">
      <PageHead eyebrow="Asesmen" title={s.data?.title ?? 'Asesmen'}><Link to="/learn/report" className="st-btn st-btn--quiet st-btn--sm"><I.back size={14} />Kembali</Link></PageHead>
      <Loaded state={s}>
        {(p) => (
          <Card desc={`Lulus ≥ ${p.pass_score}. Jawaban dikirim sekali; banding tersedia setelah hasil keluar.`}>
            <ol className="st-qs">
              {p.questions.map((q, i) => (
                <li key={i} className="st-stack">
                  <b>{q.prompt}</b>
                  <small className="st-muted">Acuan: {q.source}</small>
                  {q.type === 'mcq' ? (
                    <div className="st-radios" role="radiogroup" aria-label={`Soal ${i + 1}`}>
                      {(q.options ?? []).map((o, k) => (
                        <label key={k} className={`st-radio ${ans[i] === k ? 'is-on' : ''}`}><input type="radio" name={`q${i}`} checked={ans[i] === k} onChange={() => { const n = [...ans]; n[i] = k; setAns(n); }} /><span className="st-radio__dot" aria-hidden="true">{ans[i] === k && <I.check size={14} />}</span><span>{o}</span></label>
                      ))}
                    </div>
                  ) : <Area label="Jawaban" value={String(ans[i] ?? '')} onChange={(v) => { const n = [...ans]; n[i] = v; setAns(n); }} rows={5} hint="Minimal 30 karakter. Dinilai reviewer dengan rubrik yang disetujui." />}
                </li>
              ))}
            </ol>
            <div className="st-row"><Btn kind="primary" busy={busy === 's'} onClick={() => submit(p)}>Kirim jawaban</Btn></div>
          </Card>
        )}
      </Loaded>
    </div>
  );
}

/** Star Ranking (v4 §06.4): bintang dengan permukaan cairan emas yang naik mengikuti progres dalam rentang level.
 *  Gelombang & glow mati saat prefers-reduced-motion. Streak check-in hanya penanda, tidak menambah Star. */
export function Stars() {
  const s = useLoad(async () => {
    const [ev, path] = await Promise.all([must(sb.from('st_star_events').select('*').order('created_at', { ascending: false })) as Promise<StarEvent[]>, rpc<MyPath>('st_my_path')]);
    return { ev, path };
  });
  const total = (s.data?.ev ?? []).reduce((a, e) => a + e.units, 0);
  const lv = starLevel(total);
  const y = 100 - lv.fill * 100;
  const STAR = 'M50 6l12.9 27.3 29.6 3.6-21.8 20.4 5.6 29.4L50 72.1 23.7 86.7l5.6-29.4L7.5 36.9l29.6-3.6z';
  return (
    <div className="st-page-in">
      <PageHead eyebrow="EDU Learner" title="Star Ranking" desc="Learning Engagement Rank — penanda keterlibatan belajar, bukan sertifikasi profesi dan bukan saldo token. Setiap aktivitas tercatat sekali; refund membalik progres." />
      <Card>
        <div className="st-star" role="img" aria-label={`${lv.name}: ${total} unit progres, ${Math.round(lv.fill * 100)} persen menuju ${lv.next ? 'level berikutnya' : 'puncak'}${lv.next ? `, ${lv.next - total} lagi` : ''}`}>
          <svg viewBox="0 0 100 100" width="140" height="140" aria-hidden="true" className="st-star__svg">
            <defs><clipPath id="st-star-clip"><path d={STAR} /></clipPath></defs>
            <path d={STAR} className="st-star__shell" />
            <g clipPath="url(#st-star-clip)">
              <g className="st-star__level" style={{ transform: `translateY(${y}px)` }}>
                <path className="st-star__wave st-star__wave--back" d="M0 4 Q12.5 0 25 4 T50 4 T75 4 T100 4 T125 4 T150 4 T175 4 T200 4 V120 H0 Z" />
                <path className="st-star__wave" d="M0 4 Q12.5 8 25 4 T50 4 T75 4 T100 4 T125 4 T150 4 T175 4 T200 4 V120 H0 Z" />
              </g>
            </g>
            <path d={STAR} className="st-star__glow" />
          </svg>
          <div className="st-stack--tight">
            <b className="st-big">{lv.name}</b>
            <span className="st-muted">{total} unit progres · {Math.round(lv.fill * 100)}%{lv.next ? ` · ${lv.next - total} lagi menuju level berikutnya` : ' · level tertinggi'}</span>
            <ol className="st-miles" aria-label="Milestone">{STAR_LEVELS.map(([n, a]) => <li key={n} className={total >= a ? 'is-on' : ''}><I.star size={12} />{n} <small>{a}+</small></li>)}</ol>
            {s.data && <span className="st-small">{s.data.path.state === 'OK' && s.data.path.streak_weeks > 0 ? <><b>{s.data.path.streak_weeks} minggu</b> check-in Discover My Path tepat waktu</> : <span className="st-muted">Streak check-in dimulai setelah kamu mengirim Discover My Path tepat waktu.</span>} <span className="st-muted">· streak tidak menambah Star</span></span>}
          </div>
        </div>
      </Card>
      <Card title="Riwayat">
        <Loaded state={s} empty={(d) => (d.ev.length ? null : <Empty title="Belum ada aktivitas" icon={I.star}>Progres bertambah dari pembelian e-book terverifikasi (+10), kehadiran webinar terverifikasi (+25), lulus asesmen webinar (+60), dan lulus esai e-book (+50). Pembelian tanpa asesmen hanya progres kecil, bukan nilai kompetensi.</Empty>)}>
          {(d) => <ul className="st-list">{d.ev.map((e) => <li key={e.id}><span><b>{STAR_CODE[e.code] ?? e.code}</b><small>{e.source_ref} · {fmtDate(e.created_at)}</small></span><b className="st-mono">{e.units > 0 ? `+${e.units}` : e.units}</b></li>)}</ul>}
        </Loaded>
      </Card>
    </div>
  );
}

/** Token Wallet: ledger transparan, penerbitan & penukaran OFF sampai sign-off Legal + Finance (TOK-019). */
export function Tokens() {
  const s = useLoad(async () => must(sb.from('st_token_ledger').select('*').order('created_at', { ascending: false })) as Promise<TokenRow[]>);
  return (
    <div className="st-page-in">
      <PageHead eyebrow="EDU Learner" title="Token Wallet" desc="1 token = manfaat potongan Rp10 pada transaksi yang memenuhi syarat. Bukan saldo uang: tidak bisa dicairkan, ditransfer, atau dibeli." />
      <div className="st-alert st-alert--info">Penukaran token belum tersedia. Saldo dan riwayat reward tetap dapat kamu lihat. Penerbitan dan penukaran menunggu persetujuan Legal &amp; Finance.</div>
      <Card title="Ledger">
        <Loaded state={s} empty={(d) => (d.length ? null : <Empty title="Belum ada token" icon={I.wallet}>Belum ada kampanye reward yang disetujui.</Empty>)}>
          {(d) => <ul className="st-list">{d.map((t) => <li key={t.id}><span><b>{t.source}</b><small>{t.state} · {fmtDate(t.created_at)}{t.expires_at ? ` · kedaluwarsa ${fmtDate(t.expires_at, false)}` : ''}</small></span><b className="st-mono">{t.delta}</b></li>)}</ul>}
        </Loaded>
      </Card>
    </div>
  );
}

const BLANK: Omit<Talent, 'person_id' | 'opted_in_at'> = { opt_in: false, alias: '', headline: '', skills: [], availability: 'now', work_pref: 'any', portfolio_url: '', show_star: false, show_assessments: false };

/** Career & Opportunities: opt-in eksplisit (default OFF), bisa dicabut kapan saja; kontak tidak dibagikan sebelum Anda menerima undangan. */
export function Career() {
  const { me } = useAuth();
  const toast = useToast();
  const [f, setF] = useState<typeof BLANK | null>(null);
  const [thread, setThread] = useState<HiringRow | null>(null);
  const { busy, run } = useAction();
  const s = useLoad(async () => {
    const [t, inv] = await Promise.all([
      must(sb.from('st_talent_profiles').select('*').eq('person_id', me!.profile.id).maybeSingle()) as Promise<Talent | null>,
      rpc<HiringRow[]>('st_hiring_list'),
    ]);
    setF(t ? { ...BLANK, ...t, alias: t.alias ?? '', headline: t.headline ?? '', portfolio_url: t.portfolio_url ?? '' } : { ...BLANK, alias: me!.profile.display_name });
    return { t, inv: inv.filter((x) => x.side === 'candidate') };
  });
  const save = (optIn: boolean) => run(optIn ? 'in' : 'save', async () => {
    const row = { person_id: me!.profile.id, ...f!, opt_in: optIn, consent_version: 'talent-consent-draft-2026-11' };
    await must(sb.from('st_talent_profiles').upsert(row));
  }, () => { toast(optIn ? 'Profil kini dapat ditemukan perusahaan terverifikasi.' : 'Disimpan. Profil tidak terlihat perusahaan.'); s.reload(); }, (e) => toast(e, 'err'));
  const respond = (id: string, d: string) => run(id + d, () => rpc('st_hiring_respond', { p_invite: id, p_decision: d }), () => { toast('Keputusan tercatat.'); s.reload(); }, (e) => toast(e, 'err'));
  const set = <K extends keyof typeof BLANK>(k: K, v: (typeof BLANK)[K]) => setF((x) => ({ ...x!, [k]: v }));

  return (
    <div className="st-page-in">
      <PageHead eyebrow="EDU Learner" title="Karier & peluang" desc="Opsional. VIBOXS tidak menjamin perekrutan; keputusan kerja sepenuhnya antara Anda dan perusahaan." />
      <Loaded state={s}>
        {(d) => (
          <>
            <Card title="Profil kandidat" desc={d.t?.opt_in ? 'Aktif — terlihat oleh perusahaan terverifikasi (tanpa email/telepon).' : 'Profilmu tidak ditampilkan kepada perusahaan. Kamu bisa mengubah pilihan ini di sini kapan saja.'}
              actions={d.t?.opt_in ? <Badge tone="ok">Opt-in aktif</Badge> : <Badge tone="muted">Tidak terlihat</Badge>}>
              {f && (
                <div className="st-form">
                  <Text label="Nama tampilan / alias" value={f.alias} onChange={(v) => set('alias', v)} />
                  <Text label="Headline" value={f.headline} onChange={(v) => set('headline', v)} placeholder="mis. Admin operasional · siap belajar otomasi" />
                  <TagInput label="Keahlian" value={f.skills} onChange={(v) => set('skills', v)} hint="Pisahkan dengan koma." />
                  <Select label="Ketersediaan" value={(f.availability ?? 'now') as string} onChange={(v) => set('availability', v)} options={Object.entries(AVAIL)} />
                  <Select label="Preferensi kerja" value={(f.work_pref ?? 'any') as string} onChange={(v) => set('work_pref', v)} options={Object.entries(WORKPREF)} />
                  <Text label="Portofolio (https)" value={f.portfolio_url} onChange={(v) => set('portfolio_url', v)} />
                  <div className="st-field st-field--wide st-stack--tight">
                    <Toggle label="Tampilkan label Star Ranking" checked={f.show_star} onChange={(v) => set('show_star', v)} hint="Hanya label level, bukan riwayat." />
                    <Toggle label="Tampilkan jumlah asesmen lulus" checked={f.show_assessments} onChange={(v) => set('show_assessments', v)} hint="Esai mentah, transaksi, dan token tidak pernah dibagikan." />
                  </div>
                  <div className="st-form__act">
                    <Btn onClick={() => save(d.t?.opt_in ?? false)} busy={busy === 'save'}>Simpan</Btn>
                    {d.t?.opt_in ? <Btn kind="danger" onClick={() => save(false)} busy={busy === 'save'}>Cabut opt-in</Btn>
                      : <Btn kind="primary" onClick={() => save(true)} busy={busy === 'in'}>Izinkan perusahaan menemukan saya</Btn>}
                  </div>
                </div>
              )}
            </Card>
            <Card title="Undangan rekrutmen">
              {!d.inv.length ? <p className="st-muted st-small">Belum ada undangan.</p> : (
                <ul className="st-list">{d.inv.map((h) => (
                  <li key={h.id}>
                    <span><b>{h.vacancy_title} · {h.company}</b><small>{h.message}</small>{h.interview_at && <small>Interview {fmtDate(h.interview_at)}{h.interview_url ? ` · ${h.interview_url}` : ''}</small>}<VacancyLine invite={h.id} /></span>
                    <StatusBadge map={HIRE_STATUS} value={h.status} />
                    {h.stage && <Badge tone="violet">{HIRE_STAGE.find((x) => x[0] === h.stage)?.[1]}</Badge>}
                    {h.status === 'SENT' && <span className="st-row">
                      <Btn size="sm" kind="primary" busy={busy === h.id + 'ACCEPTED'} onClick={() => respond(h.id, 'ACCEPTED')}>Terima</Btn>
                      <Btn size="sm" busy={busy === h.id + 'DECLINED'} onClick={() => respond(h.id, 'DECLINED')}>Tolak</Btn>
                      <Btn size="sm" kind="quiet" busy={busy === h.id + 'BLOCKED'} onClick={() => respond(h.id, 'BLOCKED')}>Blokir</Btn></span>}
                    {h.status === 'ACCEPTED' && <span className="st-row"><Btn size="sm" onClick={() => setThread(h)}><I.chat size={14} />Pesan</Btn><Btn size="sm" kind="quiet" busy={busy === h.id + 'WITHDRAWN'} onClick={() => respond(h.id, 'WITHDRAWN')}>Tarik diri</Btn></span>}
                  </li>
                ))}</ul>
              )}
            </Card>
            <Card title="Jalur Ranger">
              <p className="st-small st-muted">Ranger baru dipilih dari EDU Learner lewat seleksi Commander. Saat Anda menjadi Ranger aktif, profil kandidat otomatis disembunyikan dari perusahaan.</p>
              <Link to="/learn/apply" className="st-btn st-btn--ghost st-btn--sm">Ajukan jalur profesional</Link>
            </Card>
          </>
        )}
      </Loaded>
      {thread && (
        <Dialog open onClose={() => setThread(null)} title={`${thread.vacancy_title} · ${thread.company}`} wide>
          <KV rows={[['Tahap', HIRE_STAGE.find((x) => x[0] === thread.stage)?.[1] ?? '—'], ['Interview', thread.interview_at ? fmtDate(thread.interview_at) : 'Belum dijadwalkan']]} />
          <Thread type="hiring" threadId={thread.id} />
        </Dialog>
      )}
    </div>
  );
}


/** Ringkasan lowongan dari undangan (tanpa kontak HR internal; kompensasi hanya bila perusahaan memilih menampilkannya). */
function VacancyLine({ invite }: { invite: string }) {
  const v = useLoad(() => rpc<VacancyBrief | null>('st_hiring_vacancy', { p_invite: invite }), [invite]);
  if (!v.data) return null;
  const x = v.data;
  return <small className="st-muted">{[WORKPREF[x.work_mode], CONTRACT[x.contract_type], x.location, x.comp_range, x.skills?.length ? x.skills.join(', ') : null].filter(Boolean).join(' · ')}{x.process ? ` — Proses: ${x.process}` : ''}</small>;
}
