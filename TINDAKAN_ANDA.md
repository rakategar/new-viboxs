# Tindakan yang harus Anda lakukan sendiri

Diperbarui: 3 Des 2026 (v4.1: DOKU QRIS, pencairan manual, akun demo dihapus; email Auth lewat SMTP sendiri — bagian H). Semua item di sini **tidak bisa** saya kerjakan karena:
- butuh login ke dashboard pihak ketiga, kontrak, atau dokumen legal; atau
- melibatkan kata sandi / API key yang tidak boleh lewat chat; atau
- merupakan keputusan bisnis/hukum.

Jangan pernah menempel API key, server key, atau kata sandi di chat. Isi langsung di dashboard yang disebut.

Urutan di bawah = urutan yang saya sarankan.

---

## A. Keamanan akun (lakukan dulu)

| # | Tindakan | Di mana | Kenapa |
| --- | --- | --- | --- |
| A1 | Daftarkan authenticator (TOTP) untuk akun Commander, lalu nyalakan flag `commander_mfa_required`. | Studio → Feature flags / halaman MFA | Membuka nomor rekening lengkap (WP07) **wajib** sesi MFA (aal2). Tanpa ini tombol "Tampilkan 30 detik" selalu ditolak. |
| A2 | Atur URL Auth: Site URL `https://studio.viboxs.com`; Redirect URLs `https://studio.viboxs.com/**`, `https://edu.viboxs.com/**`, `http://localhost:5176/**`. | Supabase → Authentication → URL Configuration | Link email (daftar, reset, undangan) harus mendarat di Studio, bukan localhost. |
| A3 | Nyalakan *Leaked password protection*. | Supabase → Authentication → Password security | Menolak kata sandi yang pernah bocor. |
| A4 | Rotasi secret yang pernah tertulis di chat: password SMTP dan API key DeepSeek. Setelah rotasi, perbarui secret `SMTP_PASS` dan `DEEPSEEK_API_KEY`. | Penyedia SMTP & DeepSeek → Supabase → Edge Functions → Secrets | Nilai lama sudah pernah terekspos. |

## B. DOKU — pembayaran masuk (QRIS saja)

Kode sudah memakai DOKU Checkout dengan kanal **QRIS saja** (edge `edu-checkout`, `doku-webhook`, `edu-order`). Midtrans dimatikan; endpoint `midtrans-webhook` kini hanya menjawab 410.

| # | Tindakan | Di mana | Catatan |
| --- | --- | --- | --- |
| B1 | **Regenerate Secret Key** DOKU. Kunci yang sekarang sudah pernah tertempel di chat, jadi anggap bocor. | DOKU Dashboard → API Keys → Regenerate Secret Key | Lakukan sebelum B2. |
| B2 | Isi tiga secret: `DOKU_CLIENT_ID` (Client ID, `BRN-…`), `DOKU_SECRET_KEY` (Secret Key **baru**), `DOKU_IS_PRODUCTION` = `false` dulu (sandbox). | Supabase → Edge Functions → Secrets | API Key `doku_key_…` dan DOKU Public Key **tidak** dipakai (itu untuk SNAP); tidak perlu diisi. Jangan kirim ke chat. |
| B3 | Pasang Notification URL untuk QRIS/Checkout: `https://lbouqcovrnuhahrcnpki.supabase.co/functions/v1/doku-webhook` | DOKU Dashboard → Settings → Notification / Payment Settings | Request juga mengirim `override_notification_url` yang sama, tapi tetap pasang di dashboard. |
| B4 | Pastikan kanal **QRIS** aktif di Checkout (sandbox lalu production). | DOKU Dashboard → Configuration → Checkout Page | Bila QRIS belum aktif, minta ke tim DOKU. |
| B5 | Kabari saya untuk uji bayar sandbox (order QA → bayar QRIS simulator → harus PAID_VERIFIED + 1 akses + email). Setelah lulus: ganti `DOKU_IS_PRODUCTION` = `true` dan nyalakan `edu_payments_enabled`. | Chat + Studio → Feature flags | Status lunas hanya dari webhook bertanda tangan / Check Status API, tidak pernah dari redirect. |
| B6 | Hapus secret Midtrans lama: `MIDTRANS_SERVER_KEY`, `MIDTRANS_SIGNATURE_KEY`, `MIDTRANS_IS_PRODUCTION`, `IRIS_*`. | Supabase → Edge Functions → Secrets | Tidak dipakai lagi. |

