#!/usr/bin/env bash
set -Eeuo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/versions.env"
export PATH="/usr/lib/wsl/lib:$PATH"
die() { echo "ERROR: $*" >&2; exit 1; }
is_wsl() { grep -qi microsoft /proc/sys/kernel/osrelease; }
k() { sudo k3s kubectl "$@"; }
require_systemd() {
  [[ $(ps -p 1 -o comm=) == systemd ]] || die 'PID 1 is not systemd. Follow README first.'
}
trap 'echo "Failed at line $LINENO; stop here and inspect the error." >&2' ERR
