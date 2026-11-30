# Analisa FIM v1.8.0

Dasar: backend `551b36a` (v1.7.1), frontend `3f4cee4` (v1.7.1).

**Status: Fase 1 disetujui (K-1–K-9, 30 November 2026); Fase 2 dan Fase 3
selesai** di branch `release/1.8.0`. Hasilnya ada di bagian *Fase 2* dan
*Fase 3* di akhir dokumen; bagian di antaranya adalah analisis Fase 1
seperti saat disetujui (butir bertanda MENUNGGU KEPUTUSAN sudah
diputuskan sesuai rekomendasi).

Nomor butir mengikuti daftar final (A-xx, B-xx). Butir C-01–C-06 di luar
cakupan repository ini dan tidak dibahas.

## Ringkasan Fase 0

| Butir | Status | Bukti |
| --- | --- | --- |
| A-02 | Terbukti ada | `frontend-fim/src/pages/DashboardPage.tsx:125` (`Panel` tanpa `'status'`), `:239-240` (hanya cabang `fulfilled`) |
| A-03 | Terbukti ada | 129 pemakaian `text-[9px]`/`text-[10px]`/`text-[11px]` di `src/` |
| A-04 | Terbukti ada | `AuditTrailPage.tsx:449` (`min-w-[820px]`) |
| A-05 | Terbukti ada, dengan koreksi | Lihat A-05: backup berkala berisi **ekspor JSON ledger**, bukan `fim.db` |
| B-02 | Terbukti ada | `deploy/install.sh:114-115` (`install … fim.new`, `mv`) tanpa cadangan |
| B-03 | Terbukti ada, dengan koreksi | Kondisi `migrate-from-fim-ipl.sh:58` **tidak mati** pada dry run (lihat B-03); `install.sh:107` melewati `override.conf` yang sudah ada |
| B-04 | Terbukti ada, dengan koreksi | 17 kunci tanpa `exclude_globs`; tetapi default tetap berlaku (lihat B-04) |
| B-05 | Terbukti ada | Tidak ada `.github/` di kedua repo |
| B-06 | Terbukti ada | 0 berkas test, tidak ada skrip `test` di `package.json` |
| B-08 | Terbukti ada | `internal/api/middleware/auth.go:24-31`, `internal/backup/backup.go:325-335`, tes `auth_test.go:207`, `backup_test.go:251` |
| B-10 | Terbukti ada (di repo: tidak ada CI) | Bagian VPS bukan tugas repo |
| B-11 | Terbukti ada | `go list -m -u`: bbolt v1.4.3 [v1.5.0], testify v1.10.0 [v1.12.1], cobra v1.8.1 [v1.10.2], pflag v1.0.6 [v1.1.0] |
| B-12 | Terbukti ada | `cmd/verify/main.go`: hanya satu argumen posisi |
| B-13 | Terbukti ada | `scripts/demo-attack.sh:23`, `scripts/dev.sh:18` menerima `FIM_DEV_ROOT` apa pun; `attack_sim.sh:23` dan `attack_sim.ps1:15` hanya memeriksa `wp-config.php` di tingkat atas |
| B-14 | Terbukti ada | `deploy/install.sh:46` hanya `go build` |
| B-15 | Sebagian | Frontend sudah menutup `.env`, `*.env`, `.env.*` (`frontend-fim/.gitignore:14-17`); backend belum |
| B-16 | Terbukti ada | `deploy/nginx/fim.conf` dan `docs/DEPLOY.md` menyajikan Nginx statis tanpa menyebut bahwa produksi memakai PM2 `:3001` |
| B-17 | Terbukti ada | `ReleaseResult` (`api.ts`), `FormatLang` (`format.ts`), `UserRole` (`auth.tsx`) tidak dipakai di luar berkasnya; `ApiErrorInfo` (`errors.ts:5`) adalah tipe kembalian `apiErrorInfo` (`:14`) |
| B-18 | Terbukti ada | `npm audit`: 9 moderate (`minimatch`), `--omit=dev`: 0 |
| B-19 | Terbukti ada | Tidak ada `Dockerfile`/compose di kedua repo |

