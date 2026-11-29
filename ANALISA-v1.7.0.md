# Analisa FIM v1.7.0

Audit kode `backend-fim` (v1.6.0, `1e511cc`) dan `frontend-fim` (v1.6.0,
`a57091a`) sebelum refactor v1.7.0. Nomor baris merujuk ke kode v1.6.0.
Kolom **Status** mencatat keputusan di branch `v1.7.0`.

Tingkat keparahan: **Tinggi** (bug nyata / celah keamanan), **Sedang**
(risiko stabilitas atau konsistensi data), **Rendah** (kebersihan kode,
dokumentasi).

## 0. Verifikasi build (v1.6.0)

| Perintah | Lingkungan | Hasil |
| --- | --- | --- |
| `go build ./...` | Windows, Go 1.26.4 | lolos |
| `go vet ./...` | Windows, dan `GOOS=linux` | lolos |
| `go test ./...` | Windows | **5 gagal**: `TestDetectQuarantineBreaches`, `TestIsPathWithinRoots`, `TestScanAndSaveBaselineRecordsModes`, `TestChmodNoFollowRegularFile`, `TestScanRecordsFileMode` — tes mengasumsikan izin POSIX atau hak membuat symlink (lihat B-15) |
| `go test ./...` | Linux (WSL Ubuntu, Go 1.26.4) | lolos, 13 paket |
| `go test -race ./...` | Linux (WSL Ubuntu) | lolos, 13 paket, tanpa data race. Di Windows tidak bisa dijalankan (tidak ada gcc, `CGO_ENABLED=0`) |
| `govulncheck ./...` | Linux | **17 kerentanan stdlib yang terjangkau** (lihat B-01) |
| `staticcheck ./...` | Linux | 2 temuan (B-11, B-12) |
| `deadcode ./cmd/...` | Linux | 5 fungsi tak terjangkau (B-10) |
| `npm install` | Windows, Node 24.18.0 | lolos; menulis ulang versi `package-lock.json` 1.5.0 → 1.6.0 (F-02) |
| `npm run build` | Windows | lolos (`tsc -b` + Vite) |
| `npm run lint` | Windows | lolos, 0 peringatan |
| `npm audit` | Windows | 9 moderate, semuanya dev-only (rantai `minimatch` lewat eslint); `npm audit --omit=dev`: 0 |

## 1. Temuan inventaris 29 Nov 2026

File ringkasan `attachment.txt` tidak ada di direktori kerja, sehingga
hanya temuan yang dirinci di instruksi yang bisa diverifikasi langsung.

| # | Temuan | Hasil verifikasi | Keparahan | Status |
| --- | --- | --- | --- | --- |
| I-3 | `deploy/fim-ipl.service` dianggap tidak memuat batas sumber daya | **Sebagian salah.** Batas sudah ada (`MemoryMax=256M`, `CPUWeight=10`, `Nice=10`, `IOSchedulingClass=idle`, baris 63–66) beserta hardening systemd. Satu-satunya drift: `FIM_COOKIE_SECURE=1` ditulis inline (baris 31), sedangkan produksi menaruhnya di `override.conf` | Rendah | Dikerjakan (D-01) |
| I-4 | README frontend menulis TypeScript 6.0.3 dan react-router-dom 7.18.5, `package.json` menulis `~6.0.2` dan `^7.15.1` | **Benar, dengan catatan.** README mencatat versi yang terkunci di `package-lock.json` (6.0.3 dan 7.18.5 memang terpasang); `package.json` masih memuat batas bawah lama. Sumber kebenaran ganda | Rendah | Dikerjakan (F-01) |
| — | Tabel API ringkasan memuat 26 path | **Salah.** Router memuat 27 path; `GET /api/v1/ledger/verify-baseline` (`router.go:189`) tidak tercantum | Rendah | Dikerjakan di README |
| — | Path module Go lama tidak sesuai nama repo | Benar (`go.mod:1`); diganti `github.com/firzaaditiya/backend-fim` | Rendah | Dikerjakan (B-02) |
| — | Remote git masih memakai nama lama | **Sudah benar.** `origin` kedua repo sudah `git@github.com:firzaaditiya/backend-fim.git` / `frontend-fim.git` | — | Tidak perlu |
| — | Tidak ada `LICENSE` | Benar, kedua repo | Rendah | Dikerjakan (MIT) |

