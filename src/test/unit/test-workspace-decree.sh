#!/usr/bin/env bash
# test-workspace-decree.sh — services/automation/exist.initial.sh seeds
# workspace/.decree, the `automation` daemon's project, from the repo's
# automation/: the plugins that are on are written to plugins/ and decree
# installs them, a person's own files stay,
# only the defaults (PLUGIN_DEFAULTS) are on, in the project's own list, notes/my-first-note.md
# is written once, and nothing secret is written under workspace/.
#
# Runs the real script, and the real decree, against a scratch copy of the files
# it reads. Read-only against the repo; the scratch dir is removed in the trap.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
[[ -f "${REPO_DIR}/.env.exist.shared" ]] || REPO_DIR="/repo"
command -v decree >/dev/null || { echo "workspace-decree: needs decree (run it through ./existential.sh test unit)"; exit 1; }

PASS=0; FAIL=0; FAIL_NAMES=()
_ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
_fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); }
check() { if eval "$2"; then _ok "$1"; else _fail "$1" "$2"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
R="${TMP}/repo"
P="${R}/workspace/.decree"

mkdir -p "${R}/services/automation" "${R}/src/utils"
cp "${REPO_DIR}/services/automation/exist.initial.sh" "${R}/services/automation/"
cp -Rp "${REPO_DIR}/workspace.example" "${R}/"
cp "${REPO_DIR}/src/plugins.sh" "${R}/src/"; cp "${REPO_DIR}/src/utils/plugin.sh" "${R}/src/utils/"
grep -E "^EXIST_IS_" "${REPO_DIR}/.env.exist.shared" > "${R}/.env.shared"
mkdir -p "${R}/services/automation/secrets/rclone"
printf 'secret\n' > "${R}/services/automation/secrets/rclone/rclone.conf"

# In adhoc, as on a real install: installing the defaults needs yq and decree.
run_init() { IN_CONTAINER=1 EXIST_IS_SERVICES_AUTOMATION=true bash "${R}/services/automation/exist.initial.sh" >/dev/null 2>&1; }

run_init; _rc=$?
check "first run exits 0" "[[ $_rc -eq 0 ]]"

check "notify, which every machine tells you through, is installed" "[[ -f '${P}/machines/notify/machine.yml' ]]"
check "nothing here installs a plugin: there is no plugin machine" "[[ ! -e '${P}/machines/plugin/machine.yml' ]]"
check "sharing plugins with another stack is off until asked for" "[[ ! -e '${P}/machines/plugin_share/machine.yml' ]] && ! grep -q 'plugin_share' '${P}/decree-go.yml'"
for _m in note_watch reconcile develop automation_propose decree_prune service_health skill; do
    check "${_m} is on by default" "[[ -f '${P}/machines/${_m}/machine.yml' ]]"
done
check "a plugin nothing turned on is not installed" "[[ ! -e '${P}/machines/comfy/machine.yml' ]]"
check "scripts stay executable" "[[ -x '${P}/machines/notify/scripts/notify.sh' ]]"
check ".gitignore and decree-go.yml (from its example) are seeded" "[[ -f '${P}/.gitignore' && -f '${P}/decree-go.yml' ]]"
check "handlers.yml is seeded, watching notes" "grep -q 'machine: note_watch' '${P}/handlers.yml'"
for _d in runs/ store/ inbox/ attention/ '*.log' '.env*'; do
    check ".gitignore ignores ${_d}" "grep -qxF '${_d}' '${P}/.gitignore'"
done
check "lib/ holds the lib of plugins that are on (note-to-automation: model)" "[[ -f '${P}/lib/model.sh' ]]"
check "...and no plugin's lib that is not on" "[[ ! -e '${P}/lib/comfy' ]]"
check "no secret lands under workspace/" "! grep -rqx 'secret' '${R}/workspace'"
check "the catalog is not copied: only what is on is in plugins/" "[[ ! -e '${P}/plugins/newsletter.md' && -f '${P}/plugins/note_watch.md' ]]"
check "nothing tagged for another project is installed (x-exist-project: host)" "[[ ! -e '${P}/machines/triage/machine.yml' && ! -e '${P}/machines/pull_existential/machine.yml' ]]"
check "pi and the model are installed, for code-server's agents" "[[ -f '${P}/lib/pi.sh' && -f '${P}/lib/model.sh' ]]"
check "the morning digest is on" "[[ -f '${P}/machines/you_were_here/cron/you-were-here.md' ]]"
check "the look backs and capture are off until asked for" "[[ ! -e '${P}/machines/look_back/machine.yml' && ! -e '${P}/machines/capture/machine.yml' ]]"
check "decree_prune and the health check are on" "[[ -f '${P}/machines/decree_prune/cron/weekly.md' && -f '${P}/machines/service_health/cron/health-checks.md' ]]"
check "a plugin that is not on is not installed" "[[ ! -e '${P}/machines/newsletter/machine.yml' ]]"
check "file_advise's list of what could be on is written" "grep -q '^newsletter	off	' '${P}/plugins.tsv'"
rm "${P}/plugins/service_health.md"; ( cd "${R}/workspace" && decree install --no-color >/dev/null 2>&1 ); run_init
check "the defaults come once: one you removed stays removed" "[[ ! -e '${P}/plugins/service_health.md' && ! -e '${P}/machines/service_health/machine.yml' ]]"
N="${R}/workspace/notes/my-first-note.md"
check "notes/my-first-note.md is written" "[[ -s '${N}' ]]"
for _w in claude .decree ntfy 'matching file' .gitignore; do
    check "the first note mentions ${_w}" "grep -qiF '${_w}' '${N}'"
done
check "nothing in the workspace names Nextcloud" "! grep -rqi 'nextcloud' '${R}/workspace/README.md' '${N}'"

# The user's edits win, and their own files stay.
printf 'my note\n' > "${N}"
printf '\n# mine\n' >> "${P}/plugins/reconcile.md"
mkdir -p "${P}/machines/mine"; printf 'mine\n' > "${P}/machines/mine/machine.yml"
chmod -R u+w "${P}/machines/decree_prune/cron"; printf -- '---\ncron: "0 6 * * *"\nmachine: decree_prune\n---\n' > "${P}/machines/decree_prune/cron/weekly.md"
run_init; _rc=$?
check "second run exits 0" "[[ $_rc -eq 0 ]]"
check "an installed plugin is never rewritten: an edit stays" "grep -qxF '# mine' '${P}/plugins/reconcile.md'"
check "a user's own machine is left alone" "[[ -f '${P}/machines/mine/machine.yml' ]]"
check "an edited first note is kept" "[[ \"\$(cat '${N}')\" == 'my note' ]]"
check "an edited schedule is kept (decree installs a plugin's cron files once)" "grep -qF '0 6 * * *' '${P}/machines/decree_prune/cron/weekly.md'"
rm "${N}"; run_init
check "a deleted first note stays deleted (workspace.example/ is copied once)" "[[ ! -e '${N}' ]]"

check "skill writes decree's skill to the workspace root, not this project's" "grep -qxF '/workspace/.claude/skills/decree' '${P}/machines/skill/scripts/dirs'"

# automation-host's secrets leave secrets/, which automation (a model's reader) can write.
S="${R}/services/automation"
mkdir -p "${S}/secrets/notes-pull"; printf 'key\n' > "${S}/secrets/notes-pull/id_ed25519"
IN_CONTAINER=1 EXIST_IS_SERVICES_AUTOMATION=true EXIST_IS_SERVICES_AUTOMATION_HOST=true bash "${S}/exist.initial.sh" >/dev/null 2>&1
check "notes_pull's key moves to secrets-host/, out of automation's reach" "[[ -f '${S}/secrets-host/notes-pull/id_ed25519' && ! -e '${S}/secrets/notes-pull' ]]"
check "...and the backups' rclone.conf is copied there" "[[ \"\$(cat '${S}/secrets-host/rclone/rclone.conf')\" == secret ]]"
printf 'mine\n' > "${S}/secrets-host/rclone/rclone.conf"
IN_CONTAINER=1 EXIST_IS_SERVICES_AUTOMATION=true EXIST_IS_SERVICES_AUTOMATION_HOST=true bash "${S}/exist.initial.sh" >/dev/null 2>&1
check "...once: a later run leaves secrets-host/'s own alone" "[[ \"\$(cat '${S}/secrets-host/rclone/rclone.conf')\" == mine ]]"

[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
if [ "$FAIL" -gt 0 ]; then
    printf 'Failed: %s\n' "${FAIL_NAMES[*]}"
    exit 1
fi
