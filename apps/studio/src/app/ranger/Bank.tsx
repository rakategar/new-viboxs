import { useState } from 'react';
import { Link } from 'react-router-dom';
import { callEdge } from '@viboxs/shared/backend';
import { useAuth } from '../../lib/auth';
import { useAction, useLoad } from '../../lib/hooks';
import { fmtDate, rupiah } from '../../lib/labels';
import { rpc, sb, type MyBeneficiary, type PayoutSummary } from '../../lib/sb';
import { Badge, Btn, Card, Dialog, Empty, I, Loaded, PageHead, Select, Stat, Text, useToast } from '../../ui/kit';

/** Kode bank mengikuti daftar Midtrans Iris (beneficiary_banks). "Lainnya" untuk kode yang belum ada di daftar ini. */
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

/** v4 WP07: Settings → Rekening & Payout (Ranger & Kontributor). Nomor lengkap tidak pernah dikirim balik ke browser. */
export default function PayoutSettings() {
  return (
    <div className="st-page-in st-narrow">
      <PageHead eyebrow="Pengaturan · Rekening & payout" title="Rekening & payout"
        desc="Rekening tujuan honor dari VIBOXS. Disimpan terenkripsi; hanya 4 digit terakhir yang ditampilkan. Mengubah rekening butuh konfirmasi identitas dan menahan payout 24 jam." />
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
            {b.hold_until && <div className="st-alert st-alert--warn">Rekening baru diubah. Payout ditahan sampai {fmtDate(b.hold_until)} demi keamanan.</div>}
            {b.verify_status === 'failed' && <div className="st-alert st-alert--danger">Rekening tidak valid — payout diblokir. Periksa bank, nomor, dan nama pemilik, lalu simpan ulang.</div>}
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
    // Cek nama pemilik ke bank lewat Midtrans Iris bila sudah aktif; bila belum, Finance memverifikasi manual.
    const { data } = await sb.auth.getSession();
    const v = await callEdge<{ status?: string; note?: string }>('payout-dispatch', { action: 'validate' }, data.session?.access_token).catch(() => null);
    return v?.data?.status === 'verified' ? 'Rekening tersimpan & terverifikasi otomatis.' : v?.data?.status === 'failed' ? `Rekening tersimpan tetapi tidak valid: ${v.data.note ?? ''}` : 'Rekening tersimpan terenkripsi. Menunggu verifikasi Finance.';
  }, onDone, (e) => toast(e, 'err'));
  return (
    <div className="st-form">
      <Select label="Bank" value={bank} onChange={setBank} options={BANKS} />
      {bank === 'other' && <><Text label="Kode bank (Iris)" value={custom} onChange={setCustom} placeholder="mis. bank_jago" /><Text label="Nama bank" value={customName} onChange={setCustomName} /></>}
      <Text label="Nomor rekening" value={acc} onChange={setAcc} inputMode="numeric" autoComplete="off" placeholder={b ? `Ganti ${b.account_masked}` : '6–20 digit'} hint="Hanya angka. Tidak disimpan di browser." />
      <Text label="Nama pemilik rekening" value={holder} onChange={setHolder} hint="Sesuai buku tabungan — dicocokkan dengan data bank." />
      <Select label="Jenis" value={kind} onChange={setKind} options={[['personal', 'Perorangan'], ['organization', 'Badan usaha']]} />
      <Text label="NPWP / NIK (opsional)" value={tax} onChange={setTax} inputMode="numeric" autoComplete="off" hint="Untuk bukti potong pajak. Disimpan terenkripsi." />
      <p className="st-hint" style={{ gridColumn: '1 / -1' }}>{b ? 'Mengubah rekening menahan payout 24 jam dan mengirim notifikasi keamanan ke email akunmu.' : 'Rekening diverifikasi sebelum payout pertama.'}</p>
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

/** agreed / earned / payable / payout pending / paid / reversal (v4 WP07 §UI). */
export function PayoutStatus() {
  const s = useLoad(() => rpc<PayoutSummary>('st_my_payout_summary'));
  return (
    <Card title="Status honor" desc="Disetujui ≠ dibayar. “Pembayaran berhasil” hanya muncul setelah bank/provider mengonfirmasi.">
      <Loaded state={s}>
        {(d) => (
          <>
            <section className="st-stats st-stats--3">
              <Stat label="Disepakati" value={d.agreed} hint="Menunggu approval" tone="warn" fmt={rupiah} />
              <Stat label="Siap dibayar" value={d.payable} hint="Disetujui, belum diantrekan" tone="gold" fmt={rupiah} />
              <Stat label="Payout berjalan" value={d.payout_pending} hint="Antre / diproses" tone="violet" fmt={rupiah} />
              <Stat label="Sudah dibayar" value={d.paid} hint="Terkonfirmasi" tone="ok" fmt={rupiah} />
              <Stat label="Total diperoleh" value={d.earned} hint="Payable disetujui" fmt={rupiah} />
              <Stat label="Dibatalkan / reversal" value={d.reversal} hint="Payable ditolak" tone="danger" fmt={rupiah} />
            </section>
            {d.payouts.length ? (
              <ul className="st-list">{d.payouts.map((x) => (
                <li key={x.id}><span><b>{x.label}</b><small>{fmtDate(x.created_at, false)}{x.settled_at ? ` · dibayar ${fmtDate(x.settled_at, false)}` : ''}</small></span>
                  <span className="st-mono">{rupiah(x.amount)}</span><Badge tone={PO[x.status]?.[1] ?? 'warn'}>{PO[x.status]?.[0] ?? x.status}</Badge></li>
              ))}</ul>
            ) : <Empty title="Belum ada payout" icon={I.wallet}>Payout dibuat Commander setelah honor disetujui. <Link to="/settings/payout">Pastikan rekeningmu sudah terisi.</Link></Empty>}
          </>
        )}
      </Loaded>
    </Card>
  );
}
