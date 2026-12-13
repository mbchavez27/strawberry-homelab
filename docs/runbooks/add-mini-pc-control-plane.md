# Runbook: mini PC as swarm manager, laptop as GPU worker

**Status:** rewritten for Docker Swarm on 2026-12-13; not run yet (no mini PC). Planned to be automated with Ansible: [docs/plans/ansible-mini-pc.md](../plans/ansible-mini-pc.md). The `join` role of `scripts/05-swarm.sh`
has only been checked with `bash -n`. The first real run happens here; log it in `docs/sessions/`.

## Target

| Node | Swarm role | Labels | Runs |
|---|---|---|---|
| Mini PC | manager (leader) | none | Portainer, Prometheus, Grafana, Homepage, socket proxy (everything constrained to `node.role == manager`), node-exporter, cAdvisor, Portainer agent |
| Laptop `maxysstrawberry-gpu-cluster` | worker | `gpu=true` | Frigate, dcgm-exporter (`node.labels.gpu == true`), node-exporter, cAdvisor, Portainer agent |

Nothing is reinstalled. The laptop is demoted in place with `docker node demote`. The only thing that has to move is data in
**named volumes** (Portainer, Prometheus, Grafana), which is node-local.

Two managers give no fault tolerance (Raft needs 3 for that), so the end state has **one** manager: the mini PC.

## Before you start

- [ ] Everything running is in `stacks/` and deployed with `scripts/deploy.sh`. Anything created by hand in Portainer is lost on redeploy.
- [ ] Optional: export Grafana alert rules and dashboards made in the UI. Prometheus history (7 days) can be dropped or moved (step 4).

## 1. Prepare the mini PC

1. Install Ubuntu Server 24.04 LTS. Use Ethernet, and give it a DHCP reservation on the Nova mesh.
2. Clone this repo, then:
   ```bash
   sudo ./scripts/01-base.sh        # the lid/Wi-Fi bits are harmless on a mini PC
   sudo ./scripts/03-docker-gpu.sh  # Docker. The NVIDIA toolkit part fails without a GPU: install Docker only (curl -fsSL https://get.docker.com | sh; usermod -aG docker $USER)
   sudo ./scripts/04-tailscale.sh   # note its 100.x IP: tailscale ip -4
   ```
   Skip `02-nvidia-driver.sh`. Install the SSH key and copy `config/ssh/10-hardening.conf` the same way as on the laptop.

## 2. Join the mini PC as a manager

On the laptop (current manager):
```bash
docker swarm join-token -q manager       # secret: don't paste it into the repo, issues or chat logs
```
On the mini PC:
```bash
SWARM_JOIN_TOKEN=<token> SWARM_MANAGER=100.111.95.48 ./scripts/05-swarm.sh join
docker node ls                           # both nodes, both managers ("Reachable" / "Leader")
```

## 3. Keep stateful services from moving before their data does

On the mini PC:
```bash
docker node update --availability drain <mini-pc-hostname>   # nothing lands on it yet
```

## 4. Move the named volumes

For each of `portainer_data`, `monitoring_prometheus`, `monitoring_grafana`:
```bash
# laptop: stop the service, then archive the volume
docker service scale portainer_portainer=0 monitoring_prometheus=0 monitoring_grafana=0
for v in portainer_data monitoring_prometheus monitoring_grafana; do
  docker run --rm -v $v:/v:ro -v "$PWD":/out alpine tar czf /out/$v.tgz -C /v .
done
# copy the .tgz files to the mini PC (scp over Tailscale), then on the mini PC:
for v in portainer_data monitoring_prometheus monitoring_grafana; do
  docker volume create $v && docker run --rm -v $v:/v -v "$PWD":/in alpine tar xzf /in/$v.tgz -C /v
done
```

## 5. Hand over the manager role

```bash
# mini PC
docker node update --availability active <mini-pc-hostname>
docker node demote maxysstrawberry-gpu-cluster
docker node ls                           # mini PC Leader, laptop worker, still Ready, label gpu=true kept
cd ~/strawberry-homelab && ./scripts/deploy.sh all   # services constrained to managers now run on the mini PC
```
Check the label: `docker node inspect maxysstrawberry-gpu-cluster --format '{{.Spec.Labels}}'` → `map[gpu:true]`.
Run deploys from the mini PC from now on (only managers can deploy).

## 6. Verify

```bash
docker service ls                        # all N/N
docker service ps frigate_frigate monitoring_dcgm-exporter   # on the laptop
./scripts/swarm-gpu-smoke-test.sh        # nvidia-smi from the laptop
```
Ports are published through the swarm routing mesh, so `:80`, `:3000`, `:8971` and `:9443` answer on **both** nodes' IPs.

## 7. Repo updates after the move

- Homepage: change the `href` IPs in `stacks/homepage/config/services.yaml` and `HOMEPAGE_ALLOWED_HOSTS` if you want the mini PC's IPs
  (either node works because of the routing mesh), then `./scripts/deploy.sh homepage`.
- README: Node table (two nodes), architecture diagram, Status checkbox. `docs/setup-log.md` + a session log for the day.

## Gotchas

- **Frigate stays on the laptop**: it needs the GPU and its data is the `/srv/frigate` LV there. Its constraint is `node.labels.gpu == true`.
- Swarm traffic goes over Tailscale: control plane on 2377/tcp, gossip on 7946/tcp+udp, overlay VXLAN on 4789/udp. The `homelab` network
  uses MTU 1200 to fit VXLAN inside Tailscale's 1280. If ufw is on, allow those ports on `tailscale0`.
- The routing mesh publishes ports on every node and bypasses ufw (Docker manages its own iptables rules).
- Rollback: on the mini PC, `docker node promote maxysstrawberry-gpu-cluster`, then `docker swarm leave --force` on the mini PC
  and `docker node rm <mini-pc-hostname>` on the laptop.
