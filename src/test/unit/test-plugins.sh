#!/usr/bin/env bash
# test-plugins.sh — `./existential.sh plugin`: what is on is each decree project's
# own .decree/plugins/.on, and the sync installs that and all it needs.
#
#   new       a project with no list starts with the defaults tagged for it
#   on        in the list of each project it is tagged for, installed with all it
#             needs, its cron and order files
#   list      every plugin, what is on and what is on because something needs it
#   off       out of the list; it, and each need nothing on needs, removed
#   yours     a plugin file of yours stays, and gets the repo plugins it needs
#   topics    every ntfy topic used is in the Topics table, and every one there is used
#
# Runs src/plugins.sh against a scratch repo: the shipped plugins and the real
# decree. Everything is under a temp dir, removed in the trap.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
[[ -f "${REPO_DIR}/.env.exist.shared" ]] || REPO_DIR="/repo"
SRC_DIR="${REPO_DIR}/src"; [[ -f "${SRC_DIR}/plugins.sh" ]] || SRC_DIR="/src"
command -v yq >/dev/null 2>&1 || { echo "skipped — yq not available (run inside existential-adhoc)"; exit 0; }
command -v decree >/dev/null || { echo "plugins: needs decree (run it through ./existential.sh test unit)"; exit 1; }

PASS=0; FAIL=0; FAIL_NAMES=()
_ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
_fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); }
assert_eq()    { if [[ "$2" == "$3" ]]; then _ok "$1"; else _fail "$1" "expected=$2 got=$3"; fi; }
assert_has()   { if [[ "$2" == *"$3"* ]]; then _ok "$1"; else _fail "$1" "missing: $3"; fi; }
assert_lacks() { if [[ "$2" != *"$3"* ]]; then _ok "$1"; else _fail "$1" "found: $3"; fi; }
is_file() { [[ -e "$1" ]] && echo yes || echo no; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
R="${TMP}/repo"
mkdir -p "${R}/src/utils" "${R}/automation"
cp -r "${REPO_DIR}/automation/plugins" "${REPO_DIR}/automation/lib" "${R}/automation/"
mkdir -p "${R}/workspace.example/.decree"; cp "${REPO_DIR}/workspace.example/.decree/decree-go.yml" "${R}/workspace.example/.decree/"
cp "${SRC_DIR}/plugins.sh" "${R}/src/"
D="${R}/workspace/.decree"
mkdir -p "$D"; cp "${REPO_DIR}/workspace.example/.decree/decree-go.yml" "${D}/decree-go.yml"

plug() { REPO_DIR="$R" bash "${R}/src/plugins.sh" "$@" 2>&1 </dev/null; }
on_list() { xargs < "${1:-$D}/plugins/.on"; }

echo ""; echo "=== new ==="
plug sync automation >/dev/null
assert_eq "a new project starts with the defaults" "note_watch reconcile service_health pi file_advise you_were_here" "$(on_list)"
assert_eq "...each installed" "yes" "$(is_file "${D}/machines/you_were_here/machine.yml")"
assert_eq "...with what they need (reconcile needs develop)" "yes" "$(is_file "${D}/machines/develop/machine.yml")"
assert_eq "...and their cron files (service_health's)" "yes" "$(is_file "${D}/machines/service_health/cron/health-checks.md")"
assert_eq "the plugin system's own is there too (decree_prune)" "yes" "$(is_file "${D}/machines/decree_prune/machine.yml")"
assert_has "file_advise's list names what is off" "$(cat "${D}/plugins.tsv")" "newsletter	off"
W="${R}/workspace"
assert_eq "a plugin's skill is written into the workspace (skill's existential)" "yes" "$(is_file "${W}/.claude/skills/existential/SKILL.md")"
assert_eq "...and one a plugin needs carries too (fleet's gpu-leasing)" "yes" "$(is_file "${W}/.claude/skills/gpu-leasing/SKILL.md")"
assert_has "...as the SKILL.md itself, frontmatter first" "$(head -2 "${W}/.claude/skills/gpu-leasing/SKILL.md")" "name: gpu-leasing"

echo ""; echo "=== on ==="
out="$(plug on newsletter)"; rc=$?
assert_eq "on succeeds" "0" "$rc"
assert_has "it is in the project's list" "$(on_list)" "newsletter"
assert_has "...and says so" "$out" "newsletter is on (automation)"
assert_eq "its machine is installed" "yes" "$(is_file "${D}/machines/newsletter/machine.yml")"
assert_eq "...and its cron" "yes" "$(is_file "${D}/machines/newsletter/cron/newsletter.md")"
assert_eq "...and what it needs (model, rss)" "yes" "$( [[ -f "${D}/lib/model.sh" && -f "${D}/lib/rss.ts" ]] && echo yes || echo no)"
assert_eq "...and what is yours in its store, once" "yes" "$(is_file "${D}/store/newsletter/feeds.txt")"
plug on router >/dev/null
assert_eq "what a plugin needs comes with it (agent_task)" "yes" "$(is_file "${D}/machines/agent_task/machine.yml")"
plug on immich_setup >/dev/null
assert_eq "a plugin's order files come with it" "yes" "$(is_file "${D}/machines/immich_setup/order/28-immich-setup.md")"
assert_eq "...and decree_order, which runs them" "yes" "$(is_file "${D}/machines/decree_order/machine.yml")"
assert_eq "an unknown plugin fails" "1" "$(plug on nope >/dev/null; echo $?)"
plug on pull_existential >/dev/null
assert_eq "a host plugin goes in the host's list" "pull_existential" "$(on_list "${R}/.decree")"
assert_eq "...is installed there, the repo's own .decree" "yes" "$(is_file "${R}/.decree/machines/pull_existential/machine.yml")"
assert_eq "...and not in the workspace" "no" "$(is_file "${D}/machines/pull_existential/machine.yml")"
assert_eq "the host gets nothing tagged for the workspace" "no" "$(is_file "${R}/.decree/machines/notify/machine.yml")"
assert_has "a plugin for automation-backup, which is off, says so" "$(plug on triage)" "automation-backup, which is off"

echo ""; echo "=== list ==="
out="$(plug list)"; rc=$?
assert_eq "list changes nothing (exit 3)" "3" "$rc"
assert_has "a plugin you turned on is marked on" "$(grep ' newsletter ' <<<"$out")" "on"
assert_has "one on because something needs it is marked +" "$(grep ' agent_task ' <<<"$out")" "+"
assert_lacks "one that is off is not" "$(grep ' check_versions ' <<<"$out" | cut -c1-6)" "on"

echo ""; echo "=== off ==="
plug off newsletter >/dev/null
assert_lacks "off takes it out of the list" "$(on_list)" "newsletter"
assert_eq "...and removes its machine and cron" "no" "$( [[ -e "${D}/machines/newsletter/machine.yml" || -e "${D}/machines/newsletter/cron/newsletter.md" ]] && echo yes || echo no)"
assert_eq "...but not what is yours" "yes" "$(is_file "${D}/store/newsletter/feeds.txt")"
plug off router >/dev/null; plug off immich_setup >/dev/null
assert_eq "a need nothing on needs goes with it" "no" "$(is_file "${D}/machines/agent_task/machine.yml")"
plug off service_health >/dev/null
assert_eq "a default goes off the same way" "no" "$(is_file "${D}/machines/service_health/machine.yml")"
assert_eq "...and stays off" "no" "$(plug sync automation >/dev/null; is_file "${D}/machines/service_health/machine.yml")"
plug on look_back >/dev/null; out="$(plug off you_were_here)"
assert_eq "one that something on needs stays (look_back needs you_were_here)" "yes" "$(is_file "${D}/machines/you_were_here/machine.yml")"
assert_has "...and says why" "$out" "something on needs it"
plug off pull_existential >/dev/null
assert_eq "a host plugin goes off in the host's project" "no" "$(is_file "${R}/.decree/machines/pull_existential/machine.yml")"

echo ""; echo "=== yours ==="
printf -- '---\nname: mine\nneeds:\n  - transcribe\nmachine:\n  description: Mine.\n  initial: a\n  states:\n    a: {final: true}\n---\n# mine\n' > "${D}/plugins/mine.md"
plug sync automation >/dev/null
assert_eq "a plugin file of yours stays" "yes" "$(is_file "${D}/plugins/mine.md")"
assert_eq "...and gets the repo plugin it needs (transcribe's lib)" "yes" "$(is_file "${D}/lib/whisperx-transcribe.ts")"
assert_lacks "...and is not in file_advise's list of the repo's" "$(cut -f1 "${D}/plugins.tsv")" "mine"
printf -- '---\nname: mine\nmachine:\n  description: Mine.\n  initial: a\n  states:\n    a: {final: true}\nx-exist-skills:\n  my-skill: |\n    ---\n    name: my-skill\n    description: Mine.\n    ---\n---\n# mine\n' > "${D}/plugins/mine.md"
plug sync automation >/dev/null
assert_eq "a skill in a plugin of yours is written too" "yes" "$(is_file "${W}/.claude/skills/my-skill/SKILL.md")"
rm -f "${D}/plugins/mine.md"; plug sync automation >/dev/null
assert_eq "...and goes with the plugin" "no" "$(is_file "${W}/.claude/skills/my-skill")"
assert_eq "...leaving a skill no plugin wrote (recall)" "yes" "$(mkdir -p "${W}/.claude/skills/recall"; plug sync automation >/dev/null; is_file "${W}/.claude/skills/recall")"
assert_eq "the host project never gets one: no .claude/ in the repo" "no" "$(is_file "${R}/.claude")"

echo ""; echo "=== topics ==="
# ntfy topics: the table on the ntfy docs page is the list, and every sender names one in it.
topics=" $(awk '/^### Topics/{f=1} f && /^## /{exit} f' "${REPO_DIR}/site/docs/services/ntfy.md" | sed -n 's/^| `\([a-z-]*\)`.*/\1/p' | xargs) "
used="$(cd "${REPO_DIR}" && {
    grep -rhoE 'ntfy_topic=[a-z-]+' automation workspace.example | cut -d= -f2
    grep -rhoE 'ntfy_topic: (\{type: string, default: )?[a-z-]+' automation workspace.example | grep -oE '[a-z-]+$'
    grep -rhoE '^x-exist-topic: [a-z-]+' automation/plugins | cut -d' ' -f2
    grep -hoE 'NTFY_URL\}/[a-z-]+\?' hosting/grafana/provisioning/alerting/*.yaml | sed 's#.*/##; s/?//'
    echo decree; } | sort -u)"   # decree: notify's default, and attention-notify's
