# Session log: 2026-12-05 — Prometheus + Grafana + GPU monitoring

## Done

- `kubectl -n monitoring create secret generic grafana-admin ...` (random 24-char password, not printed, not in git).
- `k8s/apps/monitoring/`: `kube-prometheus-stack.yaml` (94.5.0), `dcgm-exporter.yaml` (4.10.0), `dashboards/nvidia-dcgm.json`,
  `namespace.yaml`, `kustomization.yaml`. Applied with `kubectl apply -k k8s/apps/monitoring`.
- Homepage: Grafana moved from "Planned" to "Cluster" with link + pod status.

## Problems

1. **GPU panels empty.** dcgm-exporter served GPU data, but Prometheus queries for `DCGM_FI_DEV_GPU_TEMP` returned nothing.
   Cause: exporter 4.x uses unit-suffixed names (`DCGM_FI_DEV_GPU_TEMP_CELSIUS`, `..._FB_USED_BYTES`, `..._GPU_UTIL_RATIO`, ...).
   The chart has no option for the old names, so the dashboard queries were rewritten instead.
2. **Tensor-core panel:** profiling metrics aren't supported on GeForce, so the panel was replaced with VRAM used %.
3. dcgm helm-install job stalled once on `helm repo update` and succeeded after a restart.

## Verified

- All Prometheus targets up (apiserver, kubelet, coredns, node-exporter, kube-state-metrics, operator, grafana, prometheus, dcgm-exporter).
- Grafana :3000 → 200 on both the Tailscale and LAN IPs. Generated password works; the chart's default `prom-operator` → 401. 25 dashboards loaded.
- GPU via Grafana → Prometheus: 56 °C, 17.7 W, 0.9 / 4096 MiB VRAM, 0 % util. Host temps (CPU ~61 °C, NVMe 42 °C) and disk (22 % used) present.
- Homepage Grafana tile: `running`.

## Resource cost (measured)

| Pod | RAM |
|---|---|
| Prometheus | ~505 MiB |
| Grafana (+ 2 sidecars) | ~500 MiB |
| dcgm-exporter | ~400 MiB |
| kube-state-metrics, operator, node-exporter | ~55 MiB |
| **Total** | **~1.46 GiB** |

Node after: ~4.1 GiB used, ~2.9 GiB available (was ~4.8 GiB). Higher than the 0.7–1 GiB estimate.

Possible trims if RAM gets tight:
- Swap dcgm-exporter for `utkuozdemir/nvidia_gpu_exporter` (nvidia-smi based, ~20 MiB, no per-pod GPU attribution): about −380 MiB.
- Lower Prometheus retention or the scrape interval, and drop unused default rules: −100–200 MiB.
- Move Prometheus/Grafana to the mini PC when it arrives (already in the runbook).

## Follow-up: "Grafana is empty"

- Cause: nothing was broken (25 dashboards loaded, Prometheus data source healthy, data flowing). Grafana's default **Home** page has no panels,
  and the dashboards are only reachable from the menu.
- Fix: new `dashboards/homelab-overview.json` (uid `homelab-overview`, 26 panels: GPU, laptop health, Kubernetes, history) set as the org home
  dashboard via `PUT /api/org/preferences`. Every panel query was checked through Grafana's API and returns data.
- Also removed the leftover **Alertmanager** data source. `sidecar.datasources.alertmanager.enabled: false` stops creating it, but Grafana keeps
  provisioned data sources in its DB and refuses an API delete ("read-only data source"), so the fix needed `grafana.deleteDatasources`.

- Then moved the home dashboard into git: `grafana.ini.dashboards.default_home_dashboard_path: /tmp/dashboards/homelab-overview.json`
  (the sidecar's folder + ConfigMap file name, checked in the `grafana-sc-dashboard` container). Cleared the API preference
  (`homeDashboardUID: ""`), because a saved org/user preference overrides the file path. Verified that `/api/dashboards/home` → `homelab-overview`.

## Not done yet

- Grafana alert contact point (Discord/Telegram/email). Needs the user to pick a channel.
