#!/usr/bin/env bash
# Install or upgrade FIM as a systemd service on a Linux host.
#
#   sudo deploy/install.sh                      # test and build from this checkout
#   sudo FIM_BINARY=./fim deploy/install.sh     # use a prebuilt binary
#
# Idempotent: existing /etc/fim/fim.env, /opt/fim/data/config.json, the
# drop-in override.conf and the ledger database are never overwritten. Run
# deploy/migrate-from-fim-ipl.sh first on hosts that still run the v1.6.0
# unit "fim-ipl".
#
# Upgrades are reversible: the running binary is kept as
# /opt/fim/fim.bak-<time> (the three newest are kept), and when the new
# binary does not answer /api/v1/healthz within 30 seconds the previous one
# is put back and restarted.
#
# Environment:
#   FIM_BINARY          prebuilt server binary (default: go vet, go test and
#                       go build ./cmd/server from this checkout)
#   FIM_VERIFY_BINARY   prebuilt fim-verify (default: built with the server
#                       when building from source; optional with FIM_BINARY)
#   FIM_WATCH_PATH      watch path for a NEW config.json and the unit's
#                       ReadWritePaths (default: kept from the installed unit,
#                       else /var/www/html)
#   FIM_WEB_GROUP       group of the web server user (default: kept from the
#                       installed unit, else www-data)
#   FIM_ADMIN_PASSWORD  Super Admin password (8-72 chars) for a NEW fim.env;
#                       prompted when unset. Needed because the unit enforces
#                       FIM_REQUIRE_EXTERNAL_SECRETS=1 (credentials only from env).
set -euo pipefail

readonly PREFIX=/opt/fim
readonly ETC=/etc/fim
readonly UNIT=/etc/systemd/system/fim.service
readonly DROPIN=/etc/systemd/system/fim.service.d
# An upgrade without FIM_WATCH_PATH/FIM_WEB_GROUP keeps the values of the
# installed unit: falling back to /var/www/html would break hosts that
# watch another path (systemd refuses to start when a ReadWritePaths entry
# does not exist).
installed_rw="$(sed -n '/^ReadWritePaths=/{s///p;q}' "$UNIT" 2>/dev/null || true)"
installed_group="$(sed -n '/^SupplementaryGroups=/{s///p;q}' "$UNIT" 2>/dev/null || true)"
if [[ -n ${FIM_WATCH_PATH:-} ]]; then
  readonly WATCH_PATH="$FIM_WATCH_PATH"
  readonly RW_PATHS="$PREFIX/data $FIM_WATCH_PATH"
elif [[ -n $installed_rw ]]; then
  readonly WATCH_PATH="${installed_rw#"$PREFIX/data "}"
  readonly RW_PATHS="$installed_rw"
else
  readonly WATCH_PATH=/var/www/html
  readonly RW_PATHS="$PREFIX/data /var/www/html"
fi
readonly WEB_GROUP="${FIM_WEB_GROUP:-${installed_group:-www-data}}"
readonly HEALTH_URL=http://127.0.0.1:8080/api/v1/healthz
readonly REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log() { printf '[install] %s\n' "$*"; }
die() { printf '[install] ERROR: %s\n' "$*" >&2; exit 1; }

# wait_healthy polls healthz for up to 30 seconds.
wait_healthy() {
  local _
  for _ in $(seq 1 60); do
    if curl -fsS "$HEALTH_URL" >/dev/null 2>&1; then return 0; fi
    sleep 0.5
  done
  return 1
}

[[ $EUID -eq 0 ]] || die "run as root (sudo)"
command -v systemctl >/dev/null || die "systemd is required"
command -v curl >/dev/null || die "curl is required"
# systemctl cat, not "list-unit-files | grep -q": under pipefail grep -q can
# exit before systemctl has written everything, systemctl then dies of
# SIGPIPE (141) and the check reports a present unit as missing.
if systemctl cat fim-ipl.service >/dev/null 2>&1; then
  die "unit fim-ipl.service still exists; run deploy/migrate-from-fim-ipl.sh first"
fi
getent group "$WEB_GROUP" >/dev/null || die "group '$WEB_GROUP' not found (set FIM_WEB_GROUP)"
for p in $RW_PATHS; do
  [[ -e $p || $p == "$PREFIX/data" ]] || die "watch path '$p' does not exist (set FIM_WATCH_PATH)"
done

# 1. Binaries
binary="${FIM_BINARY:-}"
verify_binary="${FIM_VERIFY_BINARY:-}"
workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT
if [[ -z $binary ]]; then
  command -v go >/dev/null || die "go not found; install Go or set FIM_BINARY"
  log "running go vet and go test"
  (cd "$REPO_DIR" && go vet ./... && go test ./...) || die "tests failed; nothing was installed"
  log "building binaries"
  (cd "$REPO_DIR" && CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o "$workdir/fim" ./cmd/server)
  (cd "$REPO_DIR" && CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o "$workdir/fim-verify" ./cmd/verify)
  binary="$workdir/fim"
  [[ -n $verify_binary ]] || verify_binary="$workdir/fim-verify"
else
  log "using prebuilt $binary; tests are not run here (CI runs them for every tag)"
fi
[[ -x $binary ]] || die "binary '$binary' is not executable (chmod +x)"
[[ -z $verify_binary || -x $verify_binary ]] || die "'$verify_binary' is not executable (chmod +x)"

# 2. Service account and directories
if ! id fim >/dev/null 2>&1; then
  log "creating system user fim"
  useradd --system --no-create-home --shell /usr/sbin/nologin fim
fi
install -d -o root -g root -m 0755 "$PREFIX"
install -d -o fim -g fim -m 0700 "$PREFIX/data"
install -d -o root -g root -m 0700 "$ETC"