## 2. Backend

### Keamanan

**B-01 · Tinggi · Toolchain Go membawa 17 kerentanan stdlib yang terjangkau**
- Lokasi: `go.mod:3` (`go 1.26.0`, tanpa direktif `toolchain`).
- Bukti: `govulncheck` melaporkan 17 kerentanan di `net/http`, `crypto/tls`,
  `crypto/x509`, `net/url`, `net/textproto`, `encoding/asn1` (Go 1.26.4);
  jejak pemanggilan nyata, mis. `notifier.Telegram.sendMessageOnce →
  http.Client.Post` dan server HTTP utama. Semua diperbaiki paling lambat
  di Go 1.26.11.
- Dampak: binary produksi yang dibangun dengan Go < 1.26.11 terpapar
  kerentanan pada server HTTP dan klien TLS.
- Perbaikan: tambah `toolchain go1.26.11` di `go.mod` agar `GOTOOLCHAIN=auto`
  memakai toolchain yang sudah ditambal. Risiko: rendah.
- Status: dikerjakan.

**B-02 · Rendah · Path module Go tidak sesuai nama repository**
- Lokasi: `go.mod:1` dan seluruh import internal.
- Perbaikan: `github.com/firzaaditiya/backend-fim`; build dan tes lolos
  tanpa perubahan kode lain.
- Status: dikerjakan.

**B-03 · Sedang · Shutdown tidak menunggu `server.Shutdown` selesai**
- Lokasi: `cmd/server/main.go:133-157`.
- Bukti: `ListenAndServe` langsung mengembalikan `ErrServerClosed` begitu
  `Shutdown` dipanggil, lalu `main` keluar dan `defer db.Close()` berjalan
  sementara request yang sedang diproses masih memakai ledger. Urutannya
  juga keliru: scanner dihentikan *sebelum* HTTP berhenti menerima request,
  sehingga `POST /monitoring/start` di jendela itu dapat menyalakan
  goroutine scan baru di atas DB yang sedang ditutup. Goroutine verifikasi
  terjadwal tidak ditunggu sama sekali.
- Dampak: penulisan ledger yang terputus saat `systemctl restart`, error
  "database not open" di log, goroutine bocor saat shutdown.
- Perbaikan: `main` menunggu goroutine shutdown selesai; urutan menjadi
  tutup hub SSE → `server.Shutdown` → stop scanner → stop backup → stop
  worker alert & verifikasi (ditunggu lewat `WaitGroup`) → `db.Close`.
  Risiko: rendah, perilaku runtime normal tidak berubah.
- Status: dikerjakan.

**B-04 · Sedang · `config.json` ditulis tidak atomik**
- Lokasi: `internal/config/config.go:360-372`.
- Bukti: `os.WriteFile(path, data, 0600)` langsung menimpa file; error
  `os.MkdirAll` diabaikan.
- Dampak: crash/disk penuh di tengah penulisan meninggalkan `config.json`
  terpotong → daemon gagal boot (`json.Unmarshal` error) dan hash password
  admin hilang.
- Perbaikan: tulis ke file sementara di direktori yang sama, `fsync`, lalu
  `rename`; kembalikan error `MkdirAll`. Risiko: rendah.
- Status: dikerjakan.

**B-05 · Sedang · Gagal persist di Settings meninggalkan memori ≠ disk**
- Lokasi: `internal/api/handlers/settings.go:208-253` (UpdateSettings),
  `:300-305` (Start), `:336-341` (Stop).
