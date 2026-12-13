#!/usr/bin/env bash
# Save the cameras' RTSP login as docker secrets for Frigate. Run on a swarm manager.
# Prompts for user + password; the password is not echoed and never lands in shell history or git.
#
#   ./scripts/frigate-camera-secret.sh                 # real login
#   ./scripts/frigate-camera-secret.sh --placeholder   # dummy values so Frigate can start before camera access
#
# Docker secrets can't be changed, so each run creates a new version (frigate_rtsp_user_vN,
# frigate_rtsp_password_vN). ./scripts/deploy.sh frigate picks the newest and removes older ones.
# Frigate reads them as {FRIGATE_RTSP_USER} / {FRIGATE_RTSP_PASSWORD} in stacks/frigate/config/config.yml.
set -euo pipefail

if [ "${1:-}" = --placeholder ]; then
  U=placeholder; P=placeholder
else
  read -rp 'Camera RTSP user: ' U
  read -rsp 'Camera RTSP password: ' P; echo
  read -rsp 'Repeat password: ' P2; echo
  [ -n "$U" ] && [ -n "$P" ] || { echo "user and password must not be empty" >&2; exit 1; }
  [ "$P" = "$P2" ] || { echo "passwords do not match" >&2; exit 1; }
fi

LAST="$(docker secret ls --format '{{.Name}}' | sed -nE 's/^frigate_rtsp_user_v([0-9]+)$/\1/p' | sort -n | tail -1)"
N=$(( ${LAST:-0} + 1 ))
printf '%s' "$U" | docker secret create "frigate_rtsp_user_v$N" - >/dev/null
printf '%s' "$P" | docker secret create "frigate_rtsp_password_v$N" - >/dev/null
unset U P P2
echo "Saved as frigate_rtsp_user_v$N / frigate_rtsp_password_v$N. Apply with: ./scripts/deploy.sh frigate"
