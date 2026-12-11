#!/usr/bin/env bash
# Build the benchmark image with Docker and import it into K3s containerd.
source "$(dirname "$0")/common.sh"
command -v docker >/dev/null || die 'Docker is needed to build the image.'
docker build -t "$WORKLOAD_IMAGE" "$ROOT/workload"
docker save "$WORKLOAD_IMAGE" | sudo k3s ctr images import -
sudo k3s ctr images ls -q | grep -Fx "$WORKLOAD_IMAGE" || die 'Import into K3s failed.'
echo "Workload image ready in K3s: $WORKLOAD_IMAGE"
