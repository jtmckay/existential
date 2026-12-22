#!/usr/bin/env bash
# test-fleet-lease.sh — how a lease on another host's GPU waits, and how it stops waiting, with
# curl, sleep and the clock stubbed (a sleep moves the clock; nothing waits for real):
#
#   granted     a lease that waits its turn, then is granted, prints its id
#   ended       a lease the host ends (failed) is given up at once (2), saying so
#   stopped     the host's offer goes from the controller: given up three minutes later
#               (2), the lease released; a controller that does not answer is not that
#   stalled     a status that has not moved for FLEET_STALL, a lease the card no longer
#               lists: given up (2)
#   hold        a person's long hold: the status does not move, but the card lists the
#               lease, so it waits on; a long swap is a wait too
#   use         fleet_use returns 1, never 3 (no fleet), when a lease it asked for failed
#   model       model_base fails on a failed lease and never calls EXIST_MODEL_URL
#   backoff     model_backoff sleeps a retried attempt's value, nothing on the first
#   settle      lease_gpu's settle ends a status leave left open, and fails saying so
#   swap        a swap past LEASE_SWAP_LIMIT gives up, naming what it waited for
#
# Everything is written under a temp dir, removed in the trap.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
[[ -f "${REPO_DIR}/.env.exist.shared" ]] || REPO_DIR="/repo"
command -v yq >/dev/null 2>&1 || { echo "skipped — yq not available (run inside existential-adhoc)"; exit 0; }

PASS=0; FAIL=0; FAIL_NAMES=()
_ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
_fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); }
assert_eq()  { if [[ "$2" == "$3" ]]; then _ok "$1"; else _fail "$1" "expected=$2 got=$3"; fi; }
assert_has() { if [[ "$2" == *"$3"* ]]; then _ok "$1"; else _fail "$1" "missing: $3 in: $2"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
P="${REPO_DIR}/workspace.example/.decree/plugins"
lib() { yq --front-matter=extract -r ".[\"x-exist-lib\"][\"$2\"]" "${P}/$1.md"; }
script() { yq --front-matter=extract -r ".scripts[\"$2\"]" "${P}/$1.md"; }
lib fleet fleet.sh > "${TMP}/fleet.sh"
mkdir -p "${TMP}/w/.decree/lib"
cp "${TMP}/fleet.sh" "${TMP}/w/.decree/lib/fleet.sh"
lib model model.sh > "${TMP}/w/.decree/lib/model.sh"

# The stubs. The clock is NOW, which sleep moves. One host, h1, offers llm; its lease L1's
# status is what status() says at NOW, per the scenario in SCEN; every POST is logged.
STUBS='
NOW=1000000 T0=1000000
sleep() { NOW=$((NOW + ${1%.*})); echo "$NOW" > "$CLOCK"; }
date() { if [ "${1:-}" = +%s ]; then echo "$NOW"; else command date "$@"; fi; }
offer() { printf "{\"service\":\"llm\",\"url\":\"http://h1:8080/v1\",\"models\":[{\"id\":\"m1\"}],\"lease\":\"http://h1:8801/gpu/llm\",\"api\":\"http://h1:8801\",\"host\":\"h1\",\"at\":%s}" "$1"; }
t() { echo $((NOW - T0)); }
status() {
    case "$SCEN" in
        granted)  [ "$(t)" -lt 60 ] && echo "{\"state\":\"waiting\",\"position\":1}" || echo "{\"state\":\"granted\"}" ;;
        ended)    echo "{\"state\":\"failed\"}" ;;
        stopped|stalled|noanswer|nocard) echo "{\"state\":\"waiting\",\"position\":2}" ;;
        hold)     [ "$(t)" -lt 1500 ] && echo "{\"state\":\"waiting\",\"position\":1}" ||
                  { [ "$(t)" -lt 2700 ] && echo "{\"state\":\"swapping\"}" || echo "{\"state\":\"granted\"}"; } ;;
    esac
}
curl() {
    local url="${@: -1}" post=""
    [[ " $* " == *" -X POST "* ]] && post=1
    case "$url" in
        */fleet/offers)
            case "$SCEN" in
                stopped)  [ "$(t)" -gt 120 ] && echo "[$(offer $((NOW - 2000)))]" || echo "[$(offer "$NOW")]" ;;
                noanswer) [ "$(t)" -gt 120 ] && return 7; echo "[$(offer "$NOW")]" ;;
                *)        echo "[$(offer "$NOW")]" ;;
            esac ;;
        */gpu/llm/*) echo "POST $url" >> "$LOG"; echo "{\"id\":\"L1\"}" ;;
        */gpu/lease/L1/*) echo "POST $url" >> "$LOG" ;;
        */gpu/lease/L1) status ;;
        */gpu) [ "$SCEN" = nocard ] && return 7
               [ "$SCEN" = hold ] && echo "{\"queue\":[{\"lease\":\"L1\"}],\"holders\":[{\"lease\":\"M\"}]}" ||
                   echo "{\"queue\":[],\"holders\":[{\"lease\":\"M\"}]}" ;;
        */chat/completions) echo "POST $url" >> "$LOG"; echo "{\"choices\":[{\"message\":{\"content\":\"hi\"}}]}" ;;
        *) return 22 ;;
    esac
}
'
# lease <scenario> [env...]: fleet_lease of h1's llm offer; prints "rc<TAB>stdout<TAB>stderr<TAB>log<TAB>seconds".
lease() {
    local scen="$1"; shift
    : > "${TMP}/log"
    echo 1000000 > "${TMP}/clock"
    env "$@" SCEN="$scen" LOG="${TMP}/log" CLOCK="${TMP}/clock" EXIST_FLEET_SECRET=s EXIST_FLEET_URL=http://reg bash -c "
        $STUBS
        source '${TMP}/fleet.sh'
        rc=0; out=\"\$(fleet_lease \"\$(offer \$NOW)\" me-llm 2>'${TMP}/err')\" || rc=\$?
        printf '%s\t%s\t%s\t%s\t%s\n' \"\$rc\" \"\$out\" \"\$(tr '\n' ' ' <'${TMP}/err')\" \"\$(tr '\n' ' ' <'${TMP}/log')\" \$((\$(cat '${TMP}/clock') - 1000000))"
}
field() { cut -f"$1" <<<"$2"; }

