import { useState } from 'react';
import { Link } from 'react-router-dom';
import { useAuth } from '../../lib/auth';
import { useAction, useLoad } from '../../lib/hooks';
import { fmtDate, rupiah } from '../../lib/labels';
import { rpc, sb, type MyBeneficiary, type MyWithdrawal, type PayoutSummary } from '../../lib/sb';
import { Badge, Btn, Card, Dialog, Empty, I, KV, Loaded, PageHead, Select, Stat, Text, useToast } from '../../ui/kit';

/** Kode bank singkat untuk catatan Finance. "Lainnya" untuk bank yang belum ada di daftar ini. */
export const BANKS: [string, string][] = [
  ['bca', 'BCA'], ['mandiri', 'Mandiri'], ['bni', 'BNI'], ['bri', 'BRI'], ['bsm', 'BSI (Bank Syariah Indonesia)'], ['cimb', 'CIMB Niaga'],
  ['permata', 'Permata'], ['danamon', 'Danamon'], ['btn', 'BTN'], ['mega', 'Bank Mega'], ['btpn', 'BTPN / Jenius'], ['other', 'Lainnya…'],
];
const VERIFY: Record<string, [string, 'ok' | 'warn' | 'danger' | 'gold']> = {
  verified: ['Terverifikasi', 'ok'], pending: ['Menunggu verifikasi', 'gold'], failed: ['Tidak valid', 'danger'], unverified: ['Belum diverifikasi', 'warn'],
};
const PO: Record<string, [string, 'ok' | 'warn' | 'danger' | 'gold' | 'violet']> = {
  QUEUED: ['Menunggu persetujuan', 'gold'], PROCESSING: ['Sedang diproses bank', 'violet'], MANUAL: ['Diproses manual oleh Finance', 'warn'],
  PAID: ['Pembayaran berhasil', 'ok'], DELAYED: ['Tertunda — tim menindaklanjuti', 'danger'],
};
const WD: Record<MyWithdrawal['status'], [string, 'ok' | 'warn' | 'danger' | 'gold' | 'violet' | 'muted']> = {
  REQUESTED: ['Diajukan', 'gold'], PROCESSING: ['Sedang ditransfer', 'violet'], PAID: ['Berhasil ditransfer', 'ok'], REJECTED: ['Ditolak', 'danger'], CANCELLED: ['Dibatalkan', 'muted'],
};

/** v4 WP07: Settings → Rekening & Payout (Ranger & Kontributor). Nomor lengkap tidak pernah dikirim balik ke browser. */
export default function PayoutSettings() {
  return (
    <div className="st-page-in st-narrow">
      <PageHead eyebrow="Pengaturan · Rekening & payout" title="Rekening & payout"
        desc="Rekening tujuan honor dari VIBOXS. Disimpan terenkripsi; hanya 4 digit terakhir yang ditampilkan. Mengubah rekening butuh konfirmasi identitas dan menahan pencairan 24 jam." />
      <BankCard />
      <PayoutStatus />
    </div>
  );
}

export function BankCard() {
  const toast = useToast();
  const s = useLoad(async () => ({ b: await rpc<MyBeneficiary | null>('st_my_beneficiary') }));
  const [edit, setEdit] = useState(false);
  const b = s.data?.b ?? null;
  return (
    <Card title="Rekening payout" desc="Pembayaran hanya dikirim ke rekening yang sudah terverifikasi."
      actions={b && !edit ? <Btn size="sm" kind="quiet" onClick={() => setEdit(true)}><I.swap size={14} />Ubah rekening</Btn> : undefined}>
      <Loaded state={s}>
        {() => edit || !b ? (
          <BankForm b={b} onCancel={b ? () => setEdit(false) : undefined} onDone={(m) => { toast(m); setEdit(false); s.reload(); }} />
        ) : (
          <div className="st-stack--tight">
            <div className="row-between"><b>{b.bank_name} · <span className="st-mono">{b.account_masked}</span></b><Badge tone={VERIFY[b.verify_status]?.[1] ?? 'warn'}>{VERIFY[b.verify_status]?.[0] ?? b.verify_status}</Badge></div>
            <span className="st-small">a.n. {b.holder_name} · {b.kind === 'organization' ? 'Badan usaha' : 'Perorangan'}{b.has_tax_id ? ' · NPWP/NIK tersimpan' : ''}</span>
            {b.verify_note && <span className="st-small st-muted">{b.verify_note}</span>}
            {b.hold_until && <div className="st-alert st-alert--warn">Rekening baru diubah. Pencairan ditahan sampai {fmtDate(b.hold_until)} demi keamanan.</div>}
            {b.verify_status === 'failed' && <div className="st-alert st-alert--danger">Rekening tidak valid — pencairan diblokir. Periksa bank, nomor, dan nama pemilik, lalu simpan ulang.</div>}
            <span className="st-hint">Diubah {fmtDate(b.changed_at)} · versi {b.version}. Bila bukan kamu yang mengubah, segera hubungi admin@viboxs.com.</span>
          </div>
        )}
      </Loaded>
    </Card>
  );
}

