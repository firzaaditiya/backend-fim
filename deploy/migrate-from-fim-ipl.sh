#!/usr/bin/env bash
# Migrate a v1.6.0 host from the "fim-ipl" unit/user/paths to "fim".
#
#   sudo deploy/migrate-from-fim-ipl.sh            # dry run: print the plan
#   sudo deploy/migrate-from-fim-ipl.sh --apply    # perform the migration
#
# What it does (with --apply):
#   1. stops and disables fim-ipl.service
#   2. backs up the ledger database and config to /root/fim-migration-<ts>/
#   3. creates the system user "fim" and moves /opt/fim-ipl -> /opt/fim,
#      /etc/fim-ipl -> /etc/fim, and the binary fim-ipl -> fim
#   4. rewrites absolute /opt/fim-ipl paths inside config.json
#   5. moves the existing drop-in directory fim-ipl.service.d -> fim.service.d
#      unchanged, and keeps the old unit as fim-ipl.service.v160 for diffing
#
# Afterwards run deploy/install.sh to install the v1.7.0 binary and unit.
# The ledger, baseline, sessions and settings are carried over untouched.
set -euo pipefail

readonly OLD_PREFIX=/opt/fim-ipl NEW_PREFIX=/opt/fim
readonly OLD_ETC=/etc/fim-ipl NEW_ETC=/etc/fim
readonly UNITS=/etc/systemd/system

apply=0
[[ ${1:-} == --apply ]] && apply=1

log() { printf '[migrate] %s\n' "$*"; }
die() { printf '[migrate] ERROR: %s\n' "$*" >&2; exit 1; }
run() {
  if [[ $apply -eq 1 ]]; then "$@"; else printf '  would run: %s\n' "$*"; fi
}

[[ $EUID -eq 0 ]] || die "run as root (sudo)"
[[ -d $OLD_PREFIX ]] || die "$OLD_PREFIX not found; nothing to migrate"
[[ ! -e $NEW_PREFIX ]] || die "$NEW_PREFIX already exists; refusing to overwrite"
[[ ! -e $NEW_ETC ]] || die "$NEW_ETC already exists; refusing to overwrite"

[[ $apply -eq 1 ]] || log "dry run — re-run with --apply to perform these steps"

# 1. Stop the old service.
if systemctl list-unit-files fim-ipl.service 2>/dev/null | grep -q '^fim-ipl.service'; then
  run systemctl disable --now fim-ipl.service
fi

# 2. Backup.
backup_dir="/root/fim-migration-$(date +%Y%m%d-%H%M%S)"
run install -d -m 0700 "$backup_dir"
for f in "$OLD_PREFIX"/data/*.db "$OLD_PREFIX"/data/config.json "$OLD_ETC"/fim.env "$UNITS"/fim-ipl.service; do
  if [[ -e $f ]]; then run cp -a "$f" "$backup_dir/"; fi
done
if [[ -d $UNITS/fim-ipl.service.d ]]; then run cp -a "$UNITS/fim-ipl.service.d" "$backup_dir/"; fi

# 3. Account and paths.
if ! id fim >/dev/null 2>&1; then
  run useradd --system --no-create-home --shell /usr/sbin/nologin fim
fi
run mv "$OLD_PREFIX" "$NEW_PREFIX"
if [[ -e $OLD_PREFIX/fim-ipl || -e $NEW_PREFIX/fim-ipl ]]; then
  run mv "$NEW_PREFIX/fim-ipl" "$NEW_PREFIX/fim"
fi
if [[ -d $OLD_ETC ]]; then run mv "$OLD_ETC" "$NEW_ETC"; fi
run chown -R fim:fim "$NEW_PREFIX/data"

# 4. Absolute paths inside config.json.
run sed -i "s|${OLD_PREFIX}/|${NEW_PREFIX}/|g" "$NEW_PREFIX/data/config.json"

# 5. Unit files.
if [[ -d $UNITS/fim-ipl.service.d ]]; then
  run mv "$UNITS/fim-ipl.service.d" "$UNITS/fim.service.d"
fi
if [[ -f $UNITS/fim-ipl.service ]]; then
  run mv "$UNITS/fim-ipl.service" "$UNITS/fim-ipl.service.v160"
fi
run systemctl daemon-reload

log "backup: $backup_dir"
log "next: sudo deploy/install.sh   (installs the v1.7.0 binary and fim.service)"
log "compare your old unit with the new one: diff $UNITS/fim-ipl.service.v160 $UNITS/fim.service"