Koreksi nama yang disebut di daftar sudah dicocokkan dengan kode:
`forEachBlockNewestFirst` (ledger), `scanner.MinWorkers`/`MaxWorkers` dan
`scanner.MinIntervalSec`/`MaxIntervalSec`. Worker pool hashing masih
dipakai; hanya langkah compare yang sekuensial.

## Keputusan (semua disetujui sesuai rekomendasi)

| No. | Keputusan | Rekomendasi |
| --- | --- | --- |
| K-1 | A-03: huruf minimal 12 px untuk isi tabel dan teks bantuan | Setuju, terbatas pada isi tabel dan teks bantuan; label sidebar 9 px tetap |
| K-2 | A-04: kartu Audit Trail di bawah `md` | Tunda: layout baru di halaman terpenting, risikonya lebih besar dari manfaat di putaran terakhir |
| K-3 | B-08: hapus issuer `fim-ipl` dan header `X-FIM-IPL-*` | Setuju, **dengan syarat** penerima webhook produksi (bila ada) sudah membaca `X-FIM-*` |
| K-4 | B-19: Dockerfile + compose untuk lokal saja | Setuju |
| K-5 | B-11: naikkan bbolt ke 1.5.0 | Setuju bila seluruh tes termasuk `-race` hijau; testify ikut naik; cobra/pflag dibiarkan (lihat B-11) |
| K-6 | B-18: `npm audit fix` (dev) atau cukup dicatat | `npm audit fix` bila lint dan build tetap hijau; bila tidak, cukup dicatat |
| K-7 | A-05: jadikan backup JSON bisa dipulihkan (fitur impor)? | Tidak. Restore memakai salinan `fim.db`; JSON tetap bukti verifikasi (lihat A-05) |
| K-8 | Nama branch `v1.8.0` sama dengan nama tag `v1.8.0` | Pakai `release/1.8.0`, atau hapus branch `v1.8.0` sebelum tag dibuat (lihat Catatan proses) |
| K-9 | B-14: `go test` di `install.sh` | Jalankan `go vet` + `go test` bila membangun dari sumber; bila memakai `FIM_BINARY`, lewati dan rujuk CI (lihat B-14) |

B-01 tidak butuh keputusan untuk repo: migrasi produksi tetap pekerjaan
operator; putaran ini hanya memperbaiki skripnya (B-02, B-03).

---

## A. Pengguna (admin)

### A-02 · Penanda status verifikasi basi

- Usulan: tambah `'status'` ke `Panel` dan `NO_FAILURES`; bila `statusRes`
  rejected, set `failed.status`. Di kartu status, baris *Verifikasi
  terakhir* menampilkan nilai lama **beserta** penanda "status tidak
  diketahui" dan tombol coba lagi (`PanelError` yang sudah ada, versi
  ringkas), bukan nilai lama saja.
- Berkas: `src/pages/DashboardPage.tsx`, `src/lib/i18n.tsx` (2 kunci baru,
  ID/EN).
- Risiko: rendah. Komponen dan token yang sudah ada; string baru memang
  diizinkan daftar.

### A-03 · Huruf minimal 12 px — MENUNGGU KEPUTUSAN (K-1)

- Usulan bila disetujui: `text-[11px]` dan `text-[10px]` pada isi tabel
  dan teks bantuan → `text-xs`. Label uppercase kecil (sidebar, eyebrow,
  badge) tetap, dicatat sebagai pengecualian.
- Berkas: `AuditTrailPage.tsx`, `SettingsPage.tsx`, `DashboardPage.tsx`,
  `SystemPage.tsx`, `LoginPage.tsx`, `components/ui.tsx`.
- Risiko: sedang. Kolom tabel bisa membungkus; diperiksa di 1280 px dan
  375 px.

### A-04 · Kartu Audit Trail di ponsel — MENUNGGU KEPUTUSAN (K-2)

