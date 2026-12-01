import { useState } from 'react';
import { Link } from 'react-router-dom';
import { ORIGIN } from '@viboxs/shared/ecosystem';
import { useAction, useLoad } from '../lib/hooks';
import { fmtDate, rupiah } from '../lib/labels';
import { rpc } from '../lib/sb';
import { Area, Badge, Btn, Card, ComingSoon, Dialog, Empty, I, Loaded, PageHead, Select, Stat, StatusBadge, Text, useToast } from '../ui/kit';

interface Bal { available: number; reserved: number; pending: number; expiring_soon: number; expiring_days: number; next_expiry: string | null }
interface Entry { id: string; delta: number; state: string; source: string; expires_at: string | null; created_at: string }
interface Placement { id: string; title: string; slot: string; starts_on: string; ends_on: string; fee_cash: number; status: string; review_note: string | null }
interface Wallet {
  roles: { learner: boolean; contributor: boolean };
  redemption_enabled: boolean; placement_enabled: boolean; cv_checkout_enabled: boolean; one_on_one_available: boolean;
  policy: { version: string; token_value_idr: number; edu_pct: number; edu_max_idr: number; cv_pct: number; service_pct: number; service_max_idr: number; service_30d_idr: number; placement_pct: number };
  learner?: Bal & { history: Entry[] };
  contributor?: Bal & { history: Entry[]; sales: { orders: number; cash_share: number; token_value: number }; placements: Placement[]; programs: { id: string; title: string }[] };
}

const SOURCE: Record<string, string> = {
  edu: 'Potongan program EDU', cv: 'Potongan Profil & CV', service_learner: 'Potongan sesi 1-on-1', service_contributor: 'Potongan VIBOXS Services',
  placement: 'Potongan penempatan Promosi', sale_token: 'Token dari penjualan program', refund: 'Pembalikan (refund)', expiry: 'Kedaluwarsa',
};
const STATE: Record<string, [string, 'ok' | 'info' | 'warn' | 'muted' | 'danger' | 'gold']> = {
  AWARDED: ['Menunggu', 'info'], AVAILABLE: ['Masuk', 'ok'], RESERVED: ['Ditahan', 'warn'], SPENT: ['Dipakai', 'gold'],
  RELEASED: ['Dilepas', 'muted'], EXPIRED: ['Kedaluwarsa', 'muted'], REVERSED: ['Dibalik', 'danger'],
};
const PL_STATUS: Record<string, [string, 'ok' | 'info' | 'warn' | 'muted' | 'danger' | 'gold']> = {
  draft: ['Draf', 'muted'], review: ['Direview', 'info'], approved: ['Disetujui · menunggu bayar', 'warn'], live: ['Tayang', 'ok'], ended: ['Selesai', 'muted'], rejected: ['Ditolak', 'danger'],
};
const SLOT: Record<string, string> = { edu_home: 'Beranda EDU', edu_programs: 'Katalog program' };
const tok = (n: number) => `${new Intl.NumberFormat('id-ID').format(n)} token`;

function Disclaimer({ w }: { w: Wallet }) {
  return (
    <div className="st-alert st-alert--info">
      <b>Nilai manfaat, bukan uang tunai.</b> 1 token = potongan Rp{w.policy.token_value_idr} pada produk yang memenuhi syarat. Tidak bisa dicairkan, dijual, ditransfer, atau dibeli.
      {!w.redemption_enabled && <> Penukaran belum tersedia: saldo dan riwayat tetap tercatat, pemakaian dibuka setelah persetujuan Legal &amp; Finance.</>}
    </div>
  );
}

function Balance({ b }: { b: Bal }) {
  return (
    <section className="st-stats st-stats--3">
      <Stat label="Tersedia" value={b.available} hint="Bisa dipakai saat penukaran dibuka" tone="gold" fmt={tok} />
      <Stat label="Ditahan" value={b.reserved} hint="Menunggu pembayaran selesai" tone="warn" fmt={tok} />
      <Stat label={`Kedaluwarsa ≤ ${b.expiring_days} hari`} value={b.expiring_soon} hint={b.next_expiry ? `Terdekat ${fmtDate(b.next_expiry, false)}` : 'Tidak ada'} tone="info" fmt={tok} />
    </section>
  );
}

