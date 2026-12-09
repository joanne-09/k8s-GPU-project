#!/usr/bin/env bash
source "$(dirname "$0")/common.sh"
mkdir -p "$ROOT/validation"
sudo k3s ctr images pull "$CUDA_IMAGE"
sudo k3s ctr run --rm \
  --runc-binary /usr/bin/nvidia-container-runtime \
  --env NVIDIA_VISIBLE_DEVICES=all \
  --env NVIDIA_DRIVER_CAPABILITIES=compute,utility \
  --mount "type=bind,src=$ROOT/cuda,dst=/source,options=rbind:ro" \
  "$CUDA_IMAGE" "gpu-container-smoke-$$" \
  bash -lc 'nvcc -arch=native /source/smoke.cu -o /tmp/smoke && /tmp/smoke' \
  | tee "$ROOT/validation/container-smoke.txt"