- Usulan bila disetujui: di bawah `md`, daftar kartu (ID, aksi, waktu,
  path, tombol detail); tabel tetap di `md` ke atas. Data dan handler
  sama, hanya markup tambahan.
- Berkas: `AuditTrailPage.tsx`.
- Risiko: sedang. Dua markup untuk data yang sama; detail blok dan
  pelepasan karantina harus diuji di keduanya.

### A-05 · Prosedur restore

Koreksi atas daftar: backup berkala dan `POST /backup/run`
(`internal/backup/backup.go:254-266`) mengirim **ekspor JSON ledger**
(`fim-ledger-<label>-<waktu>.json`), bukan `fim.db`. Ekspor itu tidak
memuat baseline, akun, atau metrik, jadi tidak bisa dipakai memulihkan
daemon. Yang bisa dipulihkan adalah **salinan `fim.db`** (prosedur
cadangan di `docs/DEPLOY.md` bagian 7).

- Usulan:
  1. `fim-verify --db <fim.db>`: membuka database read-only (daemon harus
     berhenti) dan memverifikasi rantai dengan `ledger.VerifyBlocks`, sama
     dengan verifikasi server.
  2. `deploy/restore-db.sh <cadangan.db>`: hentikan `fim` → simpan
     `fim.db` sekarang ke `fim.db.before-restore-<waktu>` → verifikasi
     cadangan dengan `fim-verify --db` (tolak bila rusak) → pasang,
     `chown fim:fim`, `0600` → start → tunggu healthz. Bila healthz gagal,
     kembalikan berkas sebelumnya.
  3. README dan `docs/DEPLOY.md`: langkah bernomor untuk operator
     non-teknis, termasuk cara membuat cadangan `fim.db` dan arti ekspor
     JSON (bukti untuk diverifikasi, dibandingkan head hash-nya, bukan
     sumber restore).
  4. Uji di salinan lokal (WSL): buat ledger, cadangkan, rusak `fim.db`,
     restore, verifikasi, login.
- Berkas: `cmd/verify/main.go`, `deploy/restore-db.sh` (baru), README,
  `docs/DEPLOY*.md`.
- Risiko: rendah; tidak menyentuh daemon. Alternatif fitur impor JSON
  tidak disarankan (K-7): perilaku baru di jalur data yang diukur.

## B. Developer

### B-01 · Migrasi unit — bukan pekerjaan repo

Tidak dijalankan. Hanya skrip yang diperbaiki (B-02, B-03) dan urutan
aman didokumentasikan: cadangan → dry run → `--apply` → `install.sh` →
healthz + login + verifikasi rantai.

### B-02 · Cadangan binary dan rollback di `install.sh`

- Usulan: sebelum `mv`, salin `/opt/fim/fim` ke
  `/opt/fim/fim.bak-<YYYYmmdd-HHMMSS>` (simpan 3 terakhir). Bila healthz
  tidak menjawab dalam batas waktu, pulihkan cadangan, restart, lalu
  keluar non-zero dengan pesan jelas. Batas tunggu dinaikkan dari 10 ke
  30 detik (VPS 1 vCPU).
- Berkas: `deploy/install.sh`.
- Risiko: rendah. Diuji di container/WSL dengan systemd, binary sengaja
  rusak untuk memicu rollback.

### B-03 · Skrip migrasi

- Koreksi: kondisi `migrate-from-fim-ipl.sh:58`
  (`-e $OLD_PREFIX/fim-ipl || -e $NEW_PREFIX/fim-ipl`) tidak mati. Pada dry
  run, `run mv` hanya mencetak, sehingga `$NEW_PREFIX` belum ada dan
  cabang `$OLD_PREFIX` itulah yang mencetak rencana. Pada `--apply`,
  cabang itu memang tidak pernah benar. Usulan: biarkan logikanya, beri
  komentar satu baris.
