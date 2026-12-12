---
sidebar_position: 13
---

# The Host Daemon

The checkout's own decree project, `.decree`, runs the plugins that look after the host rather
than your workspace: [`report_host`](./controller-and-workers.md), which reports the host,
[`pull_existential`](./updates.md), which keeps the install current,
[`check_versions`](./updates.md#pinned-images), which says when a pinned image is behind,
[`lease_gpu`](./ai-box.md), which shares a GPU box's card, and the backups, `triage`,
`workspace_sync` and `notes_pull`. They run in one container, `automation-host`, which is off
until you turn it on. Nothing of the stack's runs on the host itself.

## Turn it on

```bash
./existential.sh plugin on pull_existential     # or report_host, check_versions, lease_gpu, volume_backup, triage...
./existential.sh run host-daemon install
./existential.sh && docker compose up -d
```

`plugin on` copies a plugin into the checkout's `.decree/plugins/` and installs it there;
`./existential.sh plugin` shows every plugin, which are on, and the project that runs each.
`host-daemon install` turns `automation-host` on (`EXIST_IS_SERVICES_AUTOMATION_HOST=true`);
`./existential.sh` offers the same, with Enter, on any run where a host plugin is on and it is off.
It starts with the rest of the stack, and comes back with the container engine after every reboot
(`./existential.sh` turns on podman's `podman-restart.service` and linger for you).

## What it can reach

- **The host's container engine**, through its socket: it starts and stops `lease_gpu`'s
  containers, runs `pull_existential`'s `docker compose up -d`, and lists the containers for
  `report_host`. With rootless podman that is what your user can do; **with docker it is root
  on the host**, as anything with docker's socket is. So it shares nothing `automation` can
  write: its own `/data` (`decree_host_data`), its own secrets
  (`services/automation/secrets-host/`, read-only), no Claude config. `automation` puts what it
  reads (mail, notes, web pages) in front of a model; nothing it writes is code this one runs.
- **The checkout**, read-write, at the same path as on the host, so a path it hands the engine
  means the same there; and read-only at `/repo`, for `triage`.
- **Every volume** (`volumes/` wholesale, `workspace/`, the NAS shares) and **the master `.env`**,
  for the backups and their restore (`./existential.sh run backup-restore`).
- **The host's `/`, read-only** at `/host`, for `report_host`'s disks; `nvidia-smi`, on an nvidia
  host, for its VRAM.
- **The host's own ports** at `host.docker.internal`: a plugin's `localhost` (`.decree/.env`'s
  `AI_BOX_*_URL`) is swapped for it.

Its reports, leases and notifications name the host (`EXIST_HOST_NAME`), not the container.
Nothing here puts what it reads in front of a model, which is why it is not `automation`.

## Check it's working

```bash
./existential.sh run host-daemon status
docker exec automation-host decree status --cron   # each cron file and when it fires next
```

A plugin's output is in `.decree/runs/<run>/`. A plugin's crons land in
`.decree/machines/<plugin>/cron/`, where you can change a schedule, or delete a service's line.

## After a reboot

The containers a plugin keeps up (`lease_gpu`'s ComfyUI and llama.cpp) and `automation-host-alloy`
restart with the engine. When `automation-host` starts after the host rebooted, it forgets each
lease's last mode, so the first lease swaps in a service that is gone with the reboot.

## A host without docker or podman

A worker with no container engine runs the same project in a decree daemon on the host:
`./existential.sh run host-daemon install` writes a systemd user unit (with linger), or a
LaunchAgent on a Mac, that starts a tmux session, `existential-host`. It needs decree (the
version the stack pins) and `tmux` on the host, which `./existential.sh` offers to install.
`run host-daemon uninstall` stops starting it at boot. On a host that has an engine, `install`
stops and removes that daemon, so one daemon runs the project.