## C. Pencairan honor (manual, lewat pengajuan)

Payout otomatis (Iris) **dimatikan** dan cron dispatcher dihapus. Alurnya sekarang:

1. Ranger / Contributor mengisi rekening.
2. Mereka menekan **Ajukan pencairan** di Pengaturan → Rekening & payout (atau di halaman Pendapatan).
3. Biaya admin **Rp10.000 per pencairan** dipotong dari nominal. Minimal Rp50.000. Satu pengajuan aktif per orang.
4. Commander membuka **Payable & pencairan → Pengajuan pencairan**, mentransfer jumlah *bersih*, lalu mencatat referensi + bukti bank. Batas waktunya **3 hari kerja** (Senin–Jumat; libur nasional belum dihitung).
5. Penerima mendapat notifikasi + email "Pembayaran berhasil" tanpa lampiran bukti.

| # | Tindakan | Catatan |
| --- | --- | --- |
| C1 | **Daftarkan authenticator (TOTP)** di akun Commander (lihat A1). | Nomor rekening lengkap hanya bisa dibuka dengan MFA. Tanpa itu Anda tidak bisa melihat nomor tujuan transfer. |
| C2 | Bila ingin mengubah biaya / minimum / SLA: flag `payout_withdrawal` → `config` (`fee_idr`, `min_idr`, `sla_workdays`). | Minimum Rp50.000 adalah default dari saya — ubah bila perlu. |
| C3 | Ubah teks Syarat/Kebijakan agar menyebut biaya admin Rp10.000 per pencairan dan estimasi 3 hari kerja. | Bagian dari review hukum (D3). |

## D. Keputusan bisnis / legal

| # | Keputusan | Dampak |
| --- | --- | --- |
| D1 | Provider WhatsApp (bila notifikasi WA diinginkan). | Sekarang hanya email + in-app. |
| D3 | Review hukum: Privasi, Syarat, Refund (sekarang lewat DOKU QRIS), biaya pencairan, dan teks persetujuan rekening/NPWP. | Halaman legal masih berlabel "menunggu review hukum". |
| D4 | Sign-off Legal & Finance untuk penukaran token. | `token_redemption_enabled` tetap OFF. |
| D5 | HPP/harga CV Premium (WP09) dari Finance. | `paid_cv_checkout` tetap OFF sampai ada angka. |
| D8 | Harga slot Promosi (per minggu) + terms penempatan berbayar dari Finance & Legal (WP10). | `paid_placement_enabled` tetap OFF; Contributor hanya melihat "Segera hadir". |
| D6 | Setujui email pengingat Discover My Path. | `discovery_reminder_email` OFF; sekarang hanya pengingat in-app. |
| D7 | Data lama: 2 pendaftaran Company di `submissions` (VBX-78PRZ4, VBX-U4Z36V), 1 akun Business Partner lama, dan 1 undangan collaborator pending. Setelah WP08 diterapkan, putuskan per akun di Studio → OPC & Connect → **Migrasi peran** (minta daftar perusahaan, beri izin Kolaborasi Bisnis, atau tandai selesai). | Tanpa keputusan, akun Business Partner lama tidak punya peran aktif. |

## E. Persetujuan teknis yang menunggu Anda (di chat)

