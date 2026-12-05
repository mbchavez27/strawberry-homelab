# Session log: 2026-12-06 — initial setup

Chronological record of the first setup session, from a fresh Ubuntu Server install to GPU-enabled Docker.
Each entry: what was tried, what the server said, and the fix. Secrets (Wi-Fi password) are omitted.

---

## 1. No internet after install

**Symptom:** `sudo apt update` failed with `Temporary failure resolving 'archive.ubuntu.com'`.

**Diagnosis:** The server had no network connection at all; Ubuntu Server doesn't join Wi-Fi on its own.

**Plan given:** get online → SSH + lid settings → NVIDIA driver → Docker + NVIDIA Container Toolkit → Tailscale → k3s.

## 2. Configuring Wi-Fi with netplan

- SSID found on the phone's Wi-Fi settings: the Nova mesh network.
- First attempt used the example interface name `wlp2s0` from the instructions.

**Errors seen:**

- `Permissions for /etc/netplan/50-cloud-init.yaml are too open` → `sudo chmod 600 /etc/netplan/50-cloud-init.yaml`
- `netplan apply` hung, then: `A dependency job for netplan-wpa-wlp2s0.service failed`
  → cause: interface `wlp2s0` doesn't exist on this laptop.

**Fix:** `ip link` showed the real names — Wi-Fi `wlp3s0`, Ethernet `eno1`. Rewrote the yaml with `wlp3s0` and `eno1` (optional).

## 3. Interface up but not connected

**Symptom:** `ping 1.1.1.1` → `Network is unreachable`; `ip a show wlp3s0` → `NO-CARRIER ... state DOWN`.

**Fix:** set the exact SSID (case-sensitive) and forced WPA2-PSK:

```yaml
access-points:
  "<SSID>":
    password: "<password>"
    auth:
      key-management: psk
```

**Result:** `ping 1.1.1.1` and `ping google.com` both succeeded. Server got `192.168.5.116`.

## 4. Updates and SSH

- `sudo apt update && sudo apt upgrade -y` installed kernel 6.8.0-155 (reboot required).
- `openssh-server` was already installed.

**Mistyped commands:** `systemctl enable --ssh`, `enable -ssh`, `enable now ssh` all failed.
Correct form: `sudo systemctl enable --now ssh` (two dashes before `now`).

## 5. Mac couldn't reach the server

**Symptom:** `ssh` hung with no output; `ping 192.168.5.116` from the Mac timed out.

**Diagnosis:** `ipconfig getifaddr en0` on the Mac returned `192.168.1.7`.
The home network is double-NATed:

- PLDT modem Wi-Fi → `192.168.1.0/24`
- Nova mesh → `192.168.5.0/24` (server lives here)

**Fix:** moved the Mac onto the Nova network. Also: username is `mbchavezz` (two z's).
SSH key copied with `ssh-copy-id`; login works.

**Long-term:** Tailscale, or put the Nova into bridge/AP mode.

## 6. Running with the lid closed

```bash
sudo sed -i 's/^#\?HandleLidSwitch=.*/HandleLidSwitch=ignore/; s/^#\?HandleLidSwitchExternalPower=.*/HandleLidSwitchExternalPower=ignore/' /etc/systemd/logind.conf
sudo systemctl restart systemd-logind
```

Verified with `grep HandleLid /etc/systemd/logind.conf`.

**Problem:** after closing the lid, SSH stopped responding.
**Fix:**

```bash
sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
sudo apt install -y iw
# persistent: config/systemd/wifi-powersave-off.service
```

Confirmed with `uptime` over SSH with the lid closed.

## 7. NVIDIA driver

- `lspci | grep -i nvidia` → `GA107M [GeForce RTX 3050 Mobile]`
- `ubuntu-drivers devices | grep recommended` → `nvidia-driver-620-open`
- Installed the headless variant: `sudo apt install -y nvidia-driver-620-server-open`, rebooted.
- `nvidia-smi` → driver 620.70.06, CUDA 13.5, 4096 MiB VRAM.

Harmless noise seen: `udevadm hwdb is deprecated`, `aplay command not found`, `ucsi_acpi ... PPM init failed`.

## 8. Docker + GPU

- Docker installed via `get.docker.com`.
- First test failed: `failed to discover GPU vendor from CDI: no known GPU vendor found`
  → `nvidia-container-toolkit` was never installed (repo step skipped, then `nvidia-ctk: command not found`).
- Pasting multi-line blocks over SSH from Ghostty mangled commands; fixed by running one command at a time and setting `export TERM=xterm-256color` on the server (`'xterm-ghostty': unknown terminal type`).

**Working sequence:**

```bash
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
echo 'deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://nvidia.github.io/libnvidia-container/stable/deb/$(ARCH) /' | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list
sudo apt update
sudo apt install -y nvidia-container-toolkit        # 1.20.2
sudo nvidia-ctk runtime configure --runtime=docker
sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml
sudo systemctl restart docker
docker run --rm --gpus all nvidia/cuda:12.4.0-base-ubuntu22.04 nvidia-smi   # ✅ shows RTX 3050
```

`WARN ... not found` lines from `cdi generate` (imex, fabricmanager, vulkan layers, sandboxutils) are harmless.

## 9. Tailscale

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
tailscale ip -4
```

Done; Mac on the same tailnet.

## 10. Repo

Created `strawberry-homelab` to hold setup scripts, configs and docs.
Decision: this repo holds **infrastructure only** (scripts, configs, k8s manifests, compose files, docs).
App code (face recognition, dashboard, research projects) lives in separate repos and is deployed here as container images.
Workflow going forward: write change in repo → apply from repo → log it → commit.

## Next

- [ ] Disable SSH password auth (`config/ssh/99-hardening.conf`)
- [ ] k3s + NVIDIA device plugin (`scripts/05-k3s.sh`, `k8s/`)
- [ ] Decide on Nova bridge mode vs. staying double-NATed
- [ ] DHCP reservation for the server's IP