- Bukti: `cfg.Update(...)` dijalankan sebelum `cfg.Persist()`; bila persist
  gagal, handler mengembalikan 500 tetapi nilai baru tetap aktif di memori.
  `SetupPassword`/`SetupAuditor` (`auth.go:230-249`) sudah melakukan
  rollback — pola tidak konsisten.
- Dampak: UI melaporkan "gagal menyimpan" padahal pengaturan sudah berlaku
  sampai restart; flag auto-resume monitoring di memori berbohong.
- Perbaikan: simpan nilai lama dan rollback bila persist gagal, sama seperti
  `SetupPassword`. Risiko: rendah.
- Status: dikerjakan.

**B-06 · Rendah · Respons error JSON dikirim sebagai `text/plain`**
- Lokasi: 49 pemanggilan `http.Error(w, `{"error":...}`)` di
  `internal/api` (mis. `router.go:164`, `auth.go:63`).
- Bukti: `http.Error` memaksa `Content-Type: text/plain; charset=utf-8`;
  sebagian handler lain memakai `writeJSON` (`application/json`).
- Dampak: tipe konten tidak konsisten untuk klien API; frontend tetap jalan
  karena axios mem-parse teks JSON.
- Perbaikan: satu helper `writeError` yang menulis JSON dengan
  `Content-Type: application/json`. Body identik. Risiko: rendah.
- Status: dikerjakan.

**B-07 · Rendah · Penerbit JWT dan header webhook masih memakai nama lama**
- Lokasi: `internal/api/middleware/auth.go:22` (`tokenIssuer = "fim-ipl"`),
  `internal/backup/backup.go:329,343-344` (`X-FIM-IPL-File`,
  `X-FIM-IPL-Signature`, `X-FIM-IPL-Timestamp`).
- Dampak: keduanya bagian dari protokol. Mengganti issuer membatalkan
  semua sesi aktif saat upgrade; mengganti header memutus penerima webhook
  yang memverifikasi tanda tangan.
- Perbaikan: kandidat rename `fim` / `X-FIM-*` di rilis yang secara
  eksplisit memuat perubahan protokol (penerima webhook diperbarui
  bersamaan, sesi dipaksa login ulang).
- Status: **dikerjakan** (disetujui). Token baru ber-issuer `fim`; token
  `fim-ipl` tetap diterima sampai kedaluwarsa (maks. 24 jam), sehingga
  tidak ada logout paksa. Webhook mengirim `X-FIM-*` beserta salinan
  `X-FIM-IPL-*` bernilai sama selama transisi. Keduanya dihapus di v1.8.0.

Pemeriksaan lain yang lolos tanpa temuan: JWT hanya dari cookie HttpOnly,
HS256 dikunci (`auth.go:97-105`), epoch sesi + denylist jti; rate limit
per-IP 60/menit dan 10/menit untuk login/setup; body dibatasi 1 MB;
CSRF via Origin fail-closed; CORS allowlist tanpa `*`; SSRF webhook dijaga
saat simpan, saat kirim, dan di `DialContext` (anti DNS-rebinding); token
bot Telegram disensor dari error (`redactToken`); karantina memakai
`O_PATH|O_NOFOLLOW` + verifikasi ulang `Lstat`; username dibandingkan
constant-time dan username tak dikenal tetap menjalankan bcrypt dummy.

### Stabilitas dan kebersihan kode

**B-08 · Sedang · `CompareWithBaseline` memakai goroutine untuk operasi map di memori**
- Lokasi: `internal/scanner/worker.go:54-196`.
- Bukti: setiap entri baseline dikirim lewat channel ke N goroutine yang
  hanya melakukan lookup map lalu `mu.Lock()` untuk setiap append. Tidak
  ada I/O; hasil akhirnya diurutkan ulang.
- Dampak: overhead channel + kontensi mutex lebih mahal daripada loop
  sekuensial; kode lebih panjang dan butuh `recover` per entri.
