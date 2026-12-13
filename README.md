# strawberry-homelab

Single-node GPU homelab on an ASUS TUF laptop running Ubuntu Server 24.04 LTS.
Planned uses: family CCTV face recognition (GPU) and a research-team dashboard.
Containers run on **Docker Swarm**, managed from git with `scripts/deploy.sh` and watched in **Portainer**.
Built to scale out: a future mini PC joins the swarm as the manager and this laptop becomes a GPU worker (see [Scaling](#scaling-mini-pc-as-manager)).

## Node

| Item | Value |
|---|---|
| Hostname | `maxysstrawberry-gpu-cluster` |
| OS | Ubuntu Server 24.04.5 LTS, kernel 6.8.0-155-generic |
| GPU | NVIDIA GeForce RTX 3050 Mobile (GA107M), 4 GB VRAM |
| Driver | `nvidia-driver-620-server-open` (620.70.06, CUDA 13.5) |
| Network | Wi-Fi `wlp3s0` (DHCP on the Nova mesh, 192.168.5.0/24); Ethernet `eno1` as fallback |
| Remote access | SSH (key-only, password auth disabled) + Tailscale |
| Containers | Docker 29.10.1, default runtime `nvidia` (NVIDIA Container Toolkit 1.20.2, CDI) |
| Orchestration | Docker Swarm (single manager, advertises on the Tailscale IP), node label `gpu=true`, overlay network `homelab` (MTU 1200) |
| UI | Portainer CE 2.45.5 |

## Architecture

Current state. Dashed boxes are planned, not built yet.

```mermaid
flowchart LR
    mac["Mac<br/>(SSH key, browser)"]
    gh["GitHub<br/>strawberry-homelab"]

    subgraph tailnet["Tailscale tailnet"]
        direction LR
        ts(("100.x"))
    end

    subgraph lan["Home LAN: Nova mesh, 192.168.5.0/24"]
        subgraph srv["maxysstrawberry-gpu-cluster (swarm manager, label gpu=true): Ubuntu 24.04, ASUS TUF"]
            direction TB
            nic["wlp3s0 Wi-Fi (DHCP)<br/>eno1 Ethernet fallback"]
            sshd["sshd<br/>key-only"]
            tsd["tailscaled"]

            subgraph host["Host runtime"]
                driver["NVIDIA driver 620<br/>CUDA 13.5"]
                toolkit["NVIDIA Container Toolkit 1.20.2"]
                docker["Docker 29 + Swarm<br/>default runtime: nvidia"]
            end

            subgraph net["overlay network: homelab"]
                subgraph st_sys["stack: system"]
                    proxy["socket-proxy<br/>read-only Docker API"]
                end
                subgraph st_port["stack: portainer"]
                    portainer["Portainer CE<br/>:9443"]
                    agent["portainer agent (global)"]
                end
                subgraph st_hp["stack: homepage"]
                    homepage["Homepage<br/>:80"]
                end
                subgraph st_mon["stack: monitoring"]
                    grafana["Grafana<br/>:3000"]
                    prom["Prometheus<br/>7d / 4 GB"]
                    exp["node-exporter · cAdvisor<br/>dcgm-exporter (GPU)"]
                end
                subgraph st_fr["stack: frigate"]
                    cctv["Frigate 0.18.3 (CCTV + faces)<br/>:8971<br/>paused (replicas 0)"]
                end
                dash["Research dashboard"]:::planned
            end

            gpu[["RTX 3050 Mobile<br/>4 GB VRAM"]]
            lv[("/srv/frigate<br/>250 GB LV")]
        end
        cams["IP cameras"]:::planned
    end

    mac -- "SSH" --> ts --> tsd
    tsd --> sshd
    mac -- "browser :80 / :9443 / :3000 / :8971" --> ts
    tsd --> homepage
    tsd --> portainer
    tsd --> grafana
    tsd --> cctv
    cctv --> lv
    portainer --> agent --> docker
    homepage -- "service status" --> proxy
    prom -- "swarm service discovery" --> proxy
    proxy --> docker
    prom -- "scrape /api/metrics" --> cctv
    prom -- "scrape 30s" --> exp
    grafana --> prom
    exp -. "reads" .-> gpu
    homepage -. "link + status" .-> cctv
    homepage -. "link + status" .-> grafana
    homepage -. "link + status" .-> portainer
    mac -. "git push" .-> gh
    srv -. "git pull + deploy.sh" .-> gh

    driver --> gpu
    toolkit --> driver
    docker --> toolkit
    cctv -- "NVIDIA_VISIBLE_DEVICES=all" --> docker
    cams -. "RTSP" .-> cctv

    classDef planned stroke-dasharray: 5 5,color:#888
```

## How deploys work

Every service is a **stack** in [stacks/](stacks/): `stacks/<name>/compose.yaml` plus its config files. Git is the source of truth.

```bash
git pull
./scripts/deploy.sh all            # system, portainer, monitoring, homepage, frigate (in that order)
./scripts/deploy.sh homepage       # or one stack
```

- `deploy.sh` runs `docker stack deploy --prune` for each stack. Config files become swarm configs whose names carry a hash of the stack folder,
  so editing a file and redeploying rolls the service onto the new config. Old configs are cleaned up afterwards.
- All stacks share the external overlay network `homelab`. Services reach each other by `<stack>_<service>` (e.g. `http://frigate_frigate:5000`).
- Stacks show up in Portainer as external ("limited") stacks: inspect, logs, console, restart and scale work there, but edits belong in git.
- Secrets never go in git: they are docker secrets, created by hand (Grafana) or by a prompt script (cameras).
- **Adding a service:** new folder `stacks/<name>/compose.yaml`, attach it to the `homelab` network (`external: true`), add the name to `ALL` in
  `deploy.sh`, add a Homepage tile. For Prometheus, give the service `deploy.labels` `prometheus.scrape: "true"` and `prometheus.port: "<port>"`
  (optional `prometheus.path`).

**GPU convention:** Docker's default runtime is `nvidia` (set by `03-docker-gpu.sh`), so a GPU service needs only
`environment: {NVIDIA_VISIBLE_DEVICES: all}` (add `NVIDIA_DRIVER_CAPABILITIES: compute,utility,video` for NVDEC) and
`deploy.placement.constraints: [node.labels.gpu == true]`. All GPU containers share the whole GPU and its 4 GB VRAM.
`./scripts/swarm-gpu-smoke-test.sh` checks this end to end.

## Dashboards

### Homepage: start here

**http://100.111.95.48** (Tailscale) or **http://192.168.5.116** (home Wi-Fi). [Homepage](https://gethomepage.dev) is the landing page:
host CPU, RAM, disk and temperature, a tile for every service with its swarm status, and bookmarks.
A "CCTV" group has the Frigate tile (link to :8971, status, camera/event stats from its internal API). Services not deployed yet (MinIO, MLflow, AI platform) sit in a "Planned" group.

- Stack: [stacks/homepage/](stacks/homepage/). Image pinned to v2.9.1. Status comes from the read-only socket proxy in [stacks/system/](stacks/system/).
- **Adding a tile:** add a block to [stacks/homepage/config/services.yaml](stacks/homepage/config/services.yaml)
  (`href` with the Tailscale IP, `server: swarm`, `container: <stack>_<service>`), then `./scripts/deploy.sh homepage`.
- If you open it by a new hostname or IP, add that to `HOMEPAGE_ALLOWED_HOSTS` in `compose.yaml`; otherwise Homepage returns 400.

### Portainer: swarm UI

[Portainer CE](https://www.portainer.io) shows nodes, stacks, services, containers, logs, a container console, volumes, networks, configs and secrets.
It replaces Headlamp from the k3s days.

- URL: **https://100.111.95.48:9443** over Tailscale, or https://192.168.5.116:9443 on the home Wi-Fi (self-signed certificate: accept the warning).
- First start: create the admin user **within 5 minutes**, or Portainer locks setup; then `docker service update --force portainer_portainer` and try again.
- Stack: [stacks/portainer/](stacks/portainer/) (server on the manager, agent on every node).

### Grafana: monitoring (metrics, GPU, history, alerts)

- URL: `http://100.111.95.48:3000` over Tailscale, or `http://192.168.5.116:3000` on the home Wi-Fi. User `admin`.
- The password is the docker secret `grafana_admin_password`. Docker secrets can't be read back, so it's printed once when created (below);
  keep it in a password manager. Forgot it: `docker exec -it $(docker ps -qf name=monitoring_grafana) grafana cli admin reset-admin-password <new>`.
- After login you land on **Homelab overview** ([stacks/monitoring/dashboards/homelab-overview.json](stacks/monitoring/dashboards/homelab-overview.json)):
  GPU temp/util/VRAM/power, CPU/RAM/disk/temps/uptime, containers running/(re)started, stacks, nodes, targets down, plus temperature, GPU and
  per-stack CPU/RAM history.
- More in the Homelab folder: **NVIDIA DCGM Exporter Dashboard**, **Node Exporter Full**, **cAdvisor Docker Insights** (per container).
- Stack: [stacks/monitoring/](stacks/monitoring/):
  - Prometheus 3.16: keeps **7 days** (max 4 GB) in a named volume, scraping every 30 s. Targets are found through swarm service discovery
    ([prometheus.yml](stacks/monitoring/prometheus.yml)); any service with the `prometheus.*` deploy labels is scraped.
  - Grafana 13.3.2: data source and dashboards are provisioned from git. Alerts are set up in Grafana itself (no Alertmanager).
  - node-exporter (every node), cAdvisor (every node; per-container CPU/RAM, labelled by stack and service), NVIDIA dcgm-exporter 4.10.0 (GPU nodes).
  - Extra dashboards: drop a JSON file in `stacks/monitoring/dashboards/`, add a `configs:` entry and a mount in `compose.yaml`, redeploy.
- **Fresh swarm:** create the admin secret before the first deploy (password printed once, never in git):
  ```bash
  P="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)"; printf '%s' "$P" | docker secret create grafana_admin_password - && echo "Grafana admin password: $P"; unset P
  ```
- GPU metric names: dcgm-exporter 4.x uses unit-suffixed names (`DCGM_FI_DEV_GPU_TEMP_CELSIUS`, `..._FB_USED_BYTES`, `..._GPU_UTIL_RATIO`, `..._BOARD_POWER_WATTS`).
  Older dashboards and tutorials use the old names and show "No data". The vendored dashboard is already converted.
- The home dashboard is set in git (`GF_DASHBOARDS_DEFAULT_HOME_DASHBOARD_PATH`). Don't set a "Home dashboard" under Grafana's Preferences:
  a preference saved there overrides the git setting.
- Prometheus UI (not exposed): `docker run --rm -it --network homelab -p 127.0.0.1:9090:9090 alpine/socat tcp-listen:9090,fork,reuseaddr tcp:monitoring_prometheus:9090`
  then http://localhost:9090 on the node (or tunnel it over SSH).

## CCTV: Frigate (paused, no camera yet)

[Frigate](https://frigate.video) 0.18.3 NVR with GPU object detection (YOLOv9-s on the RTX 3050), NVDEC decoding and built-in **face recognition**.
**Open http://100.111.95.48:8971** (Tailscale) or http://192.168.5.116:8971 (home Wi-Fi), log in as `admin`.
Deployed from [stacks/frigate/](stacks/frigate/) with **cam1 switched off** (`enabled: false`) and placeholder camera secrets
until there is access to the cameras.

**Paused since 2026-12-13** (`replicas: 0` in `compose.yaml`) to free ~1.6 GiB RAM while there are no cameras. The stack, config, secrets and
`/srv/frigate` data are all kept. To turn it back on: set `replicas: 1` in [stacks/frigate/compose.yaml](stacks/frigate/compose.yaml), then
`./scripts/deploy.sh frigate`, and uncomment the Frigate `siteMonitor` + `widget` in
[stacks/homepage/config/services.yaml](stacks/homepage/config/services.yaml) (`./scripts/deploy.sh homepage`). Plan for its RAM: ~1.6 GiB idle plus page cache; consider raising the 2560M limit to 3G once cameras are on.

First admin password (printed once on first start; change it in the UI under Settings → Users). Users live in `/srv/frigate/config/frigate.db`,
so they survive redeploys:
```bash
docker service logs frigate_frigate 2>&1 | grep -A1 -B1 'Password:'
```

| Piece | Where |
|---|---|
| Recordings, clips, snapshots, face library | dedicated 250 GB LV at `/srv/frigate` ([scripts/06-frigate-storage.sh](scripts/06-frigate-storage.sh)), bind-mounted |
| Detection model | [scripts/07-frigate-model.sh](scripts/07-frigate-model.sh) → `/srv/frigate/config/model_cache/yolo.onnx` |
| Config | [stacks/frigate/config/config.yml](stacks/frigate/config/config.yml); git wins, copied in on every start |
| Camera credentials | docker secrets `frigate_rtsp_user_vN` / `frigate_rtsp_password_vN`, created by [scripts/frigate-camera-secret.sh](scripts/frigate-camera-secret.sh) (prompts; never in git), mounted as `/run/secrets/FRIGATE_RTSP_*` |
| UI | `http://<node-ip>:8971` (login) |
| Metrics | Prometheus scrapes `/api/metrics` on the internal port 5000 (overlay network only) |
| Retention | motion recordings 7 days, alerts/detections + snapshots 14 days |

Adding the cameras (once you have access):
```bash
./scripts/frigate-camera-secret.sh      # real RTSP user + password (new secret version)
# config/config.yml: CAM1_IP + MAIN_PATH/SUB_PATH for the brand, cam1 enabled: true, copy for cam2
./scripts/deploy.sh frigate             # picks up the config change and the newest secrets
```
Fresh install order: `sudo ./scripts/06-frigate-storage.sh`, `./scripts/07-frigate-model.sh`,
`./scripts/frigate-camera-secret.sh` (or `--placeholder`), `./scripts/deploy.sh frigate`.

## Status

- [x] Network (netplan, Wi-Fi)
- [x] SSH from Mac with key auth
- [x] Lid-closed operation, sleep targets masked
- [x] Wi-Fi power saving disabled (systemd unit)
- [x] NVIDIA driver
- [x] Docker with GPU access (default runtime nvidia)
- [x] Tailscale
- [x] Disable SSH password auth (key-only)
- [x] Docker Swarm (single manager on the Tailscale IP, label `gpu=true`, GPU verified in a swarm service)
- [x] Portainer swarm UI (`https://<node-ip>:9443`)
- [x] Homepage landing page (`http://<node-ip>`)
- [x] Monitoring: Prometheus + Grafana + node-exporter + cAdvisor + GPU exporter (`http://<node-ip>:3000`)
- [ ] Grafana alerts to a phone/chat contact point
- [x] Frigate deployed (GPU detector, 250 GB storage LV, UI :8971, Homepage tile, Prometheus scrape); paused until cameras
- [ ] CCTV cameras connected (waiting on camera access: brand/model, IPs, RTSP login)
- [ ] Face recognition enrolled (Face Library photos per family member)
- [ ] Research-team dashboard
- [ ] Mini PC as swarm manager, laptop as GPU worker ([runbook](docs/runbooks/add-mini-pc-control-plane.md) ready, mini PC not bought yet)
- [ ] Ansible for host setup + the mini PC move ([plan](docs/plans/ansible-mini-pc.md), not started)

## Layout

```
docs/       setup log, per-session logs (docs/sessions/), runbooks (docs/runbooks/), plans not built yet (docs/plans/)
config/     host config files as deployed (secrets replaced with placeholders)
stacks/     one folder per swarm stack: compose.yaml + its config files
scripts/    idempotent setup scripts, run in order; deploy.sh deploys stacks
```

## Rebuild from scratch

```bash
# after copying config/netplan and filling in Wi-Fi credentials on the node
sudo ./scripts/01-base.sh
sudo ./scripts/02-nvidia-driver.sh      # reboots
sudo ./scripts/03-docker-gpu.sh         # Docker + NVIDIA toolkit, default runtime nvidia; log out and back in
sudo ./scripts/04-tailscale.sh
./scripts/05-swarm.sh                   # swarm manager on the Tailscale IP, gpu=true label, homelab network
./scripts/swarm-gpu-smoke-test.sh       # nvidia-smi from a swarm service
sudo ./scripts/06-frigate-storage.sh    # 250 GB LV at /srv/frigate for CCTV
./scripts/07-frigate-model.sh           # YOLOv9 ONNX model for Frigate
# Grafana admin secret (command in "Grafana" above), then camera secrets:
./scripts/frigate-camera-secret.sh      # or --placeholder before camera access
./scripts/deploy.sh all
```

`05-swarm.sh` roles:

| Role | Machine | What it does |
|---|---|---|
| `single` (default) / `manager` | the laptop today / future mini PC | `docker swarm init` on the Tailscale IP, `gpu=true` label if the node has a GPU, creates the `homelab` network, prints join commands |
| `join` | any extra node | `docker swarm join` with `SWARM_JOIN_TOKEN` + `SWARM_MANAGER` (labels are then set from a manager) |

## Scaling: mini PC as manager

Not built yet. Runbook: [docs/runbooks/add-mini-pc-control-plane.md](docs/runbooks/add-mini-pc-control-plane.md).
Planned automation: [docs/plans/ansible-mini-pc.md](docs/plans/ansible-mini-pc.md) (Ansible from the Mac: one playbook builds a node, one does the move).
Unlike k3s, nothing is reinstalled: the mini PC joins as a manager, the laptop is demoted to a worker in place, and stateful services move with their data.

```mermaid
flowchart LR
    mac["Mac<br/>browser"]
    subgraph lan["Home LAN"]
        mini["Mini PC<br/>swarm manager<br/>Portainer · Prometheus · Grafana · Homepage"]:::planned
        laptop["ASUS TUF laptop<br/>swarm worker, label gpu=true<br/>Frigate · dcgm-exporter"]
        gpu[["RTX 3050 4 GB"]]
    end
    mac -- "Tailscale" --> mini
    laptop -- "joins via Tailscale IP + token" --> mini
    laptop --> gpu
    classDef planned stroke-dasharray: 5 5,color:#888
```

See [docs/setup-log.md](docs/setup-log.md) for the full walkthrough and the problems hit along the way,
and [docs/sessions/](docs/sessions/) for per-session logs.

## Scope

This repo is infrastructure only: scripts, configs, compose stacks, docs.
Application code lives in its own repos and is deployed here as container images.
