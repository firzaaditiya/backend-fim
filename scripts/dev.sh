#!/usr/bin/env bash
# Run the FIM backend locally for development.
#
#   scripts/dev.sh            # start on 127.0.0.1:8080
#   FIM_DEV_PORT=9090 scripts/dev.sh
#
# Everything lives in .run/ (git-ignored): a sample web root to watch
# (.run/www), config.json and the ledger database. Delete .run/ to start
# over. Create the first admin account on the dashboard login page.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
root="$PWD/.run"
port="${FIM_DEV_PORT:-8080}"

mkdir -p "$root/www/wp-content/plugins" "$root/data"
if [[ ! -f $root/www/index.php ]]; then
  printf '<?php\n// FIM local demo site\necho "ok";\n' > "$root/www/index.php"
  printf '<?php\n// demo plugin\n' > "$root/www/wp-content/plugins/demo.php"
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

export FIM_CONFIG_PATH="$root/data/config.json"
export FIM_COOKIE_SECURE=0
export FIM_SERVER_PORT="127.0.0.1:${port}"

echo "FIM backend: http://127.0.0.1:${port}/api/v1/healthz"
echo "Watch path:  $root/www   (edit files here to trigger detections)"
exec go run ./cmd/server
