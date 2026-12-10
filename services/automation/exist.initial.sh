#!/usr/bin/env bash
# automation — pre-startup init: each decree project's runtime dirs and its plugins
# (automation's, and automation-backup's while EXIST_IS_SERVICES_AUTOMATION_BACKUP=true),
# and the host API's config while EXIST_IS_SERVICES_AUTOMATION_HOST_API=true.
#
# Runs on the host (and in adhoc — it is a plain file copy inside the repo).
# Called every `./existential.sh` for an enabled decree; idempotent.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${SCRIPT_DIR}/../.."

mkdir -p "${SCRIPT_DIR}/secrets"

# ── automation-backup's project ──────────────────────────────────────────────
#
# Off by default: backups are not Core. Nothing is scheduled until a plugin is on
# (./existential.sh plugin on triage, volume_backup, db_backup, ...); pruning
# finished runs is the one every project has. Its machines are plugins
# (x-exist-project: backup), installed at this checkout's version every run.
if [[ "${EXIST_IS_SERVICES_AUTOMATION_BACKUP:-false}" == true ]]; then
    mkdir -p "${REPO}"/volumes/automation_backup_data/{inbox,runs,store,lib,machines,plugins}
    if [[ -n "${IN_CONTAINER:-}" ]]; then
        REPO_DIR="$REPO" bash "${REPO}/src/plugins.sh" sync backup ||
            echo "[automation-backup] ⚠ the plugin sync failed (above); ./existential.sh plugin sync backup tries again."
    else
        ( . "${REPO}/src/utils/adhoc.sh"; run_adhoc env REPO_DIR=/repo bash /src/plugins.sh sync backup ) ||
            echo "[automation-backup] ⚠ the plugin sync failed (above); ./existential.sh plugin sync backup tries again."
    fi
fi

# ── The host API's config ────────────────────────────────────────────────────
#
# .decree/decree-go.yml is this host's (gitignored), written once: the host plugins
# add their endpoints (lease_gpu's /gpu/...), so it is never overwritten here.
if [[ "${EXIST_IS_SERVICES_AUTOMATION_HOST_API:-false}" == true && ! -f "${REPO}/.decree/decree-go.yml" ]]; then
    cat > "${REPO}/.decree/decree-go.yml" <<'YML'
# This host's own (gitignored), written once by services/automation. The host plugins add their endpoints.
listen: 0.0.0.0:8801 # open to the LAN, plain HTTP: the bearer secret is readable on the wire
secret_env: EXIST_FLEET_SECRET # from .env.shared, the same on every host
decree: decree
daemon:
  enabled: false # the host daemon works the queue
endpoints: []
YML
    echo "[automation-host-api] wrote .decree/decree-go.yml"
fi

# ── automation and its API: the workspace project ────────────────────────────
#
# Off on a host that runs only a container of its own here (a GPU box's host API).
[[ "${EXIST_IS_SERVICES_AUTOMATION:-false}" == true ]] || exit 0

# Every bind-mount source a container needs to write must exist, owned by us,
# before compose starts: a missing one is created root-owned by Docker, and
# the API queuing into a root-owned inbox/ is a daemon that can never claim a message.
WORKSPACE_DIR="${REPO}/volumes/workspace_data"
PROJECT="${WORKSPACE_DIR}/.decree"
mkdir -p "${PROJECT}"/{inbox,runs,store,machines,plugins,lib}
# decree reads .decree/.env; it is bind-mounted from decree.env here so config
# never lands in the synced workspace. A file mount needs its source to exist.
touch "${SCRIPT_DIR}/decree.env" "${PROJECT}/.env"

# ── workspace/.decree ────────────────────────────────────────────────────────
#
# The `automation` project is workspace/.decree. The repo's plugins are
# installed here, on the host, from automation/plugins/, at this checkout's
# version every run; a plugin of yours is a file in its .decree/plugins/, which
# `decree install <name>` installs from the workspace. `decree install` draws the graphs.
#
# Yours from their examples, once: what the API answers and which file
# changes start a run. An edit stays.
[[ -e "${PROJECT}/.gitignore" ]] || cp -p "${REPO}/automation/.gitignore" "${PROJECT}/.gitignore"
for _f in decree-go handlers; do
    [[ -e "${PROJECT}/${_f}.yml" ]] || cp -p "${REPO}/automation/${_f}.example.yml" "${PROJECT}/${_f}.yml"
done
# The plugin system, then the plugins this project has on (src/plugins.sh), each
# at the version in this checkout: its .decree/plugins/.on (the defaults, the first
# time) and all they need, their cron and order files included.
# In adhoc, where yq and decree are; a failure is said and the stack still comes up.
if [[ -n "${IN_CONTAINER:-}" ]]; then
    REPO_DIR="$REPO" bash "${REPO}/src/plugins.sh" sync automation ||
        echo "[automation] ⚠ the plugin sync failed (above); ./existential.sh plugin sync tries again."
else
    # A subshell: with no container runtime adhoc.sh exits, and this must not.
    # shellcheck source=../src/utils/adhoc.sh
    ( . "${REPO}/src/utils/adhoc.sh"; run_adhoc env REPO_DIR=/repo bash /src/plugins.sh sync automation ) ||
        echo "[automation] ⚠ the plugin sync failed (above); ./existential.sh plugin sync tries again."
