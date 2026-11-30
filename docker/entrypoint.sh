#!/bin/sh
# Writes a development config.json on first start, then runs the backend.
# Local development only; see the Dockerfile header.
set -eu

if [ ! -f "$FIM_CONFIG_PATH" ]; then
  umask 077
  cat > "$FIM_CONFIG_PATH" <<JSON
{
  "server_port": ":8080",
  "login_path": "/api/v1/secure-gate",
  "cookie_secure": false,
  "watch_paths": ["/watch"],
  "scan_interval_sec": 30,
  "worker_count": 2,
  "allowed_origins": [],
  "db_path": "/data/fim.db"
}
JSON
fi

exec /usr/local/bin/fim "$@"