- Perbaikan: satu loop sekuensial. Output identik (diurutkan seperti
  sebelumnya). Parameter `workers` dan `Scanner.WorkerCount` yang tidak
  terpakai lagi dihapus. Risiko: rendah, tercakup `worker_test.go`.
- Hasil `BenchmarkCompareWithBaseline` (5.000 berkas, 1% berubah):
  1,74 ms/op, 55 alokasi → 0,66 ms/op, 33 alokasi.
- Status: dikerjakan.

**B-09 · Rendah · Logika "status karantina terakhir per path" diduplikasi tiga kali**
- Lokasi: `internal/ledger/ledger.go:718-749`, `:751-777`, `:803-842`.
- Perbaikan: satu iterator `walkLatestPerPath`; `GetQuarantinedFileCount`
  dihapus (B-10). Risiko: rendah.
- Status: dikerjakan.

**B-10 · Rendah · Kode mati di jalur produksi**
- Bukti `deadcode ./cmd/...`: `middleware.ParseClaims` (`auth.go:77`),
  `RateLimiter.Handler` (`ratelimit.go:101`), `Ledger.GetBlockCount`
  (`ledger.go:671`), `Ledger.GetQuarantinedFileCount` (`ledger.go:751`),
  `Telegram.SendQuarantineFailure` (`telegram.go:287`). Tiga di antaranya
  hanya dipakai tes.
- Perbaikan: hapus; tes dialihkan ke API yang benar-benar dipakai
  (`ParseClaimsWithRevocation`, `GetDashboardCounts`,
  `SendQuarantineFailures`). Risiko: rendah.
- Status: dikerjakan.

**B-11 · Rendah · Critical section kosong di `backup.Manager.Stop`**
- Lokasi: `internal/backup/backup.go:204-206` (`staticcheck` SA2001).
- Bukti: `m.runMu.Lock(); m.runMu.Unlock()` dipakai sebagai "tunggu
  RunOnce selesai".
- Perbaikan: `sync.WaitGroup` khusus run yang sedang berjalan, didaftarkan
  di bawah lock yang sama dengan pemeriksaan `closed`. Risiko: rendah.
- Status: dikerjakan.

**B-12 · Rendah · API bbolt usang**
- Lokasi: `internal/ledger/ledger.go:95` (`bolt.ErrBucketNotFound`, SA1019).
- Perbaikan: `go.etcd.io/bbolt/errors.ErrBucketNotFound` dengan
  `errors.Is`. Risiko: tidak ada.
- Status: dikerjakan.

**B-13 · Rendah · Magic number dan magic string tersebar**
- Bukti: batas interval `30`/`86400` dan worker `1`/`16` ditulis ulang di
  `config.go:304,310`, `scanner.go:38-39`, `settings.go:121-126`; string
  `"RANTAI LEDGER RUSAK"` menghubungkan `main.go:304` dengan
  `telegram.go:139,146`; jenis alert `"system"|"failures"|"blocks"`
  (`main.go:196`); kapasitas antrean `64` (`main.go:84`).
- Perbaikan: konstanta bersama di `config` (`MinScanIntervalSec`,
  `MaxScanIntervalSec`, `MinWorkerCount`, `MaxWorkerCount`), konstanta
  judul di `notifier`, tipe `alertKind`. Risiko: rendah.
- Status: dikerjakan.

**B-14 · Rendah · Pemeriksaan pencabutan token diduplikasi empat kali**
- Lokasi: `router.go:157-162`, `auth.go:42-50`, `settings.go:60-65`,
  `helpers.go:590-595` — closure `func(jti) bool { if l == nil ... }`
  yang sama.
- Perbaikan: `Ledger.IsTokenRevoked` aman untuk receiver nil sehingga
  pemanggil cukup memberi method value; handler memakai satu helper
  `parseSession`. Risiko: rendah.
- Status: dikerjakan.

**B-15 · Rendah · Tes izin POSIX gagal di Windows**
- Lokasi: `cmd/server/main_test.go:153,187,199`,
  `internal/scanner/scanner_test.go:143`, `internal/fsx/fsx_test.go:23`,
  `internal/api/handlers/helpers_test.go:76,185`.
