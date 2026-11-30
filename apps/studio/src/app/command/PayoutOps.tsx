import { useState } from 'react';
import { callEdge } from '@viboxs/shared/backend';
import { useAction, useLoad } from '../../lib/hooks';
import { fmtDate, rupiah } from '../../lib/labels';
import { must, rpc, sb, sendOutbox, type BeneficiaryAdmin, type Payout, type PayoutGate } from '../../lib/sb';
import { Area, Badge, Btn, Card, Dialog, Empty, I, KV, Loaded, Select, Text, useToast } from '../../ui/kit';

/* v4 WP07 — antrean payout (dual control + 7 gate), rekening penerima, dan pengaturan provider Midtrans Iris. */

export const PO_STATUS: Record<Payout['status'], [string, 'ok' | 'warn' | 'danger' | 'gold' | 'violet' | 'muted']> = {
  QUEUED: ['Antre', 'gold'], PAYOUT_PROCESSING: ['Diproses provider', 'violet'], PAID: ['PAID', 'ok'], PAYOUT_FAILED: ['Gagal', 'danger'],
  MANUAL_PROCESSING: ['Manual Processing', 'warn'], CANCELLED: ['Dibatalkan', 'muted'],
};
const VERIFY: Record<string, [string, 'ok' | 'warn' | 'danger' | 'gold']> = { verified: ['Terverifikasi', 'ok'], pending: ['Perlu verifikasi', 'gold'], failed: ['Tidak valid', 'danger'], unverified: ['Belum diverifikasi', 'warn'] };
const token = async () => (await sb.auth.getSession()).data.session?.access_token;

type Row = Payout & { name: string; label: string };

export function PayoutQueue() {
  const toast = useToast();
  const [sel, setSel] = useState<Row | null>(null);
  const s = useLoad(async () => {
    const [po, pb, pr] = await Promise.all([
      must(sb.from('st_payouts').select('*').order('created_at', { ascending: false }).limit(200)) as Promise<Payout[]>,
      must(sb.from('st_payables').select('id, label')) as Promise<{ id: string; label: string }[]>,
      must(sb.from('st_profiles').select('id, display_name, email')) as Promise<{ id: string; display_name: string; email: string }[]>,
    ]);
    return po.map((x) => ({ ...x, label: pb.find((y) => y.id === x.payable_id)?.label ?? '—', name: pr.find((y) => y.id === x.person_id)?.display_name || pr.find((y) => y.id === x.person_id)?.email || '—' }));
  });
  const { busy, run } = useAction();
  const dispatch = () => run('run', async () => {
    const r = await callEdge<{ sent?: number; failed?: number; polled?: number; skipped?: string }>('payout-dispatch', { action: 'run' }, await token());
    return r.data;
  }, (d) => { toast(d?.skipped ? (d.skipped === 'flag_off' ? 'Payout otomatis OFF — tidak ada yang dikirim.' : 'Secret provider belum terpasang.') : `Dikirim ${d?.sent ?? 0}, gagal ${d?.failed ?? 0}, dicek ${d?.polled ?? 0}.`); s.reload(); }, (e) => toast(e, 'err'));
  return (
    <Card title="Antrean payout" desc="Commander mengajukan → Finance (orang lain) menyetujui → 7 gate server. Gagal satu gate = Manual Processing. PAID hanya dari konfirmasi provider atau transfer manual berbukti."
      actions={<Btn size="sm" onClick={dispatch} busy={busy === 'run'}><I.refresh size={14} />Jalankan dispatcher</Btn>}>
      <Loaded state={s} empty={(d) => (d.length ? null : <Empty title="Belum ada payout" icon={I.wallet}>Ajukan dari tab Payable → payable disetujui → “Ajukan payout”.</Empty>)}>
        {(d) => (
          <div className="st-table">
            <div className="st-tr st-tr--h"><span>Penerima · payable</span><span>Nominal</span><span>Status</span><span>Finance</span><span /></div>
            {d.map((x, i) => (
              <div key={x.id} className="st-tr" style={{ ['--i' as string]: i }}>
                <span><b>{x.name}</b><small>{x.label} · {x.idem_key}{x.frozen ? ' · FREEZE' : ''}</small></span>
                <span className="st-mono">{rupiah(x.amount)}</span>
                <span><Badge tone={PO_STATUS[x.status][1]}>{PO_STATUS[x.status][0]}</Badge></span>
                <span className="st-small">{x.approved_by_finance ? 'Disetujui' : x.status === 'QUEUED' ? 'Menunggu' : '—'}</span>
                <span><Btn size="sm" kind="quiet" onClick={() => setSel(x)}>Detail</Btn></span>
              </div>
            ))}
          </div>
        )}
      </Loaded>
      {sel && <PayoutDialog p={sel} onClose={() => setSel(null)} onDone={(m) => { toast(m); setSel(null); s.reload(); }} />}
    </Card>
  );
}

