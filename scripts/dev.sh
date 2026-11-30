#!/usr/bin/env bash
# Run the FIM backend locally for development or a demo.
#
#   scripts/dev.sh                          # 127.0.0.1:8080, data in ./.run
#   FIM_DEV_PORT=9090 scripts/dev.sh
#   FIM_DEV_ROOT="$HOME/fim-demo" scripts/dev.sh
#
# Production paths (/var/www/html, /opt/fim*) and directories inside a
# WordPress install are refused; --force-production overrides.
#
# FIM_DEV_ROOT holds everything: the sample site that is watched (www/,
# copied from scripts/demo-site), config.json, the ledger database and the
# built binary. Delete it to start over. Create the first admin account on
# the dashboard login page.
#
# Under WSL keep FIM_DEV_ROOT on the Linux filesystem (for example under
# $HOME): chmod has no effect on /mnt/<drive>, so quarantine would fail.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
root="${FIM_DEV_ROOT:-$repo/.run}"
port="${FIM_DEV_PORT:-8080}"
source "$repo/scripts/lib/guard.sh"
refuse_production_path "$root" "$([[ ${1:-} == --force-production ]] && echo 1 || echo 0)"

# Non-login shells (wsl.exe -e ...) often lack the Go install directory.
command -v go >/dev/null || PATH="$HOME/.local/go/bin:/usr/local/go/bin:$PATH"
command -v go >/dev/null || { echo "go not found: install Go 1.26 or add it to PATH" >&2; exit 1; }

mkdir -p "$root/www" "$root/data" "$root/bin"
if [[ ! -f $root/www/index.php ]]; then
  cp -R "$repo/scripts/demo-site/." "$root/www/"
  # Usual WordPress permissions (a copy from /mnt/<drive> would be 0755).
  find "$root/www" -type d -exec chmod 0755 {} +
  find "$root/www" -type f -exec chmod 0644 {} +
fi
if [[ ! -f $root/data/config.json ]]; then
  cat > "$root/data/config.json" <<EOF
{
  "server_port": "127.0.0.1:${port}",
  "login_path": "/api/v1/secure-gate",
  "cookie_secure": false,
  "watch_paths": ["${root}/www"],
  "scan_interval_sec": 30,
  "worker_count": 4,
  "allowed_origins": [],
  "db_path": "${root}/data/fim.db"
}
EOF
  chmod 600 "$root/data/config.json"
fi

echo "Building backend..."
if ! (cd "$repo" && go build -buildvcs=false -o "$root/bin/fim" ./cmd/server); then
  # Offline with an incomplete module cache: keep the last good build.
  [[ -x $root/bin/fim ]] || exit 1
  echo "warning: go build failed; using the previous build $root/bin/fim" >&2
fi

export FIM_CONFIG_PATH="$root/data/config.json"
export FIM_COOKIE_SECURE=0
export FIM_SERVER_PORT="127.0.0.1:${port}"

echo "FIM backend: http://127.0.0.1:${port}/api/v1/healthz"
echo "Watch path:  $root/www   (change files here to trigger detections)"
cd "$root"
exec "$root/bin/fim"
