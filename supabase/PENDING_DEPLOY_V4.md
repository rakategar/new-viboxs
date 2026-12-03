# Pending deploy: v4 WP03 + WP04 + WP05 part (branch `v4-wp03-wp04`)

WP05 part = rebrand without pink + Points removed. Company Showcase has not been built.

**Context:** written on 27 Nov 2026 from a Claude Code account that has no Supabase MCP. The SQL below has **not been applied** and the tests have **not been run**. Only `tsc` and `vite build` passed for `build:studio` and `build:edu`.

> **Status 27 Nov 2026 (akun dengan MCP Supabase): langkah 1–5 SELESAI.**
> - Migrasi e, f, f2 (patch sandbox demo: program demo terkirim tanpa tayang), dan g sudah diterapkan.
> - Trigger arsip Points sekarang hanya INSERT/UPDATE, supaya hapus akun (cascade) tetap jalan.
> - `st-notify` v2 sudah di-deploy; tombol email kini berteks gelap di atas oranye.
> - Tes: WP03 29/29, WP04 28/28, Points 10/10, MFA 13/13 (21 RPC), alur publikasi 30/30 (disesuaikan ke v4), isolasi demo 16/16.
> - Advisor: tidak ada temuan baru.

> **Status 29 Nov 2026 — WP05 Company Showcase + WP11 In-house Training: migrasi h & i DITERAPKAN, frontend di-push.**
> - `20261127h_company_showcase` dan `20261127i_inhouse_training_interest` lulus dry-run di produksi (transaksi + ROLLBACK): 29/29 dan 17/17.
> - `apply_migration` butuh persetujuan eksplisit. Terapkan h lalu i, kemudian push frontend (Studio memanggil RPC baru).
> - Perbaikan ikut di `i`: lead dari perusahaan kini punya `source_ref`, karena sebelumnya policy Commander menolak update status lead perusahaan.

## Deploy order (account with Supabase MCP: project `lbouqcovrnuhahrcnpki`)

### 1. Apply the migrations

Use `apply_migration`, in this order:

| # | Migration name | Source file |
|---|---|---|
| 1 | `20261127e_proof_internal_only` | `supabase/migrations/20261127e_proof_internal_only.sql` |
| 2 | `20261127f_program_formats_media` | `supabase/migrations/20261127f_program_formats_media.sql` |
| 3 | `20261127g_points_archive` | `supabase/migrations/20261127g_points_archive.sql` |

`20261127f` patches `st_release_program_payable`, and `20261127g` patches `st_register_learner`, both by text replacement. Each fails loudly if the live definition differs from what it expects.

### 2. Deploy the edge function `st-notify`

Deploy `supabase/functions/st-notify/index.ts` with `verify_jwt=false`. It adds two templates:

- `payout.paid` ("Pembayaran berhasil", sent without the proof attachment);
- `program.published` ("Program tayang").

If this step is skipped, those emails retry 5 times and then end in `failed`. Commander can resend them later with "Coba kirim lagi".

### 3. Run the tests

Run each file through `execute_sql`. Every test file ends with `rollback`. Expected result: every row has `ok = true`.

| Test file | What it covers | Expected |
|---|---|---|
| `supabase/tests/v4_proof_internal_only.sql` | V4-BP-005..010, V4-MG-001, RAN-012 | all `ok = true` |
| `supabase/tests/v4_publish_formats.sql` | V4-PF-001..015 | all `ok = true` |
| `supabase/tests/v4_points_archive.sql` | V4-TV-001..003, V4-MG-002 | all `ok = true` |
| `supabase/tests/commander_mfa.sql` | MFA regression | 21 RPCs guarded (18 + `st_set_staff_permission`, `st_payment_add_proof`, `st_review_draft`) |
| `v4_demo_isolation.sql`, `v4_activation.sql`, `v4_company_application.sql`, `edu_company_firewall.sql`, `edu_publish_learning_flow.sql` | Regression | unchanged |

