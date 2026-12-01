# Tindakan yang harus Anda lakukan sendiri

Diperbarui: 30 Nov 2026 (setelah WP07). Semua item di sini **tidak bisa** saya kerjakan karena:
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

## B. Midtrans — pembayaran masuk (sedang direview)

| # | Tindakan | Catatan |
| --- | --- | --- |
| B1 | Selesaikan review/aktivasi akun Midtrans (KYB). | Status Anda: masih review. |
| B2 | Setelah aktif: pastikan channel **QRIS** dan **Virtual Account** aktif di dashboard. | Kode sudah mendukung keduanya. |
| B3 | Kabari saya untuk uji bayar sukses di sandbox (U1), lalu nyalakan `edu_payments_enabled`. | Uji berdua: order QA → bayar di simulator → harus PAID_VERIFIED + 1 entitlement + email akses. |

## C. Midtrans Iris — payout otomatis & cek rekening (WP07)

Kerangka sudah dibangun dengan flag `automatic_payouts` **OFF**.

| # | Tindakan | Di mana | Catatan |
| --- | --- | --- | --- |
| C1 | Ajukan produk **Iris (Payouts/Disbursement)** ke Midtrans. Iris adalah produk terpisah dari pay-in dan biasanya butuh perjanjian & KYB tersendiri. | Midtrans sales/account manager | Tanyakan: biaya per transfer, biaya validasi rekening, dan apakah **IP whitelist** wajib (lihat C6). |
| C2 | Di **Iris sandbox**: ambil API key **Creator** dan **Merchant Key** (untuk tanda tangan callback). | Iris Dashboard → Settings | Approver key **tidak** perlu dipasang ke server. |
| C3 | Isi dua secret: `IRIS_CREATOR_KEY` dan `IRIS_MERCHANT_KEY`. | Supabase → Edge Functions → Secrets | Jangan kirim ke chat. Setelah terisi, Commander → Payable & payout → Pengaturan akan menampilkan centang hijau. |
| C4 | Pasang Callback/Notification URL: `https://lbouqcovrnuhahrcnpki.supabase.co/functions/v1/payout-webhook` | Iris Dashboard → Settings | Status PAID hanya dari callback/polling ini. |
| C5 | Putuskan mode persetujuan di Iris: (a) payout tetap di-approve manual di dashboard Iris oleh Approver — **saran saya untuk awal**; atau (b) auto-approve. | Iris Dashboard | Dengan (a), payout tampil "Diproses provider" sampai Anda approve di Iris. Ini lapisan kontrol ketiga. |
| C6 | Bila Iris mewajibkan **IP whitelist**: Supabase Edge Function tidak punya IP tetap. Minta Midtrans menonaktifkan whitelist, **atau** kabari saya untuk merutekan panggilan lewat VPS Anda (IP statis). | Midtrans / saya | Tanpa ini, panggilan produksi akan ditolak. |
| C7 | Isi saldo Iris secukupnya, lalu atur **budget harian** dan **maks per payout**. | Iris Dashboard; Studio → Commander → Payable & payout → Pengaturan | Budget 0 = tidak ada payout otomatis yang lolos gate. |
| C8 | Tunjuk **orang kedua** sebagai Finance. Undang sebagai Operator, lalu beri izin `FINANCE_APPROVE` (kartu "Staf Finance"). | Studio → Orang & undangan; lalu Payable & payout → Pengaturan | Dual control wajib dua orang berbeda. Selama Anda satu-satunya Commander, payout otomatis tidak bisa berjalan dan semua payout jatuh ke Manual Processing. |
| C9 | Uji sandbox berdua: rekening uji → cek bank → ajukan payout → approve Finance → dispatcher → callback. Setelah lulus, ganti `env` ke `production` dan nyalakan flag. | Studio | Saya bantu memeriksa log dan rekonsiliasi. |

### Soal "cek rekening valid"

**Sudah dibangun.**
- Setelah Ranger/Kontributor menyimpan rekening, sistem memanggil Iris `account_validation`.
- Nama pemilik dari bank dicocokkan dengan nama yang diisi:
  - **cocok** → Terverifikasi;
  - **beda** → Finance meninjau;
  - **rekening tidak ditemukan** → Tidak valid, dan payout diblokir.
- Commander/Finance juga bisa menekan "Cek ke bank (Iris)" per rekening.

**Aktif setelah C1–C3 selesai.** Sampai saat itu Finance memverifikasi manual, misalnya dengan transfer uji kecil.

## D. Keputusan bisnis / legal

| # | Keputusan | Dampak |
| --- | --- | --- |
| D1 | Provider WhatsApp (bila notifikasi WA diinginkan). | Sekarang hanya email + in-app. |
| D3 | Review hukum: Privasi, Syarat, Refund, dan teks persetujuan rekening/NPWP. | Halaman legal masih berlabel "menunggu review hukum". |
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

## F. Menutup QA v4 (WP12)

| # | Yang perlu Anda lakukan | Membuka ID |
| --- | --- | --- |
| F1 | Login dengan tiap akun demo (Learner, Contributor, Ranger, Company) di desktop dan HP, lalu ambil screenshot: dashboard, wallet (`/learn/tokens`, `/creator/wallet`), CV (`/learn/cv`), ranking. Saya tidak memasukkan password akun di produksi. | V4-UI-001..004, V4-SR-001/002/007, V4-IH-001 |
| F2 | Uji email nyata: daftar Learner baru, klik verifikasi, buka tautan kedaluwarsa, klik dua kali; buka tautan aktivasi kontributor. | AUT-001..004, AUT-012, V4-AT-010 |
| F3 | Setelah B1–B3: satu pembayaran sandbox lalu produksi (QRIS dan VA) sampai PAID + akses terkirim. | CHE-003/005/006/010/014, V4-FA-001/002 |
| F4 | Review hasil QA dan isi kolom Reviewer, lalu sign-off rilis (Commander/Legal/Finance). | SHO-012 |
