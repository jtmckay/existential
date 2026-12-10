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

WORKSPACE_DIR="${REPO}/workspace"
PROJECT="${WORKSPACE_DIR}/.decree"

# A new workspace's first contents: workspace.example/, copied once, the first time
# there is no workspace/.decree. From then on every file is yours: an edit or a
# delete stays, and nothing here writes one again.
if [[ ! -d "$PROJECT" ]]; then
    ( cd "${REPO}/workspace.example" && find . -type f ) | while IFS= read -r _f; do
        [[ -e "${WORKSPACE_DIR}/${_f}" ]] && continue
        mkdir -p "$(dirname "${WORKSPACE_DIR}/${_f}")"
        cp -p "${REPO}/workspace.example/${_f}" "${WORKSPACE_DIR}/${_f}"
    done
    echo "[automation] workspace/ seeded from workspace.example/"
fi

# Every bind-mount source a container needs to write must exist, owned by us,
# before compose starts: a missing one is created root-owned by Docker, and
# the API queuing into a root-owned inbox/ is a daemon that can never claim a message.
mkdir -p "${PROJECT}"/{inbox,runs,store,machines,plugins,lib}
# decree reads .decree/.env; it is bind-mounted from decree.env here so config
# never lands in the synced workspace. A file mount needs its source to exist.
touch "${SCRIPT_DIR}/decree.env" "${PROJECT}/.env"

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
