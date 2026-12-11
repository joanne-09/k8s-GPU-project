#!/usr/bin/env bash
source "$(dirname "$0")/common.sh"
n=${1:-1}
prog=${2:-smoke}
[[ $n =~ ^(1|2|4)$ ]] || die 'Choose 1, 2 or 4 Pods.'
[[ -f $ROOT/cuda/$prog.cu ]] || die "No such program: cuda/$prog.cu"
nodes=$(k get nodes -o name)
[[ $(echo "$nodes" | wc -l) == 1 ]] || die 'Single node required.'
slots=$(k get "$nodes" -o 'jsonpath={.status.allocatable.nvidia\.com/gpu}')
[[ ${slots:-0} -ge $n ]] || die "Only ${slots:-0} GPU slots available."
k create namespace gpu-lab --dry-run=client -o yaml | k apply -f -
[[ -z $(k get pods -n gpu-lab -l app=gpu-smoke -o name) ]] || die 'Previous smoke Pods exist; see cleanup in README.'
k create configmap gpu-smoke-source -n gpu-lab --from-file="$ROOT/cuda/" --dry-run=client -o yaml | k apply -f -
mkdir -p "$ROOT/validation"
for ((i=1;i<=n;i++)); do
cat <<EOF | k apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: gpu-smoke-$i
  namespace: gpu-lab
  labels:
    app: gpu-smoke
spec:
  restartPolicy: Never
  runtimeClassName: nvidia
  containers:
    - name: cuda
      image: $CUDA_IMAGE
      command: ["bash", "-lc"]
      args: ["nvcc -arch=native /source/$prog.cu -o /tmp/$prog && /tmp/$prog"]
      resources:
        limits:
          nvidia.com/gpu: 1
      volumeMounts:
        - name: source
          mountPath: /source
          readOnly: true
  volumes:
    - name: source
      configMap:
        name: gpu-smoke-source
EOF
done
for ((i=1;i<=n;i++)); do
  if ! k wait --for=jsonpath='{.status.phase}'=Succeeded "pod/gpu-smoke-$i" -n gpu-lab --timeout=600s; then
    k describe "pod/gpu-smoke-$i" -n gpu-lab
    k logs "gpu-smoke-$i" -n gpu-lab || true
    die 'CUDA smoke failed or timed out.'
  fi
  k logs "gpu-smoke-$i" -n gpu-lab | tee "$ROOT/validation/$prog-$n-$i.txt"
done
k get pods -n gpu-lab -l app=gpu-smoke -o json > "$ROOT/validation/$prog-$n-pods.json"
python3 - "$ROOT/validation/$prog-$n-pods.json" <<'PY'
import json, sys
from datetime import datetime
pods=json.load(open(sys.argv[1]))['items']
intervals=[]
for p in pods:
    t=p['status']['containerStatuses'][0]['state']['terminated']
    intervals.append(tuple(datetime.fromisoformat(t[k].replace('Z','+00:00')) for k in ('startedAt','finishedAt')))
overlap=(min(t[1] for t in intervals)-max(t[0] for t in intervals)).total_seconds()
print(f'Container execution overlap: {overlap:.1f}s')
if len(pods)>1 and overlap<=0:
    sys.exit('No observed overlap. Pre-pull image and repeat before claiming concurrent validation.')
print('PASS: CUDA completed. Container overlap does not prove simultaneous GPU kernels or MPS usage.')
PY
