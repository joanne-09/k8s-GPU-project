#!/usr/bin/env bash
# Compare a single-request GPU service with bounded dynamic micro-batching.
# Usage: bash scripts/18-dynamic-batching.sh
# Env: REPEATS=3, REQUEST_RATES="100 400 800", DURATION=30, CONCURRENCY=128
#      MAX_BATCH=8, MAX_WAIT_MS=5, PORT_FORWARD=18080
source "$(dirname "$0")/common.sh"

command -v curl >/dev/null || die 'curl is required for the local port-forward health check.'
command -v nvidia-smi >/dev/null || die 'nvidia-smi is unavailable.'
[[ $(k get nodes -o name | wc -l) -eq 1 ]] || die 'A single-node K3s cluster is required.'

REPEATS=${REPEATS:-3}
REQUEST_RATES=${REQUEST_RATES:-"100 400 800"}
DURATION=${DURATION:-30}
CONCURRENCY=${CONCURRENCY:-128}
MAX_BATCH=${MAX_BATCH:-8}
MAX_WAIT_MS=${MAX_WAIT_MS:-5}
PORT_FORWARD=${PORT_FORWARD:-18080}
for value in "$REPEATS" "$DURATION" "$CONCURRENCY" "$MAX_BATCH" "$PORT_FORWARD"; do
  [[ $value =~ ^[0-9]+$ ]] || die "Expected a non-negative integer, got: $value"
done
[[ $MAX_WAIT_MS =~ ^[0-9]+([.][0-9]+)?$ ]] || die 'MAX_WAIT_MS must be a non-negative number.'
(( REPEATS > 0 && DURATION > 0 && CONCURRENCY > 0 && MAX_BATCH > 1 && PORT_FORWARD > 0 )) || die 'Invalid repeat, duration, concurrency, batch or port value.'
sudo k3s ctr images ls -q | grep -qFx "$WORKLOAD_IMAGE" || die 'Workload image missing; run scripts/08-build-workload.sh.'

run="$ROOT/results/dynamic-batching-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$run"
exec > >(tee "$run/session.log") 2>&1
echo "Dynamic batching results: $run"
echo "GPU: $(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader)"
echo "Rates: $REQUEST_RATES; repeats=$REPEATS duration=$DURATION max_batch=$MAX_BATCH max_wait_ms=$MAX_WAIT_MS"

forward_pid=''
sampler=''
cleanup() {
  local code=$?
  trap - EXIT
  if [[ -n $forward_pid ]]; then kill "$forward_pid" 2>/dev/null || true; wait "$forward_pid" 2>/dev/null || true; fi
  if [[ -n $sampler ]]; then kill "$sampler" 2>/dev/null || true; wait "$sampler" 2>/dev/null || true; fi
  k delete pod gpu-dynamic-batch -n gpu-lab --wait=true >/dev/null 2>&1 || true
  if (( code != 0 )); then echo "Stopped with exit=$code. Preserve and inspect: $run" >&2; fi
  exit "$code"
}
trap cleanup EXIT

bash "$ROOT/scripts/03-mode.sh" exclusive
k create namespace gpu-lab --dry-run=client -o yaml | k apply -f - >/dev/null
nvidia-smi --query-gpu=timestamp,utilization.gpu,memory.used,power.draw,temperature.gpu --format=csv -l 1 > "$run/gpu-samples.csv" &
sampler=$!

for ((repeat=1; repeat<=REPEATS; repeat++)); do
  if (( repeat % 2 )); then configs=("1 0" "$MAX_BATCH $MAX_WAIT_MS"); else configs=("$MAX_BATCH $MAX_WAIT_MS" "1 0"); fi
  for config in "${configs[@]}"; do
    read -r max_batch max_wait <<< "$config"
    echo "=== repeat=$repeat max_batch=$max_batch max_wait_ms=$max_wait ==="
    k delete pod gpu-dynamic-batch -n gpu-lab --wait=true --ignore-not-found >/dev/null 2>&1 || true
    cat <<EOF | k apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: gpu-dynamic-batch
  namespace: gpu-lab
  labels:
    app: gpu-dynamic-batch
spec:
  restartPolicy: Never
  runtimeClassName: nvidia
  containers:
  - name: server
    image: $WORKLOAD_IMAGE
    imagePullPolicy: Never
    command: ["python", "-u", "serve.py"]
    env:
    - {name: MAX_BATCH, value: "$max_batch"}
    - {name: MAX_WAIT_MS, value: "$max_wait"}
    - {name: PORT, value: "8080"}
    ports:
    - {name: http, containerPort: 8080}
    readinessProbe:
      httpGet: {path: /health, port: 8080}
      initialDelaySeconds: 0
      periodSeconds: 2
    resources:
      limits:
        nvidia.com/gpu: 1
EOF
    k wait --for=condition=Ready pod/gpu-dynamic-batch -n gpu-lab --timeout=300s
    server_log="$run/server-r${repeat}-b${max_batch}-w${max_wait}.log"
    k logs -f pod/gpu-dynamic-batch -n gpu-lab > "$server_log" 2>&1 &
    log_pid=$!
    sudo -v
    sudo k3s kubectl port-forward --address 127.0.0.1 -n gpu-lab pod/gpu-dynamic-batch "$PORT_FORWARD:8080" > "$run/port-forward.log" 2>&1 &
    forward_pid=$!
    ready=0
    for _ in {1..60}; do
      if curl -fsS "http://127.0.0.1:$PORT_FORWARD/health" >/dev/null; then ready=1; break; fi
      sleep 1
    done
    (( ready == 1 )) || die 'HTTP port-forward did not become ready; inspect port-forward.log.'
    for rate in $REQUEST_RATES; do
      echo "--- offered load ${rate} requests/s ---"
      python3 "$ROOT/workload/loadgen.py" \
        --url "http://127.0.0.1:$PORT_FORWARD/infer" \
        --rate "$rate" --duration "$DURATION" --concurrency "$CONCURRENCY" \
        --repeat "$repeat" --max-batch "$max_batch" --max-wait-ms "$max_wait" \
        --csv "$run/requests.csv"
    done
    kill "$forward_pid" 2>/dev/null || true
    wait "$forward_pid" 2>/dev/null || true
    forward_pid=''
    k logs pod/gpu-dynamic-batch -n gpu-lab > "$server_log" 2>&1 || true
    kill "$log_pid" 2>/dev/null || true
    wait "$log_pid" 2>/dev/null || true
    k delete pod gpu-dynamic-batch -n gpu-lab --wait=true >/dev/null
  done
done

python3 "$ROOT/scripts/19-dynamic-batching-summary.py" \
  --csv "$run/requests.csv" --out "$run/summary.md"
echo "Completed. Request results: $run/requests.csv"
echo "Summary: $run/summary.md"
echo "Whole-device GPU samples: $run/gpu-samples.csv"