- Usulan lain:
  1. Pemulihan otomatis bila gagal di tengah (`trap ERR`): kembalikan
     direktori dan unit yang sudah dipindah dari jejak langkah, `daemon-
     reload`, start `fim-ipl`, cetak lokasi cadangan.
  2. Instruksi rollback manual eksplisit di akhir skrip dan di
     `docs/DEPLOY.md`.
  3. Verifikasi akhir: skrip migrasi berakhir saat belum ada unit `fim`,
     jadi healthz diperiksa oleh `install.sh` (dengan rollback B-02);
     dokumentasi menyatakan urutan ini dengan jelas.
  4. `override.conf`: bila sudah ada dan isinya berbeda dari repo,
     `install.sh` mencetak `diff` dan peringatan. **Tidak menimpa**,
     karena drop-in bisa berisi penyesuaian operator.
- Berkas: `deploy/migrate-from-fim-ipl.sh`, `deploy/install.sh`, docs.
- Risiko: sedang (skrip root). Diuji di container dengan struktur
  `/opt/fim-ipl` palsu, termasuk kegagalan buatan di tengah.

### B-04 · `exclude_globs` di `config.example.json`

- Koreksi: `config.Load` mulai dari `DefaultConfig()` lalu `json.Unmarshal`
  (`internal/config/config.go:118, 128-137`), jadi kunci yang absen tetap
  memakai `DefaultExcludeGlobs` (`wp-content/cache/**`,
  `wp-content/upgrade/**`); nilai `null` juga jatuh ke default
  (`:511-518`). Kebijakan uploads tidak bergantung pada kunci ini: ia
  bawaan dan tidak bisa dimatikan (`internal/scanner/exclude.go:13-18`).
  Instalasi baru dari contoh ini **sudah** punya pengecualian.
- Usulan: tetap tambahkan `exclude_globs` dan `monitoring_enabled`
  eksplisit agar contoh sama dengan perilaku; tambah tes yang memastikan
  setiap tag JSON di struct `Config` ada di contoh, kecuali daftar
  turunan runtime yang dicatat di tes (`telegram_*_from_env`). Tes
  memakai struct, bukan config produksi.
- Berkas: `data/config.example.json`, `internal/config/config_test.go`.
- Risiko: rendah.

### B-05 · CI GitHub Actions

- Backend (`.github/workflows/ci.yml`, push dan PR): Go dari `go.mod`,
  `gofmt -l` harus kosong, `go vet`, `go build`, `go test`,
  `go test -race`, `govulncheck`, `staticcheck`, `deadcode` (B-10).
  Runner Ubuntu, jadi tes POSIX dan symlink ikut berjalan.
- Frontend: `npm ci`, `npm run lint`, `npm run build`, `npm test`,
  `npm audit --omit=dev`. Node dari `.nvmrc`.
- Risiko: rendah. Catatan: tes izin file gagal bila runner root; runner
  GitHub bukan root.

### B-06 · Test frontend

- Usulan: Vitest + `@testing-library/react` + `jsdom` (dev-only);
  `npm test` = `vitest run`. Tes: `apiErrorInfo` (kode, status, Retry-
  After, galat jaringan), `apiErrorMessage` (kode dikenal, kode tak
  dikenal → kelas status, fallback), render `PanelError` (pesan + tombol
  coba lagi memanggil handler), `LiveUptime` (timer palsu).
- Berkas: `package.json`, lockfile, `vite.config.ts` (blok `test`),
  `src/**/*.test.ts(x)`, `tsconfig` bila perlu.
- Risiko: rendah; tidak masuk `dist/`.

### B-08 · Hapus legacy — MENUNGGU KEPUTUSAN (K-3)

- Usulan: hapus `legacyTokenIssuer` dan `validIssuer` menjadi pemeriksaan
  `fim` saja; hapus `legacyWebhookHeaderPrefix` dan salinan header; tes
  disesuaikan: token `fim-ipl` sekarang ditolak, header `X-FIM-IPL-*` tidak
  dikirim. CHANGELOG: token yang diterbitkan sebelum v1.7.0 berumur maks.
  24 jam, jadi tidak ada sesi aktif yang terdampak.