function PayoutDialog({ p, onClose, onDone }: { p: Row; onClose: () => void; onDone: (m: string) => void }) {
  const toast = useToast();
  const g = useLoad(() => rpc<PayoutGate[]>('st_payout_gate', { p_id: p.id }));
  const [note, setNote] = useState('');
  const [ref, setRef] = useState('');
  const [date, setDate] = useState(new Date().toISOString().slice(0, 10));
  const [file, setFile] = useState<File | null>(null);
  const { busy, run } = useAction();
  const fin = (ok: boolean) => run(ok ? 'fa' : 'fr', () => rpc<string>('st_payout_finance_decide', { p_id: p.id, p_approve: ok, p_note: note || null }),
    (st) => onDone(st === 'QUEUED' ? 'Disetujui Finance — semua gate lolos, menunggu dispatcher.' : st === 'MANUAL_PROCESSING' ? 'Disetujui, tetapi ada gate yang belum lolos → Manual Processing.' : 'Payout ditolak.'), (e) => toast(e, 'err'));
  const manual = () => run('m', () => rpc('st_payout_mark_manual', { p_id: p.id, p_reason: note }), () => onDone('Dialihkan ke Manual Processing.'), (e) => toast(e, 'err'));
  const cancel = () => run('c', () => rpc('st_payout_cancel', { p_id: p.id, p_reason: note }), () => onDone('Payout dibatalkan.'), (e) => toast(e, 'err'));
  const settle = () => run('s', async () => {
    if (!file) throw new Error('Lampirkan bukti transfer bank.');
    const up = await uploadProof(p.payable_id, file);
    const st = await rpc<string>('st_payout_manual_settle', { p_id: p.id, p_reference: ref, p_paid_at: date, p_method: 'bank_transfer', p_proof_path: up.path, p_proof_sha256: up.hash });
    void sendOutbox();
    return st;
  }, () => onDone('Transfer manual tercatat dengan bukti. Penerima diberi tahu tanpa lampiran.'), (e) => toast(e, 'err'));
  return (
    <Dialog open onClose={onClose} title={`Payout ${p.idem_key}`} wide>
      <div className="st-stack">
        <KV rows={[['Penerima', p.name], ['Payable', p.label], ['Nominal', rupiah(p.amount)], ['Status', <Badge key="s" tone={PO_STATUS[p.status][1]}>{PO_STATUS[p.status][0]}</Badge>],
          ['Provider', `${p.provider}${p.provider_ref ? ` · ${p.provider_ref}` : ''}${p.provider_status ? ` (${p.provider_status})` : ''}`], ['Percobaan', String(p.attempts)],
          ['Diajukan', fmtDate(p.created_at)], ['Disetujui Finance', p.finance_approved_at ? fmtDate(p.finance_approved_at) : '—']]} />
        {p.frozen && <div className="st-alert st-alert--danger"><b>FREEZE.</b> {p.last_error} Cek dashboard Iris & mutasi rekening sebelum tindakan apa pun.</div>}
        {p.manual_reason && <div className="st-alert st-alert--warn"><b>Manual Processing:</b> {p.manual_reason}</div>}
        {p.last_error && !p.frozen && <div className="st-alert st-alert--info">{p.last_error}</div>}
        <Loaded state={g}>
          {(gs) => <ul className="st-reasons">{gs.map((x) => <li key={x.gate}>{x.ok ? <I.check size={12} /> : <I.x size={12} />}<span className={x.ok ? '' : 'st-ferr'}>{x.label}{x.note ? ` — ${x.note}` : ''}</span></li>)}</ul>}
        </Loaded>
        {(p.status === 'QUEUED' || p.status === 'MANUAL_PROCESSING') && <Area label="Catatan / alasan" value={note} onChange={setNote} rows={2} />}
        {p.status === 'QUEUED' && !p.approved_by_finance && (
          <div className="st-dlg__foot"><Btn kind="danger" onClick={() => fin(false)} busy={busy === 'fr'}>Tolak (Finance)</Btn><Btn onClick={manual} busy={busy === 'm'}>Proses manual</Btn><Btn kind="primary" onClick={() => fin(true)} busy={busy === 'fa'}><I.check size={16} />Setujui sebagai Finance</Btn></div>
        )}
        {(p.status === 'MANUAL_PROCESSING' || p.status === 'PAYOUT_FAILED') && !p.frozen && (
          <div className="st-form">
            <Text label="Referensi transfer bank" value={ref} onChange={setRef} />
            <Text label="Tanggal transfer" type="date" value={date} onChange={setDate} />
            <div className="st-field"><label htmlFor="mp">Bukti transfer (wajib, gambar/PDF ≤5 MB)</label><input id="mp" type="file" accept="image/png,image/jpeg,image/webp,application/pdf" onChange={(e) => setFile(e.target.files?.[0] ?? null)} /></div>
            <div className="st-form__act">{p.status === 'MANUAL_PROCESSING' && <Btn onClick={cancel} busy={busy === 'c'}>Batalkan</Btn>}<Btn kind="primary" onClick={settle} busy={busy === 's'}>Catat transfer manual</Btn></div>
          </div>
        )}
      </div>
    </Dialog>
  );
}

