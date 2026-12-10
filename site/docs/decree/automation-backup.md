---
sidebar_position: 3
---

# Automation Backup

`automation-backup` is the second decree daemon, the other container in `automation/`. It is **off by default**: backups are not part
of Core. It holds what needs bulk access and makes no AI call:

- **Backups**: volume tarballs and database dumps, one cron file each.
- **triage**: runs every enabled service's own test on a schedule and notifies you when one
  breaks or recovers.
- **workspace-sync**: two-way sync of `workspace/` with a NAS or Nextcloud folder, every minute
  (see [Getting Started](../flows/one-place.md#the-workspace-on-your-other-devices)).
- **notes-pull**: rsync an external notes folder into `workspace/notes/`.

It mounts `volumes/` wholesale, the repo read-only and the master `.env`, which is why it is a
separate container from `automation`: nothing here puts what it reads in front of a model.

## Turning it on

```bash
./existential.sh service on automation-backup
docker compose up -d
```

Enabling it runs nothing yet. What it does is a plugin you turn on: `triage`,
`workspace_sync`, `notes_pull`, and the backups (`./existential.sh plugin on volume_backup
db_backup sqlite_backup`, each listing every service it knows). Its decree project is the
repo's own `.decree`, beside the [host's daemon](../hosting/host-daemon.md), which leaves these
plugins to it; it starts running one at its next start (`docker restart automation-backup`). A
plugin's crons land in `.decree/machines/<plugin>/cron/`, where
you can change a schedule, or delete a service's line.
Restore with `./existential.sh run backup-restore`.

```bash
docker exec automation-backup decree status --cron   # each cron file and when it fires next
```