fi

# workspace/README.md — the orientation doc. An agent confined to workspace/
# (pi, in a department without bash) has no other way to discover that ai/ is special: a bare directory
# listing shows folders with nothing to tell it to go read the README. This is
# what a first listing should surface.
WORKSPACE_README="${WORKSPACE_DIR}/README.md"
if [[ ! -e "${WORKSPACE_README}" ]]; then
    mkdir -p "${WORKSPACE_DIR}"
    cat > "${WORKSPACE_README}" << 'WORKSPACEEOF'
# workspace/

Your folder, shared with every agent the stack runs (pi and Claude, in
code-server and in automation, all at `/workspace`). Everything here is ordinary
content — notes, plans, reference material — except:

- **`notes/`** — your notes, plain markdown. Start with `my-first-note.md`.
- **`.decree/`** — your automations: the decree project the `automation`
  daemon runs. `machines/<name>/graph.md` draws each machine, and
  `store/<name>/` holds what it keeps (yours to edit: feeds, departments).
  A new automation is one file in `.decree/plugins/<name>.md`, installed with
  `decree install <name>` from a terminal here.
- **`.claude/`** — the decree skill, so `claude` started here knows how to
  write a machine.
- **`ai/`** — automation output, not yours to write to. See `ai/README.md`,
  and `ai/decree/` for what decree can run and how to ask it to.

Nothing regenerates this file — delete it once you have your bearings.
WORKSPACEEOF
    echo "[decree] workspace/README.md created."
fi

# workspace/AGENTS.md — what every agent started in the workspace reads first (opencode,
# pi; Claude Code through CLAUDE.md's import). Written once; yours to edit.
if [[ ! -e "${WORKSPACE_DIR}/AGENTS.md" ]]; then
    cat > "${WORKSPACE_DIR}/AGENTS.md" << 'AGENTSEOF'
# Instructions for every agent in this workspace

## Stay in the workspace

Work only inside `/workspace`. Never read, write or run anything outside it: not
`/`, `/etc`, `/home`, the stack's own repo, other containers or the host computer.
Don't try to reach them either (`docker`, `ssh`, `sudo`, `systemctl`). Running a
tool that is on your PATH (`decree`, `git`, `search`) is fine. If a task needs
something outside the workspace, stop and tell the person what to do on the host.
`README.md` says which folders here are special.

## How decree runs here

- The decree daemon runs in its own container, `automation`, not in this terminal.
  It starts when that container starts and never stops. From here you can't see
  its process, restart it or read its log, and you don't need to.
- It runs from `/workspace` too, on the same `.decree/`, every 2 seconds, so a
  path relative to `/workspace` means the same in a machine's script as here. Never
  start `decree daemon` yourself: a second daemon would run everything twice.
- A new automation is one file, `.decree/plugins/<name>.md`. Install it with
  `decree install <name>`, then run `decree check`. The running daemon picks it
  up on its own, with no restart. Change one the same way: edit the plugin file and
  install again. Never edit `.decree/machines/` by hand.
- Keep `decree check` clean: a daemon that starts while any machine fails the
  check runs nothing at all.
- Run one now: `echo | decree emit --machine <name>`. See what happened:
  `decree status`, `decree status <run-id>`, `decree tail`. Failed runs and
  runs waiting on a person are in `.decree/attention/` (`decree retry`,
  `decree reply`).
- Restarting the containers changes nothing in `.decree/`. The stack's own
  plugins are installed from the host, which never touches a plugin file
  whose name isn't one of its own.
AGENTSEOF
    echo "[decree] workspace/AGENTS.md created."
fi
# Claude Code reads CLAUDE.md, not AGENTS.md: one line that imports it.
[[ -e "${WORKSPACE_DIR}/CLAUDE.md" ]] || echo '@AGENTS.md' > "${WORKSPACE_DIR}/CLAUDE.md"

# notes/my-first-note.md — the loop, in the user's terms. Written once; an edit
# or a delete stays that way.
FIRST_NOTE="${WORKSPACE_DIR}/notes/my-first-note.md"
if [[ ! -e "${FIRST_NOTE}" ]]; then
    mkdir -p "${WORKSPACE_DIR}/notes"
    cat > "${FIRST_NOTE}" << 'NOTEEOF'
# My first note

This folder is yours. Write here: ideas, lists, things you keep meaning to do.

When something should happen on its own — a reminder, a weekly look back,
tidying a folder — open a terminal here in code-server, start `claude`, and say
what should happen, in your own words.

Claude writes it as one file in `.decree/plugins/` and installs it with
`decree install <name>`. From then on it runs on its own, and `.decree/machines/<name>/graph.md` draws what it does.

A change to a matching file can start an automation too ("when a PDF lands in
`inbox/`, file it"); a folder listed in a `.gitignore` never starts one.

To hear back when it runs, install ntfy on your phone and subscribe to your
stack's topic.

Edit this note or delete it; nothing writes it again.
NOTEEOF
    echo "[decree] workspace/notes/my-first-note.md created."
fi