export function Beneficiaries() {
  const toast = useToast();
  const s = useLoad(() => rpc<BeneficiaryAdmin[]>('st_beneficiaries_admin'));
  const [sel, setSel] = useState<BeneficiaryAdmin | null>(null);
  return (
    <Card title="Rekening penerima" desc="Nomor rekening tersamar. Buka nomor lengkap hanya dengan MFA (aal2) + alasan; setiap pembukaan diaudit.">
      <Loaded state={s} empty={(d) => (d.length ? null : <Empty title="Belum ada rekening" icon={I.lock}>Ranger & Kontributor mengisi di Pengaturan → Rekening & payout.</Empty>)}>
        {(d) => (
          <div className="st-table">
            <div className="st-tr st-tr--h"><span>Penerima</span><span>Bank</span><span>Status</span><span>Diubah</span><span /></div>
            {d.map((x) => (
              <div key={x.id} className="st-tr">
                <span><b>{x.name}</b><small>a.n. {x.holder_name}{x.provider_account_name ? ` · bank: ${x.provider_account_name}` : ''}{x.shared_with ? ` · ⚠ dipakai ${x.shared_with} akun lain` : ''}</small></span>
                <span className="st-mono">{x.bank_name} {x.account_masked}</span>
                <span><Badge tone={VERIFY[x.verify_status]?.[1] ?? 'warn'}>{VERIFY[x.verify_status]?.[0] ?? x.verify_status}</Badge></span>
                <span className="st-small">{fmtDate(x.changed_at, false)}{x.hold_until ? ' · ditahan' : ''}</span>
                <span><Btn size="sm" kind="quiet" onClick={() => setSel(x)}>Tinjau</Btn></span>
              </div>
            ))}
          </div>
        )}
      </Loaded>
      {sel && <BenDialog b={sel} onClose={() => setSel(null)} onDone={(m) => { toast(m); setSel(null); s.reload(); }} />}
    </Card>
  );
}