- Dampak: `go test ./...` merah di mesin pengembang Windows walau kode
  benar; menutupi kegagalan sungguhan.
- Perbaikan: `t.Skip` di Windows untuk uji izin POSIX, dan `t.Skipf` bila
  symlink tidak bisa dibuat — pola yang sudah dipakai tes lain. Cakupan di
  Linux tidak berubah. Risiko: tidak ada.
- Status: dikerjakan.

**B-16 · Rendah · Error disimpan diam-diam**
- Lokasi: `config.go:173` (`_ = Save(...)` saat migrasi hash password),
  `main.go:117` (`_ = cfg.Persist()`), `main.go:510,520,535,554,562,654`
  (`_ = db.SaveMetric(m)`).
- Dampak: migrasi password atau metrik gagal tanpa jejak di log (mis.
  disk penuh).
- Perbaikan: catat error ke log; perilaku lain tetap. Risiko: tidak ada.
- Status: dikerjakan.

**B-17 · Rendah · Duplikasi pembentukan `FileRecord` dan blok shutdown**
- Lokasi: `main.go:619-626` dan `:761-768`; `helpers.go:411-424`.
- Perbaikan: `models.RecordFromScan(sr, now)`. Risiko: tidak ada.
- Status: dikerjakan.

**B-18 · Rendah · Komentar dan string yang tidak sesuai produk**
- Bukti: komentar menyebut konteks non-produk (`middleware/auth.go:13`,
  `ledger.go:794,1267`, `metrics.go:4`, `models.go:167,232`,
  `hardening.go:106`); rujukan path keliru `scripts/fim-ipl.service`
  (`hardening.go:18`); nama lama `FIM-IPL` di log, judul Telegram, nama
  file ekspor, `app_name`.
- Perbaikan: komentar ditulis ulang sebagai dokumentasi produk; nama
  `FIM` di semua string kecuali B-07. Risiko: tidak ada (nama file
  ekspor/backup berubah dari `fim-ipl-ledger-*` menjadi `fim-ledger-*`).
- Status: dikerjakan.

### Deploy

**D-01 · Rendah · Unit systemd memakai nama lama dan drift `FIM_COOKIE_SECURE`**
- Lokasi: `deploy/fim-ipl.service`, `deploy/fim-ipl.env.example`.
- Perbaikan: `deploy/fim.service` (user/grup `fim`, `/opt/fim`,
  `/etc/fim/fim.env`), `deploy/fim.env.example`, dan
  `deploy/fim.service.d/override.conf` berisi `FIM_COOKIE_SECURE=1`
  sehingga tata letaknya sama dengan produksi. Langkah migrasi dari unit
  lama ditulis di README. Risiko: sedang **bila** dipasang tanpa migrasi —
  user `fim` dan path baru harus dibuat dulu; VPS tidak disentuh.
- Status: dikerjakan (file repo saja).

## 3. Frontend

**F-01 · Rendah · Rentang versi `package.json` tertinggal dari lockfile**
- Lokasi: `package.json` (`typescript ~6.0.2`, `react-router-dom ^7.15.1`).
- Perbaikan: naikkan batas bawah ke versi yang terkunci (`~6.0.3`,
  `^7.18.5`); README membaca tabel dari sumber yang sama. Tidak ada paket
  yang berubah di `node_modules`.
- Status: dikerjakan.

**F-02 · Rendah · `package-lock.json` tidak sinkron dengan `package.json`**
- Bukti: lockfile masih `"version": "1.5.0"`; `npm install` menulis ulang
  menjadi 1.6.0.
- Perbaikan: regenerasi metadata lockfile bersamaan dengan bump 1.7.0.
- Status: dikerjakan.

**F-03 · Rendah · Aset tidak terpakai**
- Lokasi: `public/icons.svg` — tidak dirujuk dari `src/` maupun
  `index.html`.
