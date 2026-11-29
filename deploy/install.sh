#!/usr/bin/env bash
# Install or upgrade FIM as a systemd service on a Linux host.
#
#   sudo deploy/install.sh                 # build from this checkout
#   sudo FIM_BINARY=./fim deploy/install.sh   # use a prebuilt binary
#
# Idempotent: existing /etc/fim/fim.env, /opt/fim/data/config.json and the
# ledger database are never overwritten. Run deploy/migrate-from-fim-ipl.sh
# first on hosts that still run the v1.6.0 unit "fim-ipl".
#
# Environment:
#   FIM_BINARY       prebuilt binary to install (default: go build ./cmd/server)
#   FIM_WATCH_PATH   watch path written to a NEW config.json (default /var/www/html)
#   FIM_WEB_GROUP    group of the web server user (default www-data)
#   FIM_ADMIN_PASSWORD  Super Admin password (8-72 chars) for a NEW fim.env;
#                    prompted when unset. Needed because the unit enforces
#                    FIM_REQUIRE_EXTERNAL_SECRETS=1 (credentials only from env).
set -euo pipefail

readonly PREFIX=/opt/fim
readonly ETC=/etc/fim
readonly UNIT=/etc/systemd/system/fim.service
readonly DROPIN=/etc/systemd/system/fim.service.d
readonly WATCH_PATH="${FIM_WATCH_PATH:-/var/www/html}"
readonly WEB_GROUP="${FIM_WEB_GROUP:-www-data}"
readonly REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log() { printf '[install] %s\n' "$*"; }
die() { printf '[install] ERROR: %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root (sudo)"
command -v systemctl >/dev/null || die "systemd is required"
if systemctl list-unit-files fim-ipl.service >/dev/null 2>&1 &&
   systemctl list-unit-files fim-ipl.service | grep -q '^fim-ipl.service'; then
  die "unit fim-ipl.service still exists; run deploy/migrate-from-fim-ipl.sh first"
fi
getent group "$WEB_GROUP" >/dev/null || die "group '$WEB_GROUP' not found (set FIM_WEB_GROUP)"

# 1. Binary
binary="${FIM_BINARY:-}"
if [[ -z $binary ]]; then
  command -v go >/dev/null || die "go not found; install Go or set FIM_BINARY"
  binary="$(mktemp)"
  trap 'rm -f "$binary"' EXIT
  log "building binary"
  (cd "$REPO_DIR" && CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o "$binary" ./cmd/server)
fi
[[ -x $binary ]] || die "binary '$binary' is not executable"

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

# 5. Unit and drop-in
sed "s|^ReadWritePaths=.*|ReadWritePaths=${PREFIX}/data ${WATCH_PATH}|; s|^SupplementaryGroups=.*|SupplementaryGroups=${WEB_GROUP}|" \
  "$REPO_DIR/deploy/fim.service" > "$UNIT.tmp"
chmod 0644 "$UNIT.tmp"
mv "$UNIT.tmp" "$UNIT"
install -d -m 0755 "$DROPIN"
if [[ ! -f $DROPIN/override.conf ]]; then
  install -o root -g root -m 0644 "$REPO_DIR/deploy/fim.service.d/override.conf" "$DROPIN/override.conf"
fi

# 6. Install binary and (re)start
was_active=0
systemctl is-active --quiet fim && was_active=1
install -o root -g root -m 0755 "$binary" "$PREFIX/fim.new"
mv "$PREFIX/fim.new" "$PREFIX/fim"
systemctl daemon-reload
systemctl enable fim >/dev/null
if [[ $was_active -eq 1 ]]; then
  log "restarting fim"
  systemctl restart fim
else
  log "starting fim"
  systemctl start fim
fi

for _ in $(seq 1 20); do
  if curl -fsS http://127.0.0.1:8080/api/v1/healthz >/dev/null 2>&1; then
    log "healthy: $(curl -fsS http://127.0.0.1:8080/api/v1/healthz)"
    exit 0
  fi
  sleep 0.5
done
systemctl --no-pager status fim || true
die "service did not become healthy; check: journalctl -u fim -n 50"
