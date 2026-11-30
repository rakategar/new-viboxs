import { useState } from 'react';
import { STUDIO_ORIGIN } from '@viboxs/shared/ecosystem';
import { useAction, useLoad } from '../../lib/hooks';
import { fmtDate, rupiah } from '../../lib/labels';
import { must, rpc, sb } from '../../lib/sb';
import { Area, Badge, Btn, Card, Dialog, Empty, I, Loaded, PageHead, Select, Text, useToast } from '../../ui/kit';

interface Row { person_id: string; display_name: string; email: string | null; headline: string | null; slug: string | null; pub_status: string | null;
  tier: string | null; ent_source: string | null; ent_id: string | null; expires_at: string | null }

/** Commander · Profil & CV (v4 WP09). Checkout OFF: satu-satunya jalur hak CV adalah komplimen beralasan + MFA + audit. */
export default function CvAdmin() {
  const toast = useToast();
  const [grant, setGrant] = useState(false);
  const [revoke, setRevoke] = useState<Row | null>(null);
  const s = useLoad(async () => {
    const [rows, flag] = await Promise.all([
      rpc<Row[]>('st_cv_admin_list'),
      must(sb.from('st_flags').select('enabled, config').eq('key', 'paid_cv_checkout').maybeSingle()) as Promise<{ enabled: boolean; config: Record<string, number | boolean> } | null>,
    ]);
    return { rows, flag };
  });
  return (
    <div className="st-page-in">
      <PageHead eyebrow="Commander" title="Profil & CV" desc="Profil dasar gratis untuk semua learner. Halaman publik + PDF ber-QR butuh paket CV 12 bulan, tanpa perpanjangan otomatis.">
        <Btn kind="primary" onClick={() => setGrant(true)}>Beri paket komplimen</Btn>
      </PageHead>
      <Loaded state={s}>
        {(d) => (
          <>
            <div className={`st-alert ${d.flag?.enabled ? 'st-alert--warn' : ''}`}>
              Checkout CV <b>{d.flag?.enabled ? 'ON' : 'OFF'}</b> · rencana harga Core {rupiah(Number(d.flag?.config.core_price_idr ?? 0))}, Premium {rupiah(Number(d.flag?.config.premium_price_idr ?? 0))} / 12 bulan ·
              HPP {d.flag?.config.hpp_confirmed ? 'dikonfirmasi Finance' : <b>belum dikonfirmasi Finance</b>}. Flag tetap OFF sampai HPP aktual memberi margin ≥ {String(d.flag?.config.min_margin_pct ?? 20)}%.
            </div>
            <Card title="Profil & paket">
              {!d.rows.length ? <Empty title="Belum ada profil CV" icon={I.user}>Learner mengisi profil di menu Profil & CV.</Empty> : (
                <ul className="st-list">{d.rows.map((r) => (
                  <li key={r.person_id}>
                    <span><b>{r.display_name}</b><small>{[r.email, r.headline].filter(Boolean).join(' · ')}</small>
                      {r.slug && <small>{r.pub_status === 'public' ? <a href={`${STUDIO_ORIGIN}/p/${r.slug}`} target="_blank" rel="noopener">/p/{r.slug}</a> : `/p/${r.slug}`} · {r.pub_status}</small>}</span>
                    {r.tier ? <Badge tone={r.ent_source === 'complimentary' ? 'violet' : 'ok'}>{r.tier} · {r.ent_source === 'complimentary' ? 'komplimen' : 'order'} · s.d. {fmtDate(r.expires_at, false)}</Badge> : <Badge tone="muted">Tanpa paket</Badge>}
                    {r.ent_id && <Btn size="sm" kind="quiet" onClick={() => setRevoke(r)}>Cabut paket</Btn>}
                  </li>
                ))}</ul>
              )}
            </Card>
          </>
        )}
      </Loaded>
      {grant && <Grant onClose={() => setGrant(false)} onDone={() => { setGrant(false); toast('Paket komplimen aktif & tercatat di audit.'); s.reload(); }} />}
      {revoke && <Revoke row={revoke} onClose={() => setRevoke(null)} onDone={() => { setRevoke(null); toast('Paket dicabut. Halaman publik tertutup.'); s.reload(); }} />}
    </div>
  );
}

function Grant({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const toast = useToast();
  const [email, setEmail] = useState('');
  const [tier, setTier] = useState<'core' | 'premium'>('core');
  const [months, setMonths] = useState('12');
  const [note, setNote] = useState('');
  const { busy, run } = useAction();
  const go = () => run('g', async () => {
    const p = await must(sb.from('st_profiles').select('id').ilike('email', email.trim()).maybeSingle()) as { id: string } | null;
    if (!p) throw new Error('Akun dengan email itu tidak ditemukan.');
    await rpc('st_cv_grant_comp', { p_person: p.id, p_tier: tier, p_months: Number(months), p_note: note });
  }, onDone, (e) => toast(e, 'err'));
  return (
    <Dialog open onClose={onClose} title="Paket CV komplimen">
      <div className="st-stack">
        <p className="st-small st-muted">Bukan pembayaran: tercatat sebagai komplimen, butuh alasan, MFA (bila diwajibkan), dan masuk audit. Pemilik mendapat notifikasi; tidak ada perpanjangan otomatis.</p>
        <Text label="Email akun" value={email} onChange={setEmail} type="email" />
        <Select label="Paket" value={tier} onChange={setTier} options={[['core', 'Core'], ['premium', 'Premium']]} />
        <Select label="Masa berlaku" value={months} onChange={setMonths} options={[['1', '1 bulan'], ['3', '3 bulan'], ['6', '6 bulan'], ['12', '12 bulan']]} />
        <Area label="Alasan" value={note} onChange={setNote} rows={3} hint="mis. QA internal, beasiswa program X." />
        <div className="st-dlg__foot"><Btn kind="primary" busy={busy === 'g'} onClick={go}>Aktifkan</Btn></div>
      </div>
    </Dialog>
  );
}

function Revoke({ row, onClose, onDone }: { row: Row; onClose: () => void; onDone: () => void }) {
  const toast = useToast();
  const [why, setWhy] = useState('');
  const { busy, run } = useAction();
  return (
    <Dialog open onClose={onClose} title={`Cabut paket · ${row.display_name}`}>
      <div className="st-stack">
        <Area label="Alasan" value={why} onChange={setWhy} rows={3} />
        <div className="st-dlg__foot"><Btn kind="danger" busy={busy === 'r'} onClick={() => run('r', () => rpc('st_cv_revoke_ent', { p_id: row.ent_id, p_reason: why }), onDone, (e) => toast(e, 'err'))}>Cabut</Btn></div>
      </div>
    </Dialog>
  );
}
