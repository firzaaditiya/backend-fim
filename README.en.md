# FIM Backend

[Bahasa Indonesia](README.md)

**Version 1.8.0** — single source of truth: `AppVersion` in
`internal/api/handlers/system.go`; visible only to signed-in users (System
page, `GET /api/v1/system/info`).

| Document | Contents |
| --- | --- |
| [docs/DEMO.en.md](docs/DEMO.en.md) | Live demo on Windows 11, one command, step by step |
| [docs/DEPLOY.en.md](docs/DEPLOY.en.md) | Production install on an Ubuntu VPS + WordPress + Nginx |
| [CHANGELOG.md](CHANGELOG.md) | Changes per version |

FIM (File Integrity Monitoring) is a daemon and REST API that guards the
file integrity of one WordPress web server. The daemon scans the web
directories on a schedule, computes the SHA-256 of every file, compares it
with the baseline, records every change in a hash-chained (tamper-evident)
ledger, quarantines new or changed files with `chmod 000`, and sends
Telegram notifications.

The web dashboard lives in a separate repository:
[firzaaditiya/frontend-fim](https://github.com/firzaaditiya/frontend-fim).

## How it works

```text
watch path (e.g. /var/www/html)
      │  every scan_interval_sec (polling, not inotify)
      ▼
filepath.Walk (Lstat, symlinks not followed) → SHA-256 worker pool
      ▼
compare with the baseline (hash + file permissions)
      │
      ├─ CREATED / MODIFIED / MODE_CHANGED → quarantine → ledger → Telegram
      ├─ UNREADABLE ─────────────────────→ quarantine → ledger → Telegram
      ├─ QUARANTINE_BREACH (permissions restored behind FIM's back) → quarantine again → ledger
      └─ DELETED ────────────────────────────────────→ ledger → Telegram
      ▼
cycle metrics → SSE to the dashboard → ledger backup when ≥ 5 new anomalies
```

Fixed design decisions:

- **Polling**, not filesystem events: deterministic behaviour, no changes
  lost while the daemon restarts.
- **Bbolt** as the only store (baseline, ledger, metrics, session state) —
  one file, no database server.
- **Quarantine = `chmod 000`.** Files are never moved or deleted; they
  stay as evidence. The original permissions are recorded so a release
  restores them exactly.
- **JWT only in an HttpOnly cookie** (`fim_session`, `SameSite=Lax`,
  `Path=/api/v1`). No token in a JSON body or an `Authorization` header.
- **One origin** behind a reverse proxy: dashboard and API share the host,
  so CORS is not needed.

## Features

- Detects `CREATED`, `MODIFIED`, `DELETED`, `MODE_CHANGED` (chmod without
  a content change), `UNREADABLE` (mode 000, symlink, read error) and
  `QUARANTINE_BREACH` (a quarantined file's permissions restored outside
  FIM).
- Automatic quarantine through an `O_PATH|O_NOFOLLOW` handle (Linux),
  verified by reading the permissions back.
- SHA-256 chained ledger with versioned hash formulas (v1–v3);
  administrative actions (baseline, monitoring, maintenance, settings,
  auditor, quarantine release) are recorded with actor and reason.
- The baseline digest is stored in `BASELINE_INIT`/`BASELINE_UPDATE`
  blocks and verified against the active baseline.
- Scheduled chain verification (1 minute after boot, then hourly); a
  broken chain triggers an URGENT Telegram alert.
- Standalone verifier `cmd/verify` checks an export file without opening
  the database.
- `exclude_globs` (default `wp-content/cache/**`, `wp-content/upgrade/**`)
  and a built-in uploads policy: files stay in the baseline, only events
  and quarantine are skipped.
- Maintenance mode for WordPress/plugin updates without false positives.
- Two-role RBAC: Super Admin (full) and Auditor (read-only).
- Ledger backup every 24 hours to Telegram (document) and/or an HTTP
  webhook signed with HMAC-SHA256.
- Live dashboard updates through Server-Sent Events.

## Requirements

| Component | Version |
| --- | --- |
| Go | 1.26.11 (`toolchain` in `go.mod`; with `GOTOOLCHAIN=auto`, Go ≥ 1.21 downloads it) |
| Production OS | Linux (tested on Ubuntu 24.04). Windows is for development only: quarantine becomes a best-effort ReadOnly attribute |
| Dependencies | `github.com/golang-jwt/jwt/v5` v5.3.1, `go.etcd.io/bbolt` v1.5.0, `golang.org/x/crypto` v0.59.0, `golang.org/x/sys` v0.50.0 |

## Running locally

**Backend + dashboard together (Windows)** — the frontend repository must
sit next to this one (`..\frontend-fim`):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1          # native Windows backend
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Linux   # backend in WSL (real chmod 000)
powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 stop     # also: status, reset
```

File change scenarios for a demo: `scripts\demo-attack.ps1` (`help` lists
them), and proof that an edited ledger is detected:
`scripts\demo-tamper.ps1`. Full guide: [docs/DEMO.en.md](docs/DEMO.en.md).

**Backend only** — one command, all data in `.run/` (git-ignored):

```bash
scripts/dev.sh                     # Linux/macOS/WSL (FIM_DEV_ROOT, FIM_DEV_PORT)
```

```powershell
powershell -ExecutionPolicy Bypass -File scripts\dev.ps1   # Windows
```

The script copies the sample site `scripts/demo-site` to `.run/www` (the
watch path), writes a dev `config.json` (`cookie_secure: false`, 30-second
interval), builds `.run/bin/fim` and runs it on `127.0.0.1:8080`. Change
files in `.run/www` to trigger detections. Delete `.run/` to start over.
Dashboard: `npm ci && npm run dev` in the frontend repository, then open
`http://localhost:3000`.

Running by hand without the scripts:

```bash
cp data/config.example.json data/config.json
export FIM_CONFIG_PATH="$PWD/data/config.json"
export FIM_JWT_SECRET="$(openssl rand -hex 32)"
export FIM_COOKIE_SECURE=0            # local HTTP development only
export FIM_SERVER_PORT=127.0.0.1:8080
go run ./cmd/server
```

Check: `curl http://127.0.0.1:8080/api/v1/healthz`.

`data/config.json`, `data/*.db`, `.run/` and `.env` files are in
`.gitignore`; never commit them.

The dev, demo and simulation scripts refuse `/var/www/html`, `/opt/fim`,
`/opt/fim-ipl` (and everything below them, also through symlinks) and any
directory inside a WordPress install (`wp-config.php` in the directory or
a parent), unless given `--force-production` / `-ForceProduction`.

### Docker (local development only)

Docker is **not used on the production server**, and the production
server must not be switched to it; there FIM runs as a systemd service
(`deploy/install.sh`). Docker is just another way to run the backend and
dashboard on a laptop. The frontend repository must be at
`../frontend-fim`.

```bash
docker compose up --build     # open http://localhost:8088
docker compose down           # stop; data stays in the volumes
docker compose down -v        # stop and delete all data
```

The backend runs as a non-root user with the sample site
`scripts/demo-site` as its watch path (`/watch` in the container), a
30-second interval and `chmod 000` quarantine. To change a watched file:

```bash
docker compose exec -u fim backend sh -c 'echo "<?php // test" > /watch/wp-content/uploads/test.php'
```

## First-time setup

1. Create the first Super Admin (once; afterwards this endpoint answers
   403). The dashboard sign-in page does the same.

   ```bash
   curl -X POST http://127.0.0.1:8080/api/v1/setup \
     -H 'Content-Type: application/json' \
     -d '{"username":"admin","password":"<8-72 characters>"}'
   ```

   Alternative: set `FIM_ADMIN_USERNAME` and `FIM_ADMIN_PASSWORD` in the
   environment.
2. Sign in on the dashboard (`/secure-gate`).
3. Set the watch path in Settings, then **Initialize baseline**.
4. **Start monitoring**. The monitoring state is stored in `config.json`,
   so the daemon resumes it after a restart.

Changing the admin or auditor password bumps `session_epoch` and ends
every active session.

## Configuration

### `config.json`

| Key | Default | Notes |
| --- | --- | --- |
| `server_port` | `:8080` | Listen address. Production: `127.0.0.1:8080` |
| `login_path` | `/api/v1/secure-gate` | Sign-in path. The frontend hardcodes `/secure-gate`; changing it breaks dashboard sign-in |
| `cookie_secure` | `true` | `Secure` attribute of the session cookie |
| `watch_paths` | `[]` | Watched directories (absolute) |
| `scan_interval_sec` | `300` (example: `120`) | 30–86400 |
| `worker_count` | `4` | Hashing workers, 1–16 |
| `exclude_globs` | WordPress cache + upgrade | Relative to a watch path or absolute; `[]` = no patterns |
| `telegram_token`, `telegram_chat_id` | empty | Better set through the environment |
| `backup_webhook_url` | empty | Must be a public address (SSRF is blocked) |
| `allowed_origins` | `[]` | Allowed cross-site origins. Empty = same origin only (fail-closed) |
| `db_path` | `./data/fim.db` | Bbolt file |
| `jwt_secret`, `admin_*`, `auditor_*`, `session_epoch`, `monitoring_enabled` | — | Managed by the daemon. Passwords are stored as bcrypt; plaintext is migrated at boot |

`config.json` is written atomically (temp file + `fsync` + `rename`) with
mode `0600`; looser permissions are tightened at boot.

### Environment

Environment values win over `config.json` and are never written back to
disk.

| Variable | Notes |
| --- | --- |
| `FIM_CONFIG_PATH` | Location of `config.json` (default `./data/config.json`) |
| `FIM_SERVER_PORT` | Listen address |
| `FIM_DB_PATH` | Location of the Bbolt database |
| `FIM_JWT_SECRET` | HS256 secret, at least 32 characters |
| `FIM_ADMIN_USERNAME`, `FIM_ADMIN_PASSWORD` | Super Admin account |
| `FIM_AUDITOR_USERNAME`, `FIM_AUDITOR_PASSWORD` | Auditor account |
| `FIM_TELEGRAM_TOKEN`, `FIM_TELEGRAM_CHAT_ID` | Telegram notifications. When set, the fields are locked in the dashboard |
| `FIM_BACKUP_WEBHOOK_URL` | Backup webhook URL |
| `FIM_WEBHOOK_SECRET` | Webhook HMAC secret (environment only, never stored) |
| `FIM_SCAN_INTERVAL_SEC` | 30–86400; out-of-range values are ignored |
| `FIM_WORKER_COUNT` | 1–16; out-of-range values are ignored |
| `FIM_ALLOWED_ORIGINS` | Comma-separated origins |
| `FIM_COOKIE_SECURE` | `1`/`true` or `0`/`false` |
| `FIM_TRUST_PROXY` | `1` = client IP from `CF-Connecting-IP`, then `X-Forwarded-For` (leftmost), then `X-Real-IP`. Enable only behind a trusted proxy that overwrites those headers |
| `FIM_STRICT_SECRETS` | `1` = refuse to boot with a weak JWT secret |
| `FIM_REQUIRE_EXTERNAL_SECRETS` | `1` = refuse to boot when the JWT secret, admin password or Telegram credentials come from `config.json` (the auditor bcrypt hash is allowed) |
| `FIM_REQUIRE_LOCAL_API` | `1` = refuse to boot unless the API binds `127.0.0.1`, `localhost` or `[::1]` |

`FIM_REQUIRE_EXTERNAL_SECRETS=1` does not fit managing Telegram from the
dashboard (the Settings API writes `config.json`). Pick one: Telegram in
`fim.env` with the flag on (the `deploy/` setup), or Telegram from the
dashboard with the flag off.

## API

Base URL `/api/v1`. Every response is JSON. Errors always look like
`{"error": "<diagnostic message>", "code": "<stable code>"}`; clients use
`code` to show a message in their own language (see the code table
below). Rate limit 60 requests/minute per IP (burst 60); sign-in and setup
have a separate 10/minute limiter; SSE is not counted. Request bodies are
limited to 1 MB. Mutations whose `Origin` header is neither the request
host nor in `allowed_origins` are refused with 403.

| Method | Path | Access | Notes |
| --- | --- | --- | --- |
| GET | `/healthz` | Public | Status and uptime (no version) |
| POST | `/secure-gate` | Public | Sign in; writes the `fim_session` cookie |
| POST | `/setup` | Public, once | Create the first Super Admin |
| POST | `/setup/auditor` | Super Admin | Create/rotate the Auditor |
| GET | `/auth/me` | Signed in | Session identity |
| POST | `/auth/logout` | Signed in | Clear the cookie and revoke the token (`jti` denylist) |
| GET | `/dashboard/stats` | Signed in | Files, blocks, anomalies, quarantine counts |
| GET | `/dashboard/status` | Signed in | Monitoring/maintenance state, last verification |
| GET | `/ledger/blocks` | Signed in | `page`, `limit` (≤ 100, default 20), `search`, `action` |
| GET | `/ledger/verify` | Signed in | Verify the chain; returns the head block and head hash |
| GET | `/ledger/verify-baseline` | Signed in | Compare the active baseline digest with the last baseline block |
| GET | `/ledger/export` | Signed in | Ledger JSON export (`fim-ledger-export.json`) |
| GET | `/metrics` | Signed in | Cycle metrics; `limit` ≤ 1000, default 100 |
| GET | `/system/info` | Signed in | Version, OS, Go, watch paths, interval |
| GET | `/events` | Signed in | SSE; max. 4 streams per IP, 64 total |
| GET | `/settings` | Signed in | Auditors do not receive the chat ID or webhook URL |
| POST | `/settings` | Super Admin | Update settings (partial) |
| POST | `/monitoring/start` | Super Admin | 409 when already running or the baseline is empty |
| POST | `/monitoring/stop` | Super Admin | |
| POST | `/maintenance/enable` | Super Admin | Pause scanning |
| POST | `/maintenance/disable` | Super Admin | |
| POST | `/baseline/init` | Super Admin | Monitoring must be stopped first |
| POST | `/baseline/update` | Super Admin | `reason` required; 409 + `quarantined_files` while files are quarantined |
| GET | `/quarantine/list` | Signed in | Quarantined files with their original permissions |
| POST | `/quarantine/release` | Super Admin | `file_path` and `reason` (1–500 characters) required |
| POST | `/backup/run` | Super Admin | Manual backup |
| POST | `/telegram/test` | Super Admin | Test message; optional body to test values not yet saved |

27 paths. An Auditor calling a Super Admin endpoint gets 403.

Generic error codes follow the status: `bad_request`, `unauthorized`,
`forbidden`, `not_found`, `method_not_allowed`, `conflict`,
`rate_limited`, `internal`, `unavailable`, `upstream_failed`. Specific
codes:

| Code | Status | Meaning |
| --- | --- | --- |
| `login_rate_limited` | 429 | Sign-in/setup limiter (see the `Retry-After` header) |
| `origin_forbidden` | 403 | `Origin` is neither the request host nor in `allowed_origins` |
| `read_only` | 403 | An Auditor called a mutation endpoint |
| `invalid_credentials` | 401 | Wrong username/password |
| `invalid_credentials_format` | 400 | Empty username or password outside 8–72 characters |
| `already_configured` | 403 | A Super Admin already exists (`/setup`) |
| `username_taken` | 409 | Auditor username equals the admin's |
| `invalid_interval`, `invalid_worker_count`, `invalid_watch_path`, `invalid_exclude_glob`, `invalid_origin`, `invalid_webhook_url` | 400 | `POST /settings` validation |
| `telegram_env_managed` | 400 | Telegram credentials come from `fim.env` |
| `save_failed` | 500 | `config.json` could not be written |
| `monitoring_running`, `monitoring_not_running`, `baseline_missing`, `scan_busy` | 409 | Monitoring/scan state does not allow it |
| `no_files` | 400 | Empty watch path while creating the baseline |
| `files_quarantined` | 409 | Baseline rebuild refused; the body lists `quarantined_files` |
| `reason_required`, `file_path_required` | 400 | Required field empty |
| `outside_watch_paths` | 403 | Release of a file outside the watch paths |
| `not_quarantined` | 409 | The file is not quarantined |
| `telegram_not_configured` / `telegram_failed` | 400 / 502 | Telegram test |
| `backup_no_channel` / `backup_failed` | 500 | Manual backup |
| `too_many_streams` | 429 | SSE stream limit |

## Ledger and verification

Each block holds `prev_block_hash` and `block_hash`. Verification
recomputes every hash and checks the chain and the ID order.

A local chain cannot detect **removal of the last blocks**. For that, the
head block and head hash are sent off the server: in broken-chain alerts
and in the caption of every Telegram backup. Compare the head hash in
Telegram with the verification result; if they differ, blocks are
missing.

Standalone verification with `fim-verify` (installed by `install.sh` as
`/opt/fim/fim-verify`):

```bash
go build -o fim-verify ./cmd/verify
./fim-verify fim-ledger-export.json                       # JSON export
./fim-verify --anchor <head-hash> fim-ledger-export.json  # + compare with an anchor
sudo systemctl stop fim
sudo /opt/fim/fim-verify --db /opt/fim/data/fim.db        # the database itself
sudo systemctl start fim
# exit 0 = intact (and matching the anchor), 1 = broken, empty, or head
# hash differs from the anchor, 2 = wrong usage / unreadable file
```

`--anchor` compares the chain head with the head hash kept off the server
(Telegram backup caption or alert); only this detects removed last blocks.
`--db` opens the database read-only (the daemon must be stopped) and also
reports the baseline digest for information.

The backup webhook sends `X-FIM-File` and, when `FIM_WEBHOOK_SECRET` is
set, `X-FIM-Timestamp` and
`X-FIM-Signature: sha256=<HMAC(secret, timestamp + "." + body)>`.
Receivers should reject timestamps older than 5 minutes.

## Deployment (systemd)

Step-by-step guide for an Ubuntu VPS: [docs/DEPLOY.en.md](docs/DEPLOY.en.md).

Files in `deploy/`:

- `fim.service` — main unit: user `fim`, `ProtectSystem=strict`,
  `CAP_FOWNER` only, `MemoryMax=256M`, `CPUWeight=10`, `Nice=10`,
  `IOSchedulingClass=idle`.
- `fim.service.d/override.conf` — `FIM_COOKIE_SECURE=1`.
- `fim.env.example` — sample `/etc/fim/fim.env`.
- `install.sh` — automated install/upgrade with tests and rollback.
- `restore-db.sh` — restores `fim.db` from a backup copy.
- `migrate-from-fim-ipl.sh` — migrates a v1.6.0 host and undoes itself
  when a step fails.
- `nginx/fim.conf` — Nginx site: static dashboard + `/api/` to the backend,
  for new hosts. **Production currently serves the dashboard with PM2
  (`:3001`) behind the existing proxy**; static Nginx is an alternative,
  not a required replacement.

### New install

```bash
git clone https://github.com/firzaaditiya/backend-fim.git
cd backend-fim
sudo FIM_WATCH_PATH=/var/www/html FIM_WEB_GROUP=www-data deploy/install.sh
```

`install.sh`:

1. When building from source: `go vet` and `go test` first, then builds
   `fim` and `fim-verify`. With `FIM_BINARY` (and optionally
   `FIM_VERIFY_BINARY`) tests are not run on the server; CI runs them for
   every tag.
2. Creates the `fim` user, `/opt/fim/data`, `/etc/fim/fim.env` (random
   JWT secret; the Super Admin password is prompted for or taken from
   `FIM_ADMIN_PASSWORD`) and a `config.json` for that watch path.
3. Installs the unit + drop-in with `ReadWritePaths`/`SupplementaryGroups`.
   An upgrade without `FIM_WATCH_PATH`/`FIM_WEB_GROUP` keeps the installed
   unit's values. An `override.conf` that differs from the repository is
   reported with a `diff`, not overwritten.
4. Keeps the running binary as `fim.bak-<time>` (three newest), installs
   the new one and waits up to 30 seconds for `/api/v1/healthz`. If it is
   not healthy, the previous binary and unit are restored and restarted.

The script is safe to rerun for upgrades: `fim.env`, `config.json` and
the database are never overwritten.

Next: sign in on the dashboard, **Initialize baseline**, then **Start
monitoring**. For notifications, fill `FIM_TELEGRAM_TOKEN` and
`FIM_TELEGRAM_CHAT_ID` in `/etc/fim/fim.env`, then
`sudo systemctl restart fim`.

Without the watch path in `ReadWritePaths` and the web user's group in
`SupplementaryGroups`, quarantine fails with "read-only file system".

### Migrating from the `fim-ipl` unit (v1.6.0)

Unit, user and paths changed in v1.7.0; ledger, baseline, sessions and
settings carry over unchanged.

```bash
sudo deploy/migrate-from-fim-ipl.sh           # dry run: print the plan
sudo deploy/migrate-from-fim-ipl.sh --apply   # run it
sudo deploy/install.sh                         # install the binary + unit (rolls back if unhealthy)
```

The migration script stops `fim-ipl`, backs up the database, config,
`fim.env` and old unit to `/root/fim-migration-<time>/`, moves
`/opt/fim-ipl` → `/opt/fim` and `/etc/fim-ipl` → `/etc/fim`, rewrites the
absolute paths in `config.json`, and moves the drop-in directory as is.
The old unit is kept as `fim-ipl.service.v160` to `diff` against the new
one if it was edited by hand. If a step fails, the moves already made
are undone, the data directory owner and the `config.json` paths are
restored, and `fim-ipl` is started again. A successful run prints the
manual rollback steps.

If the old `fim.env` has no `FIM_ADMIN_PASSWORD` (the admin was created
on the sign-in page), turn off `FIM_REQUIRE_EXTERNAL_SECRETS` in the
drop-in or move the admin password into `fim.env`; see Environment.

### Reverse proxy

Dashboard and API are served from one origin: Nginx serves the dashboard
`dist/` as static files and forwards `/api/` to the backend. Ready-made
config: [`deploy/nginx/fim.conf`](deploy/nginx/fim.conf). Required in
`/api/`:

```nginx
proxy_set_header Host $host;                    # compared with Origin
proxy_set_header X-Forwarded-For $remote_addr;  # overwrite, never append
proxy_buffering off;                            # required for SSE
```

HTTPS is required in production because the session cookie is `Secure`.

Behind Cloudflare Tunnel, do not overwrite `CF-Connecting-IP`; the backend
uses it as the client IP when `FIM_TRUST_PROXY=1`.

### Restoring the database

The daily Telegram/webhook backups contain the **ledger JSON export**:
evidence to verify, not a restore source (no baseline or accounts). A
restore uses a **copy of `fim.db`**.

Making a copy (the daemon stops briefly):

```bash
sudo systemctl stop fim
sudo cp -p /opt/fim/data/fim.db /root/fim-$(date +%F).db
sudo systemctl start fim
```

Restoring:

```bash
sudo deploy/restore-db.sh /root/fim-2026-11-30.db
sudo deploy/restore-db.sh --anchor <head hash from Telegram> /root/fim-2026-11-30.db
```

The script checks the copy with `fim-verify --db` (refused when the chain
is broken or the head hash differs from the anchor), stops the service,
keeps the current database as `fim.db.before-restore-<time>`, puts the
copy in place and waits for healthz. If the service is not healthy, the
previous database goes back. For a host still on the v1.6.0 unit:
`FIM_SERVICE=fim-ipl FIM_DB_PATH=/opt/fim-ipl/data/fim.db`. Operator steps
are in [docs/DEPLOY.en.md](docs/DEPLOY.en.md) section 7.

### Shutdown

`SIGTERM` runs, in order: close SSE streams → stop HTTP and wait for
in-flight requests (max. 10 seconds) → stop the scanner and backups →
wait for the scheduled verification → give the alert worker 5 seconds →
close the ledger.

## Testing

```bash
go build ./...
go vet ./...
go test ./...
go test -race ./...          # needs CGO + gcc (Linux)
govulncheck ./...
go test -run '^$' -bench . ./internal/scanner
```

POSIX permission and symlink tests are skipped (`t.Skip`) on Windows
because the behaviour is Linux-specific; run the full suite on Linux
before a release.

CI (GitHub Actions, `.github/workflows/ci.yml`) runs all of the above plus
`staticcheck`, `deadcode` and `bash -n` on every push to `main`,
`release/*` branches, tags and pull requests.

`scripts/attack_sim.sh` (Linux) and `scripts/attack_sim.ps1` (Windows)
create many harmless PHP marker files in the watch path to test detection
and quarantine at volume. For one scenario per event type, use
`scripts/demo-attack.sh` / `scripts\demo-attack.ps1`.

## Limitations

- Polling misses a change that appears and is reverted between two
  cycles.
- A TOCTOU window between hashing and quarantine remains for a host-level
  attacker.
- Symlinked directories are not traversed; their contents are not watched.
- Non-code files > 50 MB are not hashed (counted in the
  `skipped_oversize` metric); code files are scanned whatever their size.
- Telegram alerts retry but have no persistent outbox; an alert in flight
  when the daemon stops can be lost.
- On Windows, quarantine only sets the ReadOnly attribute (the file can
  still be read). For a demo that matches the server, run the backend in
  WSL (`scripts\demo.ps1 -Linux`).

## Compatibility

Since v1.8.0 tokens with the `fim-ipl` issuer are refused and the
`X-FIM-IPL-*` webhook headers are no longer sent; webhook receivers must
read `X-FIM-File`, `X-FIM-Timestamp` and `X-FIM-Signature`. Full history:
[CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)
