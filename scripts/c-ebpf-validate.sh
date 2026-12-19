#!/usr/bin/env bash
set -Eeuo pipefail
cd ~/Desktop/k8s-GPU-project
exec > >(tee results/ebpf-validate.log) 2>&1

echo "===== 0. preconditions"
sudo -n true || { echo "STOP: run sudo -v and the keepalive loop first"; exit 1; }
command -v bpftrace >/dev/null || { echo "STOP: bpftrace missing"; exit 1; }
git log --oneline -1
if pgrep -a nvidia-cuda-mps; then echo "STOP: MPS process present"; exit 1; fi
apps=$(nvidia-smi --query-compute-apps=pid,process_name --format=csv,noheader)
[[ -z $apps ]] || { echo "STOP: GPU busy: $apps"; exit 1; }
sudo k3s kubectl get pods -A --no-headers | grep -vE '^(kube-system|nvidia-device-plugin) ' && { echo "STOP: other pods present"; exit 1; } || true

echo "===== 1. symbol probe"
bash scripts/12-ebpf-trace.sh --probe

active_out=''
smoke_pid=''
trace_active=0
SMOKE_OUT=''
MEM_OUT=''
cleanup() {
  local code=$?
  trap - EXIT
  if (( trace_active )); then bash scripts/12-ebpf-trace.sh --stop "$active_out" || true; fi
  if [[ -n $smoke_pid ]]; then wait "$smoke_pid" 2>/dev/null || true; fi
  sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-smoke --wait=true >/dev/null 2>&1 || true
  sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-bench --wait=true >/dev/null 2>&1 || true
  bash scripts/03-mode.sh exclusive >/dev/null 2>&1 || true
  echo "===== EXIT CODE $code"
  exit "$code"
}
trap cleanup EXIT

run_smoke_trace() {
  local prog=$1 n=$2
  active_out="results/ebpf/$(date +%Y%m%d-%H%M%S)-$prog"
  mkdir -p "$active_out"
  bash scripts/04-smoke.sh "$n" "$prog" > "$active_out/smoke.log" 2>&1 &
  smoke_pid=$!
  EBPF_SCOPE=all bash scripts/12-ebpf-trace.sh --start "$prog" "$active_out" --require-pods
  trace_active=1
  wait "$smoke_pid"
  smoke_pid=''
  bash scripts/12-ebpf-trace.sh --stop "$active_out"
  trace_active=0
  sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-smoke --wait=true >/dev/null
}

echo "===== 2. smoke trace (time-slicing, 2 pods)"
bash scripts/03-mode.sh time-slicing
run_smoke_trace smoke 2
SMOKE_OUT=$active_out

echo "===== 3. memlimit trace (time-slicing, 1 pod)"
run_smoke_trace memlimit 1
MEM_OUT=$active_out

echo "===== 4. resnet18 b1 trace (exclusive, 1 pod)"
bash scripts/03-mode.sh exclusive
rm -f results/bench-ebpf-validate-b1.csv
EBPF=1 EBPF_SCOPE=all BATCH_SIZE=1 OUT=results/bench-ebpf-validate-b1.csv bash scripts/09-run-workload.sh resnet18-infer 1
RES_OUT=$(ls -td results/raw/*-exclusive-resnet18-infer-b1-n1 | head -1)/ebpf

echo "===== REPORT"
echo "--- symbols"
cat "$SMOKE_OUT/symbols.csv"
echo "--- smoke summary (expect 300 launches per pod)"
cat "$SMOKE_OUT/summary.csv"
echo "--- memlimit summary vs pod log"
cat "$MEM_OUT/summary.csv"
grep -h MEMLIMIT "$MEM_OUT/smoke.log" || true
echo "--- resnet18 pod-summary"
cat "$RES_OUT/pod-summary.csv"
echo "--- resnet18 bench row"
cat results/bench-ebpf-validate-b1.csv
echo "--- leftover bpftrace"
pgrep -a bpftrace || echo "none"
echo "===== VALIDATE DONE"
