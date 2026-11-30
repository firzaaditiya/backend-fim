# Deploying FIM to an Ubuntu Server

[Bahasa Indonesia](DEPLOY.md)

How to install FIM on an Ubuntu 22.04/24.04 VPS that runs WordPress with
Nginx. The end result:

```text
https://fim.<domain>/          → dashboard (static files, Nginx)
https://fim.<domain>/api/      → FIM backend 127.0.0.1:8080 (systemd: fim)
/var/www/html                  → the watched WordPress site
```

The backend binary and the dashboard are built on a laptop and copied to
the server. The server only needs Git, Nginx and Certbot: neither Go nor
Node.

> **The production server already running** still uses the v1.6.0 unit
> `fim-ipl` and serves the dashboard with PM2 (`:3001`) behind the
> existing proxy. This guide is for new hosts; the existing server is
> migrated with section 9, and replacing PM2 with static Nginx (section 4)
> is optional.

## Contents

1. [Prerequisites](#1-prerequisites)
2. [Build on the laptop](#2-build-on-the-laptop)
3. [Install on the server](#3-install-on-the-server)
4. [Nginx and HTTPS](#4-nginx-and-https)
5. [Baseline and monitoring](#5-baseline-and-monitoring)
6. [Telegram](#6-telegram)
7. [Routine work](#7-routine-work)
8. [Upgrading](#8-upgrading)
9. [Migrating from v1.6.0 (`fim-ipl`)](#9-migrating-from-v160-fim-ipl)
10. [Troubleshooting](#10-troubleshooting)
11. [Removing FIM](#11-removing-fim)

## 1. Prerequisites

- Ubuntu 22.04 or 24.04 VPS with `sudo`.
- WordPress already running with Nginx and PHP-FPM.
- A subdomain for the dashboard, e.g. `fim.<domain>`, with a DNS A/AAAA
  record pointing at the VPS. The dashboard needs its own origin because
  `/` on the main domain belongs to WordPress.
- Find two things on the server:

  ```bash
  ls -ld /var/www/html                                  # watch path: the WordPress directory
  grep -E '^(user|group) *=' /etc/php/*/fpm/pool.d/www.conf   # web user/group (usually www-data)
  ```

## 2. Build on the laptop

On Windows (PowerShell), in the `backend-fim` folder:

```powershell
git checkout v1.8.0
$env:GOOS = 'linux'; $env:GOARCH = 'amd64'; $env:CGO_ENABLED = '0'
go build -trimpath -ldflags='-s -w' -o fim ./cmd/server
go build -trimpath -ldflags='-s -w' -o fim-verify ./cmd/verify
Remove-Item Env:GOOS, Env:GOARCH, Env:CGO_ENABLED
```

ARM VPS (e.g. Ampere): use `GOARCH = 'arm64'`. Check with `uname -m` on
the server (`x86_64` = amd64, `aarch64` = arm64).

In the `frontend-fim` folder:

```powershell
git checkout v1.8.0
npm.cmd ci
npm.cmd run build        # output: dist\
```

Copy both to the server (replace `user@vps`):

```powershell
scp fim fim-verify user@vps:~/
scp -r dist user@vps:~/fim-dashboard
```

## 3. Install on the server

```bash
sudo apt update
sudo apt install -y git nginx curl rsync certbot python3-certbot-nginx

git clone https://github.com/firzaaditiya/backend-fim.git
cd backend-fim
git checkout v1.8.0

chmod +x ~/fim ~/fim-verify   # scp from Windows does not keep the execute bit
sudo FIM_BINARY=$HOME/fim FIM_VERIFY_BINARY=$HOME/fim-verify \
  FIM_WATCH_PATH=/var/www/html FIM_WEB_GROUP=www-data deploy/install.sh
```

`install.sh` asks for the **Super Admin password** (8–72 characters, no
quotes or backslashes) — keep it in a password manager. The username is
`admin`. The script then:

- creates the system user `fim`, `/opt/fim/data` and `/etc/fim/fim.env`
  (random JWT secret, mode `0600`, owned by root);
- creates `/opt/fim/data/config.json` with the watch path above;
- installs `fim.service` (only `CAP_FOWNER`, read-only filesystem except
  the data directory and the watch path, 256 MB memory limit, low CPU/I/O
  priority) and starts it;
- installs `/opt/fim/fim-verify` (ledger and backup checker);
- waits up to 30 seconds for `http://127.0.0.1:8080/api/v1/healthz`.

Check:

```bash
systemctl status fim --no-pager
curl -s http://127.0.0.1:8080/api/v1/healthz     # {"status":"ok","uptime":...}
```

The backend listens on `127.0.0.1` only; do not open port 8080 in the
firewall.

## 4. Nginx and HTTPS

For new hosts. A server that already serves the dashboard with PM2
`:3001` behind its proxy can stay that way; just copy the new `dist/` to
the folder PM2 serves.

```bash
sudo mkdir -p /var/www/fim-dashboard
sudo rsync -a --delete ~/fim-dashboard/ /var/www/fim-dashboard/

sudo cp deploy/nginx/fim.conf /etc/nginx/sites-available/fim
sudo sed -i 's/fim.example.com/fim.<domain>/' /etc/nginx/sites-available/fim
sudo ln -s /etc/nginx/sites-available/fim /etc/nginx/sites-enabled/fim
sudo nginx -t && sudo systemctl reload nginx

sudo certbot --nginx -d fim.<domain>
```

HTTPS is required: the production session cookie is `Secure`, so signing
in over plain HTTP never succeeds. With UFW: `sudo ufw allow 'Nginx Full'`.

Do not put the dashboard inside the watch path (e.g. `/var/www/html/fim`):
every dashboard file would be watched and quarantined on each update.

## 5. Baseline and monitoring

1. Make sure the WordPress site is clean and up to date. The baseline
   records the state **at that moment** as the reference.
2. Open `https://fim.<domain>/secure-gate` and sign in as `admin`.
3. **Settings → Initialize baseline**, then **Start monitoring**.

The monitoring state is persisted; after a reboot the daemon resumes on
its own. The server default interval is 120 seconds (change it in
Settings, 30–86400).

## 6. Telegram

On the server, Telegram credentials come from the environment (the unit
sets `FIM_REQUIRE_EXTERNAL_SECRETS=1`):

```bash
sudo nano /etc/fim/fim.env
#   FIM_TELEGRAM_TOKEN=<token from @BotFather>
#   FIM_TELEGRAM_CHAT_ID=<chat id>
sudo systemctl restart fim
```

Then **Settings → Send test message** (Telegram section). The Telegram
fields in the dashboard are locked because `fim.env` manages them.

## 7. Routine work

**Updating WordPress, a theme or a plugin**

1. **Settings → Enable maintenance** (scanning is paused).
2. Run the update.
3. **Update baseline** with a reason (e.g. "plugin X 2.3 update").
4. **Disable maintenance**.

Skipping this quarantines every updated file, which can break the site.
Update baseline is refused while files are quarantined; review and
release them first.

**Reviewing events**: Dashboard → *Currently quarantined files*. Inspect
the file on the server (`sudo cat <path>` as root). If it is legitimate,
**Release quarantine** with a reason; if it is malicious, leave it
quarantined and deal with it (delete it or restore it from the official
source), then update the baseline in maintenance mode.

**Logs and status**

```bash
systemctl status fim --no-pager
journalctl -u fim -f              # live log
journalctl -u fim --since today
```

**Database backup** (e.g. weekly and before every upgrade)

```bash
sudo systemctl stop fim
sudo cp -p /opt/fim/data/fim.db /root/fim-$(date +%F).db
sudo systemctl start fim
```

The daily backup sent to Telegram/webhook is a **ledger JSON export**:
evidence to check, not something the database can be restored from (it
holds no baseline or accounts). What gets restored is the `fim.db` copy
above.

**Restoring the database from a backup** (when `fim.db` is damaged or lost)

1. Pick the newest backup file, e.g. `/root/fim-2026-11-30.db`.
2. If available, take the last head hash from a Telegram backup caption.
3. Run from the `backend-fim` folder:

   ```bash
   sudo deploy/restore-db.sh --anchor <head-hash> /root/fim-2026-11-30.db
   ```

   Without a head hash: `sudo deploy/restore-db.sh /root/fim-2026-11-30.db`.
4. Read the result:
   - `VALID` then `restored; healthy` — done. Sign in to the dashboard;
     **Audit Trail → Verify ledger** must say *Chain intact*.
   - `the backup failed verification; nothing was changed` — that backup
     is damaged or does not match the head hash; nothing was changed. Try
     an older backup.
   - `restore undone` — the service would not start with that backup; the
     previous database is back. See `journalctl -u fim -n 50`.
5. The replaced database stays as
   `/opt/fim/data/fim.db.before-restore-<time>`; delete it when no longer
   needed.

`BASELINE: peringatan, tidak cocok` is information only: the baseline was
not updated after a legitimate change. Update the baseline in maintenance
mode after the restore if needed.

A server still on the `fim-ipl` unit (not migrated yet):

```bash
sudo FIM_SERVICE=fim-ipl FIM_DB_PATH=/opt/fim-ipl/data/fim.db FIM_VERIFY=$HOME/fim-verify \
  deploy/restore-db.sh /root/fim-2026-11-30.db
```

To export the ledger without stopping the daemon: **Audit Trail → Export
JSON**; check it with `/opt/fim/fim-verify --anchor <head-hash> <export.json>`.

## 8. Upgrading

On the laptop, rebuild `fim` and `dist\` from the new tag (section 2),
copy them to the server, then:

```bash
cd ~/backend-fim
git fetch --tags && git checkout <new tag>
chmod +x ~/fim ~/fim-verify
sudo FIM_BINARY=$HOME/fim FIM_VERIFY_BINARY=$HOME/fim-verify deploy/install.sh
sudo rsync -a --delete ~/fim-dashboard/ /var/www/fim-dashboard/
```

Data, `fim.env`, `config.json`, the installed watch path and web group are
kept. The old binary is kept as `/opt/fim/fim.bak-<time>`; if the new one
is not healthy within 30 seconds, `install.sh` restores the previous binary
and unit and stops with `upgrade rolled back`.

## 9. Migrating from v1.6.0 (`fim-ipl`)

On a server that still runs the `fim-ipl` unit. Safe order:

```bash
cd ~/backend-fim
sudo systemctl stop fim-ipl && sudo cp -p /opt/fim-ipl/data/fim.db /root/fim-pre-migration.db
sudo systemctl start fim-ipl                    # 1. backup
sudo deploy/migrate-from-fim-ipl.sh             # 2. dry run: read the plan
sudo deploy/migrate-from-fim-ipl.sh --apply     # 3. migrate
chmod +x ~/fim ~/fim-verify
sudo FIM_BINARY=$HOME/fim FIM_VERIFY_BINARY=$HOME/fim-verify FIM_WATCH_PATH=/var/www/html deploy/install.sh   # 4.
curl -s http://127.0.0.1:8080/api/v1/healthz    # 5. verify: healthz, sign-in, Verify ledger
```

If step 3 fails halfway, the script undoes the moves already made and
starts `fim-ipl` again. If step 4 fails, `install.sh` restores the
previous binary. The manual rollback after a successful migration is
printed at the end of step 3.

Ledger, baseline, sessions and settings carry over unchanged. If the old
`fim.env` has no `FIM_ADMIN_PASSWORD` (the admin was created on the sign-in
page), add that line to `/etc/fim/fim.env` before `install.sh`; otherwise
the daemon refuses to start because of `FIM_REQUIRE_EXTERNAL_SECRETS=1`.

A dashboard served with PM2 can stay that way. To move to static Nginx
(optional): section 4, then `pm2 delete fim-dashboard && pm2 save`.

## 10. Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| Sign-in always returns to the sign-in page | Served over HTTP; the `Secure` cookie is not sent | Use HTTPS (`certbot --nginx`) |
| Every action fails with 403 *origin* | Nginx does not forward `Host` | Keep `proxy_set_header Host $host;` in `/api/` |
| Dashboard does not update live | SSE buffering | `proxy_buffering off;` in `/api/` |
| Quarantine fails: *read-only file system* | Watch path missing from `ReadWritePaths` | Rerun `install.sh` with the right `FIM_WATCH_PATH` |
| Many `UNREADABLE` events | The daemon cannot read WordPress files (wrong web group) | `FIM_WEB_GROUP=<php-fpm group>`, rerun `install.sh` |
| `fim` does not start after migration | `FIM_ADMIN_PASSWORD` missing from `fim.env` | Add it, `sudo systemctl restart fim` |
| Many quarantined files after a plugin update | Maintenance mode was not used | Review, release legitimate files, update the baseline (section 7) |
| `healthz` does not answer | The daemon is down | `journalctl -u fim -n 50` |
| `install.sh`: `upgrade rolled back` | The new binary failed to start | The old binary runs again; read `journalctl -u fim -n 50` |
| `install.sh`: `tests failed` | Tests failed while building from source | Nothing was installed; report the output |
| `install.sh`: `differs from the repository version` | `override.conf` was edited by hand | Compare the printed `diff`; adjust if needed |

## 11. Removing FIM

```bash
sudo systemctl disable --now fim
sudo rm -rf /etc/systemd/system/fim.service /etc/systemd/system/fim.service.d
sudo systemctl daemon-reload
sudo rm -f /etc/nginx/sites-enabled/fim && sudo systemctl reload nginx
```

Before deleting `/opt/fim` and `/etc/fim`, release every file that is
still quarantined (those files keep mode `000`) and keep a ledger export
if you still need it.
