#!/usr/bin/env bash
# Docker + NVIDIA Container Toolkit (CDI). Run with sudo.
set -euo pipefail
TARGET_USER="${SUDO_USER:-$USER}"

if ! command -v docker >/dev/null; then
  curl -fsSL https://get.docker.com | sh
fi
usermod -aG docker "$TARGET_USER"

curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
echo 'deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://nvidia.github.io/libnvidia-container/stable/deb/$(ARCH) /' \
  > /etc/apt/sources.list.d/nvidia-container-toolkit.list

apt update
apt install -y nvidia-container-toolkit

# Default runtime nvidia: swarm services have no --gpus flag, so GPU containers get the GPU through
# this runtime + NVIDIA_VISIBLE_DEVICES=all (see stacks/frigate/compose.yaml).
nvidia-ctk runtime configure --runtime=docker --set-as-default
nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml
systemctl restart docker

docker run --rm --gpus all nvidia/cuda:12.4.0-base-ubuntu22.04 nvidia-smi
echo "Docker GPU setup done. Log out and back in for docker group membership."