- Risiko: penerima webhook yang masih membaca `X-FIM-IPL-*` berhenti
  menerima tanda tangan. Itulah syarat K-3.

### B-10 · Tool analisis

Dijalankan di CI (B-05) dan hasilnya dicatat di rilis. Pemasangan di VPS
bukan pekerjaan repo.

### B-11 · Dependensi

- bbolt 1.5.0: baca changelog, naikkan, jalankan seluruh tes termasuk
  `-race` dan `go test` pada paket ledger dengan database v1.4.3 yang ada
  (format berkas harus tetap terbaca). Bila ada yang merah, tetap 1.4.3
  dan dicatat.
- testify: hanya dipakai oleh tes bbolt (`go mod why`), naik bersama
  bbolt.
- cobra/pflag: `go mod why -m github.com/spf13/cobra` → "main module does
  not need module". Hanya transitif di graf modul; tidak disentuh.

### B-12 · `fim-verify --anchor`

- Usulan: `fim-verify [--anchor <head-hash>] <export.json>`. Exit 0 utuh
  dan cocok, 1 rantai rusak **atau** head hash berbeda dari jangkar
  (pesan menyebut keduanya), 2 pemakaian salah. Bantuan (`-h`) dan README
  menjelaskan asal jangkar (caption backup / alert Telegram). Digabung
  dengan `--db` dari A-05.
- Berkas: `cmd/verify/main.go`, tes baru `cmd/verify/main_test.go`, README.
- Risiko: rendah.

### B-13 · Guard path produksi di skrip demo

- Usulan: satu fungsi guard di `dev.sh`, `demo-attack.sh`, `attack_sim.sh`
  dan padanannya di `.ps1`: tolak `/var/www/html` dan apa pun di bawahnya
  (path dinormalisasi, symlink diselesaikan), juga `/opt/fim*`, kecuali
  `--force-production`. Pemeriksaan `wp-config.php` diperluas ke direktori
  induk sampai root.
- Risiko: rendah.

### B-14 · Tes sebelum pemasangan — MENUNGGU KEPUTUSAN (K-9)

- Diperiksa: `install.sh` berjalan dengan `sudo`. Seluruh suite
  `go test ./...` dijalankan sebagai root (UID 0) pada salinan di WSL dan
  hijau, jadi menjalankan tes sebagai root aman.
- Usulan: bila membangun dari sumber, jalankan `go vet ./...` dan
  `go test ./...` sebelum build; gagalkan install bila merah. Bila
  `FIM_BINARY` dipakai (alur yang disarankan `docs/DEPLOY.md`, server
  tanpa Go), tes tidak bisa dijalankan di server; skrip mencetak bahwa
  tes untuk tag tersebut dijalankan di CI (B-05).
- Risiko: rendah; menambah ±1 menit di VPS 1 vCPU.

### B-15 · `.gitignore`

Backend: tambah `.env`, `*.env`, `.env.*` dengan `!deploy/fim.env.example`.
Frontend sudah tertutup; tidak diubah.

### B-16 · Penanda mode penyajian produksi

- Usulan: header `deploy/nginx/fim.conf` dan README kedua repo:
  "Produksi saat ini menyajikan dasbor dengan PM2 (`:3001`) di balik proxy
  yang sudah ada; Nginx statis ini adalah alternatif untuk host baru."
  `docs/DEPLOY*.md` bagian migrasi: penggantian PM2 dengan Nginx statis
  ditandai opsional, bukan langkah wajib.
- Risiko: tidak ada (dokumen).

### B-17 · Export tak terpakai

Hapus `ReleaseResult`, `FormatLang`, `UserRole`. `ApiErrorInfo`
dipertahankan sebagai tipe kembalian publik `apiErrorInfo` (juga dipakai
tes B-06), dengan komentar satu baris.

### B-18 · Audit npm dev — MENUNGGU KEPUTUSAN (K-6)

`npm audit fix` mengubah `minimatch` di rantai ESLint. Bila lint dan build
hijau, dipakai; bila tidak, README mencatat 9 moderate dev-only dan
`--omit=dev` = 0.

