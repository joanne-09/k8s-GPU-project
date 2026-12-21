#!/usr/bin/env bash
cd ~/Desktop/k8s-GPU-project || exit 1
OUTDIR=results/fault-isolation
mkdir -p "$OUTDIR"
exec > >(tee "$OUTDIR/session.log") 2>&1
k() { sudo k3s kubectl "$@"; }
SLOG=/run/nvidia/mps/nvidia.com/gpu/log/server.log
REPEATS=${REPEATS:-3}

echo "===== preconditions $(date -Is)"
git log --oneline -1
sudo -n true || { echo "STOP: run sudo -v and the keepalive loop first"; exit 1; }
[[ -f cuda/fault.cu ]] || { echo "STOP: cuda/fault.cu missing"; exit 1; }
apps=$(nvidia-smi --query-compute-apps=pid,process_name --format=csv,noheader)
[[ -z $apps ]] || { echo "STOP: GPU busy: $apps"; exit 1; }
if pgrep -a nvidia-cuda-mps; then echo "STOP: MPS process present"; exit 1; fi
others=$(k get pods -A --no-headers | grep -vE '^(kube-system|nvidia-device-plugin) ')
[[ -z $others ]] || { echo "STOP: other pods present: $others"; exit 1; }

clear_smoke() { k delete pods -n gpu-lab -l app=gpu-smoke --wait=true >/dev/null 2>&1 || true; }

run_once() {
  local mode=$1 rep=$2 d="$OUTDIR/$mode-r$2" off=0 since
  mkdir -p "$d"
  if [[ $mode == mps ]]; then off=$(sudo bash -c "[[ -f $SLOG ]] && stat -c %s $SLOG || echo 0"); fi
  since=$(date '+%Y-%m-%d %H:%M:%S')
  echo "--- $mode repeat $rep $(date -Is)"
  bash scripts/04-smoke.sh 2 fault > "$d/smoke.txt" 2>&1
  echo "smoke exit=$?" >> "$d/smoke.txt"
  tail -n 3 "$d/smoke.txt"
  for i in 1 2; do k logs "gpu-smoke-$i" -n gpu-lab > "$d/pod-$i.log" 2>&1; done
  k get pods -n gpu-lab -l app=gpu-smoke -o wide > "$d/pods.txt" 2>&1
  sudo journalctl -k --since "$since" --no-pager 2>/dev/null | grep -i xid > "$d/xid.txt" || true
  if [[ $mode == mps ]]; then sudo tail -c "+$((off + 1))" "$SLOG" > "$d/server-log.txt" 2>/dev/null || true; fi
  clear_smoke
  grep -hE '^(FAULTER|FAULT|NEIGHBOR)' "$d"/pod-*.log
  echo "xid lines: $(grep -c '' "$d/xid.txt")"
  if [[ $mode == mps ]]; then
    if bash scripts/07-mps-verify.sh 2 > "$d/recover.txt" 2>&1; then
      echo "MPS recovery: PASS" | tee -a "$d/recover.txt"
    else
      echo "MPS recovery: FAIL, restarting MPS daemon" | tee -a "$d/recover.txt"
      clear_smoke
      bash scripts/03-mode.sh mps >> "$d/recover.txt" 2>&1
    fi
    clear_smoke
  fi
}

for mode in time-slicing mps; do
  bash scripts/03-mode.sh "$mode"
  for ((r=1; r<=REPEATS; r++)); do run_once "$mode" "$r"; done
done
bash scripts/03-mode.sh exclusive

echo "===== SUMMARY"
python3 - <<'PY'
import csv, glob, os
from datetime import datetime, timedelta

def ts(line):
    return datetime.fromisoformat(line.split()[2].replace('Z', '+00:00'))

def first(lines, prefix):
    for line in lines:
        if line.startswith(prefix):
            return line
    return ''

def read(path):
    try:
        return [l.rstrip() for l in open(path, errors='replace')]
    except OSError:
        return []

rows = []
for d in sorted(glob.glob('results/fault-isolation/*-r[0-9]*')):
    mode, rep = os.path.basename(d).rsplit('-r', 1)
    f, n = read(d + '/pod-1.log'), read(d + '/pod-2.log')
    fault = first(f, 'FAULT injected')
    nstart = first(n, 'NEIGHBOR start')
    nend = first(n, 'NEIGHBOR ok') or first(n, 'NEIGHBOR error')
    valid = 'no'
    if fault and nstart and nend and ts(nstart) < ts(fault) and ts(nend) >= ts(fault) - timedelta(seconds=2):
        valid = 'yes'
    if fault:
        rows.append([mode, rep, 1, 'faulter', 'fault injected', fault.split(' ', 3)[3] + ' at ' + fault.split()[2], valid, d])
    else:
        rows.append([mode, rep, 1, 'faulter', 'no result', (f[-1] if f else 'empty log')[:200], valid, d])
    if nend.startswith('NEIGHBOR ok'):
        rows.append([mode, rep, 2, 'neighbor', 'completed', nend.split()[3] + ' until ' + nend.split()[2], valid, d])
    elif nend:
        rows.append([mode, rep, 2, 'neighbor', 'error', nend.split(' ', 3)[3] + ' at ' + nend.split()[2], valid, d])
    else:
        rows.append([mode, rep, 2, 'neighbor', 'no result', (n[-1] if n else 'empty log')[:200], valid, d])

out = 'results/fault-isolation-4080s.csv'
with open(out, 'w', newline='') as fh:
    w = csv.writer(fh)
    w.writerow(['mechanism', 'repeat', 'pod', 'role', 'outcome', 'detail', 'fault_inside_neighbor_window', 'raw_dir'])
    w.writerows(rows)
for r in rows:
    print(' | '.join(str(x) for x in r[:7]))
print('wrote', out)
PY
for d in "$OUTDIR"/mps-r*; do echo "$d: $(tail -n 1 "$d/recover.txt" 2>/dev/null)"; done
echo "===== ALL DONE $(date -Is)"
