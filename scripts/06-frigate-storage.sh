#!/usr/bin/env bash
# Dedicated LVM volume for Frigate (CCTV) at /srv/frigate. Run with sudo.
#
# Ubuntu's installer gave / only 100 GB of the 477 GB NVMe; the rest of ubuntu-vg is unallocated.
# Recordings get their own LV so a full recordings disk can never fill the OS disk.
# Lives outside Docker's own directories, so it survives Docker reinstalls; Frigate bind-mounts it.
#
#   sudo ./scripts/06-frigate-storage.sh            # 250G
#   sudo SIZE=300G ./scripts/06-frigate-storage.sh
set -euo pipefail
VG="${VG:-ubuntu-vg}"
LV="${LV:-frigate}"
SIZE="${SIZE:-250G}"
MNT="${MNT:-/srv/frigate}"
TARGET_USER="${SUDO_USER:-$USER}"
DEV="/dev/$VG/$LV"

if ! lvs "$VG/$LV" >/dev/null 2>&1; then
  echo "Creating LV $VG/$LV ($SIZE). Free in $VG before:"; vgs --noheadings -o vg_free "$VG"
  lvcreate -y -L "$SIZE" -n "$LV" "$VG"
fi

if ! blkid "$DEV" >/dev/null 2>&1; then
  mkfs.ext4 -L frigate -m 0 "$DEV"   # -m 0: no root-reserved blocks, it's a data disk
fi

mkdir -p "$MNT"
UUID="$(blkid -s UUID -o value "$DEV")"
if ! grep -q "UUID=$UUID" /etc/fstab; then
  echo "UUID=$UUID  $MNT  ext4  defaults,noatime,nofail  0  2" >> /etc/fstab
  systemctl daemon-reload
fi
mountpoint -q "$MNT" || mount "$MNT"

# config/ = Frigate DB + model cache; media/ = recordings, clips, snapshots, face library.
install -d -m 755 "$MNT/config" "$MNT/config/model_cache" "$MNT/media"
# Let the regular user drop model files into model_cache (Frigate itself runs as root in the container).
chown -R "$TARGET_USER:$TARGET_USER" "$MNT/config/model_cache"

df -h "$MNT"
echo "Frigate storage ready at $MNT. Unallocated left in $VG:"; vgs --noheadings -o vg_free "$VG"
