# 2026-12-13: k3s → Docker Swarm + Portainer

- Goal: run the containers with Docker (Portainer-style UI) instead of Kubernetes, still as a cluster. Picked Docker Swarm + Portainer CE
  over Dokploy (lighter, no port grab on 80/443/3000) and removed k3s completely.
- New layout: `stacks/<name>/compose.yaml` for system (socket proxy), portainer, monitoring, homepage, frigate. `k8s/` and `config/k3s/` deleted.
- New scripts: `05-swarm.sh` (replaces `05-k3s.sh`), `deploy.sh` (stack deploy with hash-named configs), `swarm-gpu-smoke-test.sh`;
  `frigate-camera-secret.sh` now makes versioned docker secrets; `03-docker-gpu.sh` sets nvidia as Docker's default runtime.
- User ran (sudo): `nvidia-ctk runtime configure --runtime=docker --set-as-default`, `k3s-uninstall.sh`, `systemctl restart docker`.
- Swarm init on the Tailscale IP, node label `gpu=true`, overlay `homelab` (MTU 1200). GPU smoke test: nvidia-smi from a swarm job OK.
- Deployed all five stacks, all services 1/1. Checks: :80, :9443, :3000, :8971 return 200 over Tailscale (and :80 on the LAN IP);
  Prometheus targets prometheus, node-exporter, cadvisor, dcgm-exporter, frigate all up; Grafana lands on Homelab overview;
  Homepage statuses `running 1/1`; Frigate ONNX detector on GPU (158 MiB) + embeddings (444 MiB VRAM), cam1 still disabled.
- Grafana admin password is new (docker secret, printed once to the user). Frigate users kept (in `/srv/frigate/config/frigate.db`).
- RAM: available went from ~1.6 GiB (k3s + workloads) to ~3.1 GiB (swarm + same workloads). Per stack (working set): frigate ~2.2 GiB
  (~1.6 GiB anon, rest page cache), monitoring ~1.0 GiB (dcgm-exporter 430 MiB, grafana 310 MiB), homepage 160 MiB, portainer 70 MiB, socket proxy 27 MiB.
- Fix during deploy: cAdvisor sat at 188/192 MiB right after start; limit raised to 320M (settles ~60 MiB).
- Frigate paused afterwards (`replicas: 0`, everything kept) to free RAM until there are cameras: available RAM ~3.1 → ~4.9 GiB, GPU idle.
- Next: Portainer admin user (first visit, within 5 min of start or restart the service), cameras, faces.