- Perbaikan: hapus. Tidak memengaruhi tampilan.
- Status: dikerjakan.

**F-04 · Rendah · Nama lama di string terlihat pengguna**
- Lokasi: `index.html:10,12`, `App.tsx:53`, `Layout.tsx:169,286,292,363`,
  `LoginPage.tsx:154,218,374`, `SystemPage.tsx:66,135`,
  `i18n.tsx:74,104,272,543,569,736`, `AuditTrailPage.tsx:231`.
- Perbaikan: `FIM-IPL` → `FIM` (pengecualian rename yang diizinkan; tidak
  ada perubahan tata letak/warna/komponen).
- Status: dikerjakan.

**F-06 · Rendah · Export tidak terpakai**
- Lokasi: `src/lib/format.ts:132` (`ACTION_LABELS`) — tidak diimpor di
  mana pun dan tidak memuat aksi baru; label aksi berasal dari i18n.
- Status: dihapus.

**F-05 · Rendah · Dasbor dirender ulang setiap detik**
- Lokasi: `src/pages/DashboardPage.tsx:238-241` — `setNow(Date.now())`
  tiap 1 detik di komponen halaman ±1.000 baris (termasuk grafik recharts).
- Dampak: kerja render yang tidak perlu di perangkat lemah.
- Perbaikan yang diusulkan: pindahkan jam ke komponen kecil tersendiri.
- Status: **ditunda** — menyentuh struktur komponen UI; masuk daftar
  kritik UI/UX untuk diputuskan.

Pemeriksaan lain yang lolos: tidak ada `dangerouslySetInnerHTML`/`eval`;
tidak ada token di `localStorage` (hanya preferensi bahasa); semua
`setInterval`/`addEventListener` dibersihkan di cleanup `useEffect`;
halaman di-lazy-load; axios timeout 30 detik.

## 4. Hasil v1.7.0

| Pemeriksaan | Hasil |
| --- | --- |
| `go build ./...`, `go vet ./...` | lolos (Windows dan Linux) |
| `go test ./...` | lolos, 13 paket (Windows dan Linux) |
| `go test -race ./...` | lolos, 13 paket (Linux) |
| `govulncheck ./...` | 0 kerentanan (simbol, paket, dan modul) |
| `staticcheck ./...` | 0 temuan |
| `deadcode ./cmd/...` | 0 fungsi tak terjangkau |
| Uji start/stop binary | `SIGTERM` → shutdown berurutan, exit 0 |
| `npm run build`, `npm run lint` | lolos |

## 5. Tambahan setelah persetujuan

| ID | Perubahan |
| --- | --- |
| B-07 | Issuer `fim` + header `X-FIM-*` dengan kompatibilitas mundur |
| B-19 | Respons error API membawa `code` stabil; frontend memetakannya ke pesan yang bisa ditindaklanjuti |
| B-20 | `config.json` tidak lagi menyimpan JWT secret acak yang tidak terpakai bila `FIM_JWT_SECRET` di-set |
| D-02 | `deploy/install.sh` (instal/upgrade idempoten) dan `deploy/migrate-from-fim-ipl.sh` (dry run bawaan, cadangan sebelum memindah) |
| D-03 | `scripts/dev.sh` / `scripts/dev.ps1`: backend lokal satu perintah di `.run/` |
| F-07 | Proxy dev Vite meneruskan `Host` asli; sebelumnya setiap POST dari dev server ditolak 403 oleh pemeriksaan same-origin |
| F-08 | Perbaikan UI dari `KRITIK-UI-UX.md` (lihat status di dokumen itu); tema dan tata letak tidak berubah |

## 6. Sisa keputusan

1. Migrasi VPS dijalankan oleh operator dengan
   `deploy/migrate-from-fim-ipl.sh --apply` lalu `deploy/install.sh`.
2. U-04 (ukuran huruf) dan U-08 (tata letak kartu di ponsel) tidak
   dikerjakan karena mengubah tampilan.