function BenDialog({ b, onClose, onDone }: { b: BeneficiaryAdmin; onClose: () => void; onDone: (m: string) => void }) {
  const toast = useToast();
  const [note, setNote] = useState('');
  const [why, setWhy] = useState('');
  const [shown, setShown] = useState<string | null>(null);
  const { busy, run } = useAction();
  const verify = (ok: boolean) => run(ok ? 'v' : 'r', () => rpc('st_beneficiary_verify', { p_id: b.id, p_approve: ok, p_note: note }), () => onDone(ok ? 'Rekening ditandai terverifikasi.' : 'Rekening ditandai tidak valid; penerima diberi tahu.'), (e) => toast(e, 'err'));
  const reveal = () => run('x', () => rpc<{ account: string }>('st_beneficiary_reveal', { p_id: b.id, p_reason: why }), (r) => { setShown(r.account); window.setTimeout(() => setShown(null), 30000); }, (e) => toast(e, 'err'));
  const check = () => run('c', async () => (await callEdge<{ status?: string; note?: string; error?: string }>('payout-dispatch', { action: 'validate', beneficiary_id: b.id }, await token())).data,
    (d) => onDone(d?.error ?? `Cek bank: ${d?.status ?? '—'}. ${d?.note ?? ''}`), (e) => toast(e, 'err'));
  return (
    <Dialog open onClose={onClose} title={`Rekening · ${b.name}`}>
      <div className="st-stack">
        <KV rows={[['Bank', `${b.bank_name} (${b.bank_code})`], ['Nomor', shown ? <span key="n" className="st-mono">{shown}</span> : b.account_masked], ['Nama isian', b.holder_name],
          ['Nama dari bank', b.provider_account_name ?? '—'], ['Status', `${VERIFY[b.verify_status]?.[0] ?? b.verify_status}${b.verify_source ? ` · ${b.verify_source}` : ''}`], ['Catatan', b.verify_note ?? '—'], ['Versi', String(b.version)]]} />
        {b.shared_with > 0 && <div className="st-alert st-alert--danger">Nomor rekening yang sama dipakai {b.shared_with} akun lain. Periksa kemungkinan fraud sebelum verifikasi.</div>}
        <div className="st-form"><Text label="Alasan membuka nomor lengkap" value={why} onChange={setWhy} wide placeholder="mis. transfer manual payout VBXPO…" />
          <div className="st-form__act"><Btn size="sm" onClick={reveal} busy={busy === 'x'}><I.eye size={14} />Tampilkan 30 detik (MFA)</Btn><Btn size="sm" onClick={check} busy={busy === 'c'}><I.refresh size={14} />Cek ke bank (Iris)</Btn></div></div>
        <Area label="Dasar verifikasi manual" value={note} onChange={setNote} rows={2} />
        <div className="st-dlg__foot"><Btn kind="danger" onClick={() => verify(false)} busy={busy === 'r'}>Tidak valid</Btn><Btn kind="primary" onClick={() => verify(true)} busy={busy === 'v'}><I.check size={16} />Verifikasi</Btn></div>
      </div>
    </Dialog>
  );
}

