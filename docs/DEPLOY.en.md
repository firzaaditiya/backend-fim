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
git checkout v1.7.1
$env:GOOS = 'linux'; $env:GOARCH = 'amd64'; $env:CGO_ENABLED = '0'
go build -trimpath -ldflags='-s -w' -o fim ./cmd/server
Remove-Item Env:GOOS, Env:GOARCH, Env:CGO_ENABLED
```

ARM VPS (e.g. Ampere): use `GOARCH = 'arm64'`. Check with `uname -m` on
the server (`x86_64` = amd64, `aarch64` = arm64).

In the `frontend-fim` folder:

```powershell
git checkout v1.7.1
npm.cmd ci
npm.cmd run build        # output: dist\
```

Copy both to the server (replace `user@vps`):

```powershell
scp fim user@vps:~/fim
scp -r dist user@vps:~/fim-dashboard
```

## 3. Install on the server

```bash
sudo apt update
sudo apt install -y git nginx curl rsync certbot python3-certbot-nginx

git clone https://github.com/firzaaditiya/backend-fim.git
cd backend-fim
git checkout v1.7.1

chmod +x ~/fim             # scp from Windows does not keep the execute bit
sudo FIM_BINARY=$HOME/fim FIM_WATCH_PATH=/var/www/html FIM_WEB_GROUP=www-data \
  deploy/install.sh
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
- waits for `http://127.0.0.1:8080/api/v1/healthz` to answer.

Check:

```bash
systemctl status fim --no-pager
curl -s http://127.0.0.1:8080/api/v1/healthz     # {"status":"ok","uptime":...}
```

The backend listens on `127.0.0.1` only; do not open port 8080 in the
firewall.

## 4. Nginx and HTTPS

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

**Database backup**

```bash
sudo systemctl stop fim
sudo cp /opt/fim/data/fim.db /root/fim-$(date +%F).db
sudo systemctl start fim
```

To export the ledger without stopping the daemon: **Audit Trail → Export
JSON**; check it with `cmd/verify` (see the README).

## 8. Upgrading

On the laptop, rebuild `fim` and `dist\` from the new tag (section 2),
copy them to the server, then:

```bash
cd ~/backend-fim
git fetch --tags && git checkout <new tag>
chmod +x ~/fim
sudo FIM_BINARY=$HOME/fim deploy/install.sh        # data and fim.env are kept
sudo rsync -a --delete ~/fim-dashboard/ /var/www/fim-dashboard/
```

## 9. Migrating from v1.6.0 (`fim-ipl`)

On a server that still runs the `fim-ipl` unit:

```bash
cd ~/backend-fim
sudo deploy/migrate-from-fim-ipl.sh            # dry run: print the plan
sudo deploy/migrate-from-fim-ipl.sh --apply    # back up to /root/fim-migration-<time>/, move the data
chmod +x ~/fim
sudo FIM_BINARY=$HOME/fim deploy/install.sh
```

Ledger, baseline, sessions and settings carry over unchanged. If the old
`fim.env` has no `FIM_ADMIN_PASSWORD` (the admin was created on the sign-in
page), add that line to `/etc/fim/fim.env` before `install.sh`; otherwise
the daemon refuses to start because of `FIM_REQUIRE_EXTERNAL_SECRETS=1`.

If the old dashboard was served with `pm2 serve`, switch to static Nginx
(section 4), then `pm2 delete fim-dashboard && pm2 save`.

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
