#!/usr/bin/env bash
# Explore batch-16 Pod scaling and FP32-vs-FP16 inference throughput.
# Usage: bash scripts/17-throughput-optimization.sh [all|scaling|precision]
# Env: REPEATS=3, BATCH_SIZE=16, DURATION=30, WARMUP=20, START_DELAY=30
source "$(dirname "$0")/common.sh"

stage=${1:-all}
case "$stage" in all|scaling|precision) ;; *) die 'Use all, scaling or precision.';; esac
command -v nvidia-smi >/dev/null || die 'nvidia-smi is unavailable.'
[[ $(k get nodes -o name | wc -l) -eq 1 ]] || die 'A single-node K3s cluster is required.'

REPEATS=${REPEATS:-3}
BATCH_SIZE=${BATCH_SIZE:-16}
DURATION=${DURATION:-30}
WARMUP=${WARMUP:-20}
START_DELAY=${START_DELAY:-30}
for value in "$REPEATS" "$BATCH_SIZE" "$DURATION" "$WARMUP" "$START_DELAY"; do
  [[ $value =~ ^[0-9]+$ ]] || die "Expected a non-negative integer, got: $value"
done
(( REPEATS >= 1 && BATCH_SIZE >= 1 && DURATION > 0 )) || die 'Repeats, batch size and duration must be positive.'
sudo k3s ctr images ls -q | grep -qFx "$WORKLOAD_IMAGE" || die 'Workload image missing; run scripts/08-build-workload.sh.'

run="$ROOT/results/exploratory-optimization-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$run"
exec > >(tee "$run/session.log") 2>&1
echo "Throughput optimization results: $run"
echo "GPU: $(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader)"
echo "Stages: $stage; repeats=$REPEATS batch=$BATCH_SIZE duration=$DURATION warmup=$WARMUP"

restore_exclusive() {
  local code=$?
  trap - EXIT
  local remaining
  remaining=$(k get pods -n gpu-lab -l app=gpu-bench -o name 2>/dev/null || true)
  if [[ -z $remaining ]]; then
    bash "$ROOT/scripts/03-mode.sh" exclusive || echo 'Could not restore exclusive mode; inspect K3s state.' >&2
  else
    echo "GPU benchmark Pods remain; inspect and clean them before restoring exclusive mode: $remaining" >&2
  fi
  if (( code != 0 )); then echo "Stopped with exit=$code. Preserve and inspect: $run" >&2; fi
  exit "$code"
}
trap restore_exclusive EXIT

run_scaling() {
  local repeat n out="$run/batch${BATCH_SIZE}-pod-scaling.csv"
  echo '=== Batch-size Pod scaling (time-slicing) ==='
  bash "$ROOT/scripts/03-mode.sh" time-slicing
  for ((repeat=1; repeat<=REPEATS; repeat++)); do
    for n in 1 2 4; do
      echo "--- scaling: repeat=$repeat batch=$BATCH_SIZE pods=$n ---"
      BATCH_SIZE="$BATCH_SIZE" DURATION="$DURATION" WARMUP="$WARMUP" START_DELAY="$START_DELAY" OUT="$out" \
        bash "$ROOT/scripts/09-run-workload.sh" resnet18-infer "$n"
    done
  done
}

run_precision() {
  local repeat precision out="$run/precision.csv"
  local -a precisions
  echo '=== FP32 vs FP16 autocast inference (exclusive, one Pod) ==='
  bash "$ROOT/scripts/03-mode.sh" exclusive
  for ((repeat=1; repeat<=REPEATS; repeat++)); do
    # Alternate order to reduce bias from warm-up, clock and temperature drift.
    if (( repeat % 2 )); then precisions=(fp32 fp16); else precisions=(fp16 fp32); fi
    for precision in "${precisions[@]}"; do
      echo "--- precision: repeat=$repeat precision=$precision batch=$BATCH_SIZE ---"
      BATCH_SIZE="$BATCH_SIZE" DURATION="$DURATION" WARMUP="$WARMUP" START_DELAY="$START_DELAY" OUT="$out" \
        bash "$ROOT/scripts/09-run-workload.sh" resnet18-infer 1 -- --precision "$precision"
    done
  done
}

case "$stage" in
  all) run_scaling; run_precision ;;
  scaling) run_scaling ;;
  precision) run_precision ;;
esac

echo "Completed. Results and raw logs: $run"
