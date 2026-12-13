#!/usr/bin/env bash
# Docker Swarm by role. Needs docker group membership (no sudo), plus 03-docker-gpu.sh on GPU nodes
# and 04-tailscale.sh everywhere: swarm traffic goes over the tailnet.
#
#   ./scripts/05-swarm.sh [single]   first node: swarm manager (+ GPU label if it has a GPU). Today's laptop.
#   ./scripts/05-swarm.sh manager    same as single; name used for the future mini PC
#   SWARM_JOIN_TOKEN=<token> SWARM_MANAGER=<manager-tailscale-ip> ./scripts/05-swarm.sh join
#                                     join an existing swarm (token from 'docker swarm join-token -q worker|manager')
#
# Creates the shared overlay network "homelab" that every stack attaches to.
# See docs/runbooks/add-mini-pc-control-plane.md for the single -> mini PC manager move.
set -euo pipefail
ROLE="${1:-single}"

docker info >/dev/null 2>&1 || { echo "docker not reachable: run 03-docker-gpu.sh, then log out and back in"; exit 1; }
TS_IP="$(tailscale ip -4 2>/dev/null | head -1 || true)"
[ -n "$TS_IP" ] || { echo "no Tailscale IP: run 04-tailscale.sh first"; exit 1; }

HAS_GPU=0
if command -v nvidia-smi >/dev/null && nvidia-smi -L >/dev/null 2>&1; then
  HAS_GPU=1
  [ "$(docker info --format '{{.DefaultRuntime}}')" = nvidia ] \
    || { echo "GPU node but Docker's default runtime isn't nvidia: sudo ./scripts/03-docker-gpu.sh"; exit 1; }
fi

STATE="$(docker info --format '{{.Swarm.LocalNodeState}}')"
case "$ROLE" in
  single|manager)
    if [ "$STATE" != active ]; then
      # Output silenced: it prints the worker join token. The commands at the end fetch it on demand.
      docker swarm init --advertise-addr "$TS_IP" --listen-addr "$TS_IP:2377" >/dev/null
    fi
    if [ "$HAS_GPU" = 1 ]; then
      docker node update --label-add gpu=true "$(docker info --format '{{.Swarm.NodeID}}')"
    fi
    if ! docker network inspect homelab >/dev/null 2>&1; then
      # MTU 1200: VXLAN (50 bytes) inside Tailscale's 1280 MTU.
      docker network create --driver overlay --attachable --opt com.docker.network.driver.mtu=1200 homelab
    fi
    echo
    docker node ls
    echo
    echo "Join another node (tokens are secrets: keep them out of git and chat logs):"
    echo "  worker:  SWARM_JOIN_TOKEN=\$(docker swarm join-token -q worker)  SWARM_MANAGER=$TS_IP ./scripts/05-swarm.sh join"
    echo "  manager: SWARM_JOIN_TOKEN=\$(docker swarm join-token -q manager) SWARM_MANAGER=$TS_IP ./scripts/05-swarm.sh join"
    ;;
  join)
    : "${SWARM_JOIN_TOKEN:?set SWARM_JOIN_TOKEN}"
    : "${SWARM_MANAGER:?set SWARM_MANAGER=<manager tailscale ip>}"
    if [ "$STATE" != active ]; then
      docker swarm join --token "$SWARM_JOIN_TOKEN" --advertise-addr "$TS_IP" --listen-addr "$TS_IP:2377" "$SWARM_MANAGER:2377"
    fi
    echo "Joined. Node labels can only be set on a manager:"
    if [ "$HAS_GPU" = 1 ]; then echo "  docker node update --label-add gpu=true $(hostname)"; fi
    ;;
  *) echo "usage: $0 [single|manager|join]"; exit 1 ;;
esac
