import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react';
import { NavLink, useLocation, useNavigate } from 'react-router-dom';
import { ORIGIN } from '@viboxs/shared/ecosystem';
import { useAuth } from '../lib/auth';
import { ROLE, BUSINESS_ROLES, B2B_PATHS } from '../lib/labels';
import { useB2B } from '../lib/hooks';
import { sb, type Notification, type Role } from '../lib/sb';
import { I, ToastHost, useToast, Badge, ThemeToggle } from '../ui/kit';

type NavItem = { to: string; label: string; icon: (p: { size?: number }) => JSX.Element; end?: boolean; count?: 'notif' };

const NAV: Record<Role, NavItem[]> = {
  commander: [
    { to: '/workspace', label: 'Control Center', icon: I.grid, end: true },
    { to: '/command/applications', label: 'Aplikasi', icon: I.inbox },
    { to: '/command/people', label: 'Orang & undangan', icon: I.key },
    { to: '/command/leads', label: 'Lead Services & In-house', icon: I.lead },
    { to: '/command/missions', label: 'Missions', icon: I.target },
    { to: '/command/edu-review', label: 'Review EDU', icon: I.book },
    { to: '/command/edu-orders', label: 'Order EDU', icon: I.file },
    { to: '/command/assessments', label: 'Assessment QA', icon: I.compass },
    { to: '/command/companies', label: 'Perusahaan', icon: I.users },
    { to: '/command/showcase', label: 'Showcase', icon: I.star },
    { to: '/command/cv', label: 'Profil & CV', icon: I.user },
    { to: '/command/placements', label: 'Promosi', icon: I.star },
    { to: '/command/payouts', label: 'Payable & payout', icon: I.wallet },
    { to: '/command/business', label: 'OPC & Connect', icon: I.link },
    { to: '/command/config', label: 'Feature flags', icon: I.sliders },
    { to: '/command/audit', label: 'Audit', icon: I.shield },
  ],
  operator: [{ to: '/workspace', label: 'Ringkasan', icon: I.grid, end: true }],
  ranger: [
    { to: '/workspace', label: 'Ringkasan', icon: I.grid, end: true },
    { to: '/missions/offers', label: 'Penawaran misi', icon: I.target },
    { to: '/missions/my', label: 'Misi saya', icon: I.box },
    { to: '/missions/earnings', label: 'Pendapatan', icon: I.wallet },
    { to: '/settings/payout', label: 'Rekening & payout', icon: I.lock },
    { to: '/showcase', label: 'Showcase & status', icon: I.user },
    { to: '/soon', label: 'Professional AI Tools', icon: I.spark },
  ],
  trainer: [
    { to: '/workspace', label: 'Ringkasan', icon: I.grid, end: true },
    { to: '/creator/programs', label: 'Program saya', icon: I.book },
    { to: '/creator/sales', label: 'Penjualan & peserta', icon: I.users },
    { to: '/creator/assessments', label: 'Summary & asesmen', icon: I.compass },
    { to: '/creator/earnings', label: 'Laporan & payout', icon: I.wallet },
    { to: '/creator/wallet', label: 'Wallet Contributor', icon: I.wallet },
    { to: '/settings/payout', label: 'Rekening & payout', icon: I.lock },
    { to: '/business/profile', label: 'Profil independen', icon: I.user },
    { to: '/connect/discover', label: 'VIBOXS Connect', icon: I.compass },
    { to: '/connect/requests', label: 'Kolaborasi', icon: I.chat },
  ],
  learner: [
    { to: '/workspace', label: 'Ringkasan', icon: I.grid, end: true },
    { to: '/learn/discover', label: 'Discover My Path', icon: I.compass },
    { to: '/learn/catalog', label: 'Cari program', icon: I.search },
    { to: '/learn/my', label: 'My Learning', icon: I.book },
    { to: '/learn/report', label: 'Asesmen & laporan', icon: I.file },
    { to: '/learn/stars', label: 'Star Ranking', icon: I.star },
    { to: '/learn/tokens', label: 'Token Wallet', icon: I.wallet },
    { to: '/learn/cv', label: 'Profil & CV', icon: I.user },
    { to: '/learn/career', label: 'Karier & peluang', icon: I.arrow },
  ],
  company_partner: [
    { to: '/company', label: 'Ringkasan & verifikasi', icon: I.grid, end: true },
    { to: '/company/talent', label: 'Cari kandidat', icon: I.search },
    { to: '/company/pipeline', label: 'Pipeline hiring', icon: I.users },
    { to: '/company/services', label: 'Ajukan proyek', icon: I.lead },
    { to: '/company/training', label: 'In-house Training · Segera', icon: I.book },
    { to: '/business/profile', label: 'Profil kolaborasi bisnis', icon: I.user },
    { to: '/connect/discover', label: 'Business Collaborations', icon: I.compass },
    { to: '/connect/requests', label: 'Permintaan & workspace', icon: I.chat },
  ],
  opc_founder: [], business_partner: [], collaborator: [],
};
const BIZ_NAV: NavItem[] = [
  { to: '/workspace', label: 'Ringkasan', icon: I.grid, end: true },
  { to: '/business/profile', label: 'Profil usaha', icon: I.user },
  { to: '/business/products', label: 'Produk & showcase', icon: I.box },
  { to: '/connect/discover', label: 'Discover', icon: I.compass },
  { to: '/connect/requests', label: 'Permintaan & workspace', icon: I.chat },
  { to: '/soon', label: 'Investor Network', icon: I.spark },
];
for (const r of BUSINESS_ROLES) NAV[r] = BIZ_NAV;
NAV.opc_founder = [...BIZ_NAV.slice(0, 2), { to: '/showcase', label: 'Showcase EDU', icon: I.star }, ...BIZ_NAV.slice(2)];