function BankForm({ b, onCancel, onDone }: { b: MyBeneficiary | null; onCancel?: () => void; onDone: (m: string) => void }) {
  const toast = useToast();
  const known = b && BANKS.some(([c]) => c === b.bank_code);
  const [bank, setBank] = useState(b ? (known ? b.bank_code : 'other') : 'bca');
  const [custom, setCustom] = useState(b && !known ? b.bank_code : '');
  const [customName, setCustomName] = useState(b && !known ? b.bank_name : '');
  const [holder, setHolder] = useState(b?.holder_name ?? '');
  const [acc, setAcc] = useState('');
  const [kind, setKind] = useState<'personal' | 'organization'>(b?.kind ?? 'personal');
  const [tax, setTax] = useState('');
  const [step, setStep] = useState(false);
  const { busy, run } = useAction();
  const save = () => run('save', async () => {
    const code = bank === 'other' ? custom.trim().toLowerCase() : bank;
    const name = bank === 'other' ? customName.trim() : BANKS.find(([c]) => c === bank)![1];
    if (!/^[a-z0-9_]{2,30}$/.test(code)) throw new Error('Kode bank tidak valid.');
    try {
      await rpc('st_beneficiary_save', { p_holder: holder, p_bank_code: code, p_bank_name: name, p_account: acc, p_kind: kind, p_tax_id: tax || null });
    } catch (e) {
      if (/STEP_UP_REQUIRED/.test((e as Error).message)) { setStep(true); throw new Error('Konfirmasi identitas dulu, lalu simpan lagi.'); }
      throw e;
    }
    // Verifikasi manual oleh Commander/Finance; transfer pencairan pertama yang berhasil juga menandai rekening terverifikasi.
    return 'Rekening tersimpan terenkripsi. Diverifikasi Finance sebelum atau saat pencairan pertama.';
  }, onDone, (e) => toast(e, 'err'));
  return (
    <div className="st-form">
      <Select label="Bank" value={bank} onChange={setBank} options={BANKS} />
      {bank === 'other' && <><Text label="Kode bank" value={custom} onChange={setCustom} placeholder="mis. bank_jago" /><Text label="Nama bank" value={customName} onChange={setCustomName} /></>}
      <Text label="Nomor rekening" value={acc} onChange={setAcc} inputMode="numeric" autoComplete="off" placeholder={b ? `Ganti ${b.account_masked}` : '6–20 digit'} hint="Hanya angka. Tidak disimpan di browser." />
      <Text label="Nama pemilik rekening" value={holder} onChange={setHolder} hint="Sesuai buku tabungan — dicocokkan dengan data bank." />
      <Select label="Jenis" value={kind} onChange={setKind} options={[['personal', 'Perorangan'], ['organization', 'Badan usaha']]} />
      <Text label="NPWP / NIK (opsional)" value={tax} onChange={setTax} inputMode="numeric" autoComplete="off" hint="Untuk bukti potong pajak. Disimpan terenkripsi." />
      <p className="st-hint" style={{ gridColumn: '1 / -1' }}>{b ? 'Mengubah rekening menahan pencairan 24 jam dan mengirim notifikasi keamanan ke email akunmu.' : 'Rekening diverifikasi sebelum atau saat pencairan pertama.'}</p>
      <div className="st-form__act">{onCancel && <Btn onClick={onCancel}>Batal</Btn>}<Btn kind="primary" busy={busy === 'save'} onClick={save}><I.lock size={16} />Simpan rekening</Btn></div>
      {step && <StepUp onClose={() => setStep(false)} onOk={() => { setStep(false); toast('Identitas terkonfirmasi. Simpan rekening sekarang (berlaku 15 menit).'); }} />}
    </div>
  );
}