Note: `v4_publish_formats.sql` and `v4_proof_internal_only.sql` insert rows directly into `storage.objects` to simulate uploads. If storage rejects direct inserts, replace that part with an upload through the API.

### 4. Check the advisors

Run `get_advisors` for security, then performance. The expected new objects are:

- **Tables:** `st_staff_permissions`, `st_payment_proofs`, `st_program_reviews`. All have RLS enabled.
- **Buckets:** `st-program-media` (private) and `edu-media` (public).

### 5. Merge and deploy the frontend

Merge `v4-wp03-wp04` into `main`, push, and wait for Vercel to report READY.

### 6. Check in the browser

Do these checks with the demo accounts (credentials are in the internal RAHASIA file):

- **Contributor:** for each format (ebook, webinar, workshop, kit, ecourse):
  - only the relevant fields appear;
  - the cover can be cropped and saved;
  - submitting without a cover is rejected.
- **Commander:**
  - "Setujui & tayangkan" publishes the program in one click;
  - the cover appears on EDU with the correct aspect ratio;
  - "Tayangkan ulang" does not create a duplicate.
- **Ranger/Contributor Earnings:** shows "Pembayaran berhasil" with a masked reference and no proof button.
- **Commander Payouts:**
  - "Lihat bukti" opens a 60-second link;
  - "Ganti bukti" creates version 2.
- **Rebrand (light + dark), no pink:**
  - primary buttons are orange `#FF4A26` with dark text;
  - run axe/Lighthouse for WCAG AA contrast on the landing page, Workspace and forms;
  - `/learn/early-points` redirects to `/workspace`.

## Behaviour changes to be aware of

- **Program approval publishes immediately.** There is no longer a "Kirim ke EDU" step followed by a separate publish in the CMS. Drafts that are already in `publish_queued` are published when "Tayangkan ulang" is pressed.
- **Old drafts in `submitted` cannot be approved yet.** They have no cover upload or format fields. Ask the contributor to revise them.
- **Ranger/Contributor can no longer open transfer proofs at all.** Old signed URLs expire on their own (300 seconds).
- **Access to proofs ("evidence"):**
  - Commander has access.
  - An Operator has access only with the `FINANCE_EVIDENCE` permission, granted via `st_set_staff_permission`.
  - There is no UI yet for granting that permission.
- **Points are removed:**
  - the Learner Workspace card is replaced by "Star & Token";
  - the flag is OFF and locked;
  - `st_points` is read-only and visible to Commander only;
  - points are not converted to Token.
- **The "Pembayaran berhasil" email and the "Program tayang" email** are sent only after `st-notify` is redeployed.
- **KIT is treated as a digital product**, like an e-book: it appears in the Digital Library, uses the 7-day refund window for profit sharing, and is delivered as a file through `edu-private`.

## Known gaps (follow-ups)

- **Media validation is client-side only.** Magic bytes are checked in the browser and the cover is re-encoded to WebP, which strips EXIF. The server enforces only the bucket MIME allowlist and the 5 MB limit. A `media-intake` edge function with server-side scanning (ADR-3) does not exist yet.
- **Old public cover files are not deleted.** When a cover is replaced, the old file stays in `edu-media`.

## 2026-11-29 — WP06 Discover My Path naratif (DITERAPKAN: migrasi 20261129a, st-ai v6, st-notify v3, frontend Studio)
- Migrasi `20261129a_discovery_narrative.sql` — dry-run produksi + `tests/v4_discovery_weekly.sql`: 35/35 (rollback).
- Urutan deploy wajib: (1) apply migrasi → (2) deploy edge `st-ai` + `st-notify` → (3) push frontend Studio.
  Frontend sebelum migrasi = halaman learner error (RPC `st_my_path` belum ada).
