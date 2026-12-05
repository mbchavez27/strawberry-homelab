#!/usr/bin/env bash
# k3s by role. Run with sudo.
#
#   sudo ./scripts/05-k3s.sh [single]   one node: control plane + GPU (today's laptop setup)
#   sudo ./scripts/05-k3s.sh server     control plane only (future mini PC, no GPU needed)
#   sudo K3S_URL=https://<server-tailscale-ip>:6443 K3S_TOKEN=<token> \
#        ./scripts/05-k3s.sh gpu-agent  GPU worker joining a server (laptop after the mini PC)
#
# GPU roles require 03-docker-gpu.sh (NVIDIA Container Toolkit). All roles expect 04-tailscale.sh.
# See docs/runbooks/add-mini-pc-control-plane.md for the single -> server + gpu-agent move.
set -euo pipefail
ROLE="${1:-single}"
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CFG="$REPO_DIR/config/k3s"
TARGET_USER="${SUDO_USER:-$USER}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
KUBECTL="/usr/local/bin/kubectl"
LAN_CIDR="${LAN_CIDR:-192.168.5.0/24}"

case "$ROLE" in
  single)    PARTS=(common.yaml gpu.yaml);                 GPU=1; SERVER=1 ;;
  server)    PARTS=(common.yaml);                          GPU=0; SERVER=1 ;;
  gpu-agent) PARTS=(gpu.yaml gpu-agent-taint.yaml);        GPU=1; SERVER=0
             : "${K3S_URL:?set K3S_URL=https://<server-tailscale-ip>:6443}"
             : "${K3S_TOKEN:?set K3S_TOKEN (printed by '05-k3s.sh server')}" ;;
  *) echo "usage: $0 [single|server|gpu-agent]"; exit 1 ;;
esac
echo "k3s role: $ROLE"

if [ "$GPU" = 1 ]; then
  command -v nvidia-container-runtime >/dev/null \
    || { echo "nvidia-container-runtime missing: run 03-docker-gpu.sh first"; exit 1; }
fi

# --- k3s config ---------------------------------------------------------------
mkdir -p /etc/rancher/k3s
{
  for p in "${PARTS[@]}"; do cat "$CFG/$p"; echo; done
  if [ "$SERVER" = 1 ]; then
    echo "tls-san:"
    echo "  - $(hostname)"
    if command -v tailscale >/dev/null && TS_IP="$(tailscale ip -4 2>/dev/null)"; then
      echo "  - $TS_IP"
    fi
  fi
} > /etc/rancher/k3s/config.yaml
# 644: no secrets in it (the join token is passed via env, not this file),
# and k3s's kubectl reads it even when run as a regular user.
chmod 644 /etc/rancher/k3s/config.yaml

# --- Firewall (only if ufw is filtering) ------------------------------------
if ufw status 2>/dev/null | grep -q "Status: active"; then
  ufw allow from 10.42.0.0/16 to any comment 'k3s pods'
  ufw allow from 10.43.0.0/16 to any comment 'k3s services'
  ufw allow from "$LAN_CIDR" to any port 8472 proto udp comment 'k3s flannel vxlan'
  ufw allow from "$LAN_CIDR" to any port 10250 proto tcp comment 'k3s kubelet'
  if [ "$SERVER" = 1 ]; then
    ufw allow in on tailscale0 to any port 6443 proto tcp comment 'k3s API via tailnet'
    ufw allow from "$LAN_CIDR" to any port 6443 proto tcp comment 'k3s API via LAN'
  fi
fi

# --- Install / reconfigure k3s -----------------------------------------------
if [ "$SERVER" = 1 ]; then
  SERVICE=k3s
  if ! command -v k3s >/dev/null; then
    curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL=stable sh -
  else
    systemctl restart k3s
  fi
else
  SERVICE=k3s-agent
  if [ ! -f /etc/systemd/system/k3s-agent.service ]; then
    if [ -f /etc/systemd/system/k3s.service ]; then
      echo "This node still runs a k3s server. Uninstall it first: sudo /usr/local/bin/k3s-uninstall.sh"; exit 1
    fi
    curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL=stable INSTALL_K3S_EXEC=agent \
      K3S_URL="$K3S_URL" K3S_TOKEN="$K3S_TOKEN" sh -
  else
    systemctl restart k3s-agent
  fi
fi

if [ "$GPU" = 1 ]; then
  # k3s must have picked up the NVIDIA runtime for GPU pods to work.
  for _ in $(seq 20); do
    grep -rqs nvidia /var/lib/rancher/k3s/agent/etc/containerd/ && break
    sleep 3
  done
  grep -rqs nvidia /var/lib/rancher/k3s/agent/etc/containerd/ \
    || { echo "k3s containerd has no nvidia runtime; check 'journalctl -u $SERVICE'"; exit 1; }
fi

if [ "$SERVER" = 0 ]; then
  systemctl is-active --quiet k3s-agent || { echo "k3s-agent not running; check 'journalctl -u k3s-agent'"; exit 1; }
  echo "GPU agent joined. On the server: kubectl get nodes -L gpu, then ./scripts/k3s-gpu-smoke-test.sh"
  exit 0
fi

# --- Server-only from here ----------------------------------------------------
echo "Waiting for node to be Ready..."
until "$KUBECTL" get nodes 2>/dev/null | grep -q " Ready"; do sleep 3; done
"$KUBECTL" get nodes -o wide -L gpu

# kubeconfig for the regular user
install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "$TARGET_HOME/.kube"
install -m 600 -o "$TARGET_USER" -g "$TARGET_USER" /etc/rancher/k3s/k3s.yaml "$TARGET_HOME/.kube/config"
# k3s's kubectl ignores ~/.kube/config unless KUBECONFIG is set.
grep -qs 'KUBECONFIG=' "$TARGET_HOME/.bashrc" \
  || echo 'export KUBECONFIG="$HOME/.kube/config"' >> "$TARGET_HOME/.bashrc"

# NVIDIA device plugin (runs only on nodes labelled gpu=true)
"$KUBECTL" apply -k "$REPO_DIR/k8s/system"

if [ "$GPU" = 1 ]; then
  # node-label in config only applies at first registration; make sure it's there.
  "$KUBECTL" label node "$(hostname)" gpu=true --overwrite
  sudo -u "$TARGET_USER" KUBECONFIG="$TARGET_HOME/.kube/config" "$REPO_DIR/scripts/k3s-gpu-smoke-test.sh"
else
  echo
  echo "Server ready. Join the GPU laptop with (keep the token secret, never commit it):"
  echo "  sudo /usr/local/bin/k3s-uninstall.sh   # on the laptop, if it still runs a k3s server"
  echo "  sudo K3S_URL=https://${TS_IP:-<this-node-tailscale-ip>}:6443 \\"
  echo "       K3S_TOKEN=$(cat /var/lib/rancher/k3s/server/node-token) \\"
  echo "       ./scripts/05-k3s.sh gpu-agent"
  echo "Then here: ./scripts/k3s-gpu-smoke-test.sh"
fi

echo "k3s ($ROLE) setup done. kubeconfig: $TARGET_HOME/.kube/config"
