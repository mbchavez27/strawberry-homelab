# Setup log

Initial build: 2026-12-06.

## 1. Network

Fresh Ubuntu Server install had no network (`Temporary failure resolving 'archive.ubuntu.com'`).

- `ip link` showed the real interfaces: Wi-Fi `wlp3s0`, Ethernet `eno1`.
- Wrote `/etc/netplan/50-cloud-init.yaml` (see `config/netplan/50-cloud-init.example.yaml`), set it to mode `600`, ran `sudo netplan apply`.
- Forcing `auth: key-management: psk` was needed to associate with the Nova mesh.

**Gotchas**

- `A dependency job for netplan-wpa-<iface>.service failed` = wrong interface name in the yaml.
- `Permissions ... are too open` warning: `sudo chmod 600 /etc/netplan/*.yaml`.
- `NO-CARRIER` = interface up but not associated (wrong SSID/password/auth mode).

## 2. SSH

- `sudo systemctl enable --now ssh` (note: `--now`, two dashes).
- Mac key: `ssh-keygen -t ed25519` then `ssh-copy-id mbchavezz@<server-ip>`.

**Gotchas**

- The home network is double-NATed: the PLDT modem Wi-Fi is `192.168.1.0/24`, the Nova mesh is `192.168.5.0/24`. The Mac must be on the Nova network (or use Tailscale) to reach the server.
- Ghostty terminal: set `export TERM=xterm-256color` in the server's `~/.bashrc`.
- Paste multi-line blocks one command at a time; long pastes got mangled.

## 3. Run as a server with the lid closed

- `HandleLidSwitch=ignore` and `HandleLidSwitchExternalPower=ignore` in `/etc/systemd/logind.conf`.
- `sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target`
- Wi-Fi power saving off via `config/systemd/wifi-powersave-off.service` (needs `iw`).

## 4. NVIDIA driver

- `ubuntu-drivers devices` recommended `nvidia-driver-620-open`; installed the headless server variant `nvidia-driver-620-server-open`, rebooted, verified with `nvidia-smi`.
- Kernel was updated to 6.8.0-155 and rebooted before installing the driver.

## 5. Docker + GPU

- Docker via `get.docker.com`, user added to `docker` group.
- NVIDIA Container Toolkit from NVIDIA's apt repo, then:
  - `sudo nvidia-ctk runtime configure --runtime=docker`
  - `sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml`
- Test: `docker run --rm --gpus all nvidia/cuda:12.4.0-base-ubuntu22.04 nvidia-smi`

**Gotchas**

- `failed to discover GPU vendor from CDI: no known GPU vendor found` = toolkit not installed / no CDI spec. Install the toolkit and generate the spec.
- `nvidia-cdi-refresh` (installed with the toolkit) regenerates the CDI spec after driver updates.
- The `WARN ... not found` lines from `cdi generate` (imex, fabricmanager, vulkan layers) are harmless on a laptop GPU.

## 6. Tailscale

- `curl -fsSL https://tailscale.com/install.sh | sh` then `sudo tailscale up`.
- Mac joins the same tailnet; SSH via the `100.x` address from anywhere.

## 7. SSH hardening

- Deployed `config/ssh/10-hardening.conf` to `/etc/ssh/sshd_config.d/`: password auth, keyboard-interactive and root login off.
- `sudo sshd -t` before `sudo systemctl restart ssh`; kept an existing session open while testing.
- Verified: `ssh -o PubkeyAuthentication=no ...` → `Permission denied (publickey)`.

**Gotchas**

- sshd keeps the **first** value it reads, and drop-ins load in lexical order. Ubuntu's `50-cloud-init.conf` sets `PasswordAuthentication yes`, so a `99-*` file would be silently ignored. Name the hardening file `10-*`.
- Only the Mac's key is in `authorized_keys`; losing it means console access to recover.

## 8. k3s + GPU

- `sudo ./scripts/05-k3s.sh`: single-server k3s from the `stable` channel (v1.37.3+k3s1 at time of writing),
  config from `config/k3s/` (Traefik disabled, `default-runtime: nvidia`, tls-san = hostname + Tailscale IP; split by role since §9).
- Applies the NVIDIA device plugin (`k8s/system/nvidia-device-plugin.yaml`, vendored v0.20.2), waits for
  `nvidia.com/gpu: 1` on the node, then runs `k8s/tests/gpu-smoke-test.yaml` (`nvidia-smi` in a pod).
- kubeconfig is copied to `~/.kube/config`. From the Mac: copy it and change `server:` to `https://<tailscale-ip>:6443`.

**Gotchas**

- k3s runs its own containerd; Docker's NVIDIA config doesn't apply. k3s only registers the `nvidia` runtime if
  `nvidia-container-runtime` exists when k3s starts, so install the toolkit (03) first, or `systemctl restart k3s` after.