/** Step-up: kode authenticator (aal2) atau masuk ulang dengan kata sandi. Sesi baru berlaku 15 menit untuk ubah rekening. */
function StepUp({ onClose, onOk }: { onClose: () => void; onOk: () => void }) {
  const { me } = useAuth();
  const toast = useToast();
  const [code, setCode] = useState('');
  const [pw, setPw] = useState('');
  const f = useLoad(async () => (await sb.auth.mfa.listFactors()).data?.totp?.find((x) => x.status === 'verified') ?? null);
  const { busy, run } = useAction();
  const totp = () => run('t', async () => {
    const { error } = await sb.auth.mfa.challengeAndVerify({ factorId: f.data!.id, code: code.trim() });
    if (error) throw new Error('Kode salah atau kedaluwarsa.');
  }, onOk, (e) => toast(e, 'err'));
  const relogin = () => run('p', async () => {
    const { error } = await sb.auth.signInWithPassword({ email: me?.profile.email ?? '', password: pw });
    if (error) throw new Error('Kata sandi salah.');
  }, onOk, (e) => toast(e, 'err'));
  return (
    <Dialog open onClose={onClose} title="Konfirmasi identitas">
      <div className="st-stack">
        <p className="st-small">Perubahan rekening adalah tindakan sensitif. Konfirmasi bahwa ini benar kamu.</p>
        {f.data ? (
          <form className="st-form" onSubmit={(e) => { e.preventDefault(); totp(); }}>
            <Text label="Kode authenticator (6 digit)" value={code} onChange={setCode} inputMode="numeric" autoComplete="one-time-code" />
            <div className="st-form__act"><Btn kind="primary" busy={busy === 't'}>Verifikasi</Btn></div>
          </form>
        ) : (
          <form className="st-form" onSubmit={(e) => { e.preventDefault(); relogin(); }}>
            <Text label="Kata sandi akun" type="password" value={pw} onChange={setPw} autoComplete="current-password" />
            <div className="st-form__act"><Btn kind="primary" busy={busy === 'p'}>Masuk ulang</Btn></div>
            <p className="st-hint">Masuk lewat tautan email? Keluar lalu masuk lagi, kemudian simpan rekening dalam 15 menit.</p>
          </form>
        )}
      </div>
    </Dialog>
  );
}

/** Status honor + pengajuan pencairan (v4.1): penerima mengajukan, Commander mentransfer manual dengan bukti bank. */
export function PayoutStatus() {
  const toast = useToast();
  const s = useLoad(() => rpc<PayoutSummary>('st_my_payout_summary'));
  const [open, setOpen] = useState(false);
  const { busy, run } = useAction();
  const cancel = (w: MyWithdrawal) => run(w.id, () => rpc('st_withdrawal_cancel', { p_id: w.id }), () => { toast('Pengajuan dibatalkan. Saldo kembali tersedia.'); s.reload(); }, (e) => toast(e, 'err'));
  return (
    <Card title="Saldo & pencairan" desc="Disetujui ≠ dibayar. “Berhasil ditransfer” hanya muncul setelah Finance mencatat transfer dengan bukti bank."
      actions={s.data && s.data.withdraw.enabled ? <Btn size="sm" kind="primary" onClick={() => setOpen(true)} disabled={s.data.payable < s.data.withdraw.min || s.data.withdrawals.some((w) => w.status === 'REQUESTED' || w.status === 'PROCESSING')}><I.wallet size={14} />Ajukan pencairan</Btn> : undefined}>
      <Loaded state={s}>
        {(d) => {
          const running = d.withdrawals.find((w) => w.status === 'REQUESTED' || w.status === 'PROCESSING');
          return (
            <>
              <section className="st-stats st-stats--3">
                <Stat label="Bisa dicairkan" value={d.payable} hint={`Minimal ${rupiah(d.withdraw.min)}`} tone="gold" fmt={rupiah} />
                <Stat label="Sedang dicairkan" value={d.payout_pending} hint="Diajukan / ditransfer" tone="violet" fmt={rupiah} />
                <Stat label="Sudah dibayar" value={d.paid} hint="Terkonfirmasi" tone="ok" fmt={rupiah} />
                <Stat label="Menunggu approval" value={d.agreed} hint="Honor belum disetujui" tone="warn" fmt={rupiah} />
                <Stat label="Total diperoleh" value={d.earned} hint="Honor disetujui" fmt={rupiah} />
                <Stat label={d.on_hold ? 'Ditahan' : 'Dibatalkan / reversal'} value={d.on_hold || d.reversal} hint={d.on_hold ? 'Hold refund/rekonsiliasi' : 'Honor ditolak'} tone="danger" fmt={rupiah} />
              </section>
              <div className="st-alert st-alert--info">
                Biaya admin <b>{rupiah(d.withdraw.fee)}</b> per pencairan dipotong dari nominal yang diajukan. Transfer diproses paling lambat <b>{d.withdraw.sla_workdays} hari kerja</b> (Senin–Jumat) setelah pengajuan.
                {running && <> Pengajuan {running.code} sedang berjalan — pengajuan berikutnya bisa dibuat setelah selesai.</>}
              </div>
              {d.withdrawals.length > 0 && (
                <ul className="st-list">{d.withdrawals.map((w) => (
                  <li key={w.id}>
                    <span><b>{w.code}</b><small>Diajukan {fmtDate(w.created_at, false)} · {rupiah(w.amount)} − biaya {rupiah(w.fee)} = <b>{rupiah(w.net)}</b>
                      {w.status === 'PAID' ? ` · ditransfer ${fmtDate(w.paid_at!, false)} · Ref ${w.reference_masked ?? '••••'}` : w.status === 'REQUESTED' || w.status === 'PROCESSING' ? ` · paling lambat ${fmtDate(w.due_at, false)}` : ''}
                      {w.reason && w.status !== 'CANCELLED' ? ` · ${w.reason}` : ''}</small></span>
                    <Badge tone={WD[w.status][1]}>{WD[w.status][0]}</Badge>
                    {w.status === 'REQUESTED' && <Btn size="sm" kind="quiet" onClick={() => cancel(w)} busy={busy === w.id}>Batalkan</Btn>}
                  </li>
                ))}</ul>
              )}
              {d.payouts.length > 0 && (
                <ul className="st-list">{d.payouts.map((x) => (
                  <li key={x.id}><span><b>{x.label}</b><small>{fmtDate(x.created_at, false)}{x.settled_at ? ` · dibayar ${fmtDate(x.settled_at, false)}` : ''}</small></span>
                    <span className="st-mono">{rupiah(x.amount)}</span><Badge tone={PO[x.status]?.[1] ?? 'warn'}>{PO[x.status]?.[0] ?? x.status}</Badge></li>
                ))}</ul>
              )}
              {!d.withdrawals.length && !d.payouts.length && <Empty title="Belum ada pencairan" icon={I.wallet}>Saldo bisa dicairkan setelah honor disetujui Commander. <Link to="/settings/payout">Pastikan rekeningmu sudah terisi.</Link></Empty>}
              {open && <WithdrawDialog d={d} onClose={() => setOpen(false)} onDone={(m) => { setOpen(false); toast(m); s.reload(); }} />}
            </>
          );
        }}
      </Loaded>
    </Card>
  );
}

