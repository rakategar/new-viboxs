import { useState } from 'react';
import { useAction, useLoad } from '../../lib/hooks';
import { fmtDate, rupiah } from '../../lib/labels';
import { rpc, sb, sendOutbox, type WithdrawalAdmin } from '../../lib/sb';
import { Area, Badge, Btn, Card, Dialog, Empty, I, KV, Loaded, Stat, Tabs, Text, useToast } from '../../ui/kit';
import { uploadProof } from './PayoutOps';

/* v4.1 — pengajuan pencairan dari Ranger/Contributor. Commander mentransfer manual (SLA hari kerja), lalu mencatatnya dengan bukti bank.
   Nomor rekening lengkap dibuka di tab "Rekening penerima" (butuh MFA + alasan, diaudit). */

const WD: Record<WithdrawalAdmin['status'], [string, 'ok' | 'warn' | 'danger' | 'gold' | 'violet' | 'muted']> = {
  REQUESTED: ['Baru', 'gold'], PROCESSING: ['Sedang ditransfer', 'violet'], PAID: ['Lunas', 'ok'], REJECTED: ['Ditolak', 'danger'], CANCELLED: ['Dibatalkan pemohon', 'muted'],
};
const VERIFY: Record<string, string> = { verified: 'terverifikasi', pending: 'perlu verifikasi', failed: 'tidak valid', unverified: 'belum diverifikasi' };

export default function Withdrawals() {
  const toast = useToast();
  const [tab, setTab] = useState<'open' | 'done'>('open');
  const [sel, setSel] = useState<WithdrawalAdmin | null>(null);
  const s = useLoad(() => rpc<WithdrawalAdmin[]>('st_withdrawals_admin'));
  const rows = (s.data ?? []).filter((x) => (tab === 'open' ? x.open : !x.open));
  const open = (s.data ?? []).filter((x) => x.open);
  return (
    <>
      <section className="st-stats st-stats--3">
        <Stat label="Perlu ditransfer" value={s.data ? open.reduce((a, x) => a + Number(x.net), 0) : null} hint={`${open.length} pengajuan · jumlah bersih`} tone="gold" fmt={rupiah} />
        <Stat label="Lewat batas SLA" value={s.data ? open.filter((x) => x.overdue).length : null} hint="Selesaikan hari ini" tone="danger" />
        <Stat label="Biaya admin terkumpul" value={s.data ? (s.data).filter((x) => x.status === 'PAID').reduce((a, x) => a + Number(x.fee), 0) : null} hint="Dari pencairan lunas" tone="ok" fmt={rupiah} />
      </section>
      <Card title="Pengajuan pencairan" desc="Transfer ke rekening penerima sebesar jumlah BERSIH (sudah dipotong biaya), lalu catat referensi + bukti bank. Penerima tidak bisa melihat bukti.">
        <Tabs label="Status" value={tab} onChange={setTab} tabs={[['open', 'Perlu diproses', open.length], ['done', 'Selesai']]} />
        <Loaded state={s} empty={() => (rows.length ? null : <Empty title={tab === 'open' ? 'Tidak ada pengajuan terbuka' : 'Belum ada riwayat'} icon={I.wallet}>Ranger & Contributor mengajukan dari Pengaturan → Rekening & payout setelah honor disetujui.</Empty>)}>
          {() => (
            <div className="st-table">
              <div className="st-tr st-tr--h"><span>Penerima · kode</span><span>Bersih</span><span>Batas</span><span>Status</span><span /></div>
              {rows.map((x, i) => (
                <div key={x.id} className="st-tr" style={{ ['--i' as string]: i }}>
                  <span><b>{x.name}</b><small>{x.code} · {x.beneficiary.bank_name} {x.beneficiary.account_masked}{x.beneficiary.changed ? ' · ⚠ rekening berubah' : ''}</small></span>
                  <span className="st-mono">{rupiah(x.net)}</span>
                  <span className={x.overdue ? 'st-ferr' : 'st-small'}>{x.open ? fmtDate(x.due_at, false) : x.paid_at ? fmtDate(x.paid_at, false) : '—'}{x.overdue ? ' · lewat' : ''}</span>
                  <span><Badge tone={WD[x.status][1]}>{WD[x.status][0]}</Badge></span>
                  <span><Btn size="sm" kind={x.open ? 'primary' : 'quiet'} onClick={() => setSel(x)}>{x.open ? 'Proses' : 'Detail'}</Btn></span>
                </div>
              ))}
            </div>
          )}
        </Loaded>
      </Card>
      {sel && <WithdrawalDialog w={sel} onClose={() => setSel(null)} onDone={(m) => { toast(m); setSel(null); s.reload(); }} />}
    </>
  );
}

