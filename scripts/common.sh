#!/usr/bin/env bash
set -Eeuo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/versions.env"
export PATH="/usr/lib/wsl/lib:$PATH"
die() { echo "ERROR: $*" >&2; exit 1; }
is_wsl() { grep -qi microsoft /proc/sys/kernel/osrelease; }
k() { sudo k3s kubectl "$@"; }
# Both chart DaemonSets share one selector, so `ds/<name>` may pick the wrong Pod.
ds_pod() {
  k get pods -n nvidia-device-plugin -o json | python3 -c 'import json,sys; ds=sys.argv[1]; print(next((p["metadata"]["name"] for p in json.load(sys.stdin)["items"] if not p["metadata"].get("deletionTimestamp") and p["status"].get("phase")=="Running" and any(o["name"]==ds for o in p["metadata"].get("ownerReferences",[]))), ""))' "$1"
}
require_systemd() {
  [[ $(ps -p 1 -o comm=) == systemd ]] || die 'PID 1 is not systemd. Follow README first.'
}
trap 'echo "Failed at line $LINENO; stop here and inspect the error." >&2' ERR
