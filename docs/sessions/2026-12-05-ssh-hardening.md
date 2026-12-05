# Session log: 2026-12-05 — SSH hardening

## 1. Disable password auth

- Planned file was `99-hardening.conf`. Caught before deploying: sshd uses the first value read, drop-ins load alphabetically,
  and `50-cloud-init.conf` (Ubuntu default) sets `PasswordAuthentication yes` → would win. Renamed to `10-hardening.conf`.
- Applied:

```bash
sudo install -m 644 ~/strawberry-homelab/config/ssh/10-hardening.conf /etc/ssh/sshd_config.d/10-hardening.conf
sudo sshd -t
sudo systemctl restart ssh
```

- Test: `ssh -o PubkeyAuthentication=no mbchavezz@100.111.95.48` → `Permission denied (publickey)`. ✅

**Note:** typing `! cmd` directly in bash (not in Claude Code) negates the exit status. The command still runs, but `&&` chains after it behave inverted. Don't prefix with `!` on the server.