- The device plugin needs NVML inside its container, so it must run under the nvidia runtime; that's why it's the default.
- Swap (4 GB `/swap.img`) left on; the node went Ready without complaint.
- k3s's `kubectl` ignores `~/.kube/config` unless `KUBECONFIG` is set; the script exports it in `~/.bashrc`.
  It also reads `/etc/rancher/k3s/config.yaml`, so that file is 0644 (no secrets in it) to avoid permission warnings.
- k3s auto-creates RuntimeClasses (`nvidia`, `nvidia-experimental`, wasm ones); not needed since nvidia is the default.
- If ufw is active, the script allows 6443 on `tailscale0` and the pod/service CIDRs (10.42/16, 10.43/16).

## 9. Multi-node prep (mini PC later)

- `config/k3s/` split by role: `common.yaml` (server), `gpu.yaml` (nvidia runtime + `gpu=true` label), `gpu-agent-taint.yaml`.
- `05-k3s.sh [single|server|gpu-agent]`; `single` reproduces today's setup. GPU check moved to `scripts/k3s-gpu-smoke-test.sh`.
- Device plugin applied with `kubectl apply -k k8s/system` (kustomize patch adds `nodeSelector: gpu=true`; vendored file unmodified).
- Live: node labelled `gpu=true`, plugin re-applied, smoke test passed. The live `/etc/rancher/k3s/config.yaml` is still the
  pre-split one (no `node-label`), which is equivalent since the label was set with kubectl.
- Runbook for the move: `docs/runbooks/add-mini-pc-control-plane.md` (`server` / `gpu-agent` roles not run yet).

## 10. Headlamp dashboard

- `kubectl apply -k k8s/apps/headlamp`: k3s `HelmChart` (chart 0.46.0) + `headlamp-admin` ServiceAccount bound to cluster-admin,
  with a token Secret that Kubernetes fills in.
- Service type `LoadBalancer` port 4466: k3s servicelb binds it on every node IP, so it works on both the LAN and Tailscale.
- The chart's own pod ServiceAccount gets no ClusterRoleBinding (`clusterRoleBinding.create: false`); users log in with their token.

**Gotchas**

- The first `helm-install-headlamp` attempt timed out fetching the repo index (`context deadline exceeded`). The job retried by itself and succeeded.
  Pod egress tested fine right after, so it was transient. If it repeats, check `kubectl -n kube-system logs job/helm-install-headlamp`.

## 11. Homepage landing page

- `kubectl apply -k k8s/apps/homepage`: plain manifests (Namespace, read-only ClusterRole, Deployment v2.9.1, LoadBalancer :80 → 3000),
  with config files fed in by a kustomize `configMapGenerator`.
- Widgets: kubernetes (cluster + node CPU/mem via metrics-server) and datetime. Services: Headlamp (live pod status), plus Grafana / MinIO /
  MLflow / AI platform as "Planned".

**Gotchas**

- Homepage validates the Host header against `HOMEPAGE_ALLOWED_HOSTS` and returns 400 otherwise. The kubelet readiness probe sends the
  **pod IP** as Host, so the pod never went Ready. Fix: probe `httpHeaders: Host: localhost:3000`.
- No NVIDIA GPU widget in Homepage; GPU utilisation comes with Grafana + the DCGM exporter.

## 12. Monitoring: Prometheus + Grafana + GPU exporter

- Grafana admin Secret created by hand first (random password, never in git), then `kubectl apply -k k8s/apps/monitoring`:
  kube-prometheus-stack 94.5.0 + dcgm-exporter 4.10.0 as k3s `HelmChart`s, plus the NVIDIA GPU dashboard as a sidecar-loaded ConfigMap.
- Grafana on LoadBalancer :3000. Prometheus 7d / 4 GB on a 5 Gi local-path PVC, 30 s scrape. Alertmanager off.
- k3s: controller-manager/scheduler/proxy/etcd scrape targets disabled (they live inside the k3s process). All remaining targets are up.

**Gotchas**

- dcgm-exporter 4.x (`schema: dcgm/v1`) renamed metrics with unit suffixes and ratios: `GPU_TEMP` → `GPU_TEMP_CELSIUS`,
  `POWER_USAGE` → `BOARD_POWER_WATTS`, `GPU_UTIL` (0–100) → `GPU_UTIL_RATIO` (0–1), `FB_USED` (MiB) → `FB_USED_BYTES`, `SM_CLOCK` (MHz) → `SM_CLOCK_HERTZ`.
  Grafana.com dashboard 12239 uses the old names, so all its panels were empty. Rewrote its queries (converting back to the old units).
- GeForce GPUs don't support DCGM profiling metrics (`Profiling is not supported`), so the tensor-core panel became "VRAM used %".
- dcgm-exporter must not request `nvidia.com/gpu`, or it would take the only GPU slot. It gets access through the nvidia default runtime
  plus `NVIDIA_VISIBLE_DEVICES=all`.
- The `helm-install-dcgm-exporter` job hung on `helm repo update` once and restarted; the second try worked (same as Headlamp).
- Real RAM ~1.4 GiB, not the estimated 0.7–1 GiB.