r="$(lease granted)"
assert_eq "granted: a lease that waits its turn, then is granted, prints its id" "0 L1" "$(field 1 "$r") $(field 2 "$r")"

r="$(lease ended)"
assert_eq "ended: a lease the host ends is given up at once (2)" "2" "$(field 1 "$r")"
assert_has "...saying how it ended" "$(field 3 "$r")" "lease L1 on h1 ended: failed"

r="$(lease stopped)"
assert_eq "stopped: a host whose offer is gone from the controller: given up (2)" "2" "$(field 1 "$r")"
assert_has "...saying the host stopped reporting" "$(field 3 "$r")" "h1 stopped reporting to the controller"
assert_has "...and the lease is released" "$(field 4 "$r")" "POST http://h1:8801/gpu/lease/L1/release"
s="$(field 5 "$r")"
if [ "$s" -ge 240 ] && [ "$s" -le 400 ]; then _ok "...three minutes after the offer went (${s}s)"; else _fail "...three minutes after the offer went" "after ${s}s"; fi

r="$(lease noanswer FLEET_WAIT=1200)"
assert_eq "...a controller that does not answer is not a host gone: it waits on" "2 " "$(field 1 "$r") $(field 3 "$r" | grep -o 'stopped reporting' || true)"
assert_has "...(to FLEET_WAIT, here)" "$(field 3 "$r")" "not granted within 1200s"

