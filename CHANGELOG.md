# Changelog — FIM backend

Format: newest first. Dates are release dates (UTC+7).

## Unreleased (1.8.1)

### Fixed

- `migrate-from-fim-ipl.sh` and `install.sh` could miss an existing
  `fim-ipl` unit. The check piped `systemctl list-unit-files` into
  `grep -q` under `pipefail`; when `grep -q` exited before `systemctl` had
  written all its output, `systemctl` died of SIGPIPE (exit 141) and the
  pipeline reported the unit as absent. The migration then moved the
  directories without stopping the old daemon (which kept port 8080, so
  `install.sh` afterwards could not become healthy), and `install.sh`
  installed while `fim-ipl` still existed. Both now use
  `systemctl cat fim-ipl.service`, which also detects a masked unit. Seen
  on the production host during the v1.8.0 deployment; the host was
  migrated by stopping `fim-ipl` by hand first.
- `install.sh` reads `ReadWritePaths`/`SupplementaryGroups` from the
  installed unit with `sed … q` instead of `sed | head -n 1`, so no
  early-exit pipe is left in the scripts.

## 1.8.0 — 2026-11-30

Final release of the v1 line. Scanning, the default 120-second interval,
SHA-256 hashing, the block hash formulas, `chmod 000` quarantine with
re-verification and the order "quarantine first, then record the block"
are unchanged.

### Removed

- Tokens with the issuer `fim-ipl` are no longer accepted. Only tokens
  issued before v1.7.0 used it and they expired at most 24 hours later,
  so no active session is affected.
- Webhook backups no longer send the `X-FIM-IPL-*` header copies. Receivers
  must read `X-FIM-File`, `X-FIM-Timestamp` and `X-FIM-Signature`.

### Added

- `fim-verify --anchor <head-hash>`: fails when the chain head differs
  from a hash kept off the server (Telegram backup caption or alert).
- `fim-verify --db <fim.db>`: verifies a stopped or copied database
  read-only and reports the baseline digest.
- `deploy/restore-db.sh`: restores `fim.db` from a backup copy after
  verifying it, keeps the current database and puts it back if the
  service does not become healthy.
- GitHub Actions CI: gofmt, vet, build, test, `-race`, govulncheck,
  staticcheck, deadcode and `bash -n`.
- Docker setup for local development only (`docker compose up`); the
  production server keeps the systemd install.
- `install.sh` installs `fim-verify` next to the server binary.

### Changed

- `install.sh` runs `go vet` and `go test` before building from source,
  keeps the running binary (three newest backups), and restores the
  previous binary and unit when the new one is not healthy within 30
  seconds.
- `install.sh` keeps the installed unit's watch path and web group on an
  upgrade without `FIM_WATCH_PATH`/`FIM_WEB_GROUP`, and reports a drifted
  `override.conf` with a diff instead of skipping it silently.
- `migrate-from-fim-ipl.sh` undoes its moves, the data owner and the
  `config.json` paths when a step fails, and starts `fim-ipl` again.
- Dev, demo and simulation scripts refuse `/var/www/html`, `/opt/fim*` and
  directories inside a WordPress install unless `--force-production` is
  given.
- `data/config.example.json` lists `exclude_globs` and
  `monitoring_enabled`; a test keeps it in step with every config key.
- bbolt v1.4.3 → v1.5.0 (existing databases open unchanged).
- `.gitignore` covers `.env` files.

### Fixed

- An upgrade with `install.sh` without `FIM_WATCH_PATH` reset the unit's
  `ReadWritePaths` to `/var/www/html`; on hosts watching another path the
  service then refused to start.

## 1.7.1 — 2026-11-29

- `GET /api/v1/healthz` no longer reports the version.
- On Windows, a quarantined (ReadOnly) file was reported again as
  `MODE_CHANGED`, which overwrote the recorded original mode.
- One-command demo scripts, sample site, `.gitattributes` (LF), demo and
  deployment guides.

## 1.7.0 — 2026-11-29

- Product name FIM: JWT issuer `fim`, webhook headers `X-FIM-*`, systemd
  unit `fim` (old names accepted or sent during the transition).
- Patched Go toolchain, ordered shutdown, atomic config writes, settings
  rollback on save failure, stable error codes in API responses,
  install/migration/dev scripts.
