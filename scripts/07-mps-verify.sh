#!/usr/bin/env bash
# Prove smoke Pods are MPS clients, not just Pods holding MPS-mode GPU slots.
source "$(dirname "$0")/common.sh"
n=${1:-2}
[[ $n =~ ^(1|2|4)$ ]] || die 'Choose 1, 2 or 4 Pods.'
[[ $(k get nodes -o 'jsonpath={.items[0].metadata.labels.nvidia\.com/device-plugin\.config}') == mps* ]] || die 'Run: bash scripts/03-mode.sh mps'
daemon=$(ds_pod nvdp-mps-control-daemon)
[[ -n $daemon ]] || die 'MPS control daemon Pod is not running.'
# Chart default mps.root; the daemon writes the MPS server log here on the host.
server_log=/run/nvidia/mps/nvidia.com/gpu/log/server.log
out="$ROOT/validation/mps-verify-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out"

k logs -n nvidia-device-plugin "$daemon" -c mps-control-daemon-ctr | grep -E 'set_default|Starting control daemon' > "$out/daemon-limits.txt"
# get_client_list stays empty here because clients live in other PID namespaces,
# so count ACTIVE clients in the server log written after this point.
offset=$(sudo bash -c "[[ -f $server_log ]] && stat -c %s $server_log || echo 0")
bash "$ROOT/scripts/04-smoke.sh" "$n" > "$out/smoke.txt" 2>&1 &
smoke=$!
active=0
for i in {1..90}; do
  sleep 2
  sudo tail -c "+$((offset + 1))" "$server_log" > "$out/server-log.txt" 2>/dev/null || true
  active=$(grep -c 'Status of client .* is ACTIVE' "$out/server-log.txt" || true)
  [[ $active -ge $n ]] && break
done
# Snapshot while the clients still hold their contexts (smoke.cu holds ~30 s).
nvidia-smi > "$out/nvidia-smi.txt"
for ((i=1;i<=n;i++)); do
  echo "gpu-smoke-$i: $(k exec -n gpu-lab "gpu-smoke-$i" -- printenv CUDA_MPS_PIPE_DIRECTORY 2>&1)"
done > "$out/pod-mps-env.txt"
wait "$smoke" || { cat "$out/smoke.txt"; die "Smoke Pods failed; see $out"; }
sudo tail -c "+$((offset + 1))" "$server_log" > "$out/server-log.txt"
grep -E 'PASS|overlap' "$out/smoke.txt"
cat "$out/daemon-limits.txt" "$out/pod-mps-env.txt"
grep -E 'ACTIVE|active client contexts' "$out/server-log.txt"
grep -E 'mps-server|M\+C' "$out/nvidia-smi.txt" || true
envs=$(grep -c '/mps/' "$out/pod-mps-env.txt" || true)
[[ $active -ge $n && $envs -ge $n ]] || die "Expected $n MPS clients; server log has $active ACTIVE, $envs Pods have MPS env. See $out"
echo "MPS client PASS: $active ACTIVE clients in server log, $envs Pods with CUDA_MPS_PIPE_DIRECTORY. Saved $out"