### B-19 · Docker lokal — MENUNGGU KEPUTUSAN (K-4)

- Usulan: `Dockerfile` multi-stage di backend (Go → image kecil, user non-
  root), `Dockerfile` di frontend (build Vite → Nginx statis dengan proxy
  `/api/` ke backend), `docker-compose.yml` di backend yang mereferensikan
  `../frontend-fim`, satu volume data contoh berisi situs contoh
  `scripts/demo-site`. Karantina di dalam container memakai `chmod 000`
  di volume.
- README: build, jalan, hentikan, dan peringatan tegas: Docker hanya untuk
  pengembangan lokal; VPS produksi tidak memakai Docker dan tidak boleh
  diubah ke Docker.
- Risiko: rendah; berkas tambahan saja.

## Dokumentasi dan versi

README kedua repo (ID dan EN): tabel versi, 27 rute API (sudah termasuk
`GET /api/v1/ledger/verify-baseline`), prosedur restore, penanda mode
produksi, catatan audit dev-only, Docker lokal. `CHANGELOG.md` baru untuk
v1.8.0. `AppVersion` dan `package.json` → 1.8.0.

## Yang tidak dikerjakan (bukan pekerjaan repo)

- A-01 pelepasan 27 berkas karantina dan rebuild baseline produksi.
- A-06 rotasi token Telegram; A-07 pengingat domain.
- B-07 `pm2 update`; B-09 pembersihan `jwt_secret` lama di config produksi.
- B-10 pemasangan tool di VPS (diganti CI).
- Menjalankan migrasi unit di VPS (B-01).

## Perilaku yang dijaga

Tidak ada usulan yang mengubah: polling, interval default 120 detik,
SHA-256 dan rumus hash blok (v1–v3), karantina `chmod 000` dengan
verifikasi ulang, urutan karantina sebelum pencatatan blok, dan isi
baseline. B-08 hanya mengubah autentikasi token lama dan header webhook;
B-11 mengganti versi pustaka penyimpanan tanpa mengubah format data yang
ditulis aplikasi (diverifikasi dengan database lama).

## Catatan proses

- **Nama branch dan tag sama (K-8).** Branch `v1.8.0` dan tag `v1.8.0`
  membuat `git checkout v1.8.0` dan `git push origin v1.8.0` ambigu; hal
  yang sama terjadi pada v1.7.0 dan harus dibereskan dengan menghapus
  branch. Diputuskan: branch `release/1.8.0`.

---

## Fase 2 — Perubahan yang dikerjakan

Branch `release/1.8.0` di kedua repo. Commit kecil per butir.

### Backend

