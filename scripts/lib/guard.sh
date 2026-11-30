# Shared guard for the development, demo and simulation scripts.
# Source it, then call: refuse_production_path <dir> <force: 0|1>
#
# Refuses, unless force is 1:
#   - /var/www/html, /opt/fim and /opt/fim-ipl, and anything below them;
#   - any directory inside a WordPress install (wp-config.php in the
#     directory itself or in one of its parents).
# Symlinks and ".." are resolved first, so a link pointing into a production
# tree is refused as well.

refuse_production_path() {
  local target="$1" force="${2:-0}" real dir
  [[ $force == 1 ]] && return 0
  real="$(realpath -m -- "$target")"
  case "$real/" in
    /var/www/html/* | /opt/fim/* | /opt/fim-ipl/*)
      echo "refusing $real: production path (pass --force-production only if you really mean it)" >&2
      exit 1
      ;;
  esac
  dir="$real"
  while [[ -n $dir && $dir != / ]]; do
    if [[ -f $dir/wp-config.php ]]; then
      echo "refusing $real: inside a WordPress install ($dir/wp-config.php; --force-production overrides)" >&2
      exit 1
    fi
    dir="$(dirname -- "$dir")"
  done
}
