#!/usr/bin/env bash
# Checks that a GPU node advertises nvidia.com/gpu, then runs nvidia-smi in a pod.
# Run on the k3s server as the regular user (no sudo). Safe to re-run.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"

kubectl -n kube-system rollout status ds/nvidia-device-plugin-daemonset --timeout=300s

echo "Waiting for a gpu=true node to advertise nvidia.com/gpu..."
GPUS=""
for _ in $(seq 60); do
  GPUS="$(kubectl get nodes -l gpu=true -o jsonpath='{.items[*].status.allocatable.nvidia\.com/gpu}')"
  [ -n "$GPUS" ] && [ "$GPUS" != "0" ] && break
  sleep 5
done
[ -n "$GPUS" ] && [ "$GPUS" != "0" ] \
  || { echo "No GPU advertised. Check: kubectl get nodes -L gpu; kubectl -n kube-system logs ds/nvidia-device-plugin-daemonset"; exit 1; }
echo "nvidia.com/gpu: $GPUS"

kubectl delete pod gpu-smoke-test --ignore-not-found
kubectl apply -f "$REPO_DIR/k8s/tests/gpu-smoke-test.yaml"
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/gpu-smoke-test --timeout=300s
kubectl logs gpu-smoke-test
kubectl delete pod gpu-smoke-test
echo "GPU smoke test passed."