- (Selesai 30 Nov) Migrasi WP07 sudah diterapkan.
- (Selesai 30 Nov) Migrasi WP08 sudah diterapkan. Tinjau 2 item di OPC & Connect → Migrasi peran (lihat D7).
- (Selesai 30 Nov) Migrasi WP09 + edge function `cv-export` sudah diterapkan. Checkout CV tetap OFF sampai D5. Untuk mencoba halaman publik/PDF: Commander → Profil & CV → Beri paket komplimen (wajib alasan, tercatat di audit).
- (Selesai 1 Des) Migrasi WP10 sudah diterapkan: wallet Learner (`/learn/tokens`), Wallet Contributor (`/creator/wallet`), antrean Promosi (`/command/placements`). Penukaran token tetap OFF (D4); Promosi tetap OFF sampai D8.
- (Selesai 1 Des) WP12 QA v4: 302 ID diisi (231 PASS · 39 HOLD · 28 BLOCKED · 4 NOT_RUN · 0 FAIL), regresi 18 tes SQL 513/513. Hasil & tracker ada di folder dokumen v2 (`…_QA_ACCEPTANCE_HASIL_v4_2026-12-01.csv` / `.xlsx`); laporan PDF `~/Documents/Laporan-Progres-VIBOXS-Web-01Des2026.pdf`.

- (Selesai 3 Des) Uji bayar **DOKU QRIS production Rp1.000** lulus: invoice EDU261203-BDF12DC6 → webhook bertanda tangan valid → FULFILLED + 1 akses. Jendela uji `edu_qa_live_test` sudah dimatikan. Uji sandbox belum (butuh kunci sandbox DOKU).
- (Selesai 3 Des) `edu_payments_enabled` **ON** atas perintah Anda — program publik berbayar kini bisa dibayar dengan QRIS. Saat ini belum ada program yang tayang.
- (Selesai 3 Des) `SMTP_PASS` sudah Anda perbarui; email akses order uji EDU261203-BDF12DC6 terkirim ulang lewat SMTP (status `sent_smtp`). Email akses EDU kini lewat antrean `st_outbox` (retry otomatis) + tombol Commander **Kirim ulang email akses** di detail order.

## F. Menutup QA v4 (WP12)

| # | Yang perlu Anda lakukan | Membuka ID |
| --- | --- | --- |
| F1 | Akun demo sudah **dihapus** (2 Des). Ambil screenshot dengan akun nyata: Commander (`admin@viboxs.com`) dan Ranger (`tegarrakaw@gmail.com`) di desktop dan HP: dashboard, Rekening & payout + Ajukan pencairan, antrean pencairan Commander. Learner/Contributor/Company: pakai akun nyata saat sudah ada. | V4-UI-001..004, V4-SR-001/002/007, V4-IH-001 |
| F2 | Uji email nyata: daftar Learner baru, klik verifikasi, buka tautan kedaluwarsa, klik dua kali; buka tautan aktivasi kontributor. | AUT-001..004, AUT-012, V4-AT-010 |
| F3 | Setelah B1–B5: satu pembayaran QRIS sandbox lalu produksi sampai PAID + akses terkirim. | CHE-003/005/006/010/014, V4-FA-001/002 |
| F4 | Review hasil QA dan isi kolom Reviewer, lalu sign-off rilis (Commander/Legal/Finance). | SHO-012 |

## G. Akun (v4.1, 2 Des 2026)

| # | Tindakan | Catatan |
| --- | --- | --- |
| G1 | `admin@viboxs.com` (Commander) dan `tegarrakaw@gmail.com` (Ranger) **sudah ada** sejak 19–20 Nov. Saya tidak membuat akun baru dan tidak mengisi password apa pun. Semua pengaturan Commander sudah berada di akun ini (tidak pernah ada Commander demo), jadi tidak ada yang perlu dipindahkan. | — |
| G2 | Atur password sendiri: masuk lalu Profil & privasi → **Keamanan akun → Ganti password**. Bila lupa: halaman login → Lupa password (tautan ke email). | Password yang tertulis di chat sebaiknya **tidak** dipakai — pilih yang baru. |
| G3 | Akun demo `demo.*@demo.viboxs.com` (4 akun + 1 perusahaan demo + 1 draf demo) sudah dihapus permanen. File `AKUN_DEMO_STUDIO_RAHASIA.md` (bila masih ada di komputer Anda) boleh dihapus. | — |
| G4 | Manajemen user: Studio → **Orang & undangan** → Kelola. Commander bisa memberi/menangguhkan/mencabut peran, mengirim tautan atur ulang password, dan memblokir/membuka blokir login (wajib alasan, tercatat di audit). | Akun Commander tidak bisa diblokir dari sana. |
| G5 | CMS EDU (`edu.viboxs.com/admin`) kini bisa dimasuki **semua Commander aktif** dengan email + password Studio. Sampul program bisa diunggah langsung. | — |

