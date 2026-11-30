#!/usr/bin/env bash
# Harmless change scenarios for a live FIM demo (Linux / WSL).
#
#   scripts/demo-attack.sh <scenario> [site-relative path] [--force-production]
#
# Changes files in the demo site started by scripts/dev.sh (or by
# scripts\demo.ps1 -Linux on Windows), so the next scan cycle (at most 30
# seconds) shows the detection on the dashboard. The files written are
# inert text markers: nothing is executed and nothing leaves the machine.
#
# Scenarios (expected result on the next scan):
#   hashes    print the SHA-256 and mode of every file (what the baseline holds)
#   webshell  new PHP file in wp-content/uploads   -> CREATED, quarantined
#   upload    new image in wp-content/uploads      -> no event (non-code uploads are excluded)
#   modify    append a line to index.php           -> MODIFIED, quarantined
#   delete    delete the theme stylesheet          -> DELETED, recorded
#   chmod     chmod 777 the plugin file            -> MODE_CHANGED, quarantined
#   breach    chmod 644 a quarantined file         -> QUARANTINE_BREACH, quarantined again
#   check     show what quarantine does to a file
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo/scripts/lib/guard.sh"
force=0
args=()
for a in "$@"; do
  if [[ $a == --force-production ]]; then force=1; else args+=("$a"); fi
done
set -- "${args[@]+"${args[@]}"}"
root="${FIM_DEV_ROOT:-$repo/.run}"
site="$root/www"

webshell=wp-content/uploads/2026/11/wp-cache.php
upload=wp-content/uploads/2026/11/banner.jpg
modified=index.php
deleted=wp-content/themes/demo-theme/style.css
chmodded=wp-content/plugins/hello-demo/hello-demo.php

scenario="${1:-help}"
target="${2:-}"

usage() { sed -n '2,19p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
expect() { printf '\033[33mExpected on the next scan (max. 30 s): %s\033[0m\n' "$1"; }
fail() { printf '\033[31m%s\033[0m\n' "$1" >&2; exit 1; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
require_writable() {
  [[ $(stat -c %a "$site/$1") != 0 ]] || fail "$1 is quarantined (mode 000). Release it on the dashboard first."
}

if [[ $scenario == help ]]; then usage; exit 0; fi
refuse_production_path "$site" "$force"
[[ -f $site/index.php ]] || fail "Demo site not found in $site. Start the demo first (scripts/dev.sh)."

case $scenario in
  hashes)
    echo "SHA-256 and mode of every file under $site"
    (cd "$site" && find . -type f -printf '%P\n' | sort | while read -r f; do
      if [[ -r $f ]]; then h=$(sha "$f"); else h="(unreadable: quarantined)"; fi
      printf '%s  %s  %s\n' "$(stat -c %a "$f")" "$h" "$f"
    done)
    ;;
  webshell)
    mkdir -p "$site/$(dirname "$webshell")"
    printf '%s\n' '<?php' '// FIM demo marker: stands in for an uploaded webshell. It does nothing.' > "$site/$webshell"
    echo "Created  $webshell"
    echo "SHA-256  $(sha "$site/$webshell")"
    expect "CREATED, file quarantined (chmod 000)"
    ;;
  upload)
    mkdir -p "$site/$(dirname "$upload")"
    printf '%s\n' 'FIM demo image placeholder' > "$site/$upload"
    echo "Created  $upload"
    expect "no event: non-code files under wp-content/uploads are excluded (counted as excluded)"
    ;;
  modify)
    require_writable "$modified"
    before=$(sha "$site/$modified")
    printf '// FIM demo: injected line %s\n' "$(date -Iseconds)" >> "$site/$modified"
    echo "Modified $modified"
    echo "SHA-256 before  $before"
    echo "SHA-256 after   $(sha "$site/$modified")"
    expect "MODIFIED, file quarantined (chmod 000)"
    ;;
  delete)
    if [[ ! -e $site/$deleted ]]; then
      echo "$deleted is already deleted. Run 'scripts\\demo.ps1 reset' (or delete the demo root) to restore the site."
      exit 0
    fi
    rm -f "$site/$deleted"
    echo "Deleted  $deleted"
    expect "DELETED, recorded in the ledger (nothing left to quarantine)"
    ;;
  chmod)
    require_writable "$chmodded"
    chmod 0777 "$site/$chmodded"
    echo "chmod 777 $chmodded (content unchanged)"
    expect "MODE_CHANGED, file quarantined (chmod 000)"
    ;;
  breach)
    rel="${target:-$webshell}"
    [[ -e $site/$rel ]] || fail "$rel not found."
    [[ $(stat -c %a "$site/$rel") == 0 ]] || fail "$rel is not quarantined."
    chmod 0644 "$site/$rel"
    echo "chmod 644 $rel without FIM (simulated attacker undoing the quarantine)"
    expect "QUARANTINE_BREACH, file quarantined again"
    ;;
  check)
    rel="${target:-$webshell}"
    [[ -e $site/$rel ]] || fail "$rel not found."
    echo "File   $rel"
    echo "Mode   $(stat -c '%A (%a)' "$site/$rel")"
    if cat "$site/$rel" >/dev/null 2>&1; then
      echo "Read   allowed (not quarantined)"
    else
      printf '\033[32mRead   blocked: %s\033[0m\n' "$(cat "$site/$rel" 2>&1 >/dev/null | sed 's/^cat: //')"
    fi
    [[ $EUID -ne 0 ]] || echo "Note: root ignores file permissions; the web server user (www-data) cannot read the file."
    ;;
  *)
    usage
    exit 2
    ;;
esac
