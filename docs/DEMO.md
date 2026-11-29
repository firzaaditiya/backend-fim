# Panduan Demo Langsung FIM (Windows 11)

[English](DEMO.en.md)

Panduan ini menjalankan FIM lengkap (backend + dasbor) di satu laptop
Windows 11 dengan satu perintah, lalu memperagakan setiap kemampuan
deteksi secara berurutan. Semua perubahan berkas terjadi di situs contoh
di folder demo; tidak ada server lain yang disentuh dan tidak ada koneksi
keluar kecuali Telegram (opsional).

Durasi alur lengkap: ±15 menit. Alur singkat (langkah 1–6 dan 10): ±7 menit.

## Isi

1. [Yang diperagakan](#1-yang-diperagakan)
2. [Persiapan, sehari sebelumnya](#2-persiapan-sehari-sebelumnya)
3. [Memulai demo](#3-memulai-demo)
4. [Alur demo langkah demi langkah](#4-alur-demo-langkah-demi-langkah)
5. [Menghentikan dan mengulang](#5-menghentikan-dan-mengulang)
6. [Bila terjadi masalah](#6-bila-terjadi-masalah)
7. [Pertanyaan yang sering muncul](#7-pertanyaan-yang-sering-muncul)
8. [Ringkasan perintah](#8-ringkasan-perintah)

## 1. Yang diperagakan

| Kemampuan | Bukti yang terlihat | Langkah |
| --- | --- | --- |
| Baseline SHA-256 | Daftar hash setiap berkas; tombol Inisialisasi baseline | 2 |
| Deteksi berkas baru | Event `CREATED` di Dashboard dan Audit Trail | 4 |
| Deteksi perubahan isi | `MODIFIED`, hash lama ≠ hash baru | 5 |
| Kebijakan uploads | Gambar di `wp-content/uploads` tidak memicu event | 6 |
| Deteksi perubahan izin | `MODE_CHANGED` tanpa perubahan isi | 7 |
| Deteksi penghapusan | `DELETED` | 8 |
| Karantina otomatis | Berkas tidak bisa dibaca (`chmod 000`) / ReadOnly | 4, 9 |
| Karantina dibobol | `QUARANTINE_BREACH`, lalu dikarantina ulang | 9 |
| Pelepasan dengan alasan | Blok `RELEASED` beserta pelaku dan alasan | 10 |
| Ledger berantai hash | Verifikasi rantai utuh; salinan yang diubah gagal | 11 |
| Mode maintenance | Pemindaian dijeda saat pembaruan resmi | 12 |
| Peran Auditor | Semua kontrol perubahan nonaktif | 13 |

## 2. Persiapan, sehari sebelumnya

Persiapan butuh internet satu kali (unduh Go module dan paket npm).
Setelah itu demo berjalan tanpa internet.

### 2.1 Pasang perangkat lunak

Buka PowerShell, lalu:

```powershell
winget install --id GoLang.Go -e
winget install --id OpenJS.NodeJS.LTS -e
winget install --id Git.Git -e
```

Tutup dan buka lagi PowerShell, lalu periksa:

```powershell
go version     # go1.26.x
node --version # v22.12 atau lebih baru
```

### 2.2 Mode Linux lewat WSL (disarankan)

Di Windows, karantina hanya bisa menyetel atribut ReadOnly: berkas masih
bisa dibaca. Agar audiens melihat karantina yang sama dengan server
produksi (`chmod 000`, berkas tidak bisa dibaca sama sekali), jalankan
backend di WSL. Lewati bagian ini bila tidak memakai WSL.

```powershell
wsl --install -d Ubuntu    # sekali; restart bila diminta, lalu buat user Ubuntu
```

Di terminal Ubuntu, pasang Go (tanpa sudo, ke `~/.local/go`):

```bash
curl -fsSL https://go.dev/dl/go1.26.11.linux-amd64.tar.gz -o /tmp/go.tgz
mkdir -p ~/.local && tar -C ~/.local -xzf /tmp/go.tgz
echo 'export PATH=$HOME/.local/go/bin:$PATH' >> ~/.bashrc
~/.local/go/bin/go version
```

### 2.3 Ambil kode

Kedua repository harus berdampingan dalam satu folder:

```powershell
cd D:\
git clone https://github.com/firzaaditiya/backend-fim.git
git clone https://github.com/firzaaditiya/frontend-fim.git
```

```text
D:\
├── backend-fim\
└── frontend-fim\
```

### 2.4 Gladi bersih

Jalankan seluruh alur di bagian 4 satu kali. Gladi pertama memasang paket
npm dan meng-compile backend, jadi lebih lama (1–3 menit).

```powershell
cd D:\backend-fim
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Linux   # atau tanpa -Linux
```

Selesai gladi, bersihkan data agar demo dimulai dari nol:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 reset
```

### 2.5 Telegram (opsional)

Bila ingin notifikasi masuk ke ponsel saat demo: buat bot lewat
@BotFather, catat token dan chat ID, lalu saat demo isi di
**Pengaturan → Telegram notification** dan tekan tombol uji. Telegram
butuh internet; tanpa Telegram semua fitur lain tetap berjalan.

### 2.6 Laptop

- Power plan: jangan sleep, layar tidak mati.
- Aktifkan *Do not disturb* agar notifikasi tidak muncul di proyektor.
- Zoom browser 110–125% agar teks terbaca dari jauh.
- Tutup program lain yang memakai port 3000 atau 8080.

## 3. Memulai demo

Buka PowerShell di folder `backend-fim`:

```powershell
cd D:\backend-fim
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Linux
```

Tanpa WSL, hilangkan `-Linux`.

Yang terjadi:

1. Backend di-build dan dijalankan di **jendela sendiri**, sehingga log
   pemindaian (`[Scan]`, `[Quarantine]`, `[Metrics]`) terlihat langsung.
   Jendela ini boleh ditampilkan ke audiens.
2. Dasbor (Vite) berjalan di jendela kedua.
3. Browser terbuka di `http://localhost:3000/secure-gate`.
4. Jendela PowerShell awal menampilkan ringkasan dan siap dipakai untuk
   perintah skenario.

```text
FIM demo is running
  Dashboard   http://localhost:3000
  Backend     http://127.0.0.1:8080/api/v1/healthz
  Watch path  /home/<user>/fim-demo/www
  Quarantine  chmod 000 (WSL)
```

Situs contoh yang dipantau berisi tujuh berkas mirip WordPress
(`index.php`, `wp-login.php`, `wp-includes/`, tema, plugin, `.htaccess`).

## 4. Alur demo langkah demi langkah

Setiap skenario mengubah berkas di situs contoh. Perubahan terlihat di
dasbor pada **pemindaian berikutnya, paling lama 30 detik**; hitung
mundurnya tampil di Dashboard (*Pemindaian berikutnya*). Gunakan jeda itu
untuk menjelaskan apa yang sedang terjadi.

Semua perintah skenario dijalankan di jendela PowerShell awal, dari folder
`backend-fim`. Agar lebih singkat, buat alias dulu:

```powershell
function attack { powershell -ExecutionPolicy Bypass -File scripts\demo-attack.ps1 @args }
```

### Langkah 1 — Akun Super Admin

1. Di halaman login, klik **Setup admin pertama**.
2. Isi username (mis. `admin`) dan password 8–72 karakter, lalu buat akun.
3. Masuk dengan akun itu.

Penjelasan: setup hanya bisa dilakukan sekali; setelah ada admin,
endpoint setup menolak permintaan. Sesi disimpan di cookie HttpOnly,
tidak bisa dibaca JavaScript.

### Langkah 2 — Baseline

Tunjukkan dulu isi baseline yang akan dibuat:

```powershell
attack hashes
```

Keluarannya adalah hash SHA-256 (dan izin, di mode Linux) setiap berkas.

Lalu di dasbor: **Pengaturan → Inisialisasi baseline**, kemudian **Mulai
monitoring**.

Penjelasan: baseline adalah sidik jari setiap berkas saat situs dalam
keadaan bersih. Setiap siklus, FIM menghitung ulang hash dan
membandingkannya; timestamp tidak dipakai karena mudah dipalsukan. Blok
`BASELINE_INIT` dan `MONITORING_START` langsung tercatat di Audit Trail.

### Langkah 3 — Dashboard

Buka **Dashboard**: jumlah berkas yang dipantau, hitung mundur pemindaian
berikutnya, grafik performa per siklus, dan panel karantina (masih kosong).

### Langkah 4 — Webshell diunggah

```powershell
attack webshell
```

Membuat `wp-content/uploads/2026/11/wp-cache.php`, berkas penanda yang
tidak melakukan apa pun. Setelah pemindaian berikutnya:

- Dashboard: event **CREATED**, berkas muncul di panel *Berkas dikarantina
  saat ini*.
- Jendela backend: log `[Quarantine]`.

Tunjukkan efek karantina:

```powershell
attack check
```

Mode Linux: izin `----------` dan `Permission denied` saat dibaca. Mode
Windows: atribut ReadOnly, penulisan ditolak.

Penjelasan: berkas tidak dihapus agar tetap menjadi barang bukti; izin
aslinya dicatat agar bisa dipulihkan persis.

### Langkah 5 — Isi berkas diubah

```powershell
attack modify
```

Keluaran menampilkan SHA-256 sebelum dan sesudah. Setelah pemindaian:
event **MODIFIED** dan `index.php` dikarantina. Buka **Audit Trail**,
klik blok tersebut: hash lama dan hash baru terlihat, sama dengan
keluaran perintah.

### Langkah 6 — Gambar diunggah (tidak ada alarm)

```powershell
attack upload
```

Tidak ada event. Penjelasan: berkas non-kode di `wp-content/uploads`
(gambar, dokumen) dikecualikan agar unggahan media yang sah tidak memicu
alarm; berkas yang menyerupai kode (`.php`, `.htaccess`, …) di folder yang
sama tetap dipantau, seperti pada langkah 4.

### Langkah 7 — Izin berkas diubah

```powershell
attack chmod
```

Mode Linux: `chmod 777` pada berkas plugin tanpa mengubah isinya. Mode
Windows: atribut ReadOnly dipasang. Event **MODE_CHANGED**, berkas
dikarantina.

### Langkah 8 — Berkas dihapus

```powershell
attack delete
```

Event **DELETED**. Tidak ada yang dikarantina karena berkasnya sudah tidak
ada, tetapi kejadiannya tercatat.

### Langkah 9 — Penyerang membatalkan karantina

```powershell
attack breach
```

Memulihkan izin webshell dari langkah 4 di luar FIM. Event
**QUARANTINE_BREACH**, berkas langsung dikarantina lagi. Jalankan
`attack check` untuk menunjukkan berkas kembali terkunci.

### Langkah 10 — Melepas karantina

Di Dashboard, panel *Berkas dikarantina saat ini*: pilih `index.php`,
**Lepas karantina**, isi alasan (mis. "perubahan sudah diperiksa"),
konfirmasi. Izin asli dikembalikan dan blok **RELEASED** tercatat beserta
pelaku dan alasannya.

### Langkah 11 — Bukti ledger tidak bisa diubah diam-diam

1. **Audit Trail → Verifikasi ledger**: *Chain intact*.
2. **Verifikasi baseline**: digest baseline cocok.
3. **Export JSON**: berkas `fim-ledger-export.json` tersimpan di Downloads.
4. Di PowerShell:

   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts\demo-tamper.ps1
   ```

   Skrip membuat salinan ekspor dan mengganti nama berkas pada satu blok
   deteksi (seolah penyerang menyembunyikan jejak), lalu memeriksa
   keduanya dengan verifier mandiri `cmd/verify`:

   ```text
   1) Original export ...   VALID: ... exit code 0
   2) Edited copy ...       INVALID: block BLK-000003 hash mismatch ... exit code 1
   ```

Penjelasan: setiap blok menyimpan hash blok sebelumnya. Mengubah satu
catatan mengubah hash-nya sehingga tidak cocok lagi; verifikasi menunjuk
blok yang diubah. Ekspor asli dan data server tidak diubah.

### Langkah 12 — Mode maintenance (opsional)

1. **Pengaturan → Aktifkan maintenance**. Dashboard menampilkan
   MAINTENANCE; siklus pemindaian dilewati.
2. Jelaskan: dipakai saat pembaruan WordPress/plugin resmi agar
   perubahannya tidak dikarantina.
3. Setelah pembaruan: **Perbarui baseline** dengan alasan, lalu
   **Nonaktifkan maintenance**.

Perbarui baseline ditolak selama masih ada berkas terkarantina; lepaskan
dulu berkas di panel karantina, atau lewati bagian ini.

### Langkah 13 — Peran Auditor (opsional)

1. **Pengaturan → Akun auditor**, buat akun.
2. Buka jendela InPrivate/Incognito, masuk sebagai auditor.
3. Tunjukkan Dashboard dan Audit Trail bisa dibaca, sedangkan semua tombol
   perubahan nonaktif. Backend juga menolak permintaan perubahan dari
   auditor (HTTP 403), jadi pembatasannya bukan hanya di tampilan.

## 5. Menghentikan dan mengulang

```powershell
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 status   # apa yang berjalan
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 stop     # hentikan semuanya
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 reset    # hapus akun, ledger, situs contoh
```

`reset` meminta konfirmasi `yes`. Data demo ada di `backend-fim\.run\`
(mode Windows) atau `~/fim-demo` di WSL (mode Linux) dan tidak pernah
masuk Git.

## 6. Bila terjadi masalah

| Gejala | Penyebab | Tindakan |
| --- | --- | --- |
| `Port 8080 is already in use` | Backend lama masih berjalan | `scripts\demo.ps1 stop`; bila tetap, tutup program yang memakai port itu |
| `Port 3000 is already in use` | Dev server lain berjalan | Tutup jendela Vite/Node lama |
| `running scripts is disabled` | Execution policy | Selalu jalankan lewat `powershell -ExecutionPolicy Bypass -File ...` |
| Backend tidak start | Galat build atau config | Baca jendela backend, atau jalankan `scripts\dev.ps1` untuk melihat galat di jendela yang sama |
| `-Linux`: `go not found` | Go belum terpasang di WSL | Ulangi bagian 2.2 |
| `-Linux` lama sekali saat pertama | Compile pertama di WSL | Normal (±1 menit); berikutnya cepat |
| Event belum muncul | Menunggu siklus | Tunggu hitung mundur (maks. 30 detik) |
| `is quarantined ... Release it first` | Berkas skenario sudah dikarantina | Lepas karantina di Dashboard, atau `reset` |
| `already deleted` | Skenario hapus sudah dijalankan | `reset` untuk memulihkan situs contoh |
| Login: *Terlalu banyak percobaan* | Limiter login 10/menit | Tunggu sesuai pesan |
| Telegram uji gagal | Tidak ada internet / token salah | Lanjutkan tanpa Telegram |
| Mode Windows: berkas karantina masih bisa dibaca | Batas Windows (ReadOnly) | Jelaskan; pakai `-Linux` untuk `chmod 000` |

## 7. Pertanyaan yang sering muncul

**Mengapa polling, bukan notifikasi filesystem (inotify)?**
Hasilnya deterministik dan tidak ada perubahan yang terlewat saat daemon
restart; setiap siklus membandingkan seluruh berkas dengan baseline.
Konsekuensinya, perubahan yang muncul lalu dipulihkan di antara dua siklus
tidak terlihat, dan deteksi tertunda paling lama satu interval.

**Mengapa berkas dikarantina, bukan dihapus?**
Berkas tetap ada sebagai barang bukti dan bisa diperiksa. Izin asli
dicatat sehingga pelepasan mengembalikannya persis bila ternyata berkas
itu sah.

**Bagaimana bila penyerang mengubah ledger?**
Perubahan satu blok membuat hash-nya tidak cocok dengan blok berikutnya;
verifikasi menunjuk blok tersebut (langkah 11). Rantai lokal tidak dapat
mendeteksi penghapusan blok paling akhir; untuk itu head hash dikirim ke
luar server lewat alert dan backup Telegram sebagai pembanding.

**Bagaimana bila penyerang mendapat akses root?**
Penyerang dengan root dapat menghentikan daemon atau mengubah apa pun di
server. FIM mendeteksi dan mencatat perubahan berkas; ia bukan pengganti
pengamanan akses server.

**Apakah pemindaian membebani server web?**
Di server, daemon berjalan dengan prioritas CPU dan I/O rendah serta batas
memori 256 MB (`deploy/fim.service`). Durasi dan memori setiap siklus
tercatat di grafik performa Dashboard.

**Mengapa demo di Windows berbeda dengan server?**
Windows tidak punya izin Unix; `chmod 000` menjadi atribut ReadOnly. Mode
`-Linux` menjalankan backend yang sama di Linux (WSL) sehingga perilakunya
identik dengan server Ubuntu.

## 8. Ringkasan perintah

```powershell
cd D:\backend-fim
function attack { powershell -ExecutionPolicy Bypass -File scripts\demo-attack.ps1 @args }

powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Linux   # mulai (tanpa -Linux: Windows)
attack hashes      # isi baseline
attack webshell    # CREATED
attack check       # efek karantina
attack modify      # MODIFIED
attack upload      # tidak ada event
attack chmod       # MODE_CHANGED
attack delete      # DELETED
attack breach      # QUARANTINE_BREACH
powershell -ExecutionPolicy Bypass -File scripts\demo-tamper.ps1   # ledger diubah -> terdeteksi
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 stop
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 reset
```
