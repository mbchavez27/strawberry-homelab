# Plan: Ansible for the mini PC move (mini PC = swarm manager)

**Status:** plan only, written 2026-12-13. Nothing built yet. Start when the mini PC is bought.
Replaces the manual steps in [docs/runbooks/add-mini-pc-control-plane.md](../runbooks/add-mini-pc-control-plane.md);
the runbook stays as the "what happens under the hood" reference.

## Goal

One command takes a bare Ubuntu machine to a working swarm node, and one playbook does the whole mini-PC move:

```bash
ansible-playbook site.yml -K                  # every node: OS, Docker, Tailscale, swarm membership, then stacks
ansible-playbook migrate-manager.yml -K       # one time: laptop manager -> mini PC manager, data moved
```

End state (same as the runbook):

| Node | Inventory group | Swarm role | Labels | Runs |
|---|---|---|---|---|
| Mini PC | `managers` | manager (only one) | none | Portainer, Prometheus, Grafana, Homepage, socket proxy (+ per-node agents) |
| Laptop `maxysstrawberry-gpu-cluster` | `gpu_workers` | worker | `gpu=true` | Frigate, dcgm-exporter (+ per-node agents) |

## Decisions (defaults chosen; change before building if you disagree)

| Question | Default | Why |
|---|---|---|
| Where Ansible runs | **From the Mac**, over Tailscale SSH (key-only, already set up) | Configures both machines from one place, survives either one being reinstalled. Fallback: run on the mini PC against `localhost` + the laptop |
| sudo | `-K` (asks for the become password once per run) | No passwordless sudo on the nodes. Claude can't type it, so you start the runs |
| Secrets (Grafana admin password, camera RTSP login, swarm join token) | **Grafana + camera: `ansible-vault`** file `group_vars/all/vault.yml`, encrypted in git. Join token: read live from the manager at run time, never stored | Vault keeps a rebuild one command. Join tokens rotate and must not be in git |
| Stack deploys | Playbook **calls `scripts/deploy.sh all`** on the manager at the end | `deploy.sh` already works (config hashing, secret versions). No rewrite into `docker_stack` |
| NVIDIA driver | Role installs only if `nvidia-smi` doesn't already report the pinned version; reboots via `ansible.builtin.reboot` | Safe to run against the laptop that already has it |
| Bash scripts | Deleted once the playbook covers them, except `deploy.sh`, `07-frigate-model.sh` and `swarm-gpu-smoke-test.sh` (called by the playbook) | One way to do each thing |

## Repo layout

```
ansible/
  ansible.cfg              inventory path, ssh pipelining, roles path
  inventory.yml            hosts by Tailscale IP / MagicDNS name, groups below
  group_vars/
    all/main.yml           repo path on nodes, timezone, swarm network name + MTU
    all/vault.yml          (encrypted) grafana_admin_password, frigate_rtsp_user, frigate_rtsp_password
    gpu_workers.yml        nvidia_driver: nvidia-driver-620-server-open, laptop: true, frigate_lv_size: 250G
    managers.yml
  site.yml                 full build: base -> nvidia (gpu) -> docker -> tailscale -> swarm -> secrets -> stacks
  migrate-manager.yml      one-time move (below)
  roles/
    base/                  apt upgrade, openssh-server, iw; SSH hardening (config/ssh/10-hardening.conf);
                           laptop only: logind lid ignore, mask sleep targets, wifi-powersave-off unit
    nvidia/                driver package, reboot handler, nvidia-container-toolkit repo + package
    docker/                get.docker.com or apt repo, user in docker group, daemon.json default-runtime
                           (nvidia on gpu_workers, runc elsewhere), CDI spec on GPU nodes
    tailscale/             install; `tailscale up` only if not logged in (interactive login stays manual)
    swarm/                 init on first manager (advertise Tailscale IP), join others with token fetched via
                           delegate_to, node labels from inventory vars, `homelab` overlay network (MTU 1200)
    frigate_storage/       LV + ext4 + fstab + dirs (community.general.lvol / filesystem, ansible.posix.mount)
    stack_secrets/         grafana_admin_password + frigate_rtsp_*_vN from vault (community.docker.docker_secret)
    stacks/                git pull on the manager, run scripts/deploy.sh all
```

