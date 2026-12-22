#!/usr/bin/env bash
# test-plugins.sh — `./existential.sh plugin`: a plugin is on in a project when its
# file is in that project's .decree/plugins/, copied there from the catalog
# (workspace.example/.decree/plugins/) when a person turns it on.
#
#   new       a new workspace project gets the defaults, once
#   on        copied, with all it needs, into each project it is tagged for, and installed
#   list      every plugin, and what is on
#   off       its file and what it added gone; what it needed stays, and is named
#   update    nothing changes an installed plugin but this, and it shows the diff
#   yours     a plugin file of yours gets what decree does not install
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
mkdir -p "${R}/src/utils" "${R}/workspace.example/.decree"
cp -r "${REPO_DIR}/workspace.example/.decree/plugins" "${R}/workspace.example/.decree/"
cp "${SRC_DIR}/plugins.sh" "${R}/src/"; cp "${SRC_DIR}/utils/plugin.sh" "${R}/src/utils/"
D="${R}/workspace/.decree"
mkdir -p "$D"; cp "${REPO_DIR}/workspace.example/.decree/decree-go.yml" "${D}/decree-go.yml"
W="${R}/workspace"

plug() { REPO_DIR="$R" bash "${R}/src/plugins.sh" "$@" 2>&1 </dev/null; }
installed() { (cd "${1:-$D}/plugins" && ls *.md 2>/dev/null | sed 's/\.md$//' | xargs); }

echo ""; echo "=== new ==="
plug seed automation >/dev/null
assert_eq "a new project gets the defaults, its kernel and what they need" \
    "agent automation_propose decree_ai decree_order decree_prune decree_skill develop file_advise firecrawl fleet model note_watch notify ollama_pull pi reconcile rss service_health skill you_were_here" "$(installed)"
assert_eq "...each installed" "yes" "$(is_file "${D}/machines/you_were_here/machine.yml")"
assert_eq "...and their cron files (service_health's)" "yes" "$(is_file "${D}/machines/service_health/cron/health-checks.md")"
assert_has "file_advise's list names what is off" "$(cat "${D}/plugins.tsv")" "news	off"
assert_eq "a plugin's skill is written into the workspace (skill's existential)" "yes" "$(is_file "${W}/.claude/skills/existential/SKILL.md")"
assert_eq "...and one a plugin needs carries too (fleet's gpu-leasing)" "yes" "$(is_file "${W}/.claude/skills/gpu-leasing/SKILL.md")"
assert_has "...as the SKILL.md itself, frontmatter first" "$(head -2 "${W}/.claude/skills/gpu-leasing/SKILL.md")" "name: gpu-leasing"
plug off service_health >/dev/null; plug seed automation >/dev/null
assert_eq "the defaults come once: one turned off stays off" "no" "$(is_file "${D}/plugins/service_health.md")"

echo ""; echo "=== on ==="
out="$(plug on news)"; rc=$?
assert_eq "on succeeds" "0" "$rc"
assert_has "it is copied into the project" "$out" "+ .decree/plugins/news.md"
assert_has "...with what it needs, each named" "$(plug on router)" "+ .decree/plugins/agent_task.md"
assert_has "...and each lib file it writes" "$(plug on transcribe)" "+ .decree/lib/whisperx-transcribe.ts"
assert_eq "its machine is installed" "yes" "$(is_file "${D}/machines/news/machine.yml")"
assert_eq "...and its cron" "yes" "$(is_file "${D}/machines/news/cron/news.md")"
assert_eq "...and what is yours in its store, once" "yes" "$(is_file "${D}/store/news/feeds.txt")"
plug on immich_setup >/dev/null
assert_eq "a plugin's order files come with it" "yes" "$(is_file "${D}/machines/immich_setup/order/28-immich-setup.md")"
assert_eq "...and decree_order, which runs them" "yes" "$(is_file "${D}/machines/decree_order/machine.yml")"
assert_eq "an unknown plugin fails" "1" "$(plug on nope >/dev/null; echo $?)"
plug on pull_existential >/dev/null
assert_eq "a host plugin is installed in the repo's own .decree" "yes" "$(is_file "${R}/.decree/machines/pull_existential/machine.yml")"
assert_eq "...and not in the workspace" "no" "$(is_file "${D}/machines/pull_existential/machine.yml")"
assert_eq "the host gets nothing tagged for the workspace alone" "no" "$(is_file "${R}/.decree/plugins/skill.md")"
assert_eq "...but its kernel, notify included" "yes" "$(is_file "${R}/.decree/machines/notify/machine.yml")"
out="$(plug on triage)"
assert_has "a host plugin, with automation-host off, says so" "$out" "automation-host runs it, and is off"
assert_eq "...in the repo's .decree, with notify" "yes" "$(is_file "${R}/.decree/machines/notify/machine.yml")"
assert_eq "...its state/ decree's own folder, as every host plugin's" "no" "$( [[ -L "${R}/.decree/machines/triage/state" ]] && echo yes || echo no)"

