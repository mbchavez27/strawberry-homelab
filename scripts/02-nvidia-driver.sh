#!/usr/bin/env bash
# Install the headless NVIDIA driver and reboot. Verify afterwards with: nvidia-smi
# If Secure Boot is on, complete "Enroll MOK" on the laptop screen during reboot.
set -euo pipefail
DRIVER="${DRIVER:-nvidia-driver-620-server-open}"

lspci | grep -i nvidia
ubuntu-drivers devices 2>/dev/null | grep recommended || true

apt install -y "$DRIVER"
echo "Rebooting in 5s..."
sleep 5
reboot
