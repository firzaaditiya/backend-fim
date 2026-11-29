# FIM Backend

[Bahasa Indonesia](README.md)

**Version 1.7.1** — single source of truth: `AppVersion` in
`internal/api/handlers/system.go`; visible only to signed-in users (System
page, `GET /api/v1/system/info`).

| Document | Contents |
| --- | --- |
| [docs/DEMO.en.md](docs/DEMO.en.md) | Live demo on Windows 11, one command, step by step |
| [docs/DEPLOY.en.md](docs/DEPLOY.en.md) | Production install on an Ubuntu VPS + WordPress + Nginx |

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
| Dependencies | `github.com/golang-jwt/jwt/v5` v5.3.1, `go.etcd.io/bbolt` v1.4.3, `golang.org/x/crypto` v0.59.0, `golang.org/x/sys` v0.50.0 |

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

`data/config.json`, `data/*.db` and `.run/` are in `.gitignore`; never
commit them.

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

Standalone verification of an export file:

```bash
go build -o fim-verify ./cmd/verify
./fim-verify fim-ledger-export.json
# exit 0 = intact, 1 = broken/empty, 2 = wrong usage or unreadable file
```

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
- `install.sh` — automated install/upgrade.
- `migrate-from-fim-ipl.sh` — migrates a v1.6.0 host.
- `nginx/fim.conf` — Nginx site: static dashboard + `/api/` to the backend.

### New install

```bash
git clone https://github.com/firzaaditiya/backend-fim.git
cd backend-fim
sudo FIM_WATCH_PATH=/var/www/html FIM_WEB_GROUP=www-data deploy/install.sh
```

`install.sh` builds the binary (needs Go; or set `FIM_BINARY` to a
prebuilt binary), creates the `fim` user, `/opt/fim/data`,
`/etc/fim/fim.env` (random JWT secret; the Super Admin password is
prompted for or taken from `FIM_ADMIN_PASSWORD`), a `config.json` for that
watch path, installs the unit + drop-in with matching
`ReadWritePaths`/`SupplementaryGroups`, then waits for `/api/v1/healthz`.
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
sudo deploy/install.sh                         # install the v1.7.x binary + unit
```

The migration script stops `fim-ipl`, backs up the database, config,
`fim.env` and old unit to `/root/fim-migration-<time>/`, moves
`/opt/fim-ipl` → `/opt/fim` and `/etc/fim-ipl` → `/etc/fim`, rewrites the
absolute paths in `config.json`, and moves the drop-in directory as is.
The old unit is kept as `fim-ipl.service.v160` to `diff` against the new
one if it was edited by hand.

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

## Changes in v1.7.1

- `GET /api/v1/healthz` no longer includes a `version` field; the version
  is only available to signed-in users through `GET /api/v1/system/info`.
- On Windows, a quarantined (ReadOnly) file is no longer reported again as
  `MODE_CHANGED` on the next cycle. That repeat report used to overwrite
  the recorded original permissions, so a release left the file ReadOnly.
- One-command demo scripts (`scripts/demo.ps1`, `demo-attack`,
  `demo-tamper`), the sample site `scripts/demo-site`, and
  `.gitattributes` (LF) so shell scripts from a Windows checkout run in
  WSL/Linux.

## Compatibility with v1.6.0

- **JWT issuer** changed from `fim-ipl` to `fim`. Old tokens are accepted
  until they expire (max. 24 hours), so upgrading does not force a new
  sign-in.
- **Webhook headers** are now `X-FIM-File`, `X-FIM-Timestamp`,
  `X-FIM-Signature`. Copies named `X-FIM-IPL-*` with the same values are
  still sent during the transition; update receivers to the new names.
- Accepting the old issuer and sending the old header copies are
  scheduled for removal in v1.8.0.

## License

[MIT](LICENSE)