r="$(lease stalled)"
assert_eq "stalled: unmoved for FLEET_STALL, and the card no longer lists it: given up (2)" "2" "$(field 1 "$r")"
assert_has "...saying so" "$(field 3 "$r")" "its status has not moved for 30 minutes (waiting) and the card no longer lists it; given up"
s="$(field 5 "$r")"
if [ "$s" -ge 1800 ] && [ "$s" -le 1950 ]; then _ok "...after 30 minutes, the default, and two checks (${s}s)"; else _fail "...after 30 minutes, the default, and two checks" "after ${s}s"; fi
assert_has "...and the lease is released" "$(field 4 "$r")" "POST http://h1:8801/gpu/lease/L1/release"
r="$(lease stalled FLEET_STALL=600)"
s="$(field 5 "$r")"
if [ "$s" -ge 600 ] && [ "$s" -le 750 ]; then _ok "...FLEET_STALL sets it (${s}s)"; else _fail "...FLEET_STALL sets it" "after ${s}s"; fi

r="$(lease nocard FLEET_STALL=600 FLEET_WAIT=1200)"
assert_eq "...a card that does not answer is not one that lost it: it waits on" "2 not granted within 1200s" \
    "$(field 1 "$r") $(field 3 "$r" | grep -o 'not granted within 1200s')"

r="$(lease hold FLEET_STALL=600)"
assert_eq "hold: unmoved past FLEET_STALL while the card lists it, then a 20m swap: a wait, granted" "0 L1" "$(field 1 "$r") $(field 2 "$r")"

# fleet_use: a lease asked for and ended is 1, though by then no host offers it (3 before).
r="$(SCEN=stopped LOG="${TMP}/log" CLOCK="${TMP}/clock" EXIST_FLEET_SECRET=s EXIST_FLEET_URL=http://reg FLEET_STATE_DIR="${TMP}/fs" bash -c "
    $STUBS
    source '${TMP}/fleet.sh'
    rc=0; fleet_use llm 2>/dev/null || rc=\$?; echo \$rc")"
assert_eq "use: fleet_use returns 1, not 3 (no fleet), when its lease failed" "1" "$r"

# model_base: the failed lease fails the call, and EXIST_MODEL_URL is never asked.
: > "${TMP}/log"
r="$(cd "${TMP}/w" && SCEN=ended LOG="${TMP}/log" CLOCK="${TMP}/clock" EXIST_FLEET_SECRET=s EXIST_FLEET_URL=http://reg FLEET_STATE_DIR="${TMP}/fs2" \
    EXIST_MODEL_URL=http://gateway/v1 EXIST_MODEL_CHAT=m1 bash -c "
    $STUBS
    source .decree/lib/model.sh
    rc=0; model_chat sys user 2>'${TMP}/err' || rc=\$?; echo \$rc")"
assert_eq "model: model_chat fails when the lease fails" "1" "$r"
assert_has "...saying no other address is tried" "$(cat "${TMP}/err")" "not trying another address"
assert_eq "...and EXIST_MODEL_URL (the gateway) is never called" "" "$(grep -o 'http://gateway[^ ]*' "${TMP}/log" || true)"

# model_backoff: the attempt's value, in s, m or h.
bo() { (cd "${TMP}/w" && DECREE_ATTEMPT_VALUE="$1" bash -c 'sleep() { echo "slept $1"; }; source .decree/lib/model.sh; model_backoff 2>/dev/null; echo end'); }
assert_eq "backoff: a first attempt (0) does not wait" "end" "$(bo 0)"
assert_eq "...nor one with no value (attempts: n)" "end" "$(bo '')"
assert_eq "...5m waits 300 s" "slept 300 end" "$(bo 5m | tr '\n' ' ' | sed 's/ $//')"
assert_eq "...1h waits 3600 s" "slept 3600 end" "$(bo 1h | tr '\n' ' ' | sed 's/ $//')"
for p in news meal_plan; do
    assert_eq "...$p's model step retries with it" '["0","5m","15m","30m"]' \
        "$(yq --front-matter=extract -o=json -I=0 '[.machine.states[] | select(.invoke.script.attempts) | .invoke.script.attempts][0]' "${P}/${p}.md")"
