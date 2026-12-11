#!/usr/bin/env bash
# Run the basic exclusive and time-slicing experiment on one-node K3s.
source "$(dirname "$0")/common.sh"

usage() {
  echo "Usage: bash scripts/06-basic-experiment.sh [pod-count ...]"
  echo "Example: bash scripts/06-basic-experiment.sh 1 2 4"
}

pod_counts=("$@")
[[ ${#pod_counts[@]} -gt 0 ]] || pod_counts=(1 2 4)
for n in "${pod_counts[@]}"; do
  [[ $n =~ ^[1-4]$ ]] || die "Pod count must be 1, 2, 3 or 4: $n"
done
[[ $(uname -m) == x86_64 ]] || die 'This script expects x86_64 Linux.'
[[ -x $(command -v nvidia-smi || true) ]] || die 'nvidia-smi is unavailable.'

mkdir -p "$ROOT/validation"
run=$(mktemp -d "$ROOT/validation/pod-scaling-$(date +%Y%m%d-%H%M%S)-XXXX")
declare -A outcomes=()
active_monitor=''
active_pid=''
stage='preflight'

stop_monitor() {
  if [[ -n $active_pid ]]; then
    kill "$active_pid" 2>/dev/null || true
    wait "$active_pid" 2>/dev/null || true
    active_pid=''
    active_monitor=''
  fi
}

snapshot() {
  local dest=$1
  mkdir -p "$dest"
  k get pods -n gpu-lab -o json > "$dest/pods.json" 2>&1 || true
  k describe nodes > "$dest/nodes.txt" 2>&1 || true
  k logs -n gpu-lab -l app=gpu-smoke --all-containers=true --prefix=true > "$dest/pod-logs.txt" 2>&1 || true
}

start_monitor() {
  local label=$1 csv="$run/$1/gpu-samples.csv"
  mkdir -p "$run/$label"
  printf 'recorded_at,gpu_timestamp,gpu_index,utilization_gpu_percent,memory_used_MiB,memory_total_MiB,power_draw_W,temperature_C\n' > "$csv"
  (
    while :; do
      local recorded row
      # Nanosecond ISO output uses a comma, which would create an extra CSV column.
      recorded=$(date --iso-8601=seconds)
      if row=$(nvidia-smi --query-gpu=timestamp,index,utilization.gpu,memory.used,memory.total,power.draw,temperature.gpu --format=csv,noheader,nounits 2>&1); then
        while IFS= read -r line; do
          [[ -z $line ]] || printf '%s,%s\n' "$recorded" "$line" >> "$csv"
        done <<< "$row"
      else
        printf '%s,QUERY_ERROR,%s\n' "$recorded" "${row//$'\n'/ }" >> "$csv"
      fi
      sleep 1
    done
  ) &
  active_pid=$!
  active_monitor=$label
  sleep 2
}

finish() {
  local code=$?
  trap - EXIT
  stop_monitor
  {
    echo '# GPU Pod scaling experiment'
    echo
    echo "- Time: $(date -Is)"
    echo "- Stage: $stage"
    echo "- Exit code: $code"
    echo "- GPU monitor: nvidia-smi, one-second polling, whole-device scope"
    echo
    echo '| Mode | Pods | Result | GPU samples |'
    echo '|---|---:|---|---|'
    for n in "${pod_counts[@]}"; do
      echo "| Time-slicing | $n | ${outcomes[$n]:-NOT RUN} | ts-$n/gpu-samples.csv |"
    done
    if [[ -f "$run/exclusive/exclusive.txt" ]]; then
      echo "| Exclusive | 1 | ${outcomes[exclusive]:-NOT RUN} | exclusive/gpu-samples.csv |"
    fi
    echo
    echo '## Evidence'
    echo
    for f in "$run"/exclusive/exclusive.txt "$run"/ts-*/test.txt; do
      [[ -f $f ]] || continue
      echo "### ${f#"$run"/}"
      echo
      echo '```text'
      grep -E 'GPU allocation count PASS|CUDA .*PASS|Container execution overlap|ERROR|Failed|No observed overlap' "$f" || true
      echo '```'
      echo
    done
    echo 'GPU CSV records whole-device metrics; on WSL, unsupported fields may be N/A. Samples do not identify usage per Pod.'
    echo 'Smoke workload validates CUDA completion and container interval overlap. It is not a throughput/latency benchmark or proof of simultaneous GPU kernels.'
    if [[ $code != 0 ]]; then
      echo
      echo 'Experiment stopped on error. Existing pods/mode are retained for diagnosis; inspect logs before cleanup.'
    fi
  } > "$run/result.md"
  echo "Report: $run/result.md"
  exit "$code"
}
trap finish EXIT
exec > >(tee "$run/session.txt") 2>&1

sudo true
k get nodes -o wide
[[ $(k get nodes -o name | wc -l) == 1 ]] || die 'Single node required.'
k wait --for=condition=Ready nodes --all --timeout=120s
k rollout status ds/nvdp -n nvidia-device-plugin --timeout=120s
{ date -Is; cat /etc/os-release; uname -a; nvidia-smi; sudo k3s --version; nvidia-ctk --version; } > "$run/environment.txt"

cleanup() {
  if k get namespace gpu-lab >/dev/null 2>&1; then
    k delete pods -n gpu-lab -l app=gpu-smoke --wait=true
  fi
}

for n in "${pod_counts[@]}"; do
  stage="Time-slicing $n Pods"
  outcomes[$n]='RUNNING'
  cleanup
  start_monitor "ts-$n"
  if bash "$ROOT/scripts/03-mode.sh" time-slicing && bash "$ROOT/scripts/04-smoke.sh" "$n" | tee "$run/ts-$n/test.txt"; then
    outcomes[$n]='PASS'
  else
    outcomes[$n]='FAIL'
    snapshot "$run/ts-$n"
    stop_monitor
    exit 1
  fi
  snapshot "$run/ts-$n"
  stop_monitor
  bash "$ROOT/scripts/05-collect.sh" > "$run/ts-$n/collection.txt"
done

stage='Exclusive one Pod'
cleanup
start_monitor exclusive
if bash "$ROOT/scripts/03-mode.sh" exclusive && bash "$ROOT/scripts/04-smoke.sh" 1; then
  outcomes[exclusive]='PASS'
else
  outcomes[exclusive]='FAIL'
  snapshot "$run/exclusive"
  stop_monitor
  exit 1
fi
snapshot "$run/exclusive"
cp "$run/exclusive/pod-logs.txt" "$run/exclusive/exclusive.txt"
stop_monitor
bash "$ROOT/scripts/05-collect.sh" > "$run/exclusive/collection.txt"

stage='restore exclusive and cleanup'
cleanup
bash "$ROOT/scripts/03-mode.sh" exclusive > "$run/restore.txt"
stage='complete'
