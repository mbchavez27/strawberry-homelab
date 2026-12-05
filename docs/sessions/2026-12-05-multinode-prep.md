# Session log: 2026-12-05 — prepare for a mini PC control plane

## Goal

Later, a mini PC becomes the k3s server and this laptop a GPU-only agent. It isn't bought yet, so this session only
makes the move a one-script-per-machine job. No migration was done.

## Repo changes

- `config/k3s/config.yaml` replaced by role parts: `common.yaml`, `gpu.yaml`, `gpu-agent-taint.yaml`.
- `scripts/05-k3s.sh` takes a role: `single` (default, current), `server`, `gpu-agent`. The agent role refuses to run while
  a k3s server is still installed, and the server role prints the join command (token shown on screen only).
- `scripts/k3s-gpu-smoke-test.sh`: device plugin rollout, GPU allocatable check, nvidia-smi pod. No sudo.
- `k8s/system/kustomization.yaml`: adds `nodeSelector: gpu=true` to the vendored device plugin.
- `k8s/tests/gpu-smoke-test.yaml`: nodeSelector + toleration, the template for GPU workloads.
- `docs/runbooks/add-mini-pc-control-plane.md`: step-by-step move, rollback, gotchas.

## Live changes (no sudo)

```bash
kubectl label node maxysstrawberry-gpu-cluster gpu=true
kubectl apply -k k8s/system            # device plugin pod recreated with the nodeSelector
./scripts/k3s-gpu-smoke-test.sh        # nvidia.com/gpu: 1, nvidia-smi OK ✅
```

Undo: `kubectl label node maxysstrawberry-gpu-cluster gpu-` and `kubectl apply -f k8s/system/nvidia-device-plugin.yaml`
(the plain apply leaves the nodeSelector in place; delete and re-create the DaemonSet to drop it).

## Not tested

- `05-k3s.sh server` and `05-k3s.sh gpu-agent`: only `bash -n` and review. First real run on mini-PC day.
