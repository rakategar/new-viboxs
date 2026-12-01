import { Suspense, lazy, useEffect, type ReactNode } from 'react';
import { Navigate, Route, Routes, useLocation } from 'react-router-dom';
import { applySeo } from '@viboxs/shared/seo';
import { STUDIO_ORIGIN } from '@viboxs/shared/ecosystem';
import { useAuth } from './lib/auth';
import { ROLE, B2B_ROLES } from './lib/labels';
import { useB2B } from './lib/hooks';
import type { Role } from './lib/sb';
import { Btn, Empty, I } from './ui/kit';
import Landing from './public/Landing';
import { Login, Register, Reset } from './public/Auth';
import Invite from './public/Invite';
import Shell from './app/Shell';
import Workspace from './app/Workspace';
import { MfaChallenge } from './app/Mfa';
import { Notifications, Settings, Soon, NoRole } from './app/Common';

const Applications = lazy(() => import('./app/command/Applications'));
const People = lazy(() => import('./app/command/People'));
const Leads = lazy(() => import('./app/command/Leads'));
const Missions = lazy(() => import('./app/command/Missions'));
const MissionDetail = lazy(() => import('./app/command/MissionDetail'));
const EduReview = lazy(() => import('./app/command/EduReview'));
const Payouts = lazy(() => import('./app/command/Payouts'));
const Business = lazy(() => import('./app/command/Business'));
const Config = lazy(() => import('./app/command/Config'));
const AuditLog = lazy(() => import('./app/command/Audit'));
const RangerList = lazy(() => import('./app/ranger/RangerList'));
const CvPage = lazy(() => import('./app/learn/Cv'));
const CvPublic = lazy(() => import('./public/CvPublic'));
const CvAdmin = lazy(() => import('./app/command/Cv'));
const RangerMission = lazy(() => import('./app/ranger/RangerMission'));
const Earnings = lazy(() => import('./app/ranger/Earnings'));
const PayoutSettings = lazy(() => import('./app/ranger/Bank'));
const Programs = lazy(() => import('./app/creator/Programs'));
const DiscoverPath = lazy(() => import('./app/learn/Discover'));
const Recommendations = lazy(() => import('./app/learn/Recommendations'));
const Apply = lazy(() => import('./app/learn/Apply'));
const OrgProfile = lazy(() => import('./app/business/OrgProfile'));
const Products = lazy(() => import('./app/business/Products'));
const Discover = lazy(() => import('./app/business/Discover'));
const Requests = lazy(() => import('./app/business/Requests'));
const WorkspaceRoom = lazy(() => import('./app/business/WorkspaceRoom'));
const EduOrders = lazy(() => import('./app/command/Edu'));
const AssessmentQA = lazy(() => import('./app/command/Edu').then((m) => ({ default: m.AssessmentQA })));
const Companies = lazy(() => import('./app/command/Partners').then((m) => ({ default: m.Companies })));
const ShowcaseReview = lazy(() => import('./app/command/Partners').then((m) => ({ default: m.ShowcaseReview })));
const Catalog = lazy(() => import('./app/learn/Commerce').then((m) => ({ default: m.Catalog })));
const MemberCheckout = lazy(() => import('./app/learn/Commerce').then((m) => ({ default: m.MemberCheckout })));
const MyLearning = lazy(() => import('./app/learn/Commerce').then((m) => ({ default: m.MyLearning })));
const OrderStatus = lazy(() => import('./app/learn/Commerce').then((m) => ({ default: m.OrderStatus })));
const Report = lazy(() => import('./app/learn/Progress').then((m) => ({ default: m.Report })));
const TakeAssessment = lazy(() => import('./app/learn/Progress').then((m) => ({ default: m.TakeAssessment })));
const Stars = lazy(() => import('./app/learn/Progress').then((m) => ({ default: m.Stars })));
const Tokens = lazy(() => import('./app/Wallet').then((m) => ({ default: m.LearnerWallet })));
const CreatorWallet = lazy(() => import('./app/Wallet').then((m) => ({ default: m.ContributorWallet })));
const PlacementAdmin = lazy(() => import('./app/Wallet').then((m) => ({ default: m.PlacementAdmin })));
const Career = lazy(() => import('./app/learn/Progress').then((m) => ({ default: m.Career })));
const CreatorSales = lazy(() => import('./app/creator/Edu').then((m) => ({ default: m.Sales })));
const CreatorAssessments = lazy(() => import('./app/creator/Edu').then((m) => ({ default: m.Assessments })));
const CompanyHome = lazy(() => import('./app/company/Company').then((m) => ({ default: m.CompanyHome })));
const Talent = lazy(() => import('./app/company/Company').then((m) => ({ default: m.Talent })));
const Pipeline = lazy(() => import('./app/company/Company').then((m) => ({ default: m.Pipeline })));
const CompanyServices = lazy(() => import('./app/company/Company').then((m) => ({ default: m.Services })));
const InhouseTraining = lazy(() => import('./app/company/Company').then((m) => ({ default: m.InhouseTraining })));
const ShowcaseProfile = lazy(() => import('./app/ranger/Profile'));

