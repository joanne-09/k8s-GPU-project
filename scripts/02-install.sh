#!/usr/bin/env bash
source "$(dirname "$0")/common.sh"
require_systemd
bash "$ROOT/scripts/01-preflight.sh"
# Avoid silently changing an existing cluster or its installation flags.
command -v k3s >/dev/null && die 'Existing K3s found; inspect it manually before changing this cluster.'
sudo apt-get update
sudo apt-get install -y ca-certificates curl gnupg python3
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey -o "$work/nvidia.asc"
gpg --batch --dearmor --output "$work/nvidia.gpg" "$work/nvidia.asc"
sudo install -m 644 "$work/nvidia.gpg" /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list -o "$work/nvidia.list"
sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' "$work/nvidia.list" | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list >/dev/null
sudo apt-get update
sudo apt-get install -y \
  "nvidia-container-toolkit=$TOOLKIT_VERSION" \
  "nvidia-container-toolkit-base=$TOOLKIT_VERSION" \
  "libnvidia-container-tools=$TOOLKIT_VERSION" \
  "libnvidia-container1=$TOOLKIT_VERSION"
command -v nvidia-container-runtime
# Explicit legacy mode matches device-plugin envvar injection, including WSL.
sudo nvidia-ctk config --in-place --set nvidia-container-runtime.mode=legacy
# K3s discovers the runtime itself; do not edit /etc/containerd/config.toml.
curl -fsSL https://get.k3s.io -o "$work/install-k3s.sh"
sha256sum "$work/install-k3s.sh" | tee "$ROOT/validation/k3s-installer.sha256"
sudo env INSTALL_K3S_VERSION="$K3S_VERSION" sh "$work/install-k3s.sh" server \
  --disable traefik --disable servicelb --write-kubeconfig-mode 600
# The node object may not exist yet right after K3s starts.
for i in {1..60}; do
  [[ -n $(k get nodes -o name 2>/dev/null) ]] && break
  sleep 3
done
k wait --for=condition=Ready node --all --timeout=180s
sudo grep -n nvidia /var/lib/rancher/k3s/agent/etc/containerd/config.toml
k get runtimeclass nvidia
# Install Helm through the K3s Helm controller; no separate Helm CLI needed.
k apply -f "$ROOT/manifests/plugin-helmchart.yaml"
echo 'Installer submitted plugin chart. Next: bash scripts/03-mode.sh exclusive'