function History({ rows }: { rows: Entry[] }) {
  if (!rows.length) return <Empty title="Belum ada riwayat token" icon={I.wallet}>Token hanya masuk dari kampanye atau milestone yang benar-benar diaktifkan VIBOXS, atau dari penjualan programmu yang dibayar sebagian dengan token.</Empty>;
  return (
    <ul className="st-list">{rows.map((t) => (
      <li key={t.id}>
        <span><b>{SOURCE[t.source] ?? t.source}</b><small>{fmtDate(t.created_at)}{t.expires_at ? ` · berlaku s.d. ${fmtDate(t.expires_at, false)}` : ''}</small></span>
        <StatusBadge map={STATE} value={t.state} />
        <b className="st-mono">{t.delta > 0 ? '+' : ''}{new Intl.NumberFormat('id-ID').format(t.delta)}</b>
      </li>
    ))}</ul>
  );
}

/** Wallet Learner (PRD v4 §07.2, V4-TV-004/009/013/017). */
export function LearnerWallet() {
  const s = useLoad(() => rpc<Wallet>('st_my_wallet'));
  return (
    <div className="st-page-in">
      <PageHead eyebrow="EDU Learner" title="Token Wallet" desc="Saldo, token yang ditahan, dan yang akan kedaluwarsa. Bintang (Star Ranking) terpisah dan tidak bernilai token." />
      <Loaded state={s}>
        {(w) => {
          const b = w.learner ?? { available: 0, reserved: 0, pending: 0, expiring_soon: 0, expiring_days: 30, next_expiry: null, history: [] };
          return (
            <>
              <Disclaimer w={w} />
              <Balance b={b} />
              <Card title="Pakai token untuk" desc={`Batas: program EDU ${w.policy.edu_pct}% harga (maks ${rupiah(w.policy.edu_max_idr)}), Profil & CV ${w.policy.cv_pct}%, sesi 1-on-1 ${w.policy.service_pct}% (maks ${rupiah(w.policy.service_max_idr)}). Sisa dibayar tunai.`}>
                <div className="st-stack">
                  <div className="st-alert st-alert--row">
                    <span><b>Webinar & e-book yang menerima token</b><br /><small>Hanya produk yang Contributor-nya mengaktifkan token.</small></span>
                    <Link className="st-btn st-btn--ghost st-btn--sm" to="/learn/catalog">Cari program</Link>
                  </div>
                  <div className="st-alert st-alert--row">
                    <span><b>Profil & CV Premium</b><br /><small>{w.cv_checkout_enabled ? 'Tersedia di menu Profil & CV.' : 'Segera hadir — harga menunggu konfirmasi biaya oleh Finance.'}</small></span>
                    <Link className="st-btn st-btn--ghost st-btn--sm" to="/learn/cv">Buka Profil & CV</Link>
                  </div>
                  {w.one_on_one_available && (
                    <div className="st-alert st-alert--row"><span><b>Sesi 1-on-1 bersama Commander</b></span></div>
                  )}
                  <ComingSoon title="Professional Tools">Belum bisa dipesan dan tidak bisa memakai token.</ComingSoon>
                </div>
              </Card>
              <Card title="Riwayat"><History rows={b.history} /></Card>
            </>
          );
        }}
      </Loaded>
    </div>
  );
}

