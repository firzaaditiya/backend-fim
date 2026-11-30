# FIM Backend

[English](README.en.md)

**Versi 1.8.0** — sumber versi tunggal: `AppVersion` di
`internal/api/handlers/system.go`; hanya terlihat oleh pengguna yang login
(halaman Sistem, `GET /api/v1/system/info`).

| Dokumen | Isi |
| --- | --- |
| [docs/DEMO.md](docs/DEMO.md) | Demo langsung di Windows 11, satu perintah, langkah demi langkah |
| [docs/DEPLOY.md](docs/DEPLOY.md) | Pemasangan produksi di VPS Ubuntu + WordPress + Nginx |
| [CHANGELOG.md](CHANGELOG.md) | Perubahan per versi |

FIM (File Integrity Monitoring) adalah daemon dan REST API untuk menjaga
integritas berkas satu server web WordPress. Daemon memindai direktori web
secara berkala, menghitung SHA-256 setiap berkas, membandingkannya dengan
baseline, mencatat setiap perubahan ke ledger berantai-hash
(tamper-evident), mengarantina berkas baru atau berubah dengan `chmod 000`,
dan mengirim notifikasi Telegram.

Dasbor web ada di repository terpisah:
[firzaaditiya/frontend-fim](https://github.com/firzaaditiya/frontend-fim).

## Cara kerja

```text
watch path (mis. /var/www/html)
      │  setiap scan_interval_sec (polling, bukan inotify)
      ▼
filepath.Walk (Lstat, symlink tidak diikuti) → worker pool SHA-256
      ▼
bandingkan dengan baseline (hash + izin berkas)
      │
      ├─ CREATED / MODIFIED / MODE_CHANGED → karantina → ledger → Telegram
      ├─ UNREADABLE ─────────────────────→ karantina → ledger → Telegram
      ├─ QUARANTINE_BREACH (izin dipulihkan diam-diam) → karantina ulang → ledger
      └─ DELETED ────────────────────────────────────→ ledger → Telegram
      ▼
metrik siklus → SSE ke dasbor → backup ledger bila ≥ 5 anomali baru
```

Keputusan desain yang tetap:

- **Polling**, bukan filesystem event: perilaku deterministik, tidak
  kehilangan perubahan saat daemon restart.
- **Bbolt** sebagai penyimpanan tunggal (baseline, ledger, metrik, status
  sesi) — satu berkas, tanpa server database.
- **Karantina = `chmod 000`.** Berkas tidak pernah dipindah atau dihapus;
  tetap ada sebagai barang bukti. Izin asli dicatat agar pelepasan
  mengembalikannya persis.
- **JWT hanya di cookie HttpOnly** (`fim_session`, `SameSite=Lax`,
  `Path=/api/v1`). Tidak ada token di body JSON atau header
  `Authorization`.
- **Satu origin** lewat reverse proxy: dasbor dan API berada di host yang
  sama, sehingga CORS tidak dibutuhkan.

## Fitur

- Deteksi `CREATED`, `MODIFIED`, `DELETED`, `MODE_CHANGED` (chmod tanpa
  perubahan isi), `UNREADABLE` (izin 000, symlink, galat baca), dan
  `QUARANTINE_BREACH` (izin berkas terkarantina dipulihkan di luar FIM).
- Karantina otomatis lewat handle `O_PATH|O_NOFOLLOW` (Linux) dan
  diverifikasi ulang dengan membaca kembali izin berkas.
- Ledger berantai SHA-256 dengan formula hash berversi (v1–v3); aksi
  administratif (baseline, monitoring, maintenance, pengaturan, auditor,
  pelepasan karantina) ikut tercatat beserta pelaku dan alasannya.
- Digest baseline dicatat di blok `BASELINE_INIT`/`BASELINE_UPDATE` dan
  diverifikasi terhadap baseline aktif.
- Verifikasi rantai terjadwal (1 menit setelah boot, lalu tiap jam);
  rantai rusak memicu alert Telegram URGENT.
- Verifier mandiri `cmd/verify` untuk memeriksa file ekspor tanpa
  membuka database.
- Pengecualian `exclude_globs` (default `wp-content/cache/**`,
  `wp-content/upgrade/**`) dan kebijakan uploads bawaan: berkas tetap masuk
  baseline, hanya event dan karantina yang dilewati.
- Mode maintenance untuk update WordPress/plugin tanpa false positive.
- RBAC dua peran: Super Admin (penuh) dan Auditor (read-only).
- Backup ledger tiap 24 jam ke Telegram (dokumen) dan/atau webhook HTTP
  bertanda tangan HMAC-SHA256.
- Pembaruan dasbor realtime lewat Server-Sent Events.

## Persyaratan

| Komponen | Versi |
| --- | --- |
| Go | 1.26.11 (`toolchain` di `go.mod`; dengan `GOTOOLCHAIN=auto`, Go ≥ 1.21 mengunduhnya otomatis) |
| OS produksi | Linux (diuji di Ubuntu 24.04). Windows hanya untuk pengembangan: karantina menjadi atribut ReadOnly best-effort |
| Dependensi | `github.com/golang-jwt/jwt/v5` v5.3.1, `go.etcd.io/bbolt` v1.5.0, `golang.org/x/crypto` v0.59.0, `golang.org/x/sys` v0.50.0 |

## Menjalankan lokal

**Backend + dasbor sekaligus (Windows)** — repository frontend harus berada
di sebelah repository ini (`..\frontend-fim`):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1          # backend native Windows
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Linux   # backend di WSL (chmod 000 asli)
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 stop     # juga: status, reset
```

Skenario perubahan berkas untuk demo: `scripts\demo-attack.ps1`
(`help` untuk daftar), dan bukti ledger yang diubah terdeteksi:
`scripts\demo-tamper.ps1`. Panduan lengkap: [docs/DEMO.md](docs/DEMO.md).

**Backend saja** — satu perintah, semua data di `.run/` (di-ignore Git):

```bash
scripts/dev.sh                     # Linux/macOS/WSL (FIM_DEV_ROOT, FIM_DEV_PORT)
```

```powershell
powershell -ExecutionPolicy Bypass -File scripts\dev.ps1   # Windows
```

Skrip menyalin situs contoh `scripts/demo-site` ke `.run/www` (watch
path), membuat `config.json` dev (`cookie_secure: false`, interval 30
detik), mem-build `.run/bin/fim`, lalu menjalankannya di `127.0.0.1:8080`.
Ubah berkas di `.run/www` untuk memicu deteksi. Hapus `.run/` untuk mulai
dari awal. Dasbor: `npm ci && npm run dev` di repository frontend, lalu
buka `http://localhost:3000`.

Menjalankan manual tanpa skrip:

```bash
cp data/config.example.json data/config.json
export FIM_CONFIG_PATH="$PWD/data/config.json"
export FIM_JWT_SECRET="$(openssl rand -hex 32)"
export FIM_COOKIE_SECURE=0            # dev HTTP lokal saja
export FIM_SERVER_PORT=127.0.0.1:8080
go run ./cmd/server
```

Periksa: `curl http://127.0.0.1:8080/api/v1/healthz`.

`data/config.json`, `data/*.db`, `.run/`, dan berkas `.env` ada di
`.gitignore`; jangan pernah di-commit.

Skrip dev, demo, dan simulasi menolak `/var/www/html`, `/opt/fim`,
`/opt/fim-ipl` (beserta isinya, juga lewat symlink) dan direktori di dalam
instalasi WordPress (ada `wp-config.php` di direktori itu atau induknya),
kecuali diberi `--force-production` / `-ForceProduction`.

### Docker (khusus pengembangan lokal)

Docker **tidak dipakai di server produksi** dan server produksi tidak boleh
dipindah ke Docker; di sana FIM berjalan sebagai service systemd
(`deploy/install.sh`). Docker hanya cara lain menjalankan backend +
dasbor di laptop. Repository frontend harus berada di `../frontend-fim`.

```bash
docker compose up --build     # buka http://localhost:8088
docker compose down           # hentikan; data tetap di volume
docker compose down -v        # hentikan dan hapus semua data
```

Backend berjalan sebagai user non-root dengan situs contoh
`scripts/demo-site` sebagai watch path (`/watch` di container), interval
30 detik, dan karantina `chmod 000`. Untuk mengubah berkas yang dipantau:

```bash
docker compose exec -u fim backend sh -c 'echo "<?php // uji" > /watch/wp-content/uploads/uji.php'
```

## Setup awal

1. Buat Super Admin pertama (sekali saja; setelah ada, endpoint ini
   menjawab 403). Bisa juga lewat halaman login dasbor.

   ```bash
   curl -X POST http://127.0.0.1:8080/api/v1/setup \
     -H 'Content-Type: application/json' \
     -d '{"username":"admin","password":"<8-72 karakter>"}'
   ```

   Alternatif: set `FIM_ADMIN_USERNAME` dan `FIM_ADMIN_PASSWORD` di
   environment.
2. Login di dasbor (`/secure-gate`).
3. Atur watch path di Settings, lalu **Initialize baseline**.
4. **Start monitoring**. Status monitoring disimpan di `config.json`,
   sehingga daemon melanjutkannya otomatis setelah restart.

Mengganti password admin atau auditor menaikkan `session_epoch` dan
membatalkan semua sesi aktif.

## Konfigurasi

### `config.json`

| Kunci | Default | Keterangan |
| --- | --- | --- |
| `server_port` | `:8080` | Alamat listen. Produksi: `127.0.0.1:8080` |
| `login_path` | `/api/v1/secure-gate` | Path login. Frontend meng-hardcode `/secure-gate`; mengubahnya memutus login dasbor |
| `cookie_secure` | `true` | Atribut `Secure` cookie sesi |
| `watch_paths` | `[]` | Direktori yang dipantau (absolut) |
| `scan_interval_sec` | `300` (contoh: `120`) | 30–86400 |
| `worker_count` | `4` | Worker hashing, 1–16 |
| `exclude_globs` | cache + upgrade WordPress | Relatif terhadap watch path atau absolut; `[]` = tanpa pola |
| `telegram_token`, `telegram_chat_id` | kosong | Lebih baik lewat environment |
| `backup_webhook_url` | kosong | Harus alamat publik (SSRF dicegah) |
| `allowed_origins` | `[]` | Origin lintas situs yang diizinkan. Kosong = hanya same-origin (fail-closed) |
| `db_path` | `./data/fim.db` | Berkas Bbolt |
| `jwt_secret`, `admin_*`, `auditor_*`, `session_epoch`, `monitoring_enabled` | — | Dikelola daemon. Password disimpan sebagai bcrypt; plaintext dimigrasikan saat boot |

`config.json` ditulis atomik (berkas sementara + `fsync` + `rename`) dengan
izin `0600`; izin yang lebih longgar diperketat saat boot.

### Environment

Nilai dari environment menang atas `config.json` dan tidak pernah ditulis
balik ke disk.

| Variabel | Keterangan |
| --- | --- |
| `FIM_CONFIG_PATH` | Lokasi `config.json` (default `./data/config.json`) |
| `FIM_SERVER_PORT` | Alamat listen |
| `FIM_DB_PATH` | Lokasi database Bbolt |
| `FIM_JWT_SECRET` | Secret HS256, minimal 32 karakter |
| `FIM_ADMIN_USERNAME`, `FIM_ADMIN_PASSWORD` | Akun Super Admin |
| `FIM_AUDITOR_USERNAME`, `FIM_AUDITOR_PASSWORD` | Akun Auditor |
| `FIM_TELEGRAM_TOKEN`, `FIM_TELEGRAM_CHAT_ID` | Notifikasi Telegram. Bila di-set, kolomnya terkunci di dasbor |
| `FIM_BACKUP_WEBHOOK_URL` | URL webhook backup |
| `FIM_WEBHOOK_SECRET` | Secret HMAC webhook (env saja, tidak pernah disimpan) |
| `FIM_SCAN_INTERVAL_SEC` | 30–86400; nilai di luar rentang diabaikan |
| `FIM_WORKER_COUNT` | 1–16; nilai di luar rentang diabaikan |
| `FIM_ALLOWED_ORIGINS` | Daftar origin dipisah koma |
| `FIM_COOKIE_SECURE` | `1`/`true` atau `0`/`false` |
| `FIM_TRUST_PROXY` | `1` = IP klien dibaca dari `CF-Connecting-IP`, lalu `X-Forwarded-For` (paling kiri), lalu `X-Real-IP`. Aktifkan hanya di belakang proxy tepercaya yang menimpa header tersebut |
| `FIM_STRICT_SECRETS` | `1` = boot gagal bila JWT secret lemah |
| `FIM_REQUIRE_EXTERNAL_SECRETS` | `1` = boot gagal bila JWT secret, password admin, atau kredensial Telegram berasal dari `config.json` (hash bcrypt auditor diizinkan) |
| `FIM_REQUIRE_LOCAL_API` | `1` = boot gagal bila API tidak mengikat `127.0.0.1`, `localhost`, atau `[::1]` |

`FIM_REQUIRE_EXTERNAL_SECRETS=1` tidak cocok dengan pengelolaan Telegram
lewat dasbor (Settings API menulis ke `config.json`). Pilih salah satu:
Telegram di `fim.env` dengan flag aktif (setelan `deploy/`), atau Telegram
dari dasbor dengan flag mati.

## API

Base URL `/api/v1`. Semua respons berupa JSON. Error selalu berbentuk
`{"error": "<pesan diagnostik>", "code": "<kode stabil>"}`; klien memakai
`code` untuk pesan dalam bahasanya sendiri (lihat tabel kode di bawah). Rate limit 60 request/menit per IP (burst 60);
login dan setup punya limiter terpisah 10/menit; SSE tidak dihitung. Body
request dibatasi 1 MB. Mutasi dengan header `Origin` yang bukan host
request dan tidak ada di `allowed_origins` ditolak 403.

| Method | Path | Akses | Keterangan |
| --- | --- | --- | --- |
| GET | `/healthz` | Publik | Status dan uptime (tanpa versi) |
| POST | `/secure-gate` | Publik | Login; menulis cookie `fim_session` |
| POST | `/setup` | Publik, sekali | Buat Super Admin pertama |
| POST | `/setup/auditor` | Super Admin | Buat/rotasi Auditor |
| GET | `/auth/me` | Login | Identitas sesi |
| POST | `/auth/logout` | Login | Hapus cookie dan cabut token (denylist `jti`) |
| GET | `/dashboard/stats` | Login | Jumlah berkas, blok, anomali, karantina |
| GET | `/dashboard/status` | Login | Status monitoring/maintenance, verifikasi terakhir |
| GET | `/ledger/blocks` | Login | `page`, `limit` (≤ 100, default 20), `search`, `action` |
| GET | `/ledger/verify` | Login | Verifikasi rantai; mengembalikan head block dan head hash |
| GET | `/ledger/verify-baseline` | Login | Bandingkan digest baseline aktif dengan blok baseline terakhir |
| GET | `/ledger/export` | Login | Ekspor ledger JSON (`fim-ledger-export.json`) |
| GET | `/metrics` | Login | Metrik siklus; `limit` ≤ 1000, default 100 |
| GET | `/system/info` | Login | Versi, OS, Go, watch path, interval |
| GET | `/events` | Login | SSE; maks. 4 stream per IP, 64 total |
| GET | `/settings` | Login | Auditor tidak menerima chat ID dan URL webhook |
| POST | `/settings` | Super Admin | Perbarui pengaturan (parsial) |
| POST | `/monitoring/start` | Super Admin | 409 bila sudah berjalan atau baseline kosong |
| POST | `/monitoring/stop` | Super Admin | |
| POST | `/maintenance/enable` | Super Admin | Jeda pemindaian |
| POST | `/maintenance/disable` | Super Admin | |
| POST | `/baseline/init` | Super Admin | Monitoring harus berhenti dulu |
| POST | `/baseline/update` | Super Admin | Wajib `reason`; 409 + `quarantined_files` bila masih ada karantina |
| GET | `/quarantine/list` | Login | Berkas terkarantina beserta izin aslinya |
| POST | `/quarantine/release` | Super Admin | Wajib `file_path` dan `reason` (1–500 karakter) |
| POST | `/backup/run` | Super Admin | Backup manual |
| POST | `/telegram/test` | Super Admin | Pesan uji; body opsional untuk menguji nilai yang belum disimpan |

27 path. Auditor yang memanggil endpoint Super Admin menerima 403.

Kode error generik mengikuti status: `bad_request`, `unauthorized`,
`forbidden`, `not_found`, `method_not_allowed`, `conflict`,
`rate_limited`, `internal`, `unavailable`, `upstream_failed`. Kode
spesifik:

| Kode | Status | Arti |
| --- | --- | --- |
| `login_rate_limited` | 429 | Limiter login/setup (lihat header `Retry-After`) |
| `origin_forbidden` | 403 | Header `Origin` bukan host request dan tidak ada di `allowed_origins` |
| `read_only` | 403 | Auditor memanggil endpoint mutasi |
| `invalid_credentials` | 401 | Username/password salah |
| `invalid_credentials_format` | 400 | Username kosong atau password di luar 8–72 karakter |
| `already_configured` | 403 | Super Admin sudah ada (`/setup`) |
| `username_taken` | 409 | Username auditor sama dengan admin |
| `invalid_interval`, `invalid_worker_count`, `invalid_watch_path`, `invalid_exclude_glob`, `invalid_origin`, `invalid_webhook_url` | 400 | Validasi `POST /settings` |
| `telegram_env_managed` | 400 | Kredensial Telegram berasal dari `fim.env` |
| `save_failed` | 500 | `config.json` gagal ditulis |
| `monitoring_running`, `monitoring_not_running`, `baseline_missing`, `scan_busy` | 409 | Status monitoring/scan tidak sesuai |
| `no_files` | 400 | Watch path kosong saat membuat baseline |
| `files_quarantined` | 409 | Rebuild baseline ditolak; body memuat `quarantined_files` |
| `reason_required`, `file_path_required` | 400 | Field wajib kosong |
| `outside_watch_paths` | 403 | Pelepasan berkas di luar watch path |
| `not_quarantined` | 409 | Berkas tidak sedang dikarantina |
| `telegram_not_configured` / `telegram_failed` | 400 / 502 | Uji Telegram |
| `backup_no_channel` / `backup_failed` | 500 | Backup manual |
| `too_many_streams` | 429 | Batas stream SSE |

## Ledger dan verifikasi

Setiap blok memuat `prev_block_hash` dan `block_hash`. Verifikasi
menghitung ulang setiap hash dan memeriksa rantai serta urutan ID.

Rantai lokal tidak bisa mendeteksi **penghapusan blok terakhir**. Untuk
itu, head block dan head hash dikirim ke luar server: di alert rantai
rusak dan di caption setiap backup Telegram. Bandingkan head hash di
Telegram dengan hasil verifikasi; bila berbeda, ada blok yang hilang.

Verifikasi mandiri dengan `fim-verify` (dipasang `install.sh` di
`/opt/fim/fim-verify`):

```bash
go build -o fim-verify ./cmd/verify
./fim-verify fim-ledger-export.json                       # ekspor JSON
./fim-verify --anchor <head-hash> fim-ledger-export.json  # + bandingkan jangkar
sudo systemctl stop fim
sudo /opt/fim/fim-verify --db /opt/fim/data/fim.db        # database langsung
sudo systemctl start fim
# exit 0 = utuh (dan cocok dengan jangkar), 1 = rusak, kosong, atau
# head hash berbeda dari jangkar, 2 = pemakaian salah / berkas tak terbaca
```

`--anchor` membandingkan head hash rantai dengan head hash yang tersimpan
di luar server (caption backup atau alert Telegram); hanya cara ini yang
mendeteksi blok terakhir yang dihapus. `--db` membuka database read-only
(daemon harus berhenti) dan juga melaporkan digest baseline sebagai
informasi.

Webhook backup mengirim header `X-FIM-File`, dan bila
`FIM_WEBHOOK_SECRET` di-set, `X-FIM-Timestamp` serta
`X-FIM-Signature: sha256=<HMAC(secret, timestamp + "." + body)>`.
Penerima sebaiknya menolak timestamp lebih tua dari 5 menit.

## Deployment (systemd)

Panduan langkah demi langkah untuk VPS Ubuntu: [docs/DEPLOY.md](docs/DEPLOY.md).

Berkas di `deploy/`:

- `fim.service` — unit utama: user `fim`, `ProtectSystem=strict`,
  `CAP_FOWNER` saja, `MemoryMax=256M`, `CPUWeight=10`, `Nice=10`,
  `IOSchedulingClass=idle`.
- `fim.service.d/override.conf` — `FIM_COOKIE_SECURE=1`.
- `fim.env.example` — contoh `/etc/fim/fim.env`.
- `install.sh` — instalasi/upgrade otomatis dengan tes dan rollback.
- `restore-db.sh` — memulihkan `fim.db` dari salinan cadangan.
- `migrate-from-fim-ipl.sh` — migrasi host v1.6.0, dengan pembatalan
  otomatis bila gagal.
- `nginx/fim.conf` — site Nginx: dasbor statis + `/api/` ke backend, untuk
  host baru. **Produksi saat ini menyajikan dasbor dengan PM2 (`:3001`) di
  balik proxy yang sudah ada**; Nginx statis adalah alternatif, bukan
  pengganti wajib.

### Instalasi baru

```bash
git clone https://github.com/firzaaditiya/backend-fim.git
cd backend-fim
sudo FIM_WATCH_PATH=/var/www/html FIM_WEB_GROUP=www-data deploy/install.sh
```

`install.sh`:

1. Bila membangun dari sumber: `go vet` dan `go test` dulu, lalu build
   `fim` dan `fim-verify`. Bila `FIM_BINARY` (dan opsional
   `FIM_VERIFY_BINARY`) diberikan, tes tidak dijalankan di server; CI
   menjalankannya untuk setiap tag.
2. Membuat user `fim`, `/opt/fim/data`, `/etc/fim/fim.env` (secret JWT
   acak; password Super Admin ditanyakan atau dari `FIM_ADMIN_PASSWORD`),
   dan `config.json` untuk watch path tersebut.
3. Memasang unit + drop-in dengan `ReadWritePaths`/`SupplementaryGroups`.
   Upgrade tanpa `FIM_WATCH_PATH`/`FIM_WEB_GROUP` memakai nilai unit yang
   terpasang. `override.conf` yang berbeda dari repository dilaporkan
   dengan `diff`, tidak ditimpa.
4. Menyimpan binary yang sedang berjalan sebagai `fim.bak-<waktu>` (3
   terbaru), memasang yang baru, dan menunggu `/api/v1/healthz` sampai 30
   detik. Bila tidak sehat, binary dan unit sebelumnya dikembalikan dan
   dijalankan ulang.

Skrip aman dijalankan ulang untuk upgrade: `fim.env`, `config.json`, dan
database tidak pernah ditimpa.

Langkah setelahnya: login di dasbor, **Initialize baseline**, lalu
**Start monitoring**. Untuk notifikasi, isi `FIM_TELEGRAM_TOKEN` dan
`FIM_TELEGRAM_CHAT_ID` di `/etc/fim/fim.env`, lalu
`sudo systemctl restart fim`.

Tanpa `ReadWritePaths` untuk watch path dan `SupplementaryGroups` berisi
grup user web, karantina gagal dengan "read-only file system".

### Migrasi dari unit `fim-ipl` (v1.6.0)

Nama unit, user, dan path berubah di v1.7.0; ledger, baseline, sesi, dan
pengaturan dibawa apa adanya.

```bash
sudo deploy/migrate-from-fim-ipl.sh           # dry run: tampilkan rencana
sudo deploy/migrate-from-fim-ipl.sh --apply   # jalankan
sudo deploy/install.sh                         # pasang binary + unit (rollback bila tidak sehat)
```

Skrip migrasi menghentikan `fim-ipl`, mencadangkan database, config,
`fim.env`, dan unit lama ke `/root/fim-migration-<waktu>/`, memindahkan
`/opt/fim-ipl` → `/opt/fim` dan `/etc/fim-ipl` → `/etc/fim`, menulis ulang
path absolut di `config.json`, dan memindahkan direktori drop-in apa
adanya. Unit lama disimpan sebagai `fim-ipl.service.v160` untuk
dibandingkan (`diff`) dengan unit baru bila sebelumnya diubah manual.
Bila satu langkah gagal, pemindahan yang sudah terjadi dibatalkan, pemilik
direktori data dan path di `config.json` dikembalikan, dan `fim-ipl`
dijalankan lagi. Langkah rollback manual dicetak di akhir migrasi yang
berhasil.

Bila `fim.env` lama tidak memuat `FIM_ADMIN_PASSWORD` (admin dibuat lewat
halaman login), matikan `FIM_REQUIRE_EXTERNAL_SECRETS` di drop-in atau
pindahkan password admin ke `fim.env`; lihat bagian Environment.

### Reverse proxy

Dasbor dan API disajikan dari satu origin: Nginx menyajikan `dist/` dasbor
sebagai berkas statis dan meneruskan `/api/` ke backend. Konfigurasi siap
pakai: [`deploy/nginx/fim.conf`](deploy/nginx/fim.conf). Yang wajib di
`/api/`:

```nginx
proxy_set_header Host $host;                    # dibandingkan dengan Origin
proxy_set_header X-Forwarded-For $remote_addr;  # timpa, jangan append
proxy_buffering off;                            # wajib untuk SSE
```

HTTPS wajib di produksi karena cookie sesi bertanda `Secure`.

Di belakang Cloudflare Tunnel, jangan menimpa `CF-Connecting-IP`; backend
memakainya sebagai IP klien bila `FIM_TRUST_PROXY=1`.

### Pemulihan database (restore)

Cadangan harian Telegram/webhook berisi **ekspor JSON ledger**: bukti untuk
diverifikasi, bukan bahan restore (tidak memuat baseline dan akun). Restore
memakai **salinan `fim.db`**.

Membuat salinan (daemon berhenti sebentar):

```bash
sudo systemctl stop fim
sudo cp -p /opt/fim/data/fim.db /root/fim-$(date +%F).db
sudo systemctl start fim
```

Memulihkan:

```bash
sudo deploy/restore-db.sh /root/fim-2026-11-30.db
sudo deploy/restore-db.sh --anchor <head-hash dari Telegram> /root/fim-2026-11-30.db
```

Skrip memeriksa salinan dengan `fim-verify --db` (ditolak bila rantai
rusak atau head hash berbeda dari jangkar), menghentikan service,
menyimpan database sekarang sebagai `fim.db.before-restore-<waktu>`,
memasang salinan, lalu menunggu healthz. Bila service tidak sehat,
database sebelumnya dikembalikan. Untuk host yang masih memakai unit
v1.6.0: `FIM_SERVICE=fim-ipl FIM_DB_PATH=/opt/fim-ipl/data/fim.db`.
Langkah untuk operator ada di [docs/DEPLOY.md](docs/DEPLOY.md) bagian 7.

### Shutdown

`SIGTERM` menjalankan urutan: tutup stream SSE → hentikan HTTP dan tunggu
request yang berjalan (maks. 10 detik) → hentikan scanner dan backup →
tunggu verifikasi terjadwal → beri worker alert 5 detik → tutup ledger.

## Pengujian

```bash
go build ./...
go vet ./...
go test ./...
go test -race ./...          # butuh CGO + gcc (Linux)
govulncheck ./...
go test -run '^$' -bench . ./internal/scanner
```

Uji izin POSIX dan symlink dilewati (`t.Skip`) di Windows karena
perilakunya khusus Linux; jalankan suite lengkap di Linux sebelum rilis.

CI (GitHub Actions, `.github/workflows/ci.yml`) menjalankan semua perintah
di atas ditambah `staticcheck`, `deadcode`, dan `bash -n` untuk setiap push
ke `main`, branch `release/*`, tag, dan pull request.

`scripts/attack_sim.sh` (Linux) dan `scripts/attack_sim.ps1` (Windows)
membuat banyak berkas penanda PHP yang aman di watch path untuk menguji
deteksi dan karantina dalam jumlah besar. Untuk satu skenario per jenis
event, pakai `scripts/demo-attack.sh` / `scripts\demo-attack.ps1`.

## Batasan

- Polling tidak melihat perubahan yang terjadi dan pulih di antara dua
  siklus.
- Jendela TOCTOU antara hashing dan karantina tetap ada bagi penyerang
  tingkat host.
- Direktori symlink tidak ditelusuri; isinya tidak dipantau.
- Berkas non-kode > 50 MB tidak di-hash (dihitung di metrik
  `skipped_oversize`); berkas kode dipindai berapa pun ukurannya.
- Alert Telegram memakai retry tetapi tidak punya outbox persisten; alert
  yang sedang dikirim saat daemon berhenti bisa hilang.
- Di Windows, karantina hanya menyetel atribut ReadOnly (berkas masih
  bisa dibaca). Untuk demo yang setara server, jalankan backend di WSL
  (`scripts\demo.ps1 -Linux`).

## Kompatibilitas

Sejak v1.8.0 token ber-issuer `fim-ipl` ditolak dan header webhook
`X-FIM-IPL-*` tidak lagi dikirim; penerima webhook harus membaca
`X-FIM-File`, `X-FIM-Timestamp`, dan `X-FIM-Signature`. Riwayat lengkap:
[CHANGELOG.md](CHANGELOG.md).

## Lisensi

[MIT](LICENSE)