- Flag baru: `discovery_policy` (ON, 7 hari, min 80/40 karakter), `discovery_reminder_email` (OFF — pengingat in-app saja sampai disetujui).
- Cron baru `st-discovery-reminders` 01:00 UTC (08:00 WIB), dedupe per (orang, tanggal jatuh tempo).
- Dampak data nyata: 3 learner lama berstatus DISCOVERY_REQUIRED (harus menulis 6 narasi sekali untuk rekomendasi personal); akses program tidak berubah.

## WP07 — Rekening bank + kerangka payout Midtrans Iris (DITERAPKAN 30 Nov 2026)
- Migrasi `20261130a` + `20261130b` (Finance approver bisa melihat antrean) + `20261130c` (helper internal ditutup dari klien) diterapkan. Tes `v4_beneficiary_payout.sql` 48/48 (rollback). Edge: payout-dispatch v1, payout-webhook v1, st-notify v4.
- Edge function baru: `payout-dispatch`, `payout-webhook` (keduanya `verify_jwt=false`, cek auth sendiri). `st-notify` + template `security.bank_changed`.
- Flag `automatic_payouts` OFF; provider `none`; budget 0. Cron `st-payout-dispatch` tiap 10 menit, hanya saat flag ON dan ada pekerjaan.
- Tindakan user: lihat `TINDAKAN_ANDA.md` bagian C.

## WP08 — Konsolidasi role COMPANY_PARTNER (DITERAPKAN 30 Nov 2026)

- Migrasi `20261130d_company_partner_merge.sql`:
  - `st_role_migration_log` (snapshot + antrean Commander) dan `st_feature_grants` (`B2B_COLLABORATION`).
  - `st_business_ctx()` kini = Commander, atau flag `b2b_connect_enabled` ON + grant B2B + peran aktif company_partner/opc_founder/trainer + bukan Ranger aktif. Peran lama tidak dikenali lagi.
  - Peran lama tidak bisa diberikan: patch `st_issue_invite`, `st_apply`, `st_set_grant`, `st_accept_invite_by_id`.
  - `st_role_migration_run('v4-wp08')`: hanya pemilik perusahaan VERIFIED/ACTIVE yang dipetakan. Selain itu masuk antrean. Grant lama di-suspend, tidak dihapus.
  - Flag `b2b_connect_enabled` → OFF.
  - Rollback: `select public.st_role_migration_rollback('v4-wp08');` (service role).
- Dampak data nyata (dry-run 30 Nov): 0 dipetakan otomatis; 1 Business Partner → antrean "perlu verifikasi organisasi" (akun kehilangan akses Connect sampai ditinjau); 1 undangan collaborator pending → tidak bisa diterima, ditinjau Commander.
- Tes: `supabase/tests/v4_role_merge.sql` — 37/37 di produksi setelah migrasi (rollback). Hasil nyata: 1 Business Partner → antrean, 1 undangan → ditinjau, 0 grant B2B.
- Frontend: menu & rute `/connect/*`, `/business/*` mengikuti `st_business_ctx()`; tab "Migrasi peran" di Commander → OPC & Connect; halaman tanpa peran memberi tahu peran lama sedang ditinjau; aplikasi Business Partner diganti tautan pendaftaran perusahaan.

## WP09 — Profil Profesional / CV + halaman publik + PDF QR (DITERAPKAN 30 Nov 2026)