/** Izin staf Finance: FINANCE_APPROVE (persetujuan kedua payout) & FINANCE_EVIDENCE (bukti bank). Hanya untuk Operator aktif. */
export function FinanceStaff() {
  const toast = useToast();
  const s = useLoad(async () => {
    const [g, pm, pr] = await Promise.all([
      must(sb.from('st_role_grants').select('person_id').eq('role', 'operator').eq('status', 'active')) as Promise<{ person_id: string }[]>,
      must(sb.from('st_staff_permissions').select('person_id, permission').eq('status', 'active')) as Promise<{ person_id: string; permission: string }[]>,
      must(sb.from('st_profiles').select('id, display_name, email')) as Promise<{ id: string; display_name: string; email: string }[]>,
    ]);
    return g.map((x) => ({ id: x.person_id, name: pr.find((y) => y.id === x.person_id)?.display_name || pr.find((y) => y.id === x.person_id)?.email || '—',
      perms: pm.filter((y) => y.person_id === x.person_id).map((y) => y.permission) }));
  });
  const { busy, run } = useAction();
  const toggle = (id: string, perm: string, on: boolean) => run(id + perm, () => rpc('st_set_staff_permission', { p_person: id, p_permission: perm, p_active: on, p_note: 'Diatur dari Payable & payout' }),
    () => { toast(on ? 'Izin diberikan.' : 'Izin dicabut.'); s.reload(); }, (e) => toast(e, 'err'));
  return (
    <Card title="Staf Finance" desc="Payout otomatis butuh dua orang: Commander mengajukan, Operator ber-izin FINANCE_APPROVE menyetujui. Undang Operator dulu dari menu Orang & undangan.">
      <Loaded state={s} empty={(d) => (d.length ? null : <Empty title="Belum ada Operator" icon={I.users}>Tanpa Finance kedua, semua payout jatuh ke Manual Processing.</Empty>)}>
        {(d) => <ul className="st-list">{d.map((x) => (
          <li key={x.id}><span><b>{x.name}</b><small>{x.perms.join(' · ') || 'tanpa izin Finance'}</small></span>
            {(['FINANCE_APPROVE', 'FINANCE_EVIDENCE'] as const).map((pm) => { const on = x.perms.includes(pm); return (
              <Btn key={pm} size="sm" kind={on ? 'quiet' : 'ghost'} busy={busy === x.id + pm} onClick={() => toggle(x.id, pm, !on)}>{on ? `Cabut ${pm === 'FINANCE_APPROVE' ? 'approve' : 'bukti'}` : `Beri ${pm === 'FINANCE_APPROVE' ? 'approve' : 'bukti'}`}</Btn>); })}
          </li>))}</ul>}
      </Loaded>
    </Card>
  );
}

type Cfg = { enabled: boolean; provider: string; env: string; daily_budget: number; max_per_payout: number; max_attempts: number; hold_hours: number; auto_validate: boolean; frozen?: boolean; frozen_reason?: string | null };
type Status = { creator_key: boolean; merchant_key: boolean; webhook_url: string; error?: string };

export function PayoutSettingsCard() {
  const toast = useToast();
  const s = useLoad(async () => {
    const f = await must(sb.from('st_flags').select('enabled, config').eq('key', 'automatic_payouts').maybeSingle()) as { enabled: boolean; config: Omit<Cfg, 'enabled'> } | null;
    const st = (await callEdge<Status>('payout-dispatch', { action: 'status' }, await token())).data;
    return { cfg: { ...(f?.config ?? {}), enabled: !!f?.enabled } as Cfg, st };
  });
  return (
    <Card title="Pengaturan payout otomatis" desc="Provider: Midtrans Iris. Kunci API disimpan sebagai secret server (bukan di sini).">
      <Loaded state={s}>{(d) => <SettingsForm d={d} onSaved={() => { toast('Pengaturan payout disimpan & diaudit.'); s.reload(); }} />}</Loaded>
    </Card>
  );
}