| Butir | Perubahan | Berkas |
| --- | --- | --- |
| B-08 | Issuer `fim-ipl` ditolak; header `X-FIM-IPL-*` tidak dikirim; tes disesuaikan | `internal/api/middleware/auth.go`, `auth_test.go`, `internal/backup/backup.go`, `backup_test.go` |
| B-12, A-05 | `fim-verify --anchor`, `fim-verify --db` (read-only; digest baseline dilaporkan sebagai informasi); `ledger.OpenReadOnly`; 11 kasus tes | `cmd/verify/main.go`, `cmd/verify/main_test.go`, `internal/ledger/ledger.go` |
| A-05 | `deploy/restore-db.sh`: verifikasi salinan → stop → simpan database lama → pasang → healthz → kembalikan bila gagal. Bisa dipakai di unit `fim-ipl` lewat `FIM_SERVICE`, `FIM_DB_PATH`, `FIM_VERIFY` | `deploy/restore-db.sh` |
| B-02, B-14 | `install.sh`: `go vet` + `go test` sebelum build dari sumber; cadangan binary (3 terbaru); rollback binary **dan unit** bila healthz tidak menjawab dalam 30 detik; `fim-verify` ikut dipasang | `deploy/install.sh` |
| B-03 | `override.conf` yang berbeda dilaporkan dengan `diff`; migrasi membatalkan pemindahan, pemilik data, dan path `config.json` bila gagal, lalu menjalankan `fim-ipl` lagi; rollback manual dicetak; komentar kondisi dry run | `deploy/install.sh`, `deploy/migrate-from-fim-ipl.sh` |
| Temuan baru | `install.sh` lama menulis ulang `ReadWritePaths` ke `/var/www/html` pada upgrade tanpa `FIM_WATCH_PATH`; host dengan watch path lain gagal start (`226/NAMESPACE`). Sekarang nilai unit terpasang dipertahankan. Ditemukan saat menguji rollback | `deploy/install.sh` |
| B-04 | `exclude_globs` dan `monitoring_enabled` di contoh; tes kunci contoh vs struct `Config` | `data/config.example.json`, `internal/config/config_test.go` |
| B-15 | `.env`, `.env.*`, `*.env` di-ignore, kecuali `deploy/fim.env.example` | `.gitignore` |
| B-13 | `scripts/lib/guard.sh` (path produksi sesudah `realpath`, termasuk lewat symlink; `wp-config.php` di direktori atau induknya; `--force-production`) dipakai `dev.sh`, `demo-attack.sh`, `attack_sim.sh`; padanannya di `attack_sim.ps1` (`-ForceProduction`). `demo.ps1`, `dev.ps1`, `demo-attack.ps1` hanya memakai `.run` atau `~/fim-demo` | `scripts/` |
| B-11 | bbolt 1.4.3 → 1.5.0; database tulisan 1.4.3 terbuka dengan head hash dan digest baseline yang sama. testify, cobra, pflag tidak ada di `go.mod` (hanya graf modul dependensi) dan tidak dipaksa naik | `go.mod`, `go.sum` |
| B-05, B-10 | CI: gofmt, vet, build, test, `-race`, govulncheck v1.10.0, staticcheck v0.8.2, deadcode v0.53.0, `bash -n` | `.github/workflows/ci.yml` |
| B-19 | `Dockerfile` (user non-root, situs contoh sebagai volume `/watch`), `docker-compose.yml` (dasbor di `127.0.0.1:8088`), `docker/entrypoint.sh`; peringatan tertulis bahwa produksi tidak memakai Docker | `Dockerfile`, `docker-compose.yml`, `docker/`, `.dockerignore` |
| B-16 | Penanda bahwa produksi menyajikan dasbor dengan PM2 `:3001`; Nginx statis = alternatif untuk host baru | `README*.md`, `docs/DEPLOY*.md`, `deploy/nginx/fim.conf` (dirujuk README) |
| Dokumen | README ID/EN (Docker, `fim-verify`, restore, install, migrasi, CI), `docs/DEPLOY*.md` (restore untuk operator, urutan migrasi aman, upgrade), `CHANGELOG.md`, `AppVersion` 1.8.0 | — |

### Frontend

| Butir | Perubahan | Berkas |
| --- | --- | --- |
| A-02 | Panel `status`; bila gagal, *Terakhir diverifikasi* = "Status tidak diketahui" + tombol coba lagi (kunci `dash.verifyStatusUnknown`, ID/EN) | `src/pages/DashboardPage.tsx`, `src/lib/i18n.tsx` |
| A-03 | 85 baris 10–11 px → `text-xs` (isi tabel, teks bantuan, notice, baris detail; hint dan keterangan di `ui.tsx`). Tetap: semua 9 px, label uppercase, tombol, badge, `Layout.tsx` (sidebar). Warna, token, dan layout tidak berubah | `src/pages/*.tsx`, `src/components/ui.tsx` |
| B-06 | Vitest 5 + Testing Library + jsdom (dev); 25 tes: `apiErrorInfo`, `apiErrorMessage` (ID dan EN, dibandingkan dengan kamus asli), `PanelError`, `LiveUptime` (dipindah tanpa perubahan ke berkasnya sendiri) | `vitest.config.ts`, `src/test/setup.ts`, `src/**/*.test.tsx`, `src/components/LiveUptime.tsx` |
| B-17 | `export` dihapus dari `ReleaseResult`, `FormatLang`, `UserRole` (tipenya tetap dipakai di berkasnya); `ApiErrorInfo` tetap publik dengan komentar | `src/lib/*.ts(x)` |
| B-18 | `npm audit fix`: hanya rantai ESLint berubah; `npm audit` = 0 | `package-lock.json` |
| B-05 | CI: `npm ci`, lint, test, build, `npm audit --omit=dev` | `.github/workflows/ci.yml` |
| B-19 | `Dockerfile` dasbor + `docker/nginx.conf` (`Host $http_host` agar port ikut dibandingkan dengan Origin) | `Dockerfile`, `docker/`, `.dockerignore` |
| Dokumen | README ID/EN (tes, Docker, PM2 produksi, audit 0), `CHANGELOG.md`, `KRITIK-UI-UX.md` (U-04 selesai, U-08 ditunda), versi 1.8.0 | — |