- Migrasi `20261130e_cv_profile.sql`:
  - Tabel `st_cv_profiles` (privasi per field `field_visibility`: private/hiring/public; kontak default privat; `version` naik di setiap perubahan), `st_cv_work`/`st_cv_education`/`st_cv_certs` (`source` hanya `self_reported`), `st_cv_portfolio`.
  - Rekam EDU diturunkan (`st_cv_edu_records`): kehadiran terverifikasi + asesmen lulus pada program yang dimiliki. Tidak bisa diisi tangan.
  - `st_cv_entitlements` (sumber `order` — diwire saat checkout dibuka — atau `complimentary` oleh Commander: alasan + MFA + audit), `st_cv_publications` (consent wajib, revoke, expired), `st_cv_slug_tombstones` (anti hijack), `st_cv_exports` (idempoten per versi+template), bucket privat `cv-exports`.
  - RPC: `st_my_cv`, `st_cv_preview`, `st_cv_publish`, `st_cv_revoke`, `st_cv_public` + `st_cv_proof` (anon), `st_cv_for_company` (level hiring, tanpa kontak, Ranger aktif/blokir → null), `st_cv_grant_comp`, `st_cv_revoke_ent`, `st_cv_admin_list`; service role: `st_cv_export_claim`, `st_cv_export_done`, `st_cv_expiry_sweep` (cron `st-cv-expiry` harian: pengingat 30/7 hari, tanpa autocharge, tandai expired).
  - Flag `paid_cv_checkout` OFF; config Core Rp49.000 / Premium Rp79.000 per 12 bulan, `hpp_confirmed=false`.
- Edge function baru `cv-export` (verify_jwt=true; pdf-lib + qrcode; deterministik; signed URL 10 menit).
- Tes `supabase/tests/v4_cv_profile.sql`: 50/50 di produksi setelah migrasi (rollback; termasuk daftar Commander, cabut paket, export_done). Dry-run sebelumnya 46/47 karena urutan skrip tes. Advisors: hanya peringatan definer yang disengaja; fungsi service-only tidak terekspos. Edge `cv-export` v1 aktif.
- HOLD (checkout OFF): V4-CV-007, 008, 010 (bayar QRIS/VA, diskon token) — butuh HPP dari Finance (TINDAKAN_ANDA D5). V4-CV-012 (scan QR) diuji setelah ada CV publik.
- Frontend Studio: `/learn/cv` (editor + rekam EDU + publikasi + PDF), `/p/:slug` & `/p/:slug/bukti/:id` (publik, noindex sampai profil aktif), `/command/cv` (komplimen & cabut paket).

## WP10 — Wallet dua role + Promoted Placement (DITERAPKAN 1 Des 2026)

- Migrasi `20261201a_wallet_placement.sql`:
  - `edu_policy` → `edu-policy-v1.1` (tambah cap CV 20%, placement 20%, minimum tunai 80/90%, pengingat kedaluwarsa 30 hari).
  - `st_token_ledger` append-only: kolom `ref`, `program_id`, `policy_version`, `parent_id`, `settled_at`, `reminded_at`; cek tanda delta per state; trigger `g_st_token_guard` (hanya RESERVED→SPENT/RELEASED dan AWARDED→AVAILABLE).
  - Saldo FIFO per lot (`st_token_lots`, `st_token_balance`), cap per penggunaan (`st_token_cap`), hold atomik dengan advisory lock (`st_token_reserve`, menolak selama `token_redemption_enabled` OFF), `st_token_settle`, `st_token_award` (idempoten), `st_token_reverse_ref` (refund = baris REVERSED), trigger kredit Contributor T/10 token dari split penjualan bertoken, `st_token_expiry_sweep` (EXPIRED + pengingat sekali).
  - Tabel `st_promoted_placements` (label wajib "Promosi"; klien hanya baca miliknya), flag `paid_placement_enabled` OFF (harga slot `null`), `st_placement_request` (Contributor, program miliknya, H+2, butuh flag + harga), `st_placement_decide` (Commander + MFA + audit), `st_placement_activate` (service role saja — menunggu pembayaran terverifikasi), `st_placement_sweep`, `edu_promotions(slot)` publik.
  - `st_my_wallet()` untuk Learner + Contributor. Cron `st-token-expiry` 01:45 UTC.
- Tes `supabase/tests/v4_wallet_placement.sql` — dry-run 2026-12-01: 54/54; setelah migrasi diterapkan (rollback): **54/54**. Tes CV dipulihkan: 50/50.
- Studio: `/learn/tokens` (wallet Learner baru), `/creator/wallet` (Wallet Contributor), `/command/placements` (antrean Promosi). Frontend di-push setelah migrasi diterapkan.
- Belum: slot "Promosi" di situs EDU (RPC `edu_promotions` siap; tidak ada yang tayang selama flag OFF), checkout token di EDU/CV/placement (menunggu D4/D5/D8), animasi cairan emas wallet (§07.7).

