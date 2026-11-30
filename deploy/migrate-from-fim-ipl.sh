#!/usr/bin/env bash
# Migrate a v1.6.0 host from the "fim-ipl" unit/user/paths to "fim".
#
#   sudo deploy/migrate-from-fim-ipl.sh            # dry run: print the plan
#   sudo deploy/migrate-from-fim-ipl.sh --apply    # perform the migration
#
# What it does (with --apply):
#   1. stops and disables fim-ipl.service
#   2. backs up the ledger database, config, fim.env and unit to
#      /root/fim-migration-<ts>/
#   3. creates the system user "fim" and moves /opt/fim-ipl -> /opt/fim,
#      /etc/fim-ipl -> /etc/fim, and the binary fim-ipl -> fim
#   4. rewrites absolute /opt/fim-ipl paths inside config.json
#   5. moves the existing drop-in directory fim-ipl.service.d -> fim.service.d
#      unchanged, and keeps the old unit as fim-ipl.service.v160 for diffing
#
# If any step fails, the moves already made are undone in reverse order,
# the data directory gets its original owner back, and fim-ipl is started
# again. Afterwards run deploy/install.sh, which installs the new binary and
# unit and checks /api/v1/healthz (rolling the binary back if it is not
# healthy). How to roll back a completed migration is printed at the end.
#
# The ledger, baseline, sessions and settings are carried over untouched.
set -Eeuo pipefail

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

# Every completed move is recorded so a failure can undo it in reverse order.
undo_src=()
undo_dst=()
move() {
  if [[ $apply -eq 0 ]]; then
    printf '  would run: mv %s %s\n' "$1" "$2"
    return 0
  fi
  mv "$1" "$2"
  undo_src+=("$1")
  undo_dst+=("$2")
}

rollback() {
  trap - ERR
  set +e
  log "a step failed; undoing the moves made so far"
  local i
  for ((i = ${#undo_src[@]} - 1; i >= 0; i--)); do
    mv "${undo_dst[i]}" "${undo_src[i]}" && log "  restored ${undo_src[i]}"
  done
  if [[ -f $OLD_PREFIX/data/config.json ]]; then
    sed -i "s|${NEW_PREFIX}/|${OLD_PREFIX}/|g" "$OLD_PREFIX/data/config.json"
  fi
  if [[ -d $OLD_PREFIX/data && -n $old_owner ]]; then
    chown -R "$old_owner" "$OLD_PREFIX/data" && log "  owner of $OLD_PREFIX/data restored to $old_owner"
  fi
  systemctl daemon-reload
  if [[ $old_unit -eq 1 ]]; then
    systemctl enable --now fim-ipl.service && log "fim-ipl started again"
  fi
  log "backup left in $backup_dir"
  exit 1
}

[[ $EUID -eq 0 ]] || die "run as root (sudo)"
[[ -d $OLD_PREFIX ]] || die "$OLD_PREFIX not found; nothing to migrate"
[[ ! -e $NEW_PREFIX ]] || die "$NEW_PREFIX already exists; refusing to overwrite"
[[ ! -e $NEW_ETC ]] || die "$NEW_ETC already exists; refusing to overwrite"

[[ $apply -eq 1 ]] || log "dry run — re-run with --apply to perform these steps"

backup_dir="/root/fim-migration-$(date +%Y%m%d-%H%M%S)"
old_owner="$(stat -c %U:%G "$OLD_PREFIX/data" 2>/dev/null || true)"
old_unit=0
[[ $apply -eq 1 ]] && trap rollback ERR

# 1. Stop the old service.
# systemctl cat, not "list-unit-files | grep -q": under pipefail grep -q can
# exit before systemctl has written everything, systemctl then dies of
# SIGPIPE (141) and the check reports a present unit as missing.
if systemctl cat fim-ipl.service >/dev/null 2>&1; then
  old_unit=1
  run systemctl disable --now fim-ipl.service
fi

# 2. Backup.
run install -d -m 0700 "$backup_dir"
for f in "$OLD_PREFIX"/data/*.db "$OLD_PREFIX"/data/config.json "$OLD_ETC"/fim.env "$UNITS"/fim-ipl.service; do
  if [[ -e $f ]]; then run cp -a "$f" "$backup_dir/"; fi
done
if [[ -d $UNITS/fim-ipl.service.d ]]; then run cp -a "$UNITS/fim-ipl.service.d" "$backup_dir/"; fi

# 3. Account and paths.
if ! id fim >/dev/null 2>&1; then
  run useradd --system --no-create-home --shell /usr/sbin/nologin fim
fi
move "$OLD_PREFIX" "$NEW_PREFIX"
# Dry run: nothing has moved, so the binary is still under OLD_PREFIX.
# With --apply the move above has happened and it is under NEW_PREFIX.
if [[ -e $OLD_PREFIX/fim-ipl || -e $NEW_PREFIX/fim-ipl ]]; then
  move "$NEW_PREFIX/fim-ipl" "$NEW_PREFIX/fim"
fi
if [[ -d $OLD_ETC ]]; then move "$OLD_ETC" "$NEW_ETC"; fi
run chown -R fim:fim "$NEW_PREFIX/data"

# 4. Absolute paths inside config.json.
run sed -i "s|${OLD_PREFIX}/|${NEW_PREFIX}/|g" "$NEW_PREFIX/data/config.json"

# 5. Unit files.
if [[ -d $UNITS/fim-ipl.service.d ]]; then move "$UNITS/fim-ipl.service.d" "$UNITS/fim.service.d"; fi
if [[ -f $UNITS/fim-ipl.service ]]; then move "$UNITS/fim-ipl.service" "$UNITS/fim-ipl.service.v160"; fi
run systemctl daemon-reload
trap - ERR

[[ $apply -eq 1 ]] || exit 0
log "backup: $backup_dir"
log "next: sudo deploy/install.sh   (installs the binary and fim.service, then checks healthz)"
log "compare the old unit with the new one: diff $UNITS/fim-ipl.service.v160 $UNITS/fim.service"
log "to roll back later (as root):"
log "  systemctl disable --now fim && rm -f $UNITS/fim.service"
log "  mv $NEW_PREFIX $OLD_PREFIX && mv $NEW_ETC $OLD_ETC"
log "  put the old binary back as $OLD_PREFIX/fim-ipl (install.sh keeps it as fim.bak-<time>)"
[[ -d $UNITS/fim.service.d ]] && log "  mv $UNITS/fim.service.d $UNITS/fim-ipl.service.d"
log "  mv $UNITS/fim-ipl.service.v160 $UNITS/fim-ipl.service"
[[ -n $old_owner ]] && log "  chown -R $old_owner $OLD_PREFIX/data"
log "  sed -i 's|$NEW_PREFIX/|$OLD_PREFIX/|g' $OLD_PREFIX/data/config.json"
log "  systemctl daemon-reload && systemctl enable --now fim-ipl"
log "  (originals of the database, config, fim.env and unit are in $backup_dir)"