Inventory sketch:

```yaml
all:
  children:
    managers:
      hosts:
        mini-pc:            { ansible_host: <mini-pc-tailscale-ip> }
    gpu_workers:
      hosts:
        maxysstrawberry-gpu-cluster: { ansible_host: 100.111.95.48, swarm_labels: { gpu: "true" } }
  vars:
    ansible_user: mbchavezz
```

Collections: `community.docker`, `community.general`, `ansible.posix` (pinned in `ansible/requirements.yml`).

## Build order (before the mini PC exists)

1. Write the roles against **today's single laptop**. Put the laptop in **both** groups temporarily
   (`managers` + `gpu_workers`) so the inventory matches reality.
2. `ansible-playbook site.yml -K --check --diff` against the laptop. It is already set up by the bash scripts, so the run
   should report almost no changes. Every unexpected diff is a bug in a role (or drift on the node) to fix first.
3. Real run on the laptop. Expected: no service restarts, `docker service ls` unchanged.
4. Delete the replaced bash scripts, update README "Rebuild from scratch", commit.

## Mini PC day

1. Install Ubuntu Server 24.04 on the mini PC (Ethernet, DHCP reservation). Copy your SSH key, run `sudo tailscale up` once
   by hand (browser login), note its Tailscale IP.
2. Inventory: add `mini-pc` under `managers`; leave the laptop in both groups for now.
3. `ansible-playbook site.yml -K --limit mini-pc`: base, docker (runc), tailscale, then the swarm role **joins it as a manager**
   (token fetched live from the laptop). Two managers briefly.
4. `ansible-playbook migrate-manager.yml -K`, which does the runbook steps 3 to 5 in order:
   1. drain the mini PC so nothing lands on it early
   2. scale `portainer_portainer`, `monitoring_prometheus`, `monitoring_grafana` to 0
   3. archive the named volumes (`portainer_data`, `monitoring_prometheus`, `monitoring_grafana`) on the laptop, fetch to the Mac, push to the mini PC, restore
   4. mini PC active, `docker node demote` the laptop
   5. `deploy.sh all` from the mini PC (manager-only services now start there with their data)
5. Inventory: remove the laptop from `managers`. Re-run `site.yml -K --check`: no changes expected.
6. Homepage: point the `href` IPs and `HOMEPAGE_ALLOWED_HOSTS` at the mini PC (optional: the routing mesh answers on both).

Rollback (before step 4.4): `docker node demote mini-pc` + `docker swarm leave --force` on it; laptop is still the manager.
After 4.4: `docker node promote maxysstrawberry-gpu-cluster`, then the same on the mini PC.

## Verification

- `ansible-playbook site.yml -K --check` → `changed=0` on both hosts (idempotent).
- `docker node ls`: mini PC Leader, laptop worker Ready; `docker node inspect maxysstrawberry-gpu-cluster --format '{{.Spec.Labels}}'` → `map[gpu:true]`.
- `docker service ps` for Frigate and dcgm-exporter → laptop; Portainer, Prometheus, Grafana, Homepage → mini PC.
- `scripts/swarm-gpu-smoke-test.sh` from the mini PC prints nvidia-smi from the laptop.
- Grafana still has history and the Homelab dashboards; Portainer login still works (volumes moved, not recreated).
- :80, :3000, :9443 answer on both nodes' Tailscale IPs.

## Risks

- **Overlay over Tailscale**: first real multi-node VXLAN in this setup. MTU 1200 is set; if services can't reach each other across
  nodes, check 4789/udp and 7946 on `tailscale0` and try a lower MTU.
- **Two managers during the move**: no Raft quorum tolerance; don't reboot either machine between steps 3 and 4.4.
- **NVIDIA driver role on a fresh laptop install**: Secure Boot MOK enrollment still needs someone at the screen.
- **Frigate data stays on the laptop's LV**. If the laptop dies, recordings go with it; backups are a separate decision.
