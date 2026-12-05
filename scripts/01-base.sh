#!/usr/bin/env bash
# Base server setup: updates, SSH, lid/sleep handling, Wi-Fi power saving.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

apt update && apt upgrade -y
apt install -y openssh-server iw
systemctl enable --now ssh

# Keep running with the lid closed
sed -i 's/^#\?HandleLidSwitch=.*/HandleLidSwitch=ignore/; s/^#\?HandleLidSwitchExternalPower=.*/HandleLidSwitchExternalPower=ignore/' /etc/systemd/logind.conf
systemctl restart systemd-logind
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target

# Wi-Fi power saving off, persistent
install -m 644 "$REPO_DIR/config/systemd/wifi-powersave-off.service" /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now wifi-powersave-off

echo "Base setup done."
