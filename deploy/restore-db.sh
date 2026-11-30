#!/usr/bin/env bash
# Restore the FIM database (fim.db) from a backup copy.
#
#   sudo deploy/restore-db.sh /root/fim-2026-11-30.db
#   sudo deploy/restore-db.sh --anchor <head-hash> /root/fim-2026-11-30.db
#
# Steps:
#   1. check the copy with fim-verify --db (refused if the chain is broken,
#      or if --anchor is given and the head hash differs)
#   2. stop the service
#   3. keep the current database as fim.db.before-restore-<time>
#   4. put the copy in place (owner = the service user, mode 0600)
#   5. start the service and wait for /api/v1/healthz
#   If the service does not become healthy, the previous database is put
#   back and the service is started again.
#
# The ledger JSON exports sent by the daily backup (Telegram/webhook) are
# evidence to verify, not a restore source: they hold no baseline or
# accounts. Restore needs a copy of fim.db (see docs/DEPLOY.md).
#
# Environment (defaults match deploy/install.sh):
#   FIM_SERVICE   systemd unit (default fim)
#   FIM_DB_PATH   database to replace (default /opt/fim/data/fim.db)
#   FIM_VERIFY    fim-verify binary (default /opt/fim/fim-verify, then
#                 `go run ./cmd/verify` from this checkout)
set -euo pipefail

readonly SERVICE="${FIM_SERVICE:-fim}"
readonly DB="${FIM_DB_PATH:-/opt/fim/data/fim.db}"
readonly HEALTH_URL=http://127.0.0.1:8080/api/v1/healthz
readonly REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log() { printf '[restore] %s\n' "$*"; }
die() { printf '[restore] ERROR: %s\n' "$*" >&2; exit 1; }

wait_healthy() {
  local _
  for _ in $(seq 1 60); do
    if curl -fsS "$HEALTH_URL" >/dev/null 2>&1; then return 0; fi
    sleep 0.5
  done
  return 1
}

verify_args=()
if [[ ${1:-} == --anchor ]]; then
  [[ -n ${2:-} ]] || die "--anchor needs a head hash"
  verify_args+=(--anchor "$2")
  shift 2
fi
[[ $# -eq 1 ]] || die "usage: $0 [--anchor <head-hash>] <backup.db>"
src="$1"

[[ $EUID -eq 0 ]] || die "run as root (sudo)"
[[ -f $src ]] || die "backup '$src' not found"
[[ -f $DB ]] || die "database '$DB' not found (set FIM_DB_PATH)"
[[ "$(realpath "$src")" != "$(realpath "$DB")" ]] || die "the backup is the live database itself"
command -v curl >/dev/null || die "curl is required"
systemctl cat "$SERVICE" >/dev/null 2>&1 || die "unit $SERVICE not found (set FIM_SERVICE)"

# 1. Check the copy before touching anything. bbolt locks the file it
# opens, so the copy is verified from a private temporary file.
verify="${FIM_VERIFY:-}"
if [[ -z $verify && -x /opt/fim/fim-verify ]]; then verify=/opt/fim/fim-verify; fi
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cp "$src" "$tmp/check.db"
log "checking $src"
if [[ -n $verify ]]; then
  "$verify" --db "${verify_args[@]}" "$tmp/check.db" || die "the backup failed verification; nothing was changed"
elif command -v go >/dev/null; then
  (cd "$REPO_DIR" && go run ./cmd/verify --db "${verify_args[@]}" "$tmp/check.db") || die "the backup failed verification; nothing was changed"
else
  die "fim-verify not found; set FIM_VERIFY or install it with deploy/install.sh"
fi

owner="$(stat -c %U:%G "$DB")"
previous="$DB.before-restore-$(date +%Y%m%d-%H%M%S)"

# 2-4. Swap the database while the service is stopped.
log "stopping $SERVICE"
systemctl stop "$SERVICE"
cp -p "$DB" "$previous"
log "current database kept as $previous"
install -o "${owner%%:*}" -g "${owner##*:}" -m 0600 "$src" "$DB.restore"
mv "$DB.restore" "$DB"

# 5. Start and check.
log "starting $SERVICE"
systemctl reset-failed "$SERVICE" 2>/dev/null || true
systemctl start "$SERVICE" || true
if wait_healthy; then
  log "restored; healthy: $(curl -fsS "$HEALTH_URL")"
  log "next: sign in, open Audit Trail and click Verify ledger"
  exit 0
fi

log "service is not healthy with the restored database; putting the previous one back"
systemctl stop "$SERVICE" || true
cp -p "$previous" "$DB"
systemctl reset-failed "$SERVICE" 2>/dev/null || true
systemctl start "$SERVICE" || true
if wait_healthy; then
  die "restore undone: the previous database is running again; check: journalctl -u $SERVICE -n 50"
fi
die "the previous database did not start either; check: journalctl -u $SERVICE -n 50"