echo ""; echo "=== list ==="
out="$(plug list)"; rc=$?
assert_eq "list changes nothing (exit 3)" "3" "$rc"
assert_has "a plugin that is on is marked on" "$(grep ' news ' <<<"$out")" "on"
assert_lacks "one that is off is not" "$(grep ' check_versions ' <<<"$out" | cut -c1-6)" "on"

echo ""; echo "=== off ==="
out="$(plug off news)"
assert_eq "off removes its file, machine and cron" "no" "$( [[ -e "${D}/plugins/news.md" || -e "${D}/machines/news/machine.yml" || -e "${D}/machines/news/cron/news.md" ]] && echo yes || echo no)"
assert_eq "...but not what is yours" "yes" "$(is_file "${D}/store/news/feeds.txt")"
out="$(plug off router)"
assert_has "...and names what it needed that nothing needs now, left on" "$out" "agent_task"
assert_eq "...which stays" "yes" "$(is_file "${D}/plugins/agent_task.md")"
plug off pull_existential >/dev/null
assert_eq "a host plugin goes off in the repo's .decree" "no" "$(is_file "${R}/.decree/machines/pull_existential/machine.yml")"

echo ""; echo "=== update ==="
printf '\n# edited here\n' >> "${D}/plugins/reconcile.md"
before="$(cksum < "${D}/plugins/reconcile.md")"
plug seed automation >/dev/null; plug on news >/dev/null
assert_eq "nothing but update changes an installed plugin" "$before" "$(cksum < "${D}/plugins/reconcile.md")"
out="$(plug update reconcile)"
assert_has "update shows what the catalog's copy changes" "$out" "-# edited here"
assert_eq "...and, asked by name, replaces it" "yes" "$(cmp -s "${D}/plugins/reconcile.md" "${R}/workspace.example/.decree/plugins/reconcile.md" && echo yes || echo no)"

echo ""; echo "=== yours ==="
printf -- '---\nname: mine\nneeds:\n  - transcribe\nmachine:\n  description: Mine.\n  initial: a\n  states:\n    a: {final: true}\nx-exist-when: a note about mine\nx-exist-skills:\n  my-skill: |\n    ---\n    name: my-skill\n    description: Mine.\n    ---\n---\n# mine\n' > "${D}/plugins/mine.md"
plug on mine >/dev/null
assert_eq "plugin on gives yours the catalog plugins it needs (transcribe's lib)" "yes" "$(is_file "${D}/lib/whisperx-transcribe.ts")"
assert_eq "...its skill" "yes" "$(is_file "${W}/.claude/skills/my-skill/SKILL.md")"
assert_has "...its note trigger" "$(yq --front-matter=extract '.machine.states.watch.emits' "${D}/plugins/note_watch.md")" "mine"
assert_lacks "...and is not in file_advise's list of the catalog's" "$(cut -f1 "${D}/plugins.tsv")" "mine"
assert_lacks "note_watch's emits on put there are not something update offers" "$(plug update note_watch)" "differs"
plug off mine >/dev/null
assert_lacks "off takes its note trigger" "$(yq --front-matter=extract '.machine.states.watch.emits' "${D}/plugins/note_watch.md")" "mine"
assert_eq "off takes the skill with it" "no" "$(is_file "${W}/.claude/skills/my-skill")"
assert_eq "the host project never gets a skill: no .claude/ in the repo" "no" "$(is_file "${R}/.claude")"