function SettingsForm({ d, onSaved }: { d: { cfg: Cfg; st: Status }; onSaved: () => void }) {
  const toast = useToast();
  const [c, setC] = useState(d.cfg);
  const [note, setNote] = useState('');
  const { busy, run } = useAction();
  const set = (p: Partial<Cfg>) => setC((x) => ({ ...x, ...p }));
  const save = (enabled: boolean, unfreeze = false) => run('s', () => rpc('st_payout_settings_set', {
    p_enabled: enabled, p_note: note || null,
    p_config: { provider: c.provider, env: c.env, daily_budget: Number(c.daily_budget), max_per_payout: Number(c.max_per_payout), max_attempts: Number(c.max_attempts), hold_hours: Number(c.hold_hours), auto_validate: c.auto_validate, ...(unfreeze ? { frozen: false } : {}) },
  }), onSaved, (e) => toast(e, 'err'));
  const ready = d.st.creator_key && d.st.merchant_key;
  return (
    <div className="st-stack">
      <div className="row-between"><b>Status</b><Badge tone={c.frozen ? 'danger' : d.cfg.enabled ? 'ok' : 'muted'}>{c.frozen ? 'FREEZE' : d.cfg.enabled ? 'ON' : 'OFF'}</Badge></div>
      {c.frozen && <div className="st-alert st-alert--danger">Di-freeze: {c.frozen_reason}. Rekonsiliasi dengan dashboard Iris dan mutasi bank, tulis hasilnya, lalu cabut freeze.</div>}
      <ul className="st-reasons">
        <li>{d.st.creator_key ? <I.check size={12} /> : <I.x size={12} />}Secret IRIS_CREATOR_KEY {d.st.creator_key ? 'terpasang' : 'belum ada'}</li>
        <li>{d.st.merchant_key ? <I.check size={12} /> : <I.x size={12} />}Secret IRIS_MERCHANT_KEY (verifikasi webhook) {d.st.merchant_key ? 'terpasang' : 'belum ada'}</li>
        <li><I.link size={12} />Callback URL Iris: <span className="st-mono">{d.st.webhook_url ?? '—'}</span></li>
      </ul>
      <div className="st-form">
        <Select label="Provider" value={c.provider} onChange={(v) => set({ provider: v })} options={[['none', 'Tidak ada (manual)'], ['midtrans_iris', 'Midtrans Iris']]} />
        <Select label="Lingkungan" value={c.env} onChange={(v) => set({ env: v })} options={[['sandbox', 'Sandbox (uji)'], ['production', 'Production']]} />
        <Text label="Budget harian (IDR)" type="number" min={0} value={String(c.daily_budget ?? 0)} onChange={(v) => set({ daily_budget: Number(v) })} hint="0 = tidak ada payout otomatis yang lolos." />
        <Text label="Maks per payout (IDR)" type="number" min={1} value={String(c.max_per_payout ?? 0)} onChange={(v) => set({ max_per_payout: Number(v) })} />
        <Text label="Maks percobaan kirim" type="number" min={1} value={String(c.max_attempts ?? 3)} onChange={(v) => set({ max_attempts: Number(v) })} />
        <Text label="Tahan setelah ganti rekening (jam)" type="number" min={0} value={String(c.hold_hours ?? 24)} onChange={(v) => set({ hold_hours: Number(v) })} />
        <Select label="Validasi rekening otomatis (Iris)" value={c.auto_validate ? 'y' : 'n'} onChange={(v) => set({ auto_validate: v === 'y' })} options={[['y', 'Ya'], ['n', 'Tidak — manual']]} />
        <Text label="Catatan perubahan" value={note} onChange={setNote} wide placeholder="Wajib saat mencabut freeze (hasil rekonsiliasi)" />
      </div>
      <div className="st-form__act">
        {c.frozen && <Btn onClick={() => save(false, true)} busy={busy === 's'}>Cabut freeze</Btn>}
        <Btn onClick={() => save(d.cfg.enabled)} busy={busy === 's'}>Simpan pengaturan</Btn>
        {d.cfg.enabled ? <Btn kind="danger" onClick={() => save(false)} busy={busy === 's'}>Matikan payout otomatis</Btn>
          : <Btn kind="primary" onClick={() => save(true)} busy={busy === 's'} disabled={!ready || c.provider === 'none'}>Nyalakan payout otomatis</Btn>}
      </div>
      {!ready && <p className="st-hint">Tombol ON aktif setelah kedua secret Iris terpasang. Uji di sandbox dulu.</p>}
    </div>
  );
}

const sha256 = async (f: File) => Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', await f.arrayBuffer())), (b) => b.toString(16).padStart(2, '0')).join('');
export async function uploadProof(payable: string, file: File) {
  if (file.size > 5 * 1024 * 1024) throw new Error('Bukti maksimal 5 MB.');
  if (!['image/png', 'image/jpeg', 'image/webp', 'application/pdf'].includes(file.type)) throw new Error('Bukti harus PNG, JPG, WebP, atau PDF.');
  const hash = await sha256(file);
  const path = `payments/${payable}/${Date.now()}-${hash.slice(0, 12)}-${file.name.replace(/[^\w.-]+/g, '_').slice(-60)}`;
  const { error } = await sb.storage.from('st-proofs').upload(path, file, { contentType: file.type, upsert: false });
  if (error) throw new Error(error.message);
  return { path, hash };
}
