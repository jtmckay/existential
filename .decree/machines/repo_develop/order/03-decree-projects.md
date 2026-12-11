---
machine: repo_develop
---
# Every automation is a plugin; each decree project keeps its own list of what is on

## Overview

Repeatable work is a decree machine, not host cron or a one-off `docker exec`. The stack ships
many machines and a person wants few of them, so the repository is every plugin there is and
none of it is on: what is on is each project's own list, and the code has one unit (the
plugin) and one switch per project.

## Outcome

- **One decree image, two projects.** The decree image (decree 0.6) runs two daemons in
  containers, and the host may run one:
  - `automation` runs `workspace/.decree`: everything that reasons, routes or reaches a
    service API, and every order file, and serves the automation API (decree-go, beside the
    daemon in the same container, at `automation.<domain>`). It mounts none of the repo but
    `/secrets`, and `workspace/notes/` read-only.
  - The repo's own `.decree` (`x-exist-project: host`) is run by `automation-host` (off by
    default, not Core, `EXIST_IS_SERVICES_AUTOMATION_HOST`), which mounts `volumes/` wholesale,
    the checkout at its own path and read-only at `/repo`, the host engine's socket and the
    host's `/` read-only, takes the master `.env`, and makes no AI call. The repo is mounted
    nowhere else. Nothing of the stack's runs on the host itself; a host with no engine runs the
    same project in a decree daemon on the host (`run host-daemon install`).
- **A plugin is a file**, in the catalog. `workspace.example/.decree/plugins/<name>.md` is one decree plugin file (`name`,
  `extends`, `machine`, `scripts`, `cron`, `state`, `order`, `needs`) with existential's own
  keys as `x-exist-<key>` (`lib`, `handlers`, `endpoints`, `when`, `topic`, `examples`), and
  `x-exist-project: automation|backup|host` (or a list) says where it is copied. One with no
  machine is lib other plugins need. decree's official `decree_*` plugins are never edited: a
  plugin here `extends:` one under its own name and holds only what it changes.
- **A plugin is on where its file is**, a project's `.decree/plugins/`, never committed. A
  new workspace gets `PLUGIN_DEFAULTS` once (`note_watch`, `reconcile`, `service_health`,
  `pi`, `file_advise`, `you_were_here`), with its kernel (`notify`, `decree_prune`, `skill`).
  Everything else ships off.
- **`./existential.sh plugin [list|on|off|update|export]`** (`src/plugins.sh`): `on` copies it
  and all it `needs:` from the catalog into each project it is tagged for, adds what decree
  does not install, `decree install`s, and prints every file it touched; `off` undoes it.
  **Nothing else changes an installed plugin:** `update` shows the catalog's diff and replaces
  it when told. `export` writes an installed plugin back to the catalog from the most
  privileged project that runs it. `service on` is a separate step: nothing turns a service on
  for a plugin.
- **The tag is a wall.** A project never installs a plugin not tagged for it, and nothing the
  workspace can write changes what backup or the host runs.
- **What is yours is kept.** A plugin's `state:` is written once to
  `workspace/.decree/store/<plugin>/` and never overwritten; its cron files are installed once
  and are then the project's to edit; `off` deletes neither. A plugin file in
  `workspace/.decree/plugins/` whose name is not the repo's is the person's own, installed
  with `decree install` and never touched by `./existential.sh`. What the stack builds on its own is an
  offer in `workspace/ai/proposed/`, installed only when a person moves it.
- **Order files are setup that runs once**, by decree's `decree_order` at the daemon's start,
  each waiting on its service, and again only when edited.
- **Backups are three plugins** (`volume_backup`, `db_backup`, `sqlite_backup`) in
  the repo's `.decree`, run by automation-host, each with one nightly and one weekly cron file listing every service it
  knows; one that is off is skipped. The destination is `EXIST_BACKUP_RCLONE_REMOTE`, which
  `./existential.sh run rclone` asks for at its end.

## Constraints

- `plugin` is host code: bash 3.2 and BSD tools.
- A plugin turns on its own automations: every machine its cron and order files name is
  itself or something it needs. A host plugin carries no order files.
- Every notification names its ntfy topic, one of the Topics table on the ntfy docs page.

## Acceptance Criteria

- **Given** a new workspace project
  **When** `./existential.sh` first runs
  **Then** the defaults are copied into `.decree/plugins/` and installed, and a later run
  changes no installed plugin, an edited one included
- **Given** `./existential.sh plugin on newsletter`
  **Then** `newsletter`, its cron file and what it needs are installed, and `plugin off
  newsletter` removes them and leaves its store
- **Given** `./existential.sh test decree`
  **Then** `decree check` passes on each project with every plugin tagged for it, and on each
  plugin alone with only its `needs:`
- **Given** the repo
  **When** it is searched for `existential.sh flow`, `plugins.yml` or `plugins/flows`
  **Then** only `archive/` and the `.decree/` history mention them