const PUBLIC = ['/', '/login', '/daftar', '/reset'];

/** Halaman hanya untuk peran tertentu. Server tetap menolak kueri bila konteks tidak cocok (FORBIDDEN). */
function Need({ roles, children }: { roles: Role[]; children: ReactNode }) {
  const { me, switchRole } = useAuth();
  const role = me?.active_role;
  if (role && roles.includes(role)) return <>{children}</>;
  const can = me?.roles.filter((r) => roles.includes(r)) ?? [];
  return (
    <div className="st-page-in">
      <Empty title="Halaman ini tidak tersedia untuk peran yang sedang aktif" icon={I.lock}>
        <p>Dibutuhkan peran: {roles.map((r) => ROLE[r].label).join(' / ')}.{' '}
          {roles.includes('ranger') || !B2B_ROLES.some((b) => roles.includes(b)) ? '' : 'Peran Ranger tidak membuka VIBOXS Connect.'}</p>
        {can.length > 0 && <Btn kind="primary" onClick={() => switchRole(can[0])}>Ganti ke {ROLE[can[0]].label}</Btn>}
      </Empty>
    </div>
  );
}

/** V4-RM-005/007: VIBOXS Connect & profil bisnis — peran sah + grant B2B_COLLABORATION + flag. Server menolak juga (RLS st_business_ctx). */
function NeedB2B({ children }: { children: ReactNode }) {
  const { me } = useAuth();
  const role = me?.active_role;
  const b2b = useB2B(role);
  if (role === 'commander' || b2b.open) return <>{children}</>;
  if (!b2b.ready) return <div className="st-page-in"><div className="st-skel" role="status" aria-label="Memuat…"><span /><span /><span /></div></div>;
  return (
    <div className="st-page-in">
      <Empty title="Kolaborasi bisnis belum dibuka untuk akun ini" icon={I.lock}>
        <p>VIBOXS Connect sedang ditutup untuk QA. Setelah dibuka, fitur ini hanya untuk Company Partner terverifikasi (atau OPC Founder / EDU Contributor) yang diberi izin Kolaborasi Bisnis oleh Commander.
          Peran Business Partner dan Business Collaborator lama sudah digabung ke Company Partner; data kolaborasi lama Anda tetap tersimpan.</p>
      </Empty>
    </div>
  );
}

const CMD: Role[] = ['commander'];
const BIZ: Role[] = B2B_ROLES;

