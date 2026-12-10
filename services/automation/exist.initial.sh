#!/usr/bin/env bash
# automation — pre-startup init: the workspace project (seeded once, its defaults
# installed once), the repo's .decree's folders while automation-backup is on, and
# the host API's config while EXIST_IS_SERVICES_AUTOMATION_HOST_API=true.
#
# Runs on the host (and in adhoc — it is a plain file copy inside the repo).
# Called every `./existential.sh` for an enabled decree; idempotent.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${SCRIPT_DIR}/../.."

mkdir -p "${SCRIPT_DIR}/secrets"

# ── automation-backup ────────────────────────────────────────────────────────
#
# Off by default: backups are not Core. It runs the backup plugins in the repo's own
# .decree (./existential.sh plugin on triage, volume_backup, db_backup, ...), which a
# container needs to exist, owned by us, before compose mounts it.
if [[ "${EXIST_IS_SERVICES_AUTOMATION_BACKUP:-false}" == true ]]; then
    mkdir -p "${REPO}"/.decree/{inbox,runs,store,lib,machines,plugins}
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
    # Not the catalog: a plugin is copied in when it is turned on (src/plugins.sh).
    ( cd "${REPO}/workspace.example" && find . -type f ! -path './.decree/plugins/*' ) | while IFS= read -r _f; do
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

# The defaults, installed once into a new project, and file_advise's list of what
# the catalog has (src/plugins.sh seed). Nothing installed is ever changed here: a
# newer plugin is `./existential.sh plugin update`, when you ask. In adhoc, where yq
# and decree are; a failure is said and the stack still comes up.
if [[ -n "${IN_CONTAINER:-}" ]]; then
    REPO_DIR="$REPO" bash "${REPO}/src/plugins.sh" seed automation ||
        echo "[automation] ⚠ installing the workspace's plugins failed (above); ./existential.sh tries again."
else
    # A subshell: with no container runtime adhoc.sh exits, and this must not.
    # shellcheck source=../../src/utils/adhoc.sh
    ( . "${REPO}/src/utils/adhoc.sh"; run_adhoc env REPO_DIR=/repo bash /src/plugins.sh seed automation ) ||
        echo "[automation] ⚠ installing the workspace's plugins failed (above); ./existential.sh tries again."
fi
