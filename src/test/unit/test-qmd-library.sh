#!/usr/bin/env bash
# test-qmd-library.sh — the qmd_library plugin's ask script, with the engine (podman) and decree
# stubbed; its lease is held from the start, and a renew is always refused (another lease waits):
#
#   crash      a feeder that fails having embedded nothing fails the run (so it alerts), gives the
#              lease back and shows the error's first lines, where node puts the message
#   progress   a feeder that fails after embedding some goes on, as a short lease does
#
# Everything is written under a temp dir, removed in the trap.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
[[ -f "${REPO_DIR}/.env.exist.shared" ]] || REPO_DIR="/repo"
command -v yq >/dev/null 2>&1 || { echo "skipped — yq not available (run inside existential-adhoc)"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "skipped — jq not available (run inside existential-adhoc)"; exit 0; }

PASS=0; FAIL=0; FAIL_NAMES=()
_ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
_fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); }
assert_eq()  { if [[ "$2" == "$3" ]]; then _ok "$1"; else _fail "$1" "expected=$2 got=$3"; fi; }
assert_has() { if [[ "$2" == *"$3"* ]]; then _ok "$1"; else _fail "$1" "missing: $3 in: $2"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
yq --front-matter=extract -r '.scripts["ask.sh"]' "${REPO_DIR}/workspace.example/.decree/plugins/qmd_library.md" > "${TMP}/ask.sh"
mkdir -p "${TMP}/bin"

# podman: pending is the count in $TMP/pending; the feeder fails, taking off what $TMP/embeds says.
cat > "${TMP}/bin/podman" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    "ps "*) echo running ;;
    *" pending") cat "$T/pending" ;;
    *" vectors "*)
        echo $(( $(cat "$T/pending") - $(cat "$T/embeds") )) > "$T/pending"
        echo "FATAL ERROR: Reached heap limit Allocation failed - JavaScript heap out of memory"
        for i in $(seq 1 60); do echo " ${i}: 0xe85a98 [node]"; done
        exit 134 ;;
esac
EOF
# decree: the lease is L1, held from the emit; every reply is logged.
cat > "${TMP}/bin/decree" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    emit) printf "{\"state\":\"held\",\"holder\":\"qmd_library\",\"expires\":\"2099-01-01T00:00:00Z\"}\n" \
              > .decree/machines/lease_gpu/state/status/leases/L1.json; echo L1 ;;
    reply) echo "$2 $3" >> "$T/replies" ;;
esac
EOF
printf '#!/bin/sh\n' > "${TMP}/bin/sleep"
chmod +x "${TMP}/bin/"*

run() {
    local w="${TMP}/w-$1"
    mkdir -p "${w}/.decree/machines/lease_gpu/state/status/leases"
    echo 100 > "${TMP}/pending"; echo "$2" > "${TMP}/embeds"; : > "${TMP}/replies"
    (cd "$w" && T="$TMP" PATH="${TMP}/bin:$PATH" bash "${TMP}/ask.sh" 2>&1; echo "rc=$?")
}

echo ""; echo "=== crash ==="
out="$(run crash 0)"
assert_has "the run fails" "$out" "rc=1"
assert_has "...saying the feeder embedded nothing" "$out" "the feeder failed with nothing embedded"
assert_has "...with node's message" "$out" "JavaScript heap out of memory"
assert_eq "...and the lease given back" "L1 release" "$(cat "${TMP}/replies")"

echo ""; echo "=== progress ==="
out="$(run progress 10)"
assert_has "a feeder that embedded some does not fail the run" "$out" "rc=0"
assert_has "...it says it stopped early" "$out" "the feeder stopped early"
assert_has "...and goes on to the renew" "$out" "90 article(s) pending; another lease waits"

[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
[[ ${FAIL} -eq 0 ]] || { printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; }
