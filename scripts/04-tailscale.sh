#!/usr/bin/env bash
# Tailscale for remote access. Open the printed login URL to authenticate.
set -euo pipefail

if ! command -v tailscale >/dev/null; then
  curl -fsSL https://tailscale.com/install.sh | sh
fi
tailscale up
tailscale ip -4
