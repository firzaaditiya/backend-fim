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
git checkout v1.7.1
$env:GOOS = 'linux'; $env:GOARCH = 'amd64'; $env:CGO_ENABLED = '0'
go build -trimpath -ldflags='-s -w' -o fim ./cmd/server
Remove-Item Env:GOOS, Env:GOARCH, Env:CGO_ENABLED
```

VPS ARM (mis. Ampere): pakai `GOARCH = 'arm64'`. Periksa dengan `uname -m`
di server (`x86_64` = amd64, `aarch64` = arm64).

Dari folder `frontend-fim`:

```powershell
git checkout v1.7.1
npm.cmd ci
npm.cmd run build        # hasil: dist\
```

Salin keduanya ke server (ganti `user@vps`):

```powershell
scp fim user@vps:~/fim
scp -r dist user@vps:~/fim-dashboard
```

## 3. Pasang di server

```bash
sudo apt update
sudo apt install -y git nginx curl rsync certbot python3-certbot-nginx

git clone https://github.com/firzaaditiya/backend-fim.git
cd backend-fim
git checkout v1.7.1

chmod +x ~/fim             # scp dari Windows tidak membawa izin eksekusi
sudo FIM_BINARY=$HOME/fim FIM_WATCH_PATH=/var/www/html FIM_WEB_GROUP=www-data \
  deploy/install.sh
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
- menunggu `http://127.0.0.1:8080/api/v1/healthz` menjawab.

Periksa:

```bash
systemctl status fim --no-pager
curl -s http://127.0.0.1:8080/api/v1/healthz     # {"status":"ok","uptime":...}
```

Backend hanya mendengarkan `127.0.0.1`; port 8080 tidak perlu dibuka di
firewall.

## 4. Nginx dan HTTPS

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

**Cadangan database**

```bash
sudo systemctl stop fim
sudo cp /opt/fim/data/fim.db /root/fim-$(date +%F).db
sudo systemctl start fim
```

Ekspor ledger tanpa menghentikan daemon: **Audit Trail → Export JSON**;
periksa dengan `cmd/verify` (lihat README).

## 8. Upgrade

Di laptop, build ulang `fim` dan `dist\` dari tag baru (bagian 2), salin
ke server, lalu:

```bash
cd ~/backend-fim
git fetch --tags && git checkout <tag baru>
chmod +x ~/fim
sudo FIM_BINARY=$HOME/fim deploy/install.sh        # data dan fim.env tidak ditimpa
sudo rsync -a --delete ~/fim-dashboard/ /var/www/fim-dashboard/
```

## 9. Migrasi dari v1.6.0 (`fim-ipl`)

Server yang masih menjalankan unit `fim-ipl`:

```bash
cd ~/backend-fim
sudo deploy/migrate-from-fim-ipl.sh            # dry run: tampilkan rencana
sudo deploy/migrate-from-fim-ipl.sh --apply    # cadangkan ke /root/fim-migration-<waktu>/, pindahkan data
chmod +x ~/fim
sudo FIM_BINARY=$HOME/fim deploy/install.sh
```

Ledger, baseline, sesi, dan pengaturan dibawa apa adanya. Bila `fim.env`
lama tidak memuat `FIM_ADMIN_PASSWORD` (admin dulu dibuat lewat halaman
login), tambahkan baris itu ke `/etc/fim/fim.env` sebelum `install.sh`;
tanpa itu daemon menolak start karena `FIM_REQUIRE_EXTERNAL_SECRETS=1`.

Bila dasbor lama disajikan lewat `pm2 serve`, ganti dengan Nginx statis
(bagian 4), lalu `pm2 delete fim-dashboard && pm2 save`.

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