## H. Email Auth Supabase (reset password, verifikasi daftar) — 3 Des 2026

**Kenapa email reset datang dari `noreply@mail.app.supabase.io`?** Secret `SMTP_PASS` di Edge Functions hanya dipakai email buatan kita (undangan, email akses EDU, notifikasi, form). Email **Auth** (verifikasi daftar, reset password, ganti email) dikirim oleh layanan Auth Supabase dengan SMTP bawaannya. SMTP bawaan itu juga dibatasi sangat ketat (beberapa email per jam) dan hanya untuk uji — pendaftar sungguhan bisa tidak menerima email verifikasi. Pengaturannya terpisah dan hanya bisa diubah di dashboard (butuh password SMTP, jadi tidak saya isi).

| # | Tindakan | Di mana |
| --- | --- | --- |
| H1 | **Aktifkan Custom SMTP**: Enable Custom SMTP = ON. Sender email = alamat yang sama dengan secret `SMTP_USER` (mis. `admin@viboxs.com` / `noreply@viboxs.com` — harus mailbox Mailspace yang boleh mengirim). Sender name = `VIBOXS`. Host, Port, Username = sama dengan secret `SMTP_HOST` / `SMTP_PORT` / `SMTP_USER`; Password = password Mailspace yang baru (ketik langsung, jangan lewat chat). | Supabase → Authentication → **Emails → SMTP Settings** |
| H2 | Naikkan batas kirim: **Rate limit for sending emails** ≥ 30/jam (default setelah custom SMTP). | Authentication → Rate Limits |
| H3 | **Ganti template** (subjek + isi). Salin isi file berikut ke tab yang sesuai, ganti subjek sesuai daftar: | Authentication → **Emails → Templates** |
|  | • Confirm signup → `supabase/templates/auth/confirmation.html` — *Konfirmasi email akun VIBOXS Studio* | |
|  | • Reset password → `recovery.html` — *Atur ulang password akun VIBOXS Studio* | |
|  | • Change email address → `email_change.html` — *Konfirmasi perubahan email akun VIBOXS Studio* | |
|  | • Magic link → `magic_link.html` — *Tautan masuk VIBOXS Studio* | |
|  | • Invite user → `invite.html` — *Undangan bergabung ke VIBOXS Studio* | |
|  | • Reauthentication → `reauthentication.html` — *Kode verifikasi VIBOXS Studio* | |
|  | • (Security notifications, bila tersedia) Password changed → `password_changed_notification.html` — *Password akun VIBOXS Studio telah diubah*, lalu aktifkan | |
| H4 | Pastikan **Email OTP expiration = 3600 detik** (template menyebut "berlaku 1 jam") dan **Site URL** = `https://studio.viboxs.com`, Redirect URLs berisi `https://studio.viboxs.com/**`. | Authentication → Sign In / Providers → Email; URL Configuration |
| H5 | Uji: Studio → login → **Lupa password** ke email Anda. Pengirim harus `VIBOXS <alamat Anda>`, bukan Supabase. Cek juga folder Spam; bila masuk spam, minta Mailspace/DNS: SPF, DKIM, DMARC untuk `viboxs.com` (perubahan DNS = keputusan Anda). | — |

Daftar subjek juga ada di `supabase/templates/auth/SUBJECTS.txt`.
