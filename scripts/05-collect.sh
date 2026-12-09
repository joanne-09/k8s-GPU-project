#!/usr/bin/env bash
source "$(dirname "$0")/common.sh"
out="$ROOT/validation/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out"
{ date -Is; cat /etc/os-release; uname -a; nvidia-smi; sudo k3s --version; nvidia-ctk --version; dpkg-query -W 'libnvidia-container*' 'nvidia-container*'; } > "$out/versions.txt" 2>&1
k get nodes -o wide > "$out/nodes.txt"
k get pods -A -o wide > "$out/pods.txt"
k describe nodes > "$out/node-details.txt"
k get helmchart nvdp -n kube-system -o yaml > "$out/plugin-chart.yaml"
k get configmap gpu-sharing-config -n nvidia-device-plugin -o yaml > "$out/sharing-config.yaml"
k get pods -n gpu-lab -o json > "$out/test-pods.json" 2>/dev/null || true
sudo journalctl -u k3s -n 200 --no-pager > "$out/k3s-journal.txt"
echo "Saved $out (contains machine/network details; no kubeconfig or tokens collected)."