for t in $used; do [[ "$topics" == *" ${t} "* ]] || _fail "ntfy topic ${t} is used and not in site/docs/services/ntfy.md's Topics table"; done
for t in $topics; do grep -qxF "$t" <<<"$used" || _fail "ntfy topic ${t} is in the Topics table and nothing sends to it"; done
_ok "every ntfy topic used is in the Topics table, and every one there is used"
unnamed="$(cd "${REPO_DIR}" && grep -rnE -- '--machine notify' automation | grep -v -- '--machine notify --param ntfy_topic=' | grep -v '^automation/plugins/notify.md:')"
[[ -z "$unnamed" ]] || _fail "a notify call names no topic (--machine notify --param ntfy_topic=<topic>)" "$unnamed"
_ok "every notify call names its topic"

echo ""; echo "=== comfy types ==="
# comfy's endpoints list the bindings each form fits (the Run page's lists): together, every one.
comfy="${REPO_DIR}/automation/plugins/comfy.md"
bindings="$(sed -n 's#^  comfy/workflows/\([a-z0-9-]*\)\.yml: |$#\1#p' "$comfy" | sort)"
listed="$(sed -n 's/^    patterns: {type: "\([a-z0-9|-]*\)".*/\1/p' "$comfy" | tr '|' '\n' | sort)"
[[ -n "$bindings" ]] || _fail "comfy.md has no workflow bindings where this test reads them"
assert_eq "comfy's endpoints list each workflow binding once" "$bindings" "$listed"

# Self-check canary: TEST_SELFCHECK=1 forces one failure so this suite's own
# FAIL→exit path is proven (run-all.sh selfcheck).
[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
if [ "$FAIL" -gt 0 ]; then echo "Failed:"; for n in "${FAIL_NAMES[@]}"; do echo "  - $n"; done; exit 1; fi
