# Volumes

**We never use Docker-managed volumes** — they're opaque and re-init from the image (wrong UID
on NFS). Every volume is a **host bind mount**: visible, inspectable, correctly-owned. The one
exception is a NAS folder (below), which Compose mounts over NFS from a top-level volume.

A template refers to a volume by **bare name** and declares it in `x-exist-volumes` (below);
`generate-compose.ts` materialises that into an absolute host path. A bare name may carry a
**subpath** into the volume (`workspace/notes`) — to mount part of a volume elsewhere or
with other options (automation mounts `notes/` read-only over a read-write workspace). The **generated**
`docker-compose.yml` therefore has bare names and a top-level `volumes:` block only for the
NAS ones; `validate conventions` enforces that on the generated file.

## On the NAS

`EXIST_NFS_ADDRESS` (blank = not yet asked, `none` = no NAS) and one `EXIST_NFS_PATH_<VOLUME>` (a
`<name>_share` volume: `EXIST_NFS_SHARE_<NAME>`, `nfsKey` in `generate-compose.ts`) per
`nfs: true` volume of an enabled service, both in `.env.shared` and asked by `_ask_nas_if_needed`
in `src/templates.sh`. A path becomes a top-level `local` volume with NFS `driver_opts`
(`addr=<address>,rw,nfsvers=4`, `device: ":<path>"`), mounted `nocopy`; a subpath into it is an
error. `none` keeps it in `volumes/`. A missing path with an address is a hard error naming the
key. **Nothing in the stack creates or chowns a folder on the NAS** — the person makes each.
`_check_nas` in `existential.sh` proves each one before `docker-compose.yml` is written: a
throwaway volume with the same `driver_opts`, mounted as `EXIST_PUID:EXIST_PGID`, must take a
write (removed) and, for a `_data` folder, a no-op `chmod` (NFS allows only the owner, and
nextcloud's installer chmods its data dir). A volume every template mounts `:ro`
(`_nas_read_only`) must only list. A failure stops the run with the chown and the
*Mapall* fix, because otherwise it surfaces minutes later inside one service's first start.
Under rootless podman (no NFS mount in a user namespace) the host mounts each folder instead,
at `/mnt/existential/<volume>` from an `/etc/fstab` line (`_netdev`, so it is up before the
user's `podman-restart.service`), and the volume is a bind of that, `rslave`, with no relabel;
`_check_nas` (`_nas_host_mount`) offers the line and the NFS client, and checks the folder
through that bind. It is outside the checkout because a read-only mount under it stops every
container that mounts the repo `:z`. `automation-host` sees no NAS volume, so under
`pull_existential` the check is the host's last run's.

A relative bind source is for **tracked config only** — a mounted config file, or a directory of
them (`./hooks/`, `./provisioning/`). It is normalised (`../../<dir>` → `./<dir>`, prepending the
service dir) and nothing more.

**Anything gitignored is a volume.** If a directory is not tracked, it is state — regenerable or
not — and it belongs in `volumes/<name>` with a declaration, never in the service folder. There
is no "service-dir scratch" tier: that exemption is what once let a service's build trees live
in its folder for a year, outside `automation-host`'s backups and invisible to `reset`, which only knows how to offer deleting a `_cache` **volume**. The one root outside
`volumes/` is `automation/`: the plugins and plugin system the repo ships (installed into
`workspace/.decree`, the live project), plus `lib/`, `secrets/` and `.env`.
The user's own content is a volume too — `workspace`, declared identically by every
service that mounts it, and the one volume that is not under `volumes/`: it is `workspace/` at
the repo root (`ROOT_VOLUMES` in `generate-compose.ts`), where the person looks for it, and
its name has no suffix (it is never safe to delete). `workspace.example/` is its first contents,
copied in once by `services/automation/exist.initial.sh` when there is no `workspace/.decree`.

## One directory, declared properties

Every other volume lives in **`volumes/<name>`**. There is no third root — what a volume *is* comes
from its declaration, never from which folder it sits in.

Each service declares its volumes in an **`x-exist-volumes`** block, a top-level key in its
`docker-compose.exist.yml` (the same overlay pattern as `x-exist-gpu`: read by the generator,
stripped from the output). Mounts then reference the volume by bare name:

```yaml
services:
  nextcloud:
    volumes:
      - nextcloud_data:/var/www/html/data
      - nextcloud_sql_data:/var/lib/mysql

x-exist-volumes:
  nextcloud_data:     { nfs: true }
  nextcloud_sql_data: { db: true }
```

| Property | Default | Meaning |
|---|---|---|
| `nfs`    | `false` | May live on the NAS. With `EXIST_NFS_ADDRESS` set and a path in `EXIST_NFS_PATH_<VOLUME>`, `generate-compose.ts` makes it a top-level `local` volume with NFS `driver_opts`, mounted `nocopy`; with no address or `none`, it stays in `volumes/`. |
| `db`     | `false` | Holds an embedded or managed database (SQLite WAL, bbolt, a TSDB, a postgres/mysql/mongo data dir). NFS corrupts these — `validate conventions` rejects `db: true` together with `nfs: true`. |

**A bare name with no declaration is a hard error.** `generate-compose.ts` exits non-zero and
prints the block to add, rather than letting compose fall through to a Docker-managed volume —
opaque, re-inits from the image, wrong UID on NFS. That check is the reason this repo can use
bare names safely at all.

## The suffix says whether it is safe to delete

The name's suffix is the thing a human reads before running `rm -rf`, so it is **enforced** by
`validate conventions` rather than left to convention:

| Suffix | For | `reset` |
|---|---|---|
| `_data`   | user data or a live database | never touched |
| `_share`  | your own files and folders, as you keep them; on a NAS, `EXIST_NFS_SHARE_<NAME>` | never touched |
| `_backup` | archives of a `_data` volume (none today: backups go straight to rclone) | never touched |
| `_cache`  | regenerable — models, HF caches, scratch; refetched or rebuilt on next start | offers to delete |

Name volumes `<service>_<purpose>_<suffix>`. What is backed up is not a volume property: it is
a line in a backup plugin's cron files (`workspace.example/.decree/plugins/volume_backup.md`, `db_backup.md`).

A `_backup` volume only exists once something mounts and writes it, and today nothing does:
`db-backup` and `volume-backup` rclone straight to a remote (`EXIST_BACKUP_RCLONE_REMOTE`)
rather than to a local archive dir. Don't create the directory ahead of a template that declares
it — an unmounted, undeclared `volumes/<name>_backup` is just litter, and the generator makes it
the moment a template declares one.

**Decision rule:** does losing it cost the user anything they can't get back? → `_data`. Would the
stack simply re-download or rebuild it? → `_cache`. An embedded database is always `db: true`, and `_data` unless the stack rebuilds
it from files it doesn't own: qmd's SQLite index is rebuilt from the workspace, so it is
`qmd_cache` with `db: true`.

## No .gitkeep

Volume directories are **not** tracked and carry no `.gitkeep`. `volumes/` is gitignored
wholesale. The directories are created by `generate-compose.ts` for exactly the services that are
enabled — `ensureBindSource` for relative binds, and the named-volume branch for declared volumes
— running inside adhoc as the host `uid:gid`, so they land correctly owned before anything can
`docker compose up`.

That ordering is guaranteed, not hoped for: the root `docker-compose.yml` is itself generated and
gitignored, so a checkout cannot start the stack without having run `./existential.sh` first.

This replaced a committed `.gitkeep` in every bind dir, which had two problems worth remembering:

- **An image may treat `.gitkeep` as content.** The nextcloud entrypoint populates and chowns
  `config data custom_apps themes` only while it sees each as *empty*
  (`directory_empty "/var/www/html/$dir"`). One tracked file locked it out of all four: the config
  fragments were silently skipped, and `data` never got its `--chown www-data:root`, so apache
  (uid 33) could not write, `occ maintenance:install` failed ten times, and the browser got the
  **setup wizard** instead of a login page. An empty generated directory has neither problem, and
  `nas/nextcloud/exist.test.sh` asserts `"installed":true` so the fatal case cannot pass the
  health gate.
- **A tracked file inside a dir the container locks down breaks git.** An installed nextcloud
  chmods its data dir to `0770 www-data`; the host user cannot traverse it, and every later
  `git status` failed with *Permission denied*.

If an image needs a directory to be empty at first start, it now simply is.

## Moving a volume between properties

Change the declaration and, if the name changes, `mv volumes/<old> volumes/<new>` on the host with
the stack down. Nothing moves live data automatically.

### What "root-creates it" actually costs

This is not cosmetic. When a bind-mount source does not exist, the daemon creates it as an empty
`root:root` directory, and three things follow:

- The container sees an **empty directory** where the image had files — a mount over a tree the
  image ships shadows its binaries, and the service restarts forever with exit 127.
- The next render can't clean up: `rm -rf` on a root-owned dir fails for the host user, and under
  `set -e` that aborts the whole run.
- `reset` dies too, on the first `mkdir -p` under a root-owned `archive/`.

The defence is `adjustVolume` in `src/generate-compose.ts`, which pre-creates every bind source
it rewrites — declared volumes via the named-volume branch, everything relative via
`ensureBindSource` — running inside adhoc as the host uid:gid so each dir lands correctly owned.
It skips sources with a file extension, since a *file* mount must not become a directory, and
skips a destination that has a sibling `<name>.exist.*` template for the same reason.

Neither defence repairs a checkout that already went wrong: `./existential.sh run fix-permissions`
does that, borrowing root from a throwaway container rather than asking for sudo.

## Moving a volume

Renaming or relocating a volume is a one-time **host** data move (`mv volumes/<old>
volumes/<new>`) with the stack down. Never done to live data automatically — a script that
relocates a photo library or a postgres data dir unattended is a script that can lose them.
Ship the detection in the service's `exist.initial.sh` and have it refuse to continue with the
two commands printed.

There is no second volume root: `db: true` keeps a volume off NFS without needing a separate
tree, and anything outside `volumes/` is invisible to `automation-host`'s backups, which mount that
directory wholesale.