export default function App() {
  const { pathname } = useLocation();
  const { ready, session, me, error, aal } = useAuth();

  useEffect(() => {
    if (pathname.startsWith('/p/')) return; // CV publik mengatur SEO-nya sendiri (noindex sampai profil aktif terbukti)
    applySeo({ origin: STUDIO_ORIGIN, path: pathname === '/' ? '/' : pathname.split('/').slice(0, 2).join('/'), title: pathname === '/' ? 'VIBOXS Studio — Ruang kerja privat ekosistem VIBOXS' : 'VIBOXS Studio', noindex: true });
  }, [pathname]);

  if (pathname === '/') return <Landing />;
  if (pathname.startsWith('/p/')) return <Suspense fallback={null}><Routes><Route path="/p/:slug" element={<CvPublic />} /><Route path="/p/:slug/bukti/:rid" element={<CvPublic />} /></Routes></Suspense>;
  if (pathname.startsWith('/invite/')) return <Routes><Route path="/invite/:token" element={<Invite />} /></Routes>;
  if (PUBLIC.includes(pathname)) {
    return (
      <Routes>
        <Route path="/login" element={<Login />} />
        <Route path="/daftar" element={<Register />} />
        <Route path="/reset" element={<Reset />} />
      </Routes>
    );
  }
  if (!ready) return <div className="st-boot"><span className="st-boot__orb" />Menyiapkan Studio…</div>;
  if (!session) return <Navigate to={`/login?next=${encodeURIComponent(pathname)}`} replace />;
  // AUT-016: akun yang sudah punya authenticator wajib memasukkan kode sebelum workspace terbuka.
  if (aal?.next === 'aal2' && aal.current !== 'aal2') return <MfaChallenge />;
  if (!me) return <div className="st-boot st-boot--err"><b>Studio belum bisa dimuat.</b><span>{error || 'Coba muat ulang halaman.'}</span><button type="button" className="st-btn st-btn--ghost" onClick={() => location.reload()}>Muat ulang</button></div>;
  // Akun tanpa peran tetap boleh mengajukan verifikasi perusahaan (AUT-008) — fitur hiring baru aktif setelah VERIFIED.
  if (!me.roles.length) return <Shell>{pathname === '/company' ? <Suspense fallback={null}><CompanyHome /></Suspense> : <NoRole />}</Shell>;

  return (
    <Shell>
      <Suspense fallback={<div className="st-page-in"><div className="st-skel" role="status" aria-label="Memuat…"><span /><span /><span /></div></div>}>
        <Routes>
          <Route path="/workspace" element={<Workspace />} />
          <Route path="/notifications" element={<Notifications />} />
          <Route path="/settings/profile" element={<Settings />} />
          <Route path="/settings/privacy" element={<Settings />} />
          <Route path="/settings/payout" element={<Need roles={['ranger', 'trainer', 'opc_founder']}><PayoutSettings /></Need>} />
          <Route path="/soon" element={<Soon />} />

          <Route path="/command/applications" element={<Need roles={CMD}><Applications /></Need>} />
          <Route path="/command/people" element={<Need roles={CMD}><People /></Need>} />
          <Route path="/command/leads" element={<Need roles={CMD}><Leads /></Need>} />
          <Route path="/command/missions" element={<Need roles={CMD}><Missions /></Need>} />
          <Route path="/command/missions/:id" element={<Need roles={CMD}><MissionDetail /></Need>} />
          <Route path="/command/edu-review" element={<Need roles={CMD}><EduReview /></Need>} />
          <Route path="/command/payouts" element={<Need roles={CMD}><Payouts /></Need>} />
          <Route path="/command/business" element={<Need roles={CMD}><Business /></Need>} />
          <Route path="/command/config" element={<Need roles={CMD}><Config /></Need>} />
          <Route path="/command/audit" element={<Need roles={CMD}><AuditLog /></Need>} />
          <Route path="/command/edu-orders" element={<Need roles={CMD}><EduOrders /></Need>} />
          <Route path="/command/assessments" element={<Need roles={CMD}><AssessmentQA /></Need>} />
          <Route path="/command/companies" element={<Need roles={CMD}><Companies /></Need>} />
          <Route path="/command/showcase" element={<Need roles={CMD}><ShowcaseReview /></Need>} />
          <Route path="/command/cv" element={<Need roles={CMD}><CvAdmin /></Need>} />
          <Route path="/command/placements" element={<Need roles={CMD}><PlacementAdmin /></Need>} />

          <Route path="/missions/offers" element={<Need roles={['ranger']}><RangerList mode="offers" /></Need>} />
          <Route path="/missions/my" element={<Need roles={['ranger']}><RangerList mode="my" /></Need>} />
          <Route path="/missions/earnings" element={<Need roles={['ranger']}><Earnings /></Need>} />
          <Route path="/missions/:id" element={<Need roles={['ranger']}><RangerMission /></Need>} />

          <Route path="/creator/programs" element={<Need roles={['trainer']}><Programs /></Need>} />
          <Route path="/creator/earnings" element={<Need roles={['trainer']}><Earnings creator /></Need>} />
          <Route path="/creator/wallet" element={<Need roles={['trainer']}><CreatorWallet /></Need>} />
          <Route path="/creator/sales" element={<Need roles={['trainer']}><CreatorSales /></Need>} />
          <Route path="/creator/assessments" element={<Need roles={['trainer']}><CreatorAssessments /></Need>} />

          <Route path="/learn/discover" element={<Need roles={['learner']}><DiscoverPath /></Need>} />
          <Route path="/learn/assessment" element={<Navigate to="/learn/discover" replace />} />
          <Route path="/learn/recommendations" element={<Need roles={['learner']}><Recommendations /></Need>} />
          <Route path="/learn/early-points" element={<Navigate to="/workspace" replace />} />
          <Route path="/learn/apply" element={<Need roles={['learner']}><Apply /></Need>} />
          <Route path="/learn/catalog" element={<Need roles={['learner']}><Catalog /></Need>} />
          <Route path="/learn/checkout/:slug" element={<Need roles={['learner']}><MemberCheckout /></Need>} />
          <Route path="/learn/my" element={<Need roles={['learner']}><MyLearning /></Need>} />
          <Route path="/learn/orders/:orderNo" element={<Need roles={['learner']}><OrderStatus /></Need>} />
          <Route path="/learn/report" element={<Need roles={['learner']}><Report /></Need>} />
          <Route path="/learn/assessments/:id" element={<Need roles={['learner']}><TakeAssessment /></Need>} />
          <Route path="/learn/stars" element={<Need roles={['learner']}><Stars /></Need>} />
          <Route path="/learn/tokens" element={<Need roles={['learner']}><Tokens /></Need>} />
          <Route path="/learn/career" element={<Need roles={['learner']}><Career /></Need>} />
          <Route path="/learn/cv" element={<Need roles={['learner']}><CvPage /></Need>} />

          <Route path="/company" element={<CompanyHome />} />
          <Route path="/company/talent" element={<Need roles={['company_partner']}><Talent /></Need>} />
          <Route path="/company/pipeline" element={<Need roles={['company_partner']}><Pipeline /></Need>} />
          <Route path="/company/services" element={<Need roles={['company_partner']}><CompanyServices /></Need>} />
          <Route path="/company/training" element={<Need roles={['company_partner']}><InhouseTraining /></Need>} />
          <Route path="/showcase" element={<Need roles={['ranger', 'opc_founder']}><ShowcaseProfile /></Need>} />

          <Route path="/business/profile" element={<Need roles={BIZ}><NeedB2B><OrgProfile /></NeedB2B></Need>} />
          <Route path="/business/products" element={<Need roles={BIZ}><NeedB2B><Products /></NeedB2B></Need>} />
          <Route path="/connect/discover" element={<Need roles={BIZ}><NeedB2B><Discover /></NeedB2B></Need>} />
          <Route path="/connect/requests" element={<Need roles={BIZ}><NeedB2B><Requests /></NeedB2B></Need>} />
          <Route path="/connect/workspaces/:id" element={<Need roles={BIZ}><NeedB2B><WorkspaceRoom /></NeedB2B></Need>} />

          <Route path="*" element={<div className="st-page-in"><Empty title="Halaman tidak ditemukan" icon={I.compass}><a href="/workspace">Kembali ke ringkasan</a></Empty></div>} />
        </Routes>
      </Suspense>
    </Shell>
  );
}
