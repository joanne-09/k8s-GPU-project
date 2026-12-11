#!/usr/bin/env bash
source "$(dirname "$0")/common.sh"
mkdir -p "$ROOT/validation"
exec > >(tee "$ROOT/validation/preflight.txt") 2>&1
date -Is
cat /etc/os-release
uname -a
id
df -h /
free -h
[[ $(uname -m) == x86_64 ]] || die 'Only x86_64 is covered.'
source /etc/os-release
[[ $ID == ubuntu ]] || die 'These scripts target Ubuntu.'
require_systemd
command -v nvidia-smi >/dev/null || die 'GPU driver not visible; do not install Linux display drivers in WSL.'
nvidia-smi
sudo true
if is_wsl; then
  echo 'WSL detected: CUDA/time-slicing feasibility only. MPS blocked by these scripts.'
fi
echo 'PREFLIGHT PASS (does not prove container or Kubernetes GPU support).'