/** Wallet Contributor (PRD v4 §07.3, V4-TV-005/010/012). */
export function ContributorWallet() {
  const toast = useToast();
  const [req, setReq] = useState(false);
  const s = useLoad(() => rpc<Wallet>('st_my_wallet'));
  return (
    <div className="st-page-in">
      <PageHead eyebrow="EDU Creator" title="Wallet Contributor" desc="Hak tunai dari penjualan, nilai token yang dipakai pembeli, dan saldo token Contributor-mu.">
        <Link to="/creator/earnings" className="st-btn st-btn--ghost st-btn--sm"><I.file size={14} />Laporan & payout</Link>
      </PageHead>
      <Loaded state={s}>
        {(w) => {
          const c = w.contributor;
          if (!c) return <Empty title="Wallet Contributor belum aktif" icon={I.wallet}>Wallet ini muncul untuk akun Contributor EDU.</Empty>;
          return (
            <>
              <Disclaimer w={w} />
              <section className="st-stats st-stats--3">
                <Stat label="Hak tunai dari penjualan" value={Number(c.sales.cash_share)} hint={`${c.sales.orders} order terverifikasi`} tone="ok" fmt={rupiah} />
                <Stat label="Nilai token dari pembeli" value={Number(c.sales.token_value)} hint="Dikreditkan sebagai token, bukan tunai" tone="gold" fmt={rupiah} />
                <Stat label="Saldo token Contributor" value={c.available} hint={c.reserved ? `${tok(c.reserved)} ditahan` : 'Bisa dipakai saat penukaran dibuka'} tone="gold" fmt={tok} />
              </section>
              <Card title="Pakai token untuk" desc={`Penempatan Promosi maks ${w.policy.placement_pct}% fee. VIBOXS Services maks ${w.policy.service_pct}% invoice (maks ${rupiah(w.policy.service_max_idr)}, total ${rupiah(w.policy.service_30d_idr)} per 30 hari).`}>
                <div className="st-stack">
                  <div className="st-alert st-alert--row">
                    <span><b>Promosikan Produk (Penempatan Berbayar)</b><br /><small>{w.placement_enabled
                      ? 'Tampil di area berlabel “Promosi”, terpisah dari rekomendasi personal learner. Wajib lolos review; tidak menjamin penjualan.'
                      : 'Segera hadir — harga slot dan syarat menunggu Finance & Legal.'}</small></span>
                    {w.placement_enabled && <Btn size="sm" kind="primary" onClick={() => setReq(true)} disabled={!c.programs.length}>Ajukan Promosi</Btn>}
                  </div>
                  <div className="st-alert st-alert--row">
                    <span><b>Pesan VIBOXS Services</b><br /><small>Konsultasi dan pengerjaan proyek oleh tim VIBOXS. Potongan token berlaku setelah penukaran dibuka.</small></span>
                    <a className="st-btn st-btn--ghost st-btn--sm" href={ORIGIN.services} target="_blank" rel="noopener">Lihat layanan</a>
                  </div>
                  <ComingSoon title="Tools Workspace">Belum bisa dipesan dan tidak bisa memakai token.</ComingSoon>
                </div>
              </Card>
              {c.placements.length > 0 && (
                <Card title="Pengajuan Promosi">
                  <ul className="st-list">{c.placements.map((p) => (
                    <li key={p.id}>
                      <span><b>{p.title}</b><small>{SLOT[p.slot] ?? p.slot} · {fmtDate(p.starts_on, false)} – {fmtDate(p.ends_on, false)} · {rupiah(p.fee_cash)}{p.review_note ? ` · ${p.review_note}` : ''}</small></span>
                      <StatusBadge map={PL_STATUS} value={p.status} />
                    </li>
                  ))}</ul>
                </Card>
              )}
              <Card title="Riwayat token"><History rows={c.history} /></Card>
              {req && <PlacementRequest programs={c.programs} onClose={() => setReq(false)} onDone={() => { setReq(false); toast('Pengajuan terkirim untuk review.'); s.reload(); }} />}
            </>
          );
        }}
      </Loaded>
    </div>
  );
}

function PlacementRequest({ programs, onClose, onDone }: { programs: { id: string; title: string }[]; onClose: () => void; onDone: () => void }) {
  const toast = useToast();
  const min = new Date(Date.now() + 3 * 864e5).toISOString().slice(0, 10);
  const [program, setProgram] = useState(programs[0]?.id ?? '');
  const [slot, setSlot] = useState<'edu_programs' | 'edu_home'>('edu_programs');
  const [starts, setStarts] = useState(min);
  const [weeks, setWeeks] = useState('1');
  const [note, setNote] = useState('');
  const { busy, run } = useAction();
  return (
    <Dialog open onClose={onClose} title="Ajukan Promosi">
      <div className="st-stack">
        <p className="st-small st-muted">Biaya dihitung dari harga slot yang ditetapkan Finance. Tayang hanya setelah disetujui Commander dan pembayaran terverifikasi; selalu berlabel “Promosi”.</p>
        <Select label="Program" value={program} onChange={setProgram} options={programs.map((p) => [p.id, p.title] as [string, string])} />
        <Select label="Slot" value={slot} onChange={setSlot} options={[['edu_programs', 'Katalog program'], ['edu_home', 'Beranda EDU']]} />
        <Text label="Mulai" type="date" value={starts} onChange={setStarts} hint="Paling cepat H+2 (butuh review)." />
        <Select label="Durasi" value={weeks} onChange={setWeeks} options={[['1', '1 minggu'], ['2', '2 minggu'], ['3', '3 minggu'], ['4', '4 minggu']]} />
        <Area label="Catatan untuk reviewer (opsional)" value={note} onChange={setNote} rows={3} />
        <div className="st-dlg__foot"><Btn kind="primary" busy={busy === 'r'} onClick={() => run('r', () => rpc('st_placement_request', { p_program: program, p_slot: slot, p_starts: starts, p_weeks: Number(weeks), p_note: note }), onDone, (e) => toast(e, 'err'))}>Kirim untuk review</Btn></div>
      </div>
    </Dialog>
  );
}

