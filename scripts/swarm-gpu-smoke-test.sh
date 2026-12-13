#!/usr/bin/env bash
# Check that a swarm service lands on a GPU node (label gpu=true) and sees the GPU. No sudo needed.
#   ./scripts/swarm-gpu-smoke-test.sh
set -euo pipefail
NAME=gpu-smoke-test
docker service rm "$NAME" >/dev/null 2>&1 || true
docker service create --name "$NAME" --mode replicated-job --detach=false --quiet \
  --constraint 'node.labels.gpu == true' -e NVIDIA_VISIBLE_DEVICES=all \
  nvidia/cuda:12.4.0-base-ubuntu22.04 nvidia-smi
docker service logs --raw "$NAME"
docker service rm "$NAME" >/dev/null
