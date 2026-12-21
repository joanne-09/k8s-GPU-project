#!/usr/bin/env bash
# Repeated unprofiled ResNet-18 inference scaling with whole-device GPU samples.
# Usage: bash scripts/23-unprofiled-pod-scaling.sh
# Env: POD_COUNTS="1 2 4", REPEATS=5, DURATION=30, BATCH_SIZE=16
#      WARMUP=20, START_DELAY=60
source "$(dirname "$0")/common.sh"

POD_COUNTS=${POD_COUNTS:-"1 2 4"}
REPEATS=${REPEATS:-5}
DURATION=${DURATION:-30}
BATCH_SIZE=${BATCH_SIZE:-16}
WARMUP=${WARMUP:-20}
START_DELAY=${START_DELAY:-60}
for value in "$REPEATS" "$DURATION" "$BATCH_SIZE" "$WARMUP" "$START_DELAY"; do
  [[ $value =~ ^[0-9]+$ ]] || die "Expected a non-negative integer, got: $value"
done
(( REPEATS > 0 && DURATION > 0 && BATCH_SIZE > 0 && START_DELAY > 0 )) || die 'Invalid experiment settings.'
for count in $POD_COUNTS; do [[ $count =~ ^[1-4]$ ]] || die "Pod counts must be 1-4, got: $count"; done
[[ $POD_COUNTS == "1 2 4" ]] || die 'This counterbalanced experiment currently requires POD_COUNTS="1 2 4".'
sudo k3s ctr images ls -q | grep -qFx "$WORKLOAD_IMAGE" || die 'Workload image missing; run scripts/08-build-workload.sh.'

run="$ROOT/results/unprofiled-pod-scaling-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$run/raw"
exec > >(tee "$run/session.log") 2>&1
echo "Unprofiled Pod scaling results: $run"
echo "GPU: $(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader)"
echo "Pods=$POD_COUNTS repeats=$REPEATS duration=$DURATION batch=$BATCH_SIZE"
manifest="$run/manifest.tsv"
: > "$manifest"

bash "$ROOT/scripts/03-mode.sh" time-slicing
for ((repeat=1; repeat<=REPEATS; repeat++)); do
  case $(( (repeat - 1) % 3 )) in
    0) order="1 2 4" ;;
    1) order="2 4 1" ;;
    2) order="4 1 2" ;;
  esac
  for count in $order; do
    label="r${repeat}-n${count}"
    csv="$run/$label.csv"
    log="$run/$label-session.log"
    echo "=== repeat=$repeat pods=$count ==="
    RAW_ROOT="$run/raw" OUT="$csv" DURATION="$DURATION" BATCH_SIZE="$BATCH_SIZE" \
      WARMUP="$WARMUP" START_DELAY="$START_DELAY" \
      bash "$ROOT/scripts/09-run-workload.sh" resnet18-infer "$count" | tee "$log"
    raw_dir=$(sed -n 's/^Appended .* raw logs in //p' "$log" | tail -1)
    [[ -n $raw_dir && -f $raw_dir/gpu-samples.csv ]] || die "Could not locate GPU samples for $label."
    printf '%s\t%s\t%s\n' "$repeat" "$csv" "$raw_dir" >> "$manifest"
  done
done

python3 - "$manifest" "$run/summary.md" <<'PY'
import csv
import math
import statistics
import sys
from collections import defaultdict
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

manifest, output = Path(sys.argv[1]), Path(sys.argv[2])
tz = ZoneInfo("Asia/Taipei")
groups = defaultdict(list)
for line in manifest.read_text(encoding="utf-8").splitlines():
    repeat, csv_name, raw_name = line.split("\t")
    with Path(csv_name).open(newline="", encoding="utf-8") as handle:
        pods = list(csv.DictReader(handle))
    n = int(pods[0]["n_workloads"])
    start = min(datetime.fromisoformat(p["started_at"]).astimezone(tz) for p in pods)
    end = max(datetime.fromisoformat(p["finished_at"]).astimezone(tz) for p in pods)
    util, memory = [], []
    with (Path(raw_name) / "gpu-samples.csv").open(newline="", encoding="utf-8-sig") as handle:
        for row in csv.DictReader(handle):
            try:
                stamp = datetime.strptime(row["timestamp"].strip(), "%Y/%m/%d %H:%M:%S.%f").replace(tzinfo=tz)
                if not start <= stamp <= end:
                    continue
                util.append(float(row[" utilization.gpu [%]"].strip().removesuffix("%")))
                memory.append(float(row[" memory.used [MiB]"].strip().removesuffix("MiB")))
            except (KeyError, ValueError):
                continue
    groups[n].append({
        "throughput": sum(float(p["throughput"]) for p in pods),
        "p50": statistics.mean(float(p["p50_ms"]) for p in pods),
        "p99": max(float(p["p99_ms"]) for p in pods),
        "util": statistics.mean(util) if util else math.nan,
        "peak": max(util) if util else math.nan,
        "nonzero": 100 * sum(x > 0 for x in util) / len(util) if util else math.nan,
        "memory": statistics.mean(memory) if memory else math.nan,
        "samples": len(util),
    })

lines = [
    "# Unprofiled GPU Pod scaling summary", "",
    "ResNet-18 inference, time-slicing, fixed batch and warm-up. Throughput sums Pod rates; p50 is the mean Pod p50; p99 is the slowest Pod p99 in each run.",
    "GPU values are whole-device one-second samples restricted to the Pods' measured window; `[Unknown Error]` samples are excluded.", "",
    "| Pods | Runs | Total throughput mean (images/s) | Throughput range | Mean Pod p50 (ms) | Worst Pod p99 (ms) | GPU util mean (%) | GPU peak mean (%) | Nonzero samples (%) | GPU memory mean (MiB) | Valid GPU samples/run |",
    "|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
]
for n, runs in sorted(groups.items()):
    avg = lambda key: statistics.mean(r[key] for r in runs)
    lines.append(f"| {n} | {len(runs)} | {avg('throughput'):.1f} | {min(r['throughput'] for r in runs):.1f}–{max(r['throughput'] for r in runs):.1f} | {avg('p50'):.2f} | {avg('p99'):.2f} | {avg('util'):.2f} | {avg('peak'):.1f} | {avg('nonzero'):.1f} | {avg('memory'):.0f} | {avg('samples'):.1f} |")
lines += ["", "These are exploratory results for this GPU, model, batch, and runtime configuration. Whole-device utilization does not identify per-Pod use or SM occupancy.", ""]
output.write_text("\n".join(lines), encoding="utf-8")
print(f"Summary: {output}")
PY

echo "Completed. Results: $run"
