#!/usr/bin/env bash
# Run the full experiment matrix (baseline, scalability, isolation) into one CSV.
# Env: REPEATS (3), INFER_BATCHES ("1 8 32"), OUT (results/bench-<time>.csv),
#      plus DURATION etc. passed to 09/10.
# Takes about REPEATS x 50 min with the defaults. Leaves the cluster in exclusive mode.
#
# Inference runs at every batch size in INFER_BATCHES: small batches leave the GPU
# underused, which is where sharing should raise total throughput. Training uses
# BATCH_SIZE (32). mps-r2 (replicas 2, 50% SM per Pod) separates the MPS mechanism
# from the 25% cap that replicas 4 imposes.
source "$(dirname "$0")/common.sh"
REPEATS=${REPEATS:-3}
read -ra infer_batches <<< "${INFER_BATCHES:-1 8 32}"
export OUT=${OUT:-$ROOT/results/bench-$(date +%Y%m%d-%H%M%S).csv}
log="${OUT%.csv}.log"
mkdir -p "$(dirname "$OUT")"
exec > >(tee "$log") 2>&1

clear_pods() { k delete pods -n gpu-lab -l 'app in (gpu-bench,gpu-smoke)' --wait=true >/dev/null 2>&1 || true; }

# One pass over both workloads for the given Pod count.
run_workloads() {
  local n=$1 b
  for b in "${infer_batches[@]}"; do
    BATCH_SIZE=$b bash "$ROOT/scripts/09-run-workload.sh" resnet18-infer "$n"
  done
  bash "$ROOT/scripts/09-run-workload.sh" resnet18-train "$n"
}

clear_pods
bash "$ROOT/scripts/03-mode.sh" exclusive
for ((r=1;r<=REPEATS;r++)); do
  echo "=== exclusive repeat $r/$REPEATS"
  for b in "${infer_batches[@]}"; do
    BATCH_SIZE=$b bash "$ROOT/scripts/10-baseline.sh" resnet18-infer
  done
  bash "$ROOT/scripts/10-baseline.sh" resnet18-train
  run_workloads 1
done
for mode in time-slicing mps mps-r2; do
  bash "$ROOT/scripts/03-mode.sh" "$mode"
  [[ $mode == mps-r2 ]] && counts=(2) || counts=(1 2 4)
  for ((r=1;r<=REPEATS;r++)); do
    echo "=== $mode repeat $r/$REPEATS"
    for n in "${counts[@]}"; do run_workloads "$n"; done
    # Isolation: Pod 1 hogs the GPU, the others run inference.
    for n in "${counts[@]}"; do
      if (( n >= 2 )); then bash "$ROOT/scripts/09-run-workload.sh" resnet18-infer "$n" --hog; fi
    done
  done
done
bash "$ROOT/scripts/03-mode.sh" exclusive
echo "Matrix done: $OUT"