# 3. Secrets file (only when missing)
if [[ ! -f $ETC/fim.env ]]; then
  admin_pw="${FIM_ADMIN_PASSWORD:-}"
  if [[ -z $admin_pw ]]; then
    [[ -t 0 ]] || die "set FIM_ADMIN_PASSWORD (no terminal to prompt)"
    read -rsp "Super Admin password (8-72 characters): " admin_pw
    echo
  fi
  (( ${#admin_pw} >= 8 && ${#admin_pw} <= 72 )) || die "admin password must be 8-72 characters"
  # systemd EnvironmentFile memproses kutip dan backslash, dan spasi di
  # ujung nilai dibuang; tolak karakter itu agar password terbaca persis.
  case $admin_pw in
    *\"* | *\'* | *\\* | [[:space:]]* | *[[:space:]]) die "admin password must not contain quotes or backslashes, or start/end with whitespace" ;;
  esac
  # Escape karakter khusus sed (| dan &).
  admin_pw_sed="$(printf '%s' "$admin_pw" | sed 's/[|&]/\\&/g')"
  log "creating $ETC/fim.env (random JWT secret, admin user: admin)"
  secret="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  (
    umask 077
    sed -e "s|^FIM_JWT_SECRET=.*|FIM_JWT_SECRET=${secret}|" \
        -e "s|^FIM_ADMIN_PASSWORD=.*|FIM_ADMIN_PASSWORD=${admin_pw_sed}|" \
      "$REPO_DIR/deploy/fim.env.example" > "$ETC/fim.env"
  )
  unset admin_pw admin_pw_sed secret
  chown root:root "$ETC/fim.env"
  chmod 0600 "$ETC/fim.env"
else
  log "keeping existing $ETC/fim.env"
fi

# 4. Config (only when missing)
if [[ ! -f $PREFIX/data/config.json ]]; then
  log "creating $PREFIX/data/config.json (watch path: $WATCH_PATH)"
  sed "s|\"/var/www/html\"|\"${WATCH_PATH}\"|; s|\"./data/fim.db\"|\"${PREFIX}/data/fim.db\"|" \
    "$REPO_DIR/data/config.example.json" > "$PREFIX/data/config.json"
  chown fim:fim "$PREFIX/data/config.json"
  chmod 0600 "$PREFIX/data/config.json"
else
  log "keeping existing $PREFIX/data/config.json"
fi

# 5. Unit and drop-in (the installed unit is kept for rollback)
unit_backup=""
if [[ -f $UNIT ]]; then
  unit_backup="$workdir/fim.service.previous"
  cp -p "$UNIT" "$unit_backup"
fi
sed "s|^ReadWritePaths=.*|ReadWritePaths=${RW_PATHS}|; s|^SupplementaryGroups=.*|SupplementaryGroups=${WEB_GROUP}|" \
  "$REPO_DIR/deploy/fim.service" > "$UNIT.tmp"
chmod 0644 "$UNIT.tmp"
mv "$UNIT.tmp" "$UNIT"
install -d -m 0755 "$DROPIN"
repo_override="$REPO_DIR/deploy/fim.service.d/override.conf"
if [[ ! -f $DROPIN/override.conf ]]; then
  install -o root -g root -m 0644 "$repo_override" "$DROPIN/override.conf"
elif ! cmp -s "$repo_override" "$DROPIN/override.conf"; then
  # Not overwritten: the drop-in may hold the operator's own settings.
  log "WARNING: $DROPIN/override.conf differs from the repository version (kept as is):"
  diff -u "$repo_override" "$DROPIN/override.conf" | sed 's/^/[install]   /' || true
fi

# 6. Install binaries, keeping the running one for rollback
backup=""
if [[ -f $PREFIX/fim ]]; then
  backup="$PREFIX/fim.bak-$(date +%Y%m%d-%H%M%S)"
  cp -p "$PREFIX/fim" "$backup"
  log "previous binary kept as $backup"
  # Keep the three newest backups.
  ls -1t "$PREFIX"/fim.bak-* 2>/dev/null | tail -n +4 | xargs -r rm -f
fi
was_active=0
systemctl is-active --quiet fim && was_active=1
install -o root -g root -m 0755 "$binary" "$PREFIX/fim.new"
mv "$PREFIX/fim.new" "$PREFIX/fim"
if [[ -n $verify_binary ]]; then
  install -o root -g root -m 0755 "$verify_binary" "$PREFIX/fim-verify"
fi
systemctl daemon-reload
systemctl enable fim >/dev/null
systemctl reset-failed fim 2>/dev/null || true
if [[ $was_active -eq 1 ]]; then
  log "restarting fim"
  systemctl restart fim
else
  log "starting fim"
  systemctl start fim || true
fi

if wait_healthy; then
  log "healthy: $(curl -fsS "$HEALTH_URL")"
  exit 0
fi

systemctl --no-pager status fim || true
if [[ -n $backup ]]; then
  log "new binary is not healthy; restoring $backup"
  cp -p "$backup" "$PREFIX/fim.new"
  mv "$PREFIX/fim.new" "$PREFIX/fim"
  if [[ -n $unit_backup ]]; then
    cp -p "$unit_backup" "$UNIT"
    systemctl daemon-reload
  fi
  systemctl reset-failed fim 2>/dev/null || true
  systemctl restart fim || true
  if wait_healthy; then
    die "upgrade rolled back: the previous binary is running again; check: journalctl -u fim -n 50"
  fi
  die "rollback did not become healthy either; check: journalctl -u fim -n 50"
fi
die "service did not become healthy; check: journalctl -u fim -n 50"
