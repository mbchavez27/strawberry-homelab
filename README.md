# strawberry-homelab

Single-node GPU homelab on an ASUS TUF laptop running Ubuntu Server 24.04 LTS.
Planned uses: family CCTV face recognition (GPU) and a research-team dashboard, on k3s.
Built to scale out: a future mini PC becomes the control plane and this laptop a GPU-only worker (see [Scaling](#scaling-mini-pc-as-control-plane)).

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
| Kubernetes | k3s v1.37.3+k3s1 (single node, containerd 2.3.7, default runtime `nvidia`), NVIDIA device plugin v0.20.2, GPU time-sliced into 4 shares (`nvidia.com/gpu: 4`, shared 4 GB VRAM) |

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
        subgraph srv["maxysstrawberry-gpu-cluster (label gpu=true): Ubuntu 24.04, ASUS TUF"]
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
                    dp["nvidia-device-plugin<br/>nodeSelector gpu=true<br/>nvidia.com/gpu: 1"]
                    core["coredns · metrics-server<br/>local-path-provisioner"]
                end
                subgraph hp["homepage ns"]
                    homepage["Homepage landing page<br/>LoadBalancer :80"]
                end
                subgraph hl["headlamp ns"]
                    headlamp["Headlamp dashboard<br/>LoadBalancer :4466"]
                end
                subgraph mon["monitoring ns"]
                    grafana["Grafana<br/>LoadBalancer :3000"]
                    prom["Prometheus<br/>7d / 4 GB, 5Gi PVC"]
                    exp["node-exporter · kube-state-metrics<br/>dcgm-exporter (GPU)"]
                end
                subgraph fr["frigate ns"]
                    cctv["Frigate 0.18.3 (CCTV + faces)<br/>LoadBalancer :8971<br/>camera off until access"]
                end
                dash["Research dashboard"]:::planned
            end

            gpu[["RTX 3050 Mobile<br/>4 GB VRAM"]]
            lv[("/srv/frigate<br/>250 GB LV")]
        end
        cams["IP cameras"]:::planned
    end

    mac -- "SSH / kubectl" --> ts --> tsd
    tsd --> sshd
    tsd --> api
    mac -- "browser :80 / :4466 / :3000 / :8971" --> ts
    tsd --> homepage
    tsd --> headlamp
    tsd --> grafana
    tsd --> cctv
    cctv --> lv
    prom -- "scrape /api/metrics" --> cctv
    homepage -. "link + status" .-> cctv
    grafana --> prom
    prom -- "scrape 30s" --> exp
    exp -. "reads (no GPU request)" .-> gpu
    homepage -. "link + status" .-> grafana
    homepage -. "link + status" .-> headlamp
    homepage -- "read-only SA" --> api
    headlamp -- "your token" --> api
    mac -. "git push" .-> gh
    srv -. "git pull" .-> gh

    driver --> gpu
    toolkit --> driver
    docker --> toolkit
    ctrd --> toolkit
    dp --> ctrd
    cctv -- "nvidia.com/gpu (1 of 4 shares)" --> dp
    cams -. "RTSP" .-> cctv

    classDef planned stroke-dasharray: 5 5,color:#888
```

## Dashboards

### Homepage: start here

**http://100.111.95.48** (Tailscale) or **http://192.168.5.116** (home Wi-Fi). [Homepage](https://gethomepage.dev) is the landing page:
live cluster/node CPU and memory, a tile for every service with its pod status, and bookmarks.
A "CCTV" group has the Frigate tile (link to :8971, pod status, camera/event stats from its internal API). Services not deployed yet (MinIO, MLflow, AI platform) sit in a "Planned" group.

- Manifests: [k8s/apps/homepage/](k8s/apps/homepage/). Image pinned to v2.9.1, with read-only cluster access.
- **Adding a service:** add a block to [k8s/apps/homepage/config/services.yaml](k8s/apps/homepage/config/services.yaml)
  (`href` with the Tailscale IP, plus `namespace` and `app` for live status), then `kubectl apply -k k8s/apps/homepage`.
  The ConfigMap is hash-named, so the pod restarts with the new config automatically.
- If you open it by a new hostname or IP, add that to `HOMEPAGE_ALLOWED_HOSTS` in `deployment.yaml`; otherwise Homepage returns 400.

### Headlamp: Kubernetes dashboard

[Headlamp](https://headlamp.dev) (kubernetes-sigs) shows nodes, pods, configs, logs and CPU/memory. The old Kubernetes Dashboard is archived.

- URL: `http://100.111.95.48:4466` over Tailscale, or `http://192.168.5.116:4466` on the home Wi-Fi.
- Login token (full cluster-admin, so treat it like a password; it's never in git):
  ```bash
  kubectl -n headlamp get secret headlamp-admin-token -o jsonpath='{.data.token}' | base64 -d; echo
  ```
- Manifests: [k8s/apps/headlamp/](k8s/apps/headlamp/), applied with `kubectl apply -k k8s/apps/headlamp`. It's a k3s `HelmChart`, chart pinned to 0.46.0.

### Grafana: monitoring (metrics, GPU, history, alerts)

- URL: `http://100.111.95.48:3000` over Tailscale, or `http://192.168.5.116:3000` on the home Wi-Fi. User `admin`; password:
  ```bash
  kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
  ```
- After login you land on **Homelab overview** (`k8s/apps/monitoring/dashboards/homelab-overview.json`): GPU temp/util/VRAM/power,
  CPU/RAM/disk/temps/uptime, pods running/not running/restarts, nodes, targets down, plus temperature, GPU and per-namespace CPU/RAM history.
- More under ☰ → Dashboards: **NVIDIA DCGM Exporter Dashboard** (GPU %, VRAM, temperature, power, clocks), **Node Exporter / Nodes**
  (CPU, RAM, disk, network, temperatures), **Kubernetes / Compute Resources / ...** (per namespace and per pod), plus ~20 more built-in ones.
- Stack: [k8s/apps/monitoring/](k8s/apps/monitoring/), applied with `kubectl apply -k k8s/apps/monitoring`:
  - kube-prometheus-stack 94.5.0: Prometheus, Grafana, node-exporter, kube-state-metrics. Alertmanager is off; alerts are set up in Grafana itself.
  - NVIDIA dcgm-exporter 4.10.0: GPU nodes only. It does **not** request `nvidia.com/gpu`, so the GPU stays free for workloads.
  - Prometheus keeps **7 days** (max 4 GB) on a 5 Gi local-path volume, scraping every 30 s. It picks up any ServiceMonitor in the cluster.
  - Extra dashboards: drop a JSON file in `k8s/apps/monitoring/dashboards/`, add it to `kustomization.yaml`, re-apply.
- **Fresh cluster:** create the admin Secret before the first apply (password is generated, never in git):
  ```bash
  kubectl create namespace monitoring
  kubectl -n monitoring create secret generic grafana-admin --from-literal=admin-user=admin \
    --from-literal=admin-password="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)"
  ```
- **Measured RAM (first hour):** ~1.4 GiB for the whole stack (Prometheus ~500 MiB, Grafana with its 2 sidecars ~500 MiB, dcgm-exporter ~400 MiB,
  the rest ~60 MiB). That's above the ~0.7–1 GiB estimate; trimming options are in the session log.
- GPU metric names: dcgm-exporter 4.x uses unit-suffixed names (`DCGM_FI_DEV_GPU_TEMP_CELSIUS`, `..._FB_USED_BYTES`, `..._GPU_UTIL_RATIO`, `..._BOARD_POWER_WATTS`).
  Older dashboards and tutorials use the old names and show "No data". The vendored dashboard is already converted.
- The home dashboard is set in git (`grafana.ini` → `default_home_dashboard_path` in `kube-prometheus-stack.yaml`), so a rebuild gets it automatically.
  Don't set a "Home dashboard" under Grafana's Preferences: a preference saved there overrides the git setting.
- Prometheus UI (not exposed): `kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090` → http://localhost:9090.

## CCTV: Frigate (running, no camera yet)

[Frigate](https://frigate.video) 0.18.3 NVR with GPU object detection (YOLOv9-s on the RTX 3050), NVDEC decoding and built-in **face recognition**.
**Open http://100.111.95.48:8971** (Tailscale) or http://192.168.5.116:8971 (home Wi-Fi), log in as `admin`.
Deployed from [k8s/apps/frigate/](k8s/apps/frigate/) with **cam1 switched off** (`enabled: false`) and a placeholder
`frigate-cameras` Secret until there is access to the cameras. Measured idle: detector 10 ms/inference on the GPU (158 MiB VRAM),
pod ~1.5 GiB RAM (mostly the face-recognition models), node ~1.9 GiB available.

First admin password (printed once on first start; change it in the UI under Settings → Users):
```bash
kubectl -n frigate logs deploy/frigate | grep -A1 -B1 'Password:'
```

| Piece | Where |
|---|---|
| Recordings, clips, snapshots, face library | dedicated 250 GB LV at `/srv/frigate` ([scripts/06-frigate-storage.sh](scripts/06-frigate-storage.sh)), outside k3s dirs |
| Detection model | [scripts/07-frigate-model.sh](scripts/07-frigate-model.sh) → `/srv/frigate/config/model_cache/yolo.onnx` |
| Config | [k8s/apps/frigate/config/config.yml](k8s/apps/frigate/config/config.yml); git wins, copied in on every start |
| Camera credentials | Secret `frigate/frigate-cameras`, created by [scripts/frigate-camera-secret.sh](scripts/frigate-camera-secret.sh) (prompts; never in git) |
| UI | `http://<node-ip>:8971` (login; first admin password is in the pod logs) |
| Metrics | ServiceMonitor → Prometheus (`/api/metrics` on the internal port 5000) |
| Retention | motion recordings 7 days, alerts/detections + snapshots 14 days |

Adding the cameras (once you have access):
```bash
./scripts/frigate-camera-secret.sh      # real RTSP user + password (replaces the placeholder)
# config/config.yml: CAM1_IP + MAIN_PATH/SUB_PATH for the brand, cam1 enabled: true, copy for cam2
kubectl apply -k k8s/apps/frigate        # config change rolls the pod; also picks up the new Secret
```
Fresh install order: `sudo ./scripts/06-frigate-storage.sh`, `./scripts/07-frigate-model.sh`,
`./scripts/frigate-camera-secret.sh`, `kubectl apply -k k8s/apps/frigate`.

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
- [x] GPU node labelled `gpu=true`, device plugin limited to GPU nodes (multi-node ready)
- [x] Headlamp dashboard (`http://<node-ip>:4466`)
- [x] Homepage landing page (`http://<node-ip>`)
- [x] Monitoring: Prometheus + Grafana + GPU exporter (`http://<node-ip>:3000`)
- [ ] Grafana alerts to a phone/chat contact point
- [x] GPU time-slicing (4 shares) so Frigate, tests and future AI apps can share the GPU
- [x] Frigate deployed (GPU detector, 250 GB storage LV, UI :8971, Homepage tile, Prometheus scrape)
- [ ] CCTV cameras connected (waiting on camera access: brand/model, IPs, RTSP login)
- [ ] Face recognition enrolled (Face Library photos per family member)
- [ ] Research-team dashboard
- [ ] Mini PC as control plane, laptop as GPU-only agent ([runbook](docs/runbooks/add-mini-pc-control-plane.md) ready, mini PC not bought yet)

## Layout

```
docs/       setup log, per-session logs (docs/sessions/), step-by-step runbooks (docs/runbooks/)
config/     config files as deployed (secrets replaced with placeholders); k3s config split by role
k8s/        Kubernetes manifests (system/ add-ons, apps/ workloads, tests/ smoke tests)
scripts/    idempotent setup scripts, run in order (05-k3s.sh takes a role)
```

## Rebuild from scratch

```bash
# after copying config/netplan and filling in Wi-Fi credentials on the node
sudo ./scripts/01-base.sh
sudo ./scripts/02-nvidia-driver.sh      # reboots
sudo ./scripts/03-docker-gpu.sh
sudo ./scripts/04-tailscale.sh
sudo ./scripts/05-k3s.sh               # role "single": k3s + NVIDIA device plugin + GPU smoke test
sudo ./scripts/06-frigate-storage.sh   # 250 GB LV at /srv/frigate for CCTV
./scripts/07-frigate-model.sh          # YOLOv9 ONNX model for Frigate (Docker, no sudo)
./scripts/frigate-camera-secret.sh     # camera RTSP login -> Secret frigate/frigate-cameras (prompts)
```

`05-k3s.sh` roles (k3s config = the listed parts of `config/k3s/` concatenated into `/etc/rancher/k3s/config.yaml`):

| Role | Machine | Config parts | Notes |
|---|---|---|---|
| `single` (default) | the laptop today | `common` + `gpu` | control plane + GPU, no taint |
| `server` | future mini PC | `common` | control plane only; prints the join command |
| `gpu-agent` | the laptop after the move | `gpu` + `gpu-agent-taint` | needs `K3S_URL` + `K3S_TOKEN`; only GPU pods scheduled |

`./scripts/k3s-gpu-smoke-test.sh` (no sudo) re-checks GPU scheduling at any time.

**GPU workload convention:** every GPU pod gets `nodeSelector: {gpu: "true"}`, the `nvidia.com/gpu` toleration and
`limits: {nvidia.com/gpu: 1}`. Copy the block from [k8s/tests/gpu-smoke-test.yaml](k8s/tests/gpu-smoke-test.yaml).

## Scaling: mini PC as control plane

Not built yet. Everything needed is in the repo, so on mini-PC day it's one script per machine:
[docs/runbooks/add-mini-pc-control-plane.md](docs/runbooks/add-mini-pc-control-plane.md).

```mermaid
flowchart LR
    mac["Mac<br/>kubectl"]
    subgraph lan["Home LAN"]
        mini["Mini PC<br/>k3s server (control plane)<br/>coredns · storage · dashboard"]:::planned
        laptop["ASUS TUF laptop<br/>k3s agent, label gpu=true<br/>taint nvidia.com/gpu:NoSchedule<br/>device plugin · CCTV face recognition"]
        gpu[["RTX 3050 4 GB"]]
    end
    mac -- "Tailscale :6443" --> mini
    laptop -- "joins via Tailscale IP + token" --> mini
    laptop --> gpu
    classDef planned stroke-dasharray: 5 5,color:#888
```

The laptop is reinstalled as an agent (k3s can't demote a server in place), so keep every workload in `k8s/` and
persistent data off the GPU node.

See [docs/setup-log.md](docs/setup-log.md) for the full walkthrough and the problems hit along the way,
and [docs/sessions/](docs/sessions/) for per-session logs.

## Scope

This repo is infrastructure only: scripts, configs, k8s manifests, compose files, docs.
Application code lives in its own repos and is deployed here as container images.