function WithdrawalDialog({ w, onClose, onDone }: { w: WithdrawalAdmin; onClose: () => void; onDone: (m: string) => void }) {
  const toast = useToast();
  const [ref, setRef] = useState('');
  const [date, setDate] = useState(new Date().toISOString().slice(0, 10));
  const [file, setFile] = useState<File | null>(null);
  const [reason, setReason] = useState('');
  const { busy, run } = useAction();
  const start = () => run('st', () => rpc('st_withdrawal_start', { p_id: w.id }), () => onDone('Ditandai sedang ditransfer — penerima diberi tahu.'), (e) => toast(e, 'err'));
  const reject = () => run('rj', () => rpc('st_withdrawal_reject', { p_id: w.id, p_reason: reason }), () => onDone('Pengajuan ditolak; saldo penerima kembali tersedia.'), (e) => toast(e, 'err'));
  const settle = () => run('ok', async () => {
    if (ref.trim().length < 4) throw new Error('Isi referensi transfer bank.');
    if (!file) throw new Error('Lampirkan bukti transfer bank.');
    const up = await uploadProof(`withdrawals/${w.id}`, file);
    await rpc('st_withdrawal_settle', { p_id: w.id, p_reference: ref, p_paid_at: date, p_proof_path: up.path, p_proof_sha256: up.hash });
    void sendOutbox();
  }, () => onDone('Pencairan lunas. Penerima diberi tahu tanpa lampiran bukti.'), (e) => toast(e, 'err'));
  const view = () => run('v', async () => {
    const { data, error } = await sb.storage.from('st-proofs').createSignedUrl(w.proof_path!, 60);
    if (error || !data) throw new Error('Bukti belum bisa dibuka.');
    window.open(data.signedUrl, '_blank', 'noopener');
  }, () => undefined, (e) => toast(e, 'err'));
  const b = w.beneficiary;
  return (
    <Dialog open onClose={onClose} title={`Pencairan ${w.code}`} wide>
      <div className="st-stack">
        <KV rows={[['Penerima', `${w.name}${w.email ? ` · ${w.email}` : ''}`], ['Diajukan', `${rupiah(w.amount)} pada ${fmtDate(w.created_at)}`], ['Biaya admin', rupiah(w.fee)],
          ['Transfer (bersih)', <b key="n">{rupiah(w.net)}</b>], ['Rekening', `${b.bank_name} ${b.account_masked} a.n. ${b.holder_name} · ${VERIFY[b.verify_status] ?? b.verify_status}`],
          ['Batas SLA', `${fmtDate(w.due_at)}${w.overdue ? ' (lewat)' : ''}`], ['Status', <Badge key="s" tone={WD[w.status][1]}>{WD[w.status][0]}</Badge>]]} />
        {w.items && <p className="st-small st-muted">Dari honor: {w.items.map((x) => `${x.label} (${rupiah(x.amount)})`).join(' · ')}</p>}
        {w.note && <p className="st-small">Catatan pemohon: {w.note}</p>}
        {w.reason && <p className="st-small">{w.status === 'REJECTED' ? 'Alasan ditolak' : 'Catatan'}: {w.reason}</p>}
        {w.status === 'PAID' && <KV rows={[['Referensi', w.reference ?? '—'], ['Tanggal transfer', w.paid_at ? fmtDate(w.paid_at, false) : '—']]} />}
        {w.proof_path && <Btn size="sm" kind="quiet" onClick={view} busy={busy === 'v'}>Lihat bukti</Btn>}
        {b.changed && w.open && <div className="st-alert st-alert--danger">Rekening penerima berubah setelah pengajuan. Jangan transfer — tolak agar penerima mengajukan ulang.</div>}
        {w.open && (
          <>
            <div className="st-alert st-alert--info">Nomor rekening lengkap: tab <b>Rekening penerima</b> → Detail → “Tampilkan 30 detik” (butuh authenticator/MFA). Transfer <b>{rupiah(w.net)}</b>, bukan {rupiah(w.amount)}.</div>
            <div className="st-form">
              <Text label="Referensi transfer bank" value={ref} onChange={setRef} placeholder="mis. nomor referensi m-banking" />
              <Text label="Tanggal transfer" type="date" value={date} onChange={setDate} />
              <div className="st-field st-field--wide"><label htmlFor="wd-proof">Bukti transfer (wajib, gambar/PDF ≤5 MB)</label><input id="wd-proof" type="file" accept="image/png,image/jpeg,image/webp,application/pdf" onChange={(e) => setFile(e.target.files?.[0] ?? null)} /></div>
              <div className="st-form__act">
                {w.status === 'REQUESTED' && <Btn onClick={start} busy={busy === 'st'}>Tandai sedang ditransfer</Btn>}
                <Btn kind="primary" onClick={settle} busy={busy === 'ok'} disabled={b.changed}><I.check size={16} />Catat lunas</Btn>
              </div>
            </div>
            <Area label="Alasan penolakan" value={reason} onChange={setReason} rows={2} hint="Dikirim ke penerima. Saldo kembali tersedia." />
            <div className="st-dlg__foot"><Btn kind="danger" onClick={reject} busy={busy === 'rj'}>Tolak pengajuan</Btn></div>
          </>
        )}
      </div>
    </Dialog>
  );
}