echo ""; echo "=== topics ==="
# ntfy topics: the table on the ntfy docs page is the list, and every sender names one in it.
topics=" $(awk '/^### Topics/{f=1} f && /^## /{exit} f' "${REPO_DIR}/site/docs/services/ntfy.md" | sed -n 's/^| `\([a-z-]*\)`.*/\1/p' | xargs) "
used="$(cd "${REPO_DIR}" && {
    grep -rhoE 'ntfy_topic=[a-z-]+' services/automation workspace.example | cut -d= -f2
    grep -rhoE 'ntfy_topic: (\{type: string, default: )?[a-z-]+' services/automation workspace.example | grep -oE '[a-z-]+$'
    grep -rhoE '^x-exist-topic: [a-z-]+' workspace.example/.decree/plugins | cut -d' ' -f2
    grep -hoE 'NTFY_URL\}/[a-z-]+\?' hosting/grafana/provisioning/alerting/*.yaml | sed 's#.*/##; s/?//'
    echo decree; } | sort -u)"   # decree: notify's default, and attention-notify's
for t in $used; do [[ "$topics" == *" ${t} "* ]] || _fail "ntfy topic ${t} is used and not in site/docs/services/ntfy.md's Topics table"; done
for t in $topics; do grep -qxF "$t" <<<"$used" || _fail "ntfy topic ${t} is in the Topics table and nothing sends to it"; done
_ok "every ntfy topic used is in the Topics table, and every one there is used"
unnamed="$(cd "${REPO_DIR}" && grep -rnE -- '--machine notify' services/automation workspace.example | grep -v -- '--machine notify --param ntfy_topic=' | grep -v '^workspace.example/.decree/plugins/notify.md:')"
[[ -z "$unnamed" ]] || _fail "a notify call names no topic (--machine notify --param ntfy_topic=<topic>)" "$unnamed"
_ok "every notify call names its topic"

echo ""; echo "=== comfy types ==="
# comfy's endpoints list the bindings each form fits (the Run page's lists): together, every one.
# The /comfy/video/ forms (a video's duration and size) list every video binding again, once;
# the /comfy/image/ forms (an image's size) every image binding that takes a size; the
# /comfy/edits/ forms (a batch's prompts, one by one) each batch binding, once per prompt count.
comfy="${REPO_DIR}/workspace.example/.decree/plugins/comfy.md"
bindings="$(sed -n 's#^  comfy/workflows/\([a-z0-9-]*\)\.yml: |$#\1#p' "$comfy" | sort)"
# <binding> <key>: whether its binding names a top-level key (size, items).
comfy_has() { sed -n "/^  comfy\/workflows\/$1\.yml: |$/,/^  [^ ]/p" "$comfy" | grep "^    $2:" >/dev/null; }
# <base|video|image|edits>: the types the endpoints under /comfy/<that>/ list, or the others'.
comfy_listed() {
    awk -v want="$1" '/^  - path: /{ under = ($3 ~ /^\/comfy\/(video|image|edits)\//) ? $3 : ""; sub(/^\/comfy\//, "", under); sub(/\/.*/, "", under); if (under == "") under = "base" }
        /^    patterns: \{type: "/{ if (under == want) { s = $0; sub(/^    patterns: \{type: "/, "", s); sub(/".*/, "", s); print s } }' "$comfy" |
        tr '|' '\n' | sort
}
sized=""; batches=""
for b in $bindings; do comfy_has "$b" size && sized+="${b}"$'\n'; comfy_has "$b" items && batches+="${b}"$'\n'; done
[[ -n "$bindings" ]] || _fail "comfy.md has no workflow bindings where this test reads them"
assert_eq "comfy's endpoints list each workflow binding once" "$bindings" "$(comfy_listed base)"
assert_eq "comfy's /comfy/video/ endpoints list each video binding once" "$(grep '^video-' <<<"$bindings")" "$(comfy_listed video)"
assert_eq "comfy's /comfy/image/ endpoints list each image binding with a size once" "$(grep '^image-' <<<"$sized")" "$(comfy_listed image)"
assert_eq "comfy's /comfy/edits/ endpoints list each batch binding, once per prompt count (8)" \
    "$(for b in $batches; do for _ in 1 2 3 4 5 6 7 8; do echo "$b"; done; done)" "$(comfy_listed edits)"

# Self-check canary: TEST_SELFCHECK=1 forces one failure so this suite's own
# FAIL→exit path is proven (run-all.sh selfcheck).
[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
if [ "$FAIL" -gt 0 ]; then echo "Failed:"; for n in "${FAIL_NAMES[@]}"; do echo "  - $n"; done; exit 1; fi
