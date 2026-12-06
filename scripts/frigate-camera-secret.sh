#!/usr/bin/env bash
# Create (or replace) the Secret frigate/frigate-cameras holding the cameras' RTSP login.
# Prompts for user + password; the password is not echoed and never lands in shell history or git.
#
#   ./scripts/frigate-camera-secret.sh
#
# Frigate reads these as {FRIGATE_RTSP_USER} / {FRIGATE_RTSP_PASSWORD} in k8s/apps/frigate/config/config.yml.
# Restart Frigate after changing them: kubectl -n frigate rollout restart deploy/frigate
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"

read -rp 'Camera RTSP user: ' U
read -rsp 'Camera RTSP password: ' P; echo
read -rsp 'Repeat password: ' P2; echo
[ -n "$U" ] && [ -n "$P" ] || { echo "user and password must not be empty" >&2; exit 1; }
[ "$P" = "$P2" ] || { echo "passwords do not match" >&2; exit 1; }

kubectl get namespace frigate >/dev/null 2>&1 || kubectl create namespace frigate
kubectl -n frigate create secret generic frigate-cameras \
  --from-literal=FRIGATE_RTSP_USER="$U" --from-literal=FRIGATE_RTSP_PASSWORD="$P" \
  --dry-run=client -o yaml | kubectl apply -f -
unset U P P2
echo "Secret frigate/frigate-cameras saved."
