# 2026-12-06: Frigate deployed without cameras

- No access to the cameras yet, so Frigate was deployed with `cam1` disabled and a placeholder `frigate-cameras` Secret.
- Added `scripts/frigate-camera-secret.sh` (prompts for the RTSP login; the user can't paste into the node terminal).
- Homepage: new CCTV group with a Frigate tile + widget (internal port 5000).
- Checks: detector 10 ms on GPU, UI :8971 reachable, Prometheus scrape up, pod ~1.5 GiB RAM idle.
- Next: camera brand/model + IPs + RTSP login → fill `config.yml`, enable cam1 (and cam2), then enroll faces.
- Timezone `Asia/Manila` still unconfirmed by the user.