A-04 (kartu di ponsel) tidak dikerjakan sesuai K-2.

## Fase 3 — Gerbang rilis

| Gerbang | Hasil |
| --- | --- |
| `go build ./...`, `go vet ./...` | Lulus (Linux/WSL dan Windows) |
| `gofmt -l` | Kosong (0 berkas, salinan bersih dari `git archive`) |
| `go test ./...` | 14 paket ok, 0 gagal (Linux, Windows, dan sebagai root) |
| `go test -race ./...` | 14 paket ok, 0 gagal (Linux) |
| `govulncheck ./...` | No vulnerabilities found (go1.26.11) |
| `staticcheck`, `deadcode` | Kosong |
| `bash -n` semua skrip shell | Lulus |
| `npm ci`, `npm run lint`, `npm run build` | Lulus |
| `npm test` | 2 berkas, 25 tes lulus |
| `npm audit --omit=dev` / `npm audit` | 0 / 0 |
| CI GitHub Actions di `release/1.8.0` | Hijau di kedua repo (backend run 46342677442, frontend run 46342682189), dan diulang untuk commit dokumen ini |
| Uji skrip deploy (WSL, root, systemd, salinan lokal; bukan `/var/www/html`) | 36/36 lulus: instal dari sumber dengan tes, rollback binary rusak, watch path dipertahankan, cadangan maks. 3, laporan drift `override.conf`, restore (cadangan rusak ditolak, jangkar salah ditolak, restore dengan jangkar benar, pemilik tetap, rantai valid, head = head cadangan), migrasi (dry run, gagal di tengah → semua dikembalikan dan `fim-ipl` jalan lagi, migrasi berhasil, `install.sh` sesudahnya sehat, login) |
| Restore dari cadangan di salinan (A-05) | Lulus (bagian dari uji di atas) |
| Docker lokal | `docker compose up --build`: healthz 200, dasbor 200, setup + login + baseline + monitoring, webshell penanda → `CREATED`, berkas `----------`, baca ditolak, rantai valid |
| UI di browser (demo lokal) | Dashboard dan Audit Trail dengan huruf 12 px, tema sama; backend dimatikan → *Terakhir diverifikasi* = "Status tidak diketahui" |
| `fim-ipl`/`FIM-IPL` di string pengguna | Tidak ada; hanya di komentar yang menjelaskan penghapusannya |
| Tag `v1.8.0` | Dibuat lokal di kedua repo, **belum di-push** |

## Menunggu keputusan

1. Merge `release/1.8.0` ke `main` dan push tag `v1.8.0` di kedua repo.
2. Deploy ke produksi (pekerjaan operator, bukan repo): A-01 dulu, lalu
   cadangan `fim.db`, lalu migrasi unit (`docs/DEPLOY.md` bagian 9).
   `install.sh` menolak berjalan selama unit `fim-ipl` masih ada, jadi
   v1.8.0 hanya bisa dipasang lewat `install.sh` sesudah migrasi.
3. Di luar repo dan tetap terbuka: A-01, A-06, A-07, B-07, B-09.
