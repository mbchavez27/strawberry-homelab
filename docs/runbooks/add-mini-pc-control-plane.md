# Runbook: mini PC as control plane, laptop as GPU-only agent

**Status:** prepared 2026-12-05, not run yet (no mini PC). The `server` and `gpu-agent` roles of
`scripts/05-k3s.sh` have only been checked with `bash -n` and by reading the script. The first real run
happens here; log it in `docs/sessions/`.

## Target

| Node | k3s role | Config parts (`config/k3s/`) | Runs |
|---|---|---|---|
| Mini PC | `server` (control plane) | `common.yaml` + tls-san | API server, coredns, metrics-server, storage, non-GPU apps (dashboard) |
| Laptop `maxysstrawberry-gpu-cluster` | `gpu-agent` | `gpu.yaml` + `gpu-agent-taint.yaml` | Only pods that tolerate `nvidia.com/gpu` (device plugin, CCTV face recognition) |

k3s can't turn a server into an agent in place, so the laptop is **uninstalled and rejoined**.
`k3s-uninstall.sh` deletes `/var/lib/rancher/k3s`, which includes all cluster state and local-path volumes.

## Before you start

- [ ] Everything running on the cluster is in `k8s/` (or deployed by Flux from this repo). Anything applied by hand is lost.
- [ ] Optional: export Grafana dashboards/alert rules you made in the UI (Prometheus history is lost; it's only 7 days anyway).
- [ ] Back up local-path volume data from the laptop if any workload stores data:
      `sudo tar czf ~/k3s-storage-backup.tgz -C /var/lib/rancher/k3s storage`
- [ ] Decide where persistent data (CCTV recordings) will live: the mini PC's disk or NFS, **not** the GPU laptop.

## 1. Prepare the mini PC

1. Install Ubuntu Server 24.04 LTS. Use Ethernet, and give it a DHCP reservation on the Nova mesh.
2. Clone this repo, then:
   ```bash
   sudo ./scripts/01-base.sh        # the lid/Wi-Fi bits are harmless on a mini PC
   sudo ./scripts/04-tailscale.sh   # note its 100.x IP: tailscale ip -4
   ```
   Skip `02-nvidia-driver.sh` and `03-docker-gpu.sh` (no GPU). Install the SSH key and copy `config/ssh/10-hardening.conf` the same way as on the laptop.

## 2. Install the k3s server on the mini PC

```bash
sudo ./scripts/05-k3s.sh server
```

At the end it prints the join command, including the token (from `/var/lib/rancher/k3s/server/node-token`).
**The token is a secret: don't paste it into the repo, issues or chat logs.**

## 3. Move the laptop over

On the laptop:

```bash
sudo /usr/local/bin/k3s-uninstall.sh
sudo K3S_URL=https://<mini-pc-tailscale-ip>:6443 K3S_TOKEN=<token> ./scripts/05-k3s.sh gpu-agent
```

Docker, the NVIDIA driver and the Container Toolkit are untouched. Also remove the old `~/.kube/config` on the laptop
(and the `KUBECONFIG` line in `~/.bashrc` if you won't run kubectl there).

## 4. Verify and redeploy (on the mini PC)

```bash
kubectl get nodes -L gpu                 # laptop Ready, gpu=true
kubectl describe node maxysstrawberry-gpu-cluster | grep Taints   # nvidia.com/gpu=present:NoSchedule
./scripts/k3s-gpu-smoke-test.sh          # nvidia-smi from a pod on the laptop
kubectl apply -k k8s/apps/headlamp       # dashboard (lands on the mini PC: no GPU toleration)
kubectl apply -k k8s/apps/homepage       # landing page; first update the IPs (below)
# monitoring: recreate the grafana-admin Secret first (README "Grafana"), then:
kubectl apply -k k8s/apps/monitoring     # Prometheus/Grafana land on the mini PC; dcgm-exporter on the laptop (gpu=true + toleration)
kubectl apply -k k8s/...                 # re-apply other workloads (or bootstrap Flux)
```

Restore any backed-up volume data into the new storage location.

## 5. Mac

Homepage: replace `100.111.95.48` / `192.168.5.116` with the mini PC's IPs in `k8s/apps/homepage/config/services.yaml`
and in `HOMEPAGE_ALLOWED_HOSTS` (`deployment.yaml`), then re-apply.

The dashboard moves to `http://<mini-pc-ip>:4466`, with a new token (the cluster is new). Copy `~/.kube/config` from the mini PC and change `server:` to `https://<mini-pc-tailscale-ip>:6443`.

## 6. Repo updates after the move

- README: Node table (two nodes), architecture diagram (replace the current one with the target diagram), Status checkbox.
- `docs/setup-log.md` + a session log for the day.

## Gotchas

- **Frigate stays on the laptop** (it needs the GPU; nodeSelector gpu=true + toleration). Its data at `/srv/frigate` is on its own LV,
  outside `/var/lib/rancher`, so `k3s-uninstall.sh` doesn't touch recordings or the face library. Recreate the `frigate-cameras`
  Secret on the new cluster (`./scripts/frigate-camera-secret.sh`) before `kubectl apply -k k8s/apps/frigate`.

- `node-label` / `node-taint` in the k3s config apply **only at first registration**. To change them later, use
  `kubectl label` / `kubectl taint`, not the config file.
- Agents join via the server's **Tailscale IP**, which stays stable even if DHCP changes. Pod-to-pod traffic (flannel vxlan, UDP 8472)
  goes over the LAN, between the nodes' LAN IPs. Both machines must be on the same LAN, or set `flannel-iface: tailscale0` on both.
- Every GPU workload needs `nodeSelector: {gpu: "true"}` **and** the `nvidia.com/gpu` toleration. Copy the block from
  `k8s/tests/gpu-smoke-test.yaml`. Without the toleration, the pod will sit in Pending once the taint exists.
- If ufw is enabled on either node, `05-k3s.sh` opens 8472/udp and 10250/tcp from `LAN_CIDR` (default `192.168.5.0/24`),
  plus 6443 on the server.
- Rollback: on the laptop, `sudo /usr/local/bin/k3s-agent-uninstall.sh && sudo ./scripts/05-k3s.sh single`.