export default function Shell({ children }: { children: ReactNode }) {
  const nav = useNavigate();
  return <ToastHost onOpen={(l) => nav(l)}><ShellIn>{children}</ShellIn></ToastHost>;
}

function ShellIn({ children }: { children: ReactNode }) {
  const { me, switchRole, signOut } = useAuth();
  const toast = useToast();
  const loc = useLocation();
  const nav = useNavigate();
  const [open, setOpen] = useState(false);
  const [unread, setUnread] = useState(0);
  const [live, setLive] = useState(false);
  const [switching, setSwitching] = useState(false);
  const [roleOpen, setRoleOpen] = useState(false);
  const roleRef = useRef<HTMLDivElement>(null);
  useEffect(() => { setOpen(false); setRoleOpen(false); }, [loc.pathname]);

  const role = me!.active_role;
  // v4 WP08: menu VIBOXS Connect hanya tampil bila server membuka konteks B2B (flag + grant B2B_COLLABORATION).
  const b2b = useB2B(role);
  const items = (role ? NAV[role] : []).filter((n) => role === 'commander' || b2b.open || !B2B_PATHS.some((p) => n.to.startsWith(p)));

  const countUnread = useCallback(async () => {
    const { count } = await sb.from('st_notifications').select('id', { count: 'exact', head: true }).is('read_at', null);
    setUnread(count ?? 0);
  }, []);

  // Notifikasi realtime: masuk → toast + badge. RLS realtime memastikan hanya milik sendiri.
  useEffect(() => {
    countUnread();
    const ch = sb.channel('st-notif')
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'st_notifications' }, (p) => {
        const n = p.new as Notification;
        setUnread((u) => u + 1);
        toast(n.body ?? '', 'info', { title: n.title, link: n.link ?? undefined });
      })
      .subscribe((s) => setLive(s === 'SUBSCRIBED'));
    const t = window.setInterval(countUnread, 90000);
    return () => { sb.removeChannel(ch); window.clearInterval(t); };
  }, [countUnread, toast]);
  useEffect(() => { if (loc.pathname === '/notifications') window.setTimeout(countUnread, 800); }, [loc.pathname, countUnread]);

  useEffect(() => {
    if (!roleOpen) return;
    const off = (e: MouseEvent) => { if (!roleRef.current?.contains(e.target as Node)) setRoleOpen(false); };
    const esc = (e: KeyboardEvent) => { if (e.key === 'Escape') setRoleOpen(false); };
    document.addEventListener('mousedown', off); document.addEventListener('keydown', esc);
    return () => { document.removeEventListener('mousedown', off); document.removeEventListener('keydown', esc); };
  }, [roleOpen]);

  async function pick(r: Role) {
    if (r === role) { setRoleOpen(false); return; }
    setSwitching(true);
    try { await switchRole(r); toast(`Sekarang bertindak sebagai ${ROLE[r].label}. Izin server ikut berganti.`, 'ok'); nav('/workspace'); }
    catch (e) { toast((e as Error).message, 'err'); }
    finally { setSwitching(false); setRoleOpen(false); }
  }

  const initials = (me!.profile.display_name || me!.profile.email || '?').split(/[\s@.]+/).filter(Boolean).slice(0, 2).map((s) => s[0]?.toUpperCase()).join('');

  return (
    <div className={`st ${open ? 'is-open' : ''} ${switching ? 'is-switching' : ''}`} data-role={role ?? 'none'}>
      <a href="#st-main" className="st-skip">Lewati ke konten</a>
      <aside className="st-side" aria-label="Navigasi Studio">
        <a href="/" className="st-brand" aria-label="VIBOXS Studio — beranda"><img src="/assets/viboxs-wordmark-white.png" alt="VIBOXS" height={16} /><span>STUDIO</span></a>

        <div className="st-ctx" ref={roleRef}>
          <span className="st-ctx__label">Bertindak sebagai</span>
          <button type="button" className="st-ctx__btn" aria-haspopup="listbox" aria-expanded={roleOpen} onClick={() => me!.roles.length > 1 && setRoleOpen((o) => !o)} disabled={me!.roles.length < 2}>
            <span className="st-ctx__dot" aria-hidden="true" />
            <span className="st-ctx__txt"><b>{role ? ROLE[role].label : 'Tanpa peran'}</b><small>{role ? ROLE[role].desc : '—'}</small></span>
            {me!.roles.length > 1 && <I.swap size={16} />}
          </button>
          {roleOpen && (
            <ul className="st-ctx__menu" role="listbox" aria-label="Pilih konteks peran">
              {me!.roles.map((r) => (
                <li key={r}><button type="button" role="option" aria-selected={r === role} className={r === role ? 'is-on' : ''} onClick={() => pick(r)}>
                  <b>{ROLE[r].label}</b><small>{ROLE[r].desc}</small>{r === role && <span className="st-here">Aktif</span>}
                </button></li>
              ))}
            </ul>
          )}
        </div>

        <nav className="st-nav">
          {items.map((n, i) => (
            <NavLink key={n.to + n.label} to={n.to} end={n.end} style={{ ['--i' as string]: i }} className={({ isActive }) => `st-nav__a ${isActive ? 'is-on' : ''}`}>
              <n.icon /><span>{n.label}</span>{n.to === '/soon' && <small className="st-soonchip">Soon</small>}
            </NavLink>
          ))}
        </nav>

        <div className="st-side__foot">
          <NavLink to="/notifications" className={({ isActive }) => `st-nav__a ${isActive ? 'is-on' : ''}`}>
            <I.bell /><span>Notifikasi</span>{unread > 0 && <em className="st-count">{unread > 99 ? '99+' : unread}</em>}
          </NavLink>
          <NavLink to="/settings/profile" className={({ isActive }) => `st-nav__a ${isActive ? 'is-on' : ''}`}><I.user /><span>Profil & privasi</span></NavLink>
          <button type="button" className="st-nav__a" onClick={() => signOut().then(() => nav('/login'))}><I.out /><span>Keluar</span></button>
          <div className="st-who">
            <span className="st-avatar" aria-hidden="true">{initials}</span>
            <span className="st-who__txt"><b>{me!.profile.display_name || 'Tanpa nama'}</b><small>{me!.profile.email}</small></span>
          </div>
        </div>
      </aside>
      <button type="button" className="st-scrim" aria-label="Tutup menu" tabIndex={open ? 0 : -1} onClick={() => setOpen(false)} />

      <div className="st-main">
        <div className="st-top">
          <button type="button" className="st-icon st-top__menu" onClick={() => setOpen(true)} aria-label="Buka menu"><I.menu /></button>
          <div className="st-top__brand"><img src="/assets/viboxs-wordmark-white.png" alt="VIBOXS" height={13} /><span>STUDIO</span></div>
          <div className="st-top__right">
            <span className={`st-rt ${live ? 'is-live' : ''}`} title={live ? 'Notifikasi realtime tersambung' : 'Menyambungkan realtime…'}>
              <i aria-hidden="true" />{live ? 'Realtime' : 'Menyambung…'}
            </span>
            <ThemeToggle />
            {role && <Badge tone="violet">{ROLE[role].short}</Badge>}
            <NavLink to="/notifications" className="st-icon st-bell" aria-label={`Notifikasi${unread ? `, ${unread} belum dibaca` : ''}`}>
              <I.bell />{unread > 0 && <em key={unread} className="st-bell__n">{unread > 9 ? '9+' : unread}</em>}
            </NavLink>
          </div>
        </div>
        <main id="st-main" className="st-page" key={loc.pathname + (role ?? '')}>{children}</main>
        <footer className="st-foot">
          <span>VIBOXS adalah unit AI Venture Studio di bawah PT Ekosistem Pelosok Hub.</span>
          <span><a href={ORIGIN.corporate}>viboxs.com</a> · <a href={ORIGIN.edu}>EDU</a> · <a href={ORIGIN.services}>Services</a> · © {new Date().getFullYear()}</span>
        </footer>
      </div>
    </div>
  );
}
