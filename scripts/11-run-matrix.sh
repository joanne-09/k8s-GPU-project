#!/usr/bin/env bash
# Run the full experiment matrix (baseline, scalability, isolation) into one CSV.
# Env: REPEATS (3), OUT (results/bench-<time>.csv), plus DURATION etc. passed to 09/10.
# Takes about REPEATS x 30 min with the defaults. Leaves the cluster in exclusive mode.
source "$(dirname "$0")/common.sh"
REPEATS=${REPEATS:-3}
export OUT=${OUT:-$ROOT/results/bench-$(date +%Y%m%d-%H%M%S).csv}
workloads=(resnet18-infer resnet18-train)
log="${OUT%.csv}.log"
mkdir -p "$(dirname "$OUT")"
exec > >(tee "$log") 2>&1

clear_pods() { k delete pods -n gpu-lab -l 'app in (gpu-bench,gpu-smoke)' --wait=true >/dev/null 2>&1 || true; }

clear_pods
bash "$ROOT/scripts/03-mode.sh" exclusive
for ((r=1;r<=REPEATS;r++)); do
  echo "=== repeat $r/$REPEATS"
  for w in "${workloads[@]}"; do
    bash "$ROOT/scripts/10-baseline.sh" "$w"
    bash "$ROOT/scripts/09-run-workload.sh" "$w" 1
  done
done
for mode in time-slicing mps; do
  bash "$ROOT/scripts/03-mode.sh" "$mode"
  for ((r=1;r<=REPEATS;r++)); do
    echo "=== $mode repeat $r/$REPEATS"
    for w in "${workloads[@]}"; do
      for n in 1 2 4; do bash "$ROOT/scripts/09-run-workload.sh" "$w" "$n"; done
    done
    # Isolation: Pod 1 hogs the GPU, the others run inference.
    for n in 2 4; do bash "$ROOT/scripts/09-run-workload.sh" resnet18-infer "$n" --hog; done
  done
done
bash "$ROOT/scripts/03-mode.sh" exclusive
echo "Matrix done: $OUT"