interface AdminRow { id: string; program_title: string; program_slug: string; contributor: string; slot: string; starts_on: string; ends_on: string; fee_cash: number; status: string; note: string | null; review_note: string | null; created_at: string }

/** Commander · antrean Promosi: review relevansi & kualitas. Status "tayang" hanya dari pembayaran terverifikasi, bukan tombol. */
export function PlacementAdmin() {
  const toast = useToast();
  const [dec, setDec] = useState<{ row: AdminRow; approve: boolean } | null>(null);
  const [note, setNote] = useState('');
  const { busy, run } = useAction();
  const s = useLoad(() => rpc<AdminRow[]>('st_placement_admin_list'));
  return (
    <div className="st-page-in">
      <PageHead eyebrow="Commander" title="Promosi (penempatan berbayar)" desc="Inventori “Promosi” terpisah dari rekomendasi personal learner. Setujui hanya yang relevan dan berkualitas." />
      <Loaded state={s} empty={(d) => (d.length ? null : <Empty title="Belum ada pengajuan" icon={I.star}>Pengajuan muncul setelah flag paid_placement_enabled dinyalakan dan harga slot ditetapkan Finance.</Empty>)}>
        {(d) => (
          <Card>
            <ul className="st-list">{d.map((r) => (
              <li key={r.id}>
                <span><b>{r.program_title}</b><small>{r.contributor} · {SLOT[r.slot] ?? r.slot} · {fmtDate(r.starts_on, false)} – {fmtDate(r.ends_on, false)} · {rupiah(r.fee_cash)}</small>
                  {(r.note || r.review_note) && <small>{[r.note, r.review_note && `Review: ${r.review_note}`].filter(Boolean).join(' · ')}</small>}</span>
                <StatusBadge map={PL_STATUS} value={r.status} />
                {r.status === 'review' && <Btn size="sm" kind="primary" onClick={() => { setNote(''); setDec({ row: r, approve: true }); }}>Setujui</Btn>}
                {['review', 'approved', 'live'].includes(r.status) && <Btn size="sm" kind="quiet" onClick={() => { setNote(''); setDec({ row: r, approve: false }); }}>{r.status === 'review' ? 'Tolak' : 'Hentikan'}</Btn>}
              </li>
            ))}</ul>
          </Card>
        )}
      </Loaded>
      {dec && (
        <Dialog open onClose={() => setDec(null)} title={`${dec.approve ? 'Setujui' : 'Hentikan'} · ${dec.row.program_title}`}>
          <div className="st-stack">
            {dec.approve && <p className="st-small st-muted">Disetujui ≠ dibayar. Promosi tayang otomatis setelah pembayaran terverifikasi provider.</p>}
            <Area label="Catatan review" value={note} onChange={setNote} rows={3} />
            <div className="st-dlg__foot"><Btn kind={dec.approve ? 'primary' : 'danger'} busy={busy === 'd'}
              onClick={() => run('d', () => rpc('st_placement_decide', { p_id: dec.row.id, p_approve: dec.approve, p_note: note }), () => { setDec(null); toast('Keputusan tercatat di audit.'); s.reload(); }, (e) => toast(e, 'err'))}>Simpan</Btn></div>
          </div>
        </Dialog>
      )}
      <p className="st-small st-muted"><Badge tone="muted">Info</Badge> Belum ada checkout penempatan; flag paid_placement_enabled tetap OFF sampai harga dan terms disetujui.</p>
    </div>
  );
}