## WP12 — QA v4 penuh + laporan (1 Des 2026)

- Regresi semua tes SQL di produksi setelah migrasi 20261201a (transaksi + rollback, 0 akun uji tersisa): 18 file, **513/513**.
- Empat asersi tes usang diperbaiki (bukan bug produk):
  - `commander_mfa`: RPC ber-MFA kini 32, bukan 21.
  - `studio_firewall`: konteks bisnis v4 butuh flag `b2b_connect_enabled` + fitur `B2B_COLLABORATION`; org dihitung per nama karena produksi punya org nyata; Ranger aktif tetap tak bisa discover.
  - `v4_company_showcase`: notifikasi Commander dibaca sebagai service (pemilik memang tak melihatnya).
  - `v4_beneficiary_payout`: cek verifikasi oleh Ranger memanggil RPC dengan id acak supaya guard RPC yang teruji.
- Matriks 302 ID: 231 PASS · 39 HOLD · 28 BLOCKED · 4 NOT_RUN · 0 FAIL (P0/P00: 149 PASS, 20 BLOCKED, 7 HOLD, 1 NOT_RUN). File hasil di folder dokumen v2 (tidak di-commit).
- Advisor keamanan: hanya fungsi publik yang disengaja + tabel deny-all; leaked password protection masih OFF (TINDAKAN_ANDA A3).
- Vercel: 4 proyek READY di 41b958c. Langkah penutup QA untuk Anda: TINDAKAN_ANDA bagian F.

## v4.1 — DOKU QRIS, pencairan manual, CMS Commander, manajemen akun (DITERAPKAN 2 Des 2026)

- Migrasi `20261202a_doku_withdrawals_cms.sql` diterapkan (termasuk `grant execute on is_admin() to anon` — kebijakan baca katalog publik memanggilnya).
- Edge: `edu-checkout` v6 (DOKU Checkout, `payment_method_types: ["QRIS"]`), `edu-order` v5 (DOKU Check Status), `doku-webhook` v1 (baru, verify_jwt off), `midtrans-webhook` v11 (stub 410), `st-admin-user` v1 (baru; ban/unban/reset oleh Commander).
- Secret yang dibutuhkan: `DOKU_CLIENT_ID`, `DOKU_SECRET_KEY`, `DOKU_IS_PRODUCTION`. Tanpa itu `doku-webhook` menjawab 503 dan checkout berbayar tetap tertutup (flag `edu_payments_enabled` juga OFF).
- Payout otomatis: flag `automatic_payouts` OFF, cron `st-payout-dispatch` dihapus; fungsi WP07 tetap ada (tes 48/48).
- Tes: `v41_withdrawal_doku_cms.sql` 36/36, `commander_mfa` 14/14 (35 RPC ber-MFA), `edu_commerce_transitions` 12/12 + 6/6, `v4_beneficiary_payout` 48/48 (semua rollback di produksi).
- Akun demo `@demo.viboxs.com` dihapus (cascade: 1 perusahaan demo, 1 draf demo).

## v4.1 email (3 Des 2026)
- Migrasi `20261203a_edu_access_mail_outbox` DITERAPKAN: trigger `q_edu_access_mail` (order → FULFILLED ⇒ st_outbox `edu.access`), RPC Commander `edu_resend_access_email`. Uji `tests/v41_edu_access_mail.sql` 8/8.
- Edge: st-notify v9 (template baru + email akses EDU), doku-webhook v6, edu-checkout v13, edu-order v10 (tanpa SMTP langsung; hanya membangunkan st-notify).
- Template Auth Supabase: `supabase/templates/auth/*.html` — dipasang manual di dashboard (TINDAKAN_ANDA §H).