done

# settle: leave (stubbed) left the status open; settle ends it.
M="${TMP}/h/.decree/machines/lease_gpu"
mkdir -p "${M}/scripts" "${M}/state/status/leases"
script lease_gpu settle.sh > "${M}/scripts/settle.sh"
settle() {  # <leave.sh body> <DECREE_STATE>
    printf '%s\n' "$1" > "${M}/scripts/leave.sh"
    printf '{"run":"L1","state":"waiting","position":2}\n' > "${M}/state/status/leases/L1.json"
    (cd "${TMP}/h" && DECREE_MACHINE=lease_gpu DECREE_STATE_DIR="${M}/state" DECREE_MESSAGE_ID=L1 DECREE_STATE="$2" \
        bash "${M}/scripts/settle.sh" 2>&1; echo "rc=$?")
}
r="$(settle 'exit 0' failed)"
assert_has "settle: a status leave left open is ended, failed for a failed lease" "$(jq -c '{state, ended: (.ended != null), position}' "${M}/state/status/leases/L1.json")" '{"state":"failed","ended":true,"position":null}'
assert_has "...and settle fails, saying so" "$r" "rc=1"
r="$(settle "jq '.state = \"failed\" | .ended = \"x\"' \"${M}/state/status/leases/L1.json\" > \"${TMP}/s\" && mv \"${TMP}/s\" \"${M}/state/status/leases/L1.json\"" failed)"
assert_eq "...leave run again ends it: settle passes" "settle: leave had left this lease's status open; it is ended now rc=0" "$(tr '\n' ' ' <<<"$r" | sed 's/ $//')"

# swap: ComfyUI busy past LEASE_SWAP_LIMIT: the swap gives up, naming what it waited for.
mkdir -p "${M}/scripts/swap"
script lease_gpu containers.sh > "${M}/scripts/containers.sh"
printf 'EXIST_IS_AI_COMFYUI=true\nEXIST_FLEET_SECRET=s\n' > "${TMP}/h/.env.shared"
r="$(cd "${TMP}/h" && LEASE_SWAP_LIMIT=60 bash -c "
    NOW=1000000
    sleep() { NOW=\$((NOW + \$1)); }
    date() { if [ \"\${1:-}\" = +%s ]; then echo \"\$NOW\"; else command date \"\$@\"; fi; }
    curl() { echo '{\"queue_running\":[[1]],\"queue_pending\":[]}'; }
    export SWAP_DEADLINE=\$((NOW + LEASE_SWAP_LIMIT))
    source '${M}/scripts/containers.sh'
    rc=0; free_comfy 2>&1 || rc=\$?; echo \"rc=\$rc after \$((NOW - 1000000))s\"")"
assert_has "swap: a ComfyUI queue busy past LEASE_SWAP_LIMIT fails the swap" "$r" "rc=1 after 60s"
assert_has "...naming what it waited for" "$r" "swap: gave up after 1 minutes waiting for ComfyUI's queue to empty"
assert_eq "...gpu.sh sets the deadline from LEASE_SWAP_LIMIT (default 1h)" "1" \
    "$(script lease_gpu swap/gpu.sh | grep -c 'SWAP_DEADLINE=\$(( \$(date +%s) + \${LEASE_SWAP_LIMIT:-3600} ))')"
assert_eq "...and the step's own timeout is past it" "70m" \
    "$(yq --front-matter=extract -r '.machine.states.swap.invoke.script.timeout' "${P}/lease_gpu.md")"
assert_eq "...a lease that ends runs settle after leave" "leave settle leave settle" \
    "$(yq --front-matter=extract -r '.machine.states.done.onentry[], .machine.states.failed.onentry[]' "${P}/lease_gpu.md" | tr '\n' ' ' | sed 's/ $//')"

# Self-check canary: TEST_SELFCHECK=1 forces one failure so this suite's own
# failure path is exercised.
[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]] || { printf '  failed: %s\n' "${FAIL_NAMES[@]}"; exit 1; }
