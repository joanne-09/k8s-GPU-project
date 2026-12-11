#!/usr/bin/env bash
source "$(dirname "$0")/common.sh"
mode=${1:-exclusive}
case "$mode" in exclusive|time-slicing|mps) ;; *) die 'Use exclusive, time-slicing or mps';; esac
if [[ $mode == mps ]] && is_wsl; then die 'MPS requires a separately validated native Linux environment.'; fi
nodes=$(k get nodes -o name)
[[ $(echo "$nodes" | wc -l) == 1 ]] || die 'This script is for a single-node cluster.'
# Require removal of GPU Pods before a mode change, including completed tests.
count=$(k get pods -A -o json | python3 -c 'import json,sys; p=json.load(sys.stdin)["items"]; print(sum(any("nvidia.com/gpu" in c.get("resources",{}).get("limits",{}) for c in x["spec"].get("containers",[])) for x in p))')
[[ $count == 0 ]] || die 'GPU Pods exist. Remove only your experiment Pods before switching.'
k create namespace nvidia-device-plugin --dry-run=client -o yaml | k apply -f -
k apply -f "$ROOT/configs/sharing-configmap.yaml"
k label "$nodes" gpu-project=true "nvidia.com/device-plugin.config=$mode" --overwrite
# MPS chart daemon requires an explicit capability label without GFD.
if [[ $mode == mps ]]; then
  k label "$nodes" nvidia.com/mps.capable=true --overwrite
else
  k label "$nodes" nvidia.com/mps.capable- 2>/dev/null || true
fi
for i in {1..60}; do
  if k get ds nvdp -n nvidia-device-plugin >/dev/null 2>&1; then break; fi
  sleep 5
done
k rollout restart ds/nvdp -n nvidia-device-plugin
k rollout status ds/nvdp -n nvidia-device-plugin --timeout=300s
if [[ $mode == mps ]]; then
  k rollout status ds/nvdp-mps-control-daemon -n nvidia-device-plugin --timeout=300s
fi
# The old plugin's slot count lingers until the new Pod registers with kubelet.
for i in {1..60}; do
  pod=$(ds_pod nvdp)
  [[ -n $pod ]] && k logs -n nvidia-device-plugin "$pod" -c nvidia-device-plugin-ctr 2>/dev/null | grep -q 'Registered device plugin' && break
  sleep 3
done
expected=4
[[ $mode == exclusive ]] && expected=1
for i in {1..60}; do
  actual=$(k get "$nodes" -o 'jsonpath={.status.allocatable.nvidia\.com/gpu}')
  [[ $actual == "$expected" ]] && break
  sleep 3
done
[[ $actual == "$expected" ]] || die "Expected $expected GPU slots; got $actual. Inspect plugin logs."
echo "GPU allocation count PASS: $actual. Run CUDA smoke test; this alone does not prove MPS execution."
