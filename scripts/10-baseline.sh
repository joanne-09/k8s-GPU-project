#!/usr/bin/env bash
# Baseline: the same workload on bare metal (host Python) and in plain Docker, one CSV row each.
# Usage: bash scripts/10-baseline.sh <resnet18-infer|resnet18-train>
# Env: PYTHON (python3 with torch 2.10 + torchvision), DURATION (30), BATCH_SIZE (32), WARMUP (20), OUT (results/bench.csv)
# The K8s side of the baseline is scripts/09-run-workload.sh <workload> 1 in exclusive mode.
source "$(dirname "$0")/common.sh"
workload=${1:-}
[[ $workload =~ ^(resnet18-infer|resnet18-train)$ ]] || die 'Workload must be resnet18-infer or resnet18-train.'
PYTHON=${PYTHON:-python3}
DOCKER=${DOCKER:-docker}
read -r -a docker_cmd <<< "$DOCKER"
OUT=${OUT:-$ROOT/results/bench.csv}
args=(--workload "$workload" --duration "${DURATION:-30}" --batch-size "${BATCH_SIZE:-32}" --warmup "${WARMUP:-20}")
"$PYTHON" -c 'import torch, torchvision' 2>/dev/null || die "$PYTHON lacks torch/torchvision; set PYTHON."
# Any other CUDA process (including an MPS server left by mps mode) would skew the baseline.
busy=$(nvidia-smi --query-compute-apps=pid,process_name --format=csv,noheader)
[[ -z $busy ]] || die "GPU busy: $busy. Switch to exclusive mode and stop GPU Pods first."
mkdir -p "$(dirname "$OUT")"

append() {  # $1 = bench output; keeps the header consistent with bench.py
  local header line
  header=$(grep '^RESULT_HEADER,' <<< "$1" | tail -1) || die 'No RESULT_HEADER in output.'
  line=$(grep '^RESULT_CSV,' <<< "$1" | tail -1) || die 'No RESULT_CSV in output.'
  if [[ -s $OUT ]]; then
    [[ $(head -1 "$OUT") == "${header#RESULT_HEADER,}" ]] || die "$OUT has different columns; use a new OUT file."
  else
    echo "${header#RESULT_HEADER,}" > "$OUT"
  fi
  echo "${line#RESULT_CSV,}" | tee -a "$OUT"
}

append "$("$PYTHON" "$ROOT/workload/bench.py" "${args[@]}" --mechanism baremetal)"
"${docker_cmd[@]}" image inspect "$WORKLOAD_IMAGE" >/dev/null 2>&1 || die 'Image missing or Docker unavailable; build the image and set DOCKER="sudo docker" if needed.'
append "$("${docker_cmd[@]}" run --rm --gpus all "$WORKLOAD_IMAGE" "${args[@]}" --mechanism docker)"