function WithdrawDialog({ d, onClose, onDone }: { d: PayoutSummary; onClose: () => void; onDone: (m: string) => void }) {
  const toast = useToast();
  const ben = useLoad(() => rpc<MyBeneficiary | null>('st_my_beneficiary'));
  const [amount, setAmount] = useState(String(Math.floor(d.payable)));
  const [note, setNote] = useState('');
  const { busy, run } = useAction();
  const n = Math.round(Number(amount) || 0);
  const go = () => run('go', () => rpc<{ code: string; net: number; due_at: string }>('st_withdrawal_request', { p_amount: n, p_note: note || null }),
    (r) => onDone(`Pengajuan ${r.code} terkirim. ${rupiah(r.net)} ditransfer paling lambat ${fmtDate(r.due_at, false)}.`), (e) => toast(e, 'err'));
  return (
    <Dialog open onClose={onClose} title="Ajukan pencairan">
      <Loaded state={ben}>
        {(b) => !b ? (
          <div className="st-stack"><div className="st-alert st-alert--warn">Isi rekening payout dulu.</div><Link className="st-btn st-btn--primary" to="/settings/payout" onClick={onClose}>Isi rekening</Link></div>
        ) : (
          <div className="st-stack">
            <KV rows={[['Rekening tujuan', `${b.bank_name} ${b.account_masked} a.n. ${b.holder_name}`], ['Saldo bisa dicairkan', rupiah(d.payable)]]} />
            {b.hold_until && <div className="st-alert st-alert--warn">Rekening baru diubah — pencairan bisa diajukan setelah {fmtDate(b.hold_until)}.</div>}
            <Text label="Nominal diajukan (Rp)" type="number" min={d.withdraw.min} value={amount} onChange={setAmount} hint={`Minimal ${rupiah(d.withdraw.min)}, maksimal ${rupiah(d.payable)}.`} />
            <KV rows={[['Biaya admin', `− ${rupiah(d.withdraw.fee)}`], ['Diterima di rekening', <b key="n">{rupiah(Math.max(0, n - d.withdraw.fee))}</b>], ['Estimasi', `Paling lambat ${d.withdraw.sla_workdays} hari kerja`]]} />
            <Text label="Catatan untuk Finance (opsional)" value={note} onChange={setNote} />
            <div className="st-dlg__foot"><Btn onClick={onClose}>Batal</Btn><Btn kind="primary" busy={busy === 'go'} onClick={go} disabled={n < d.withdraw.min || n > d.payable || !!b.hold_until}>Ajukan {rupiah(n)}</Btn></div>
          </div>
        )}
      </Loaded>
    </Dialog>
  );
}