## 13. CCTV prep: GPU time-slicing, Frigate storage and model

- Device plugin time-slicing (`k8s/system/nvidia-device-plugin-config.yaml`, mounted through the kustomize patch): `nvidia.com/gpu: 4`. Smoke test passes.
- Disk: the NVMe is 477 GB but `/` is a 100 GB LV; ~374 GB of `ubuntu-vg` is unallocated. `scripts/06-frigate-storage.sh` makes a 250 GB LV at `/srv/frigate`.
- `scripts/07-frigate-model.sh`: YOLOv9-s 320 ONNX export (Frigate 0.18.3 docs procedure, now in `docs/data/object_detectors_models.yaml`).
  The log shows `RuntimeError: No Adapter To Version $17 for Resize`, but it's harmless: the exporter falls back and reports `export success`.
- `k8s/apps/frigate/` written, not applied (needs camera details).

**Gotchas**

- Frigate 0.18.3 disables go2rtc's `${VAR}` expansion in stream sources; use Frigate's `{FRIGATE_*}` substitution for RTSP credentials.
- NVDEC needs `NVIDIA_DRIVER_CAPABILITIES` to include `video`; set explicitly on the Frigate container.

## 14. Frigate deployed (camera off)

- User ran `06-frigate-storage.sh` (246 GB ext4 at `/srv/frigate`) and `07-frigate-model.sh` (`yolov9-s-320.onnx` + `yolo.onnx` symlink).
- No camera access yet: `cam1` set to `enabled: false`, Secret `frigate-cameras` created in-cluster with placeholder values
  (replace with `scripts/frigate-camera-secret.sh`).
- `kubectl apply -k k8s/apps/frigate`: pod Running in ~1 min after the image pull (~5 min total), no restarts.
- Verified: ONNX detector 10 ms/inference on the GPU (158 MiB VRAM), UI :8971 200 on Tailscale + LAN IPs,
  Prometheus target `frigate-internal` up, Homepage Frigate widget returns stats, logs in Asia/Manila time.
- Face models (facedet, arcface, landmarkdet) download from GitHub on first start into `/config/model_cache`.

**Gotchas**

- Frigate idles at ~1.5 GiB RAM even without cameras (face-recognition + embeddings). Node has ~1.9 GiB available afterwards.
  If RAM gets tight with cameras: `face_recognition.model_size: small` (CPU, lighter) or swap dcgm-exporter for a lighter exporter.
- go2rtc logs `lookup CAM1_IP ... no such host` while the placeholder stream is in the config; harmless until cameras are filled in.

## 15. k3s replaced by Docker Swarm + Portainer

- Every workload moved from `k8s/` manifests to swarm stacks in `stacks/`, deployed with `scripts/deploy.sh`; Portainer CE on :9443 replaces Headlamp.
- Docker's default runtime is now `nvidia` (swarm services have no `--gpus`); GPU services use `NVIDIA_VISIBLE_DEVICES=all` + constraint
  `node.labels.gpu == true`. The GPU is shared by all containers (no time-slicing needed).
- Swarm advertises on the Tailscale IP; the `homelab` overlay network has MTU 1200 to fit VXLAN in Tailscale's 1280.
- `k3s-uninstall.sh` removed k3s, its kubectl and `/var/lib/rancher/k3s`. `/srv/frigate` (separate LV) was untouched.
- Monitoring: kube-prometheus-stack replaced by plain Prometheus + Grafana + node-exporter + cAdvisor + dcgm-exporter. Prometheus finds
  targets with `dockerswarm_sd_configs` through the read-only socket proxy and scrapes services that carry `prometheus.*` deploy labels.
- Session log: `docs/sessions/2026-12-13-swarm-migration.md`.

**Gotchas**

- Swarm configs can't be updated in place: `deploy.sh` names them `<stack>_<name>_<hash of stack folder>` and deletes the old ones.
- `$` in compose command arguments must be written `$$` (compose interpolation), e.g. node-exporter's regex flags.
- Docker secrets can't be read back: the Grafana password is printed once; reset with `grafana cli admin reset-admin-password`.
- Frigate reads `/run/secrets/FRIGATE_*` files as `{FRIGATE_*}` variables (`frigate/config/env.py`), so swarm secrets work without env vars.
- Homepage v2.9 status API is `/api/docker/statuses?server=swarm`; without `server` it falls back to the local socket and errors (harmless).
- `sudo` can't prompt through Claude Code's `!` prefix; run sudo steps in your own SSH terminal.
- The Frigate image pull (~several GB) failed once with `failed to send write: EOF`; a retry worked.

## Notes

- Staying on 24.04 LTS for now; ignoring the `do-release-upgrade` prompt for 26.04 until NVIDIA/CUDA support is confirmed there.
- 4 GB VRAM: fine for face recognition and small models, tight for LLMs above ~3B params.
- `ucsi_acpi ... PPM init failed` at boot is a harmless ASUS USB-C firmware message.
