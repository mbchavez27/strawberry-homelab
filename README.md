# strawberry-homelab

Single-node GPU homelab on an ASUS TUF laptop running Ubuntu Server 24.04 LTS.
Planned uses: family CCTV face recognition (GPU), a research-team dashboard, and a Kubernetes (k3s) cluster later.

## Node

| Item | Value |
|---|---|
| Hostname | `maxysstrawberry-gpu-cluster` |
| OS | Ubuntu Server 24.04.5 LTS, kernel 6.8.0-155-generic |
| GPU | NVIDIA GeForce RTX 3050 Mobile (GA107M), 4 GB VRAM |
| Driver | `nvidia-driver-620-server-open` (620.70.06, CUDA 13.5) |
| Network | Wi-Fi `wlp3s0` (DHCP on the Nova mesh, 192.168.5.0/24); Ethernet `eno1` as fallback |
| Remote access | SSH (key-only, password auth disabled) + Tailscale |
| Containers | Docker + NVIDIA Container Toolkit 1.20.2 (CDI) |
| Kubernetes | k3s v1.37.3+k3s1 (single node, containerd 2.3.7, default runtime `nvidia`), NVIDIA device plugin v0.20.2 |

## Architecture

Current state. Dashed boxes are planned, not built yet.

```mermaid
flowchart LR
    mac["Mac<br/>(SSH key, kubectl)"]
    gh["GitHub<br/>strawberry-homelab"]

    subgraph tailnet["Tailscale tailnet"]
        direction LR
        ts(("100.x"))
    end

    subgraph lan["Home LAN: Nova mesh, 192.168.5.0/24"]
        subgraph srv["maxysstrawberry-gpu-cluster: Ubuntu 24.04, ASUS TUF"]
            direction TB
            nic["wlp3s0 Wi-Fi (DHCP)<br/>eno1 Ethernet fallback"]
            sshd["sshd<br/>key-only"]
            tsd["tailscaled"]

            subgraph host["Host runtime"]
                driver["NVIDIA driver 620<br/>CUDA 13.5"]
                toolkit["NVIDIA Container Toolkit 1.20.2"]
                docker["Docker<br/>(--gpus / CDI)"]
            end

            subgraph k3s["k3s v1.37.3 (single node)"]
                api["API server :6443"]
                ctrd["containerd 2.3.7<br/>default runtime: nvidia"]
                subgraph sys["kube-system"]
                    dp["nvidia-device-plugin<br/>nvidia.com/gpu: 1"]
                    core["coredns · metrics-server<br/>local-path-provisioner"]
                end
                cctv["CCTV face recognition"]:::planned
                dash["Research dashboard"]:::planned
            end

            gpu[["RTX 3050 Mobile<br/>4 GB VRAM"]]
        end
        cams["IP cameras"]:::planned
    end

    mac -- "SSH / kubectl" --> ts --> tsd
    tsd --> sshd
    tsd --> api
    mac -. "git push" .-> gh
    srv -. "git pull" .-> gh

    driver --> gpu
    toolkit --> driver
    docker --> toolkit
    ctrd --> toolkit
    dp --> ctrd
    cctv -. "nvidia.com/gpu" .-> dp
    cams -. "RTSP" .-> cctv

    classDef planned stroke-dasharray: 5 5,color:#888
```

## Status

- [x] Network (netplan, Wi-Fi)
- [x] SSH from Mac with key auth
- [x] Lid-closed operation, sleep targets masked
- [x] Wi-Fi power saving disabled (systemd unit)
- [x] NVIDIA driver
- [x] Docker with GPU access
- [x] Tailscale
- [x] Disable SSH password auth (key-only)
- [x] k3s + NVIDIA device plugin (GPU verified in a pod)
- [ ] CCTV face recognition service
- [ ] Research-team dashboard

## Layout

```
docs/       setup log, troubleshooting notes, per-session logs (docs/sessions/)
config/     config files as deployed (secrets replaced with placeholders)
k8s/        Kubernetes manifests (system/ add-ons, tests/ smoke tests)
scripts/    idempotent setup scripts, run in order
```

## Rebuild from scratch

```bash
# after copying config/netplan and filling in Wi-Fi credentials on the node
sudo ./scripts/01-base.sh
sudo ./scripts/02-nvidia-driver.sh      # reboots
sudo ./scripts/03-docker-gpu.sh
sudo ./scripts/04-tailscale.sh
sudo ./scripts/05-k3s.sh               # k3s + NVIDIA device plugin + GPU smoke test
```

See [docs/setup-log.md](docs/setup-log.md) for the full walkthrough and the problems hit along the way,
and [docs/sessions/](docs/sessions/) for per-session logs.

## Scope

This repo is infrastructure only: scripts, configs, k8s manifests, compose files, docs.
Application code lives in its own repos and is deployed here as container images.
