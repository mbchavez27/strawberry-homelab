#!/usr/bin/env bash
# k3s (single server node) + NVIDIA device plugin + GPU smoke test. Run with sudo.
# Requires 03-docker-gpu.sh (NVIDIA Container Toolkit) and 04-tailscale.sh.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_USER="${SUDO_USER:-$USER}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
KUBECTL="/usr/local/bin/kubectl"

command -v nvidia-container-runtime >/dev/null \
  || { echo "nvidia-container-runtime missing: run 03-docker-gpu.sh first"; exit 1; }

# --- k3s config ---------------------------------------------------------------
mkdir -p /etc/rancher/k3s
{
  cat "$REPO_DIR/config/k3s/config.yaml"
  echo "tls-san:"
  echo "  - $(hostname)"
  if command -v tailscale >/dev/null && TS_IP="$(tailscale ip -4 2>/dev/null)"; then
    echo "  - $TS_IP"
  fi
} > /etc/rancher/k3s/config.yaml
# 644: no secrets in it, and k3s's kubectl reads it even when run as a regular user.
chmod 644 /etc/rancher/k3s/config.yaml

# --- Firewall (only if ufw is filtering) ------------------------------------
if ufw status | grep -q "Status: active"; then
  ufw allow in on tailscale0 to any port 6443 proto tcp comment 'k3s API via tailnet'
  ufw allow from 10.42.0.0/16 to any comment 'k3s pods'
  ufw allow from 10.43.0.0/16 to any comment 'k3s services'
fi

# --- Install / reconfigure k3s -----------------------------------------------
if ! command -v k3s >/dev/null; then
  curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL=stable sh -
else
  systemctl restart k3s
fi

echo "Waiting for node to be Ready..."
until "$KUBECTL" get nodes 2>/dev/null | grep -q " Ready"; do sleep 3; done
"$KUBECTL" get nodes -o wide

# k3s must have picked up the NVIDIA runtime for anything below to work.
grep -rqs nvidia /var/lib/rancher/k3s/agent/etc/containerd/ \
  || { echo "k3s containerd has no nvidia runtime; check 'journalctl -u k3s'"; exit 1; }

# --- kubeconfig for the regular user ----------------------------------------
install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "$TARGET_HOME/.kube"
install -m 600 -o "$TARGET_USER" -g "$TARGET_USER" /etc/rancher/k3s/k3s.yaml "$TARGET_HOME/.kube/config"
# k3s's kubectl ignores ~/.kube/config unless KUBECONFIG is set.
grep -qs 'KUBECONFIG=' "$TARGET_HOME/.bashrc" \
  || echo 'export KUBECONFIG="$HOME/.kube/config"' >> "$TARGET_HOME/.bashrc"

# --- NVIDIA device plugin ----------------------------------------------------
"$KUBECTL" apply -f "$REPO_DIR/k8s/system/nvidia-device-plugin.yaml"
"$KUBECTL" -n kube-system rollout status ds/nvidia-device-plugin-daemonset --timeout=300s

echo "Waiting for nvidia.com/gpu to be allocatable..."
for _ in $(seq 60); do
  GPUS="$("$KUBECTL" get nodes -o jsonpath='{.items[0].status.allocatable.nvidia\.com/gpu}')"
  [ -n "$GPUS" ] && [ "$GPUS" != "0" ] && break
  sleep 5
done
[ -n "${GPUS:-}" ] && [ "$GPUS" != "0" ] \
  || { echo "GPU not advertised; check 'kubectl -n kube-system logs ds/nvidia-device-plugin-daemonset'"; exit 1; }
echo "nvidia.com/gpu: $GPUS"

# --- Smoke test ---------------------------------------------------------------
"$KUBECTL" delete pod gpu-smoke-test --ignore-not-found
"$KUBECTL" apply -f "$REPO_DIR/k8s/tests/gpu-smoke-test.yaml"
"$KUBECTL" wait --for=jsonpath='{.status.phase}'=Succeeded pod/gpu-smoke-test --timeout=300s
"$KUBECTL" logs gpu-smoke-test
"$KUBECTL" delete pod gpu-smoke-test

echo "k3s + GPU setup done. kubeconfig: $TARGET_HOME/.kube/config"
