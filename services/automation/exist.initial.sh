#!/usr/bin/env bash
# automation — pre-startup init: the workspace project (seeded once, its defaults
# installed once), the repo's .decree's folders while automation-host is on, and
# the host API's config while EXIST_IS_SERVICES_AUTOMATION_HOST_API=true.
#
# Runs on the host (and in adhoc — it is a plain file copy inside the repo).
# Called every `./existential.sh` for an enabled decree; idempotent.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${SCRIPT_DIR}/../.."

mkdir -p "${SCRIPT_DIR}/secrets"

# automation-host's own secrets (secrets-host/, read-only at its /secrets): never in
# secrets/, which automation, the container that hands what it reads to a model, can
# read and write. What an earlier version kept there for the host plugins moves over:
# notes_pull's key, which only automation-host uses; the backups' rclone.conf is copied
# (note_connect, in automation, may use one of its own) and left to you to delete there.
if [[ "${EXIST_IS_SERVICES_AUTOMATION_HOST:-false}" == true ]]; then
    mkdir -p "${SCRIPT_DIR}/secrets-host"
    if [[ -d "${SCRIPT_DIR}/secrets/notes-pull" && ! -e "${SCRIPT_DIR}/secrets-host/notes-pull" ]]; then
        mv "${SCRIPT_DIR}/secrets/notes-pull" "${SCRIPT_DIR}/secrets-host/notes-pull"
        echo "[automation-host] moved secrets/notes-pull to secrets-host/, where only automation-host reads it"
    fi
    if [[ -f "${SCRIPT_DIR}/secrets/rclone/rclone.conf" && ! -e "${SCRIPT_DIR}/secrets-host/rclone/rclone.conf" ]]; then
        mkdir -p "${SCRIPT_DIR}/secrets-host/rclone"
        cp -p "${SCRIPT_DIR}/secrets/rclone/rclone.conf" "${SCRIPT_DIR}/secrets-host/rclone/rclone.conf"
        echo "[automation-host] copied secrets/rclone/rclone.conf to secrets-host/ for the backups."
        echo "  automation can still read the copy in secrets/: delete it unless note_connect uploads with it."
    fi
fi

# ── automation-host ──────────────────────────────────────────────────────────
#
# Off by default: nothing Core runs there. It runs the host plugins in the repo's own
# .decree (./existential.sh plugin on report_host, volume_backup, lease_gpu, ...), whose
# folders exist, owned by us, before compose mounts the checkout.
if [[ "${EXIST_IS_SERVICES_AUTOMATION_HOST:-false}" == true ]]; then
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
limits: {rate_max: 600} # the whole fleet shares it, through the model gateway; the default 60 a minute is not enough
daemon:
  enabled: false # automation-host works the queue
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

# A new workspace's first contents: workspace.example/, copied once, while the workspace has
# neither its README.md nor its decree-go.yml (the folder itself is no sign: compose's mount
# of workspace/.decree makes it first). From then on every file is yours: an edit stays.
if [[ ! -e "${WORKSPACE_DIR}/README.md" && ! -e "${PROJECT}/decree-go.yml" ]]; then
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
