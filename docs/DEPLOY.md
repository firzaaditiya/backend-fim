# Deploy FIM ke Server Ubuntu

[English](DEPLOY.en.md)

Panduan memasang FIM di VPS Ubuntu 22.04/24.04 yang menjalankan
WordPress dengan Nginx. Hasil akhirnya:

```text
https://fim.<domain>/          → dasbor (berkas statis, Nginx)
https://fim.<domain>/api/      → backend FIM 127.0.0.1:8080 (systemd: fim)
/var/www/html                  → situs WordPress yang dipantau
```

Binary backend dan dasbor di-build di laptop, lalu disalin ke server.
Server hanya butuh Git, Nginx, dan Certbot: tidak perlu Go maupun Node.

> **Server produksi yang sudah berjalan** masih memakai unit v1.6.0
> `fim-ipl` dan menyajikan dasbor dengan PM2 (`:3001`) di balik proxy yang
> ada. Panduan ini untuk host baru; server lama dimigrasikan lewat
> bagian 9, dan penggantian PM2 dengan Nginx statis (bagian 4) bersifat
> opsional.

## Isi

1. [Prasyarat](#1-prasyarat)
2. [Build di laptop](#2-build-di-laptop)
3. [Pasang di server](#3-pasang-di-server)
4. [Nginx dan HTTPS](#4-nginx-dan-https)
5. [Baseline dan monitoring](#5-baseline-dan-monitoring)
6. [Telegram](#6-telegram)
7. [Pekerjaan rutin](#7-pekerjaan-rutin)
8. [Upgrade](#8-upgrade)
9. [Migrasi dari v1.6.0 (`fim-ipl`)](#9-migrasi-dari-v160-fim-ipl)
10. [Bila terjadi masalah](#10-bila-terjadi-masalah)
11. [Menghapus FIM](#11-menghapus-fim)

## 1. Prasyarat

- VPS Ubuntu 22.04 atau 24.04, akses `sudo`.
- WordPress sudah berjalan dengan Nginx dan PHP-FPM.
- Satu subdomain untuk dasbor, mis. `fim.<domain>`, dengan record DNS A/AAAA
  ke IP VPS. Dasbor butuh origin sendiri karena `/` di domain utama
  dipakai WordPress.
- Ketahui dua hal di server:

  ```bash
  ls -ld /var/www/html                                  # watch path: direktori WordPress
  grep -E '^(user|group) *=' /etc/php/*/fpm/pool.d/www.conf   # user/grup web (umumnya www-data)
  ```

## 2. Build di laptop

Di Windows (PowerShell), dari folder `backend-fim`:

```powershell
git checkout v1.8.0
$env:GOOS = 'linux'; $env:GOARCH = 'amd64'; $env:CGO_ENABLED = '0'
go build -trimpath -ldflags='-s -w' -o fim ./cmd/server
go build -trimpath -ldflags='-s -w' -o fim-verify ./cmd/verify
Remove-Item Env:GOOS, Env:GOARCH, Env:CGO_ENABLED
```

VPS ARM (mis. Ampere): pakai `GOARCH = 'arm64'`. Periksa dengan `uname -m`
di server (`x86_64` = amd64, `aarch64` = arm64).

Dari folder `frontend-fim`:

```powershell
git checkout v1.8.0
npm.cmd ci
npm.cmd run build        # hasil: dist\
```

Salin keduanya ke server (ganti `user@vps`):

```powershell
scp fim fim-verify user@vps:~/
scp -r dist user@vps:~/fim-dashboard
```

## 3. Pasang di server

```bash
sudo apt update
sudo apt install -y git nginx curl rsync certbot python3-certbot-nginx

git clone https://github.com/firzaaditiya/backend-fim.git
cd backend-fim
git checkout v1.8.0

chmod +x ~/fim ~/fim-verify   # scp dari Windows tidak membawa izin eksekusi
sudo FIM_BINARY=$HOME/fim FIM_VERIFY_BINARY=$HOME/fim-verify \
  FIM_WATCH_PATH=/var/www/html FIM_WEB_GROUP=www-data deploy/install.sh
```

`install.sh` menanyakan **password Super Admin** (8–72 karakter, tanpa
tanda kutip atau backslash) — catat di pengelola password. Username-nya
`admin`. Skrip lalu:

- membuat user sistem `fim`, `/opt/fim/data`, dan `/etc/fim/fim.env`
  (secret JWT acak, izin `0600` milik root);
- membuat `/opt/fim/data/config.json` dengan watch path di atas;
- memasang unit `fim.service` (hanya `CAP_FOWNER`, filesystem read-only
  kecuali data dan watch path, memori maks. 256 MB, prioritas CPU/I/O
  rendah) lalu menjalankannya;
- memasang `/opt/fim/fim-verify` (pemeriksa ledger dan cadangan);
- menunggu `http://127.0.0.1:8080/api/v1/healthz` menjawab sampai 30 detik.

Periksa:

```bash
systemctl status fim --no-pager
curl -s http://127.0.0.1:8080/api/v1/healthz     # {"status":"ok","uptime":...}
```

Backend hanya mendengarkan `127.0.0.1`; port 8080 tidak perlu dibuka di
firewall.

## 4. Nginx dan HTTPS

Untuk host baru. Server yang sudah menyajikan dasbor lewat PM2 `:3001`
di balik proxy boleh tetap begitu; cukup salin `dist/` baru ke folder yang
disajikan PM2.

```bash
sudo mkdir -p /var/www/fim-dashboard
sudo rsync -a --delete ~/fim-dashboard/ /var/www/fim-dashboard/

sudo cp deploy/nginx/fim.conf /etc/nginx/sites-available/fim
sudo sed -i 's/fim.example.com/fim.<domain>/' /etc/nginx/sites-available/fim
sudo ln -s /etc/nginx/sites-available/fim /etc/nginx/sites-enabled/fim
sudo nginx -t && sudo systemctl reload nginx

sudo certbot --nginx -d fim.<domain>
```

HTTPS wajib: cookie sesi produksi bertanda `Secure`, jadi login lewat
HTTP biasa tidak akan pernah berhasil. Bila memakai UFW:
`sudo ufw allow 'Nginx Full'`.

Jangan taruh dasbor di dalam watch path (mis. `/var/www/html/fim`): setiap
berkas dasbor akan ikut dipantau dan dikarantina saat diperbarui.

## 5. Baseline dan monitoring

1. Pastikan situs WordPress dalam keadaan bersih dan sudah diperbarui.
   Baseline merekam keadaan **saat itu** sebagai acuan.
2. Buka `https://fim.<domain>/secure-gate`, masuk sebagai `admin`.
3. **Pengaturan → Inisialisasi baseline**, lalu **Mulai monitoring**.

Status monitoring disimpan; setelah server reboot, daemon melanjutkannya
sendiri. Interval bawaan server 120 detik (ubah di Pengaturan, 30–86400).

## 6. Telegram

Kredensial Telegram di server dibaca dari environment (unit memakai
`FIM_REQUIRE_EXTERNAL_SECRETS=1`):

```bash
sudo nano /etc/fim/fim.env
#   FIM_TELEGRAM_TOKEN=<token dari @BotFather>
#   FIM_TELEGRAM_CHAT_ID=<chat id>
sudo systemctl restart fim
```

Lalu **Pengaturan → Kirim pesan uji** (bagian Telegram). Kolom Telegram di
dasbor terkunci karena nilainya dikelola `fim.env`.

## 7. Pekerjaan rutin

**Memperbarui WordPress, tema, atau plugin**

1. **Pengaturan → Aktifkan maintenance** (pemindaian dijeda).
2. Lakukan pembaruan.
3. **Perbarui baseline** dengan alasan (mis. "update plugin X 2.3").
4. **Nonaktifkan maintenance**.

Tanpa langkah ini, setiap berkas hasil pembaruan dikarantina dan situs
bisa rusak. Perbarui baseline ditolak selama masih ada berkas
terkarantina; tinjau dan lepaskan dulu.

**Meninjau kejadian**: Dashboard → *Berkas dikarantina saat ini*. Periksa
berkasnya di server (`sudo cat <path>` sebagai root). Bila sah, **Lepas
karantina** dengan alasan; bila berbahaya, biarkan terkarantina dan
tangani (hapus/ganti dari sumber resmi), lalu perbarui baseline lewat
mode maintenance.

**Log dan status**

```bash
systemctl status fim --no-pager
journalctl -u fim -f              # log langsung
journalctl -u fim --since today
```

**Cadangan database** (mis. seminggu sekali dan sebelum upgrade)

```bash
sudo systemctl stop fim
sudo cp -p /opt/fim/data/fim.db /root/fim-$(date +%F).db
sudo systemctl start fim
```

Cadangan harian yang dikirim ke Telegram/webhook adalah **ekspor JSON
ledger**: bukti untuk diperiksa, tidak bisa dipakai memulihkan database
(tidak berisi baseline dan akun). Yang dipulihkan adalah salinan `fim.db`
di atas.

**Memulihkan database dari cadangan** (bila `fim.db` rusak atau hilang)

1. Pilih berkas cadangan terbaru, mis. `/root/fim-2026-11-30.db`.
2. Bila ada, ambil head hash terakhir dari caption backup Telegram.
3. Jalankan dari folder `backend-fim`:

   ```bash
   sudo deploy/restore-db.sh --anchor <head-hash> /root/fim-2026-11-30.db
   ```

   Tanpa head hash: `sudo deploy/restore-db.sh /root/fim-2026-11-30.db`.
4. Baca hasilnya:
   - `VALID` lalu `restored; healthy` — selesai. Masuk ke dasbor,
     **Audit Trail → Verifikasi ledger** harus *Chain intact*.
   - `the backup failed verification; nothing was changed` — cadangan itu
     rusak atau tidak cocok dengan head hash; tidak ada yang diubah. Coba
     cadangan yang lebih lama.
   - `restore undone` — service tidak mau jalan dengan cadangan itu;
     database sebelumnya sudah dikembalikan. Lihat
     `journalctl -u fim -n 50`.
5. Database yang diganti tetap ada sebagai
   `/opt/fim/data/fim.db.before-restore-<waktu>`; hapus bila sudah tidak
   diperlukan.

`BASELINE: peringatan, tidak cocok` hanya informasi: baseline belum
diperbarui sesudah perubahan sah. Bila perlu, perbarui baseline lewat
mode maintenance sesudah restore.

Server yang masih memakai unit `fim-ipl` (belum migrasi):

```bash
sudo FIM_SERVICE=fim-ipl FIM_DB_PATH=/opt/fim-ipl/data/fim.db FIM_VERIFY=$HOME/fim-verify \
  deploy/restore-db.sh /root/fim-2026-11-30.db
```

Ekspor ledger tanpa menghentikan daemon: **Audit Trail → Export JSON**;
periksa dengan `/opt/fim/fim-verify --anchor <head-hash> <ekspor.json>`.

## 8. Upgrade

Di laptop, build ulang `fim` dan `dist\` dari tag baru (bagian 2), salin
ke server, lalu:

```bash
cd ~/backend-fim
git fetch --tags && git checkout <tag baru>
chmod +x ~/fim ~/fim-verify
sudo FIM_BINARY=$HOME/fim FIM_VERIFY_BINARY=$HOME/fim-verify deploy/install.sh
sudo rsync -a --delete ~/fim-dashboard/ /var/www/fim-dashboard/
```

Data, `fim.env`, `config.json`, watch path, dan grup web yang terpasang
tidak berubah. Binary lama disimpan sebagai `/opt/fim/fim.bak-<waktu>`;
bila binary baru tidak sehat dalam 30 detik, `install.sh` mengembalikan
binary dan unit lama lalu berhenti dengan pesan `upgrade rolled back`.

## 9. Migrasi dari v1.6.0 (`fim-ipl`)

Server yang masih menjalankan unit `fim-ipl`. Urutan aman:

```bash
cd ~/backend-fim
sudo systemctl stop fim-ipl && sudo cp -p /opt/fim-ipl/data/fim.db /root/fim-pre-migration.db
sudo systemctl start fim-ipl                    # 1. cadangan
sudo deploy/migrate-from-fim-ipl.sh             # 2. dry run: baca rencananya
sudo deploy/migrate-from-fim-ipl.sh --apply     # 3. migrasi
chmod +x ~/fim ~/fim-verify
sudo FIM_BINARY=$HOME/fim FIM_VERIFY_BINARY=$HOME/fim-verify FIM_WATCH_PATH=/var/www/html deploy/install.sh   # 4.
curl -s http://127.0.0.1:8080/api/v1/healthz    # 5. verifikasi: healthz, login, Verifikasi ledger
```

Bila langkah 3 gagal di tengah, skrip membatalkan pemindahan yang sudah
terjadi dan menjalankan `fim-ipl` lagi. Bila langkah 4 gagal, `install.sh`
mengembalikan binary sebelumnya. Langkah rollback manual sesudah migrasi
berhasil dicetak di akhir langkah 3.

Ledger, baseline, sesi, dan pengaturan dibawa apa adanya. Bila `fim.env`
lama tidak memuat `FIM_ADMIN_PASSWORD` (admin dulu dibuat lewat halaman
login), tambahkan baris itu ke `/etc/fim/fim.env` sebelum `install.sh`;
tanpa itu daemon menolak start karena `FIM_REQUIRE_EXTERNAL_SECRETS=1`.

Dasbor yang disajikan lewat PM2 boleh tetap begitu. Bila ingin pindah ke
Nginx statis (opsional): bagian 4, lalu `pm2 delete fim-dashboard && pm2 save`.

## 10. Bila terjadi masalah

| Gejala | Penyebab | Tindakan |
| --- | --- | --- |
| Login selalu kembali ke halaman login | Diakses lewat HTTP; cookie `Secure` tidak dikirim | Pakai HTTPS (`certbot --nginx`) |
| Semua aksi gagal dengan 403 *origin* | Nginx tidak meneruskan `Host` | Pastikan `proxy_set_header Host $host;` di `/api/` |
| Dasbor tidak update realtime | Buffering SSE | `proxy_buffering off;` di `/api/` |
| Karantina gagal: *read-only file system* | Watch path tidak ada di `ReadWritePaths` | Jalankan ulang `install.sh` dengan `FIM_WATCH_PATH` yang benar |
| Banyak event `UNREADABLE` | Daemon tidak bisa membaca berkas WordPress (grup web salah) | `FIM_WEB_GROUP=<grup php-fpm>`, jalankan ulang `install.sh` |
| `fim` tidak start setelah migrasi | `FIM_ADMIN_PASSWORD` tidak ada di `fim.env` | Tambahkan, `sudo systemctl restart fim` |
| Banyak karantina setelah update plugin | Lupa mode maintenance | Tinjau, lepaskan yang sah, perbarui baseline (bagian 7) |
| `healthz` tidak menjawab | Daemon mati | `journalctl -u fim -n 50` |
| `install.sh`: `upgrade rolled back` | Binary baru gagal start | Binary lama sudah berjalan lagi; baca `journalctl -u fim -n 50` |
| `install.sh`: `tests failed` | Tes gagal saat build dari sumber | Tidak ada yang dipasang; laporkan keluarannya |
| `install.sh`: `differs from the repository version` | `override.conf` diubah manual | Bandingkan `diff` yang dicetak; sesuaikan bila perlu |

## 11. Menghapus FIM

```bash
sudo systemctl disable --now fim
sudo rm -rf /etc/systemd/system/fim.service /etc/systemd/system/fim.service.d
sudo systemctl daemon-reload
sudo rm -f /etc/nginx/sites-enabled/fim && sudo systemctl reload nginx
```

Sebelum menghapus `/opt/fim` dan `/etc/fim`, lepaskan semua berkas yang
masih dikarantina (berkas itu tetap ber-izin `000`) dan simpan ekspor
ledger bila masih dibutuhkan.
