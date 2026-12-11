#!/usr/bin/env bash
# peers — what the other hosts offer, asked of the controller: every host's report_host sends
# its offers to the controller's fleet_registry, and this reads them (GET /fleet/offers).
#   ./existential.sh run peers [<service>] [--json]     every host's offers, or one service's
#   ./existential.sh run peers lease <host> <service> <client>
#                                   ask that host for its card, wait until it is held, print the id
#   ./existential.sh run peers release <host> <service> <id>   give the lease back
# A lease needs EXIST_FLEET_SECRET in .env.shared, the same on every host.
#
# The same code as the stack's decree scripts: the fleet lib (workspace.example/.decree/plugins/fleet.md).
# Runs on the host, a Mac included: bash 3.2. Needs curl and jq.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
die() { echo "peers: $*" >&2; exit 1; }
for t in curl jq; do command -v "$t" >/dev/null 2>&1 || die "needs ${t} on this host"; done
env_get() { grep -E "^$1=" "${REPO_DIR}/.env.shared" 2>/dev/null | head -1 | cut -d= -f2-; }

lib="$(mktemp)"; trap 'rm -f "$lib"' EXIT
# The lib as the plugin file holds it: x-exist-lib's fleet.sh, indented four.
awk 'f && (/^[^ ]/ || /^ [^ ]/ || /^  [^ ]/) { exit } f { sub(/^    /, ""); print } /^  fleet\.sh: \|$/ { f = 1 }' \
    "${REPO_DIR}/workspace.example/.decree/plugins/fleet.md" > "$lib"
# shellcheck source=/dev/null
. "$lib"

# The controller's fleet_registry: https://model-gateway.<EXIST_CONTROLLER>/fleet, through its
# Caddy; on the controller (no EXIST_CONTROLLER), its own automation-host-api on loopback.
EXIST_FLEET_URL="http://127.0.0.1:8801"
ctl="$(env_get EXIST_CONTROLLER)"
[[ -z "$ctl" ]] || EXIST_FLEET_URL="https://model-gateway.${ctl}"
EXIST_FLEET_SECRET="$(env_get EXIST_FLEET_SECRET)"

# The one offer of <service> by <host>, or fail.
offer_of() {
    local o
    o="$(fleet_offers "$2" | jq -c --arg h "$1" 'select(.host == $h)' | head -n 1)"
    [[ -n "$o" ]] || die "${1} offers no ${2} (./existential.sh run peers)"
    [[ -n "$(jq -r '.lease // empty' <<<"$o")" ]] || die "${1}'s ${2} takes no lease"
    [[ -n "$EXIST_FLEET_SECRET" ]] || die "set EXIST_FLEET_SECRET in .env.shared, the same on every host"
    echo "$o"
}

case "${1:-}" in
    lease)
        [[ $# -eq 4 ]] || die "usage: peers lease <host> <service> <client>"
        fleet_lease "$(offer_of "$2" "$3")" "$4" || die "${2} did not lease its ${3}" ;;
    release)
        [[ $# -eq 4 ]] || die "usage: peers release <host> <service> <id>"
        fleet_answer "$(offer_of "$2" "$3")" "$4" release || die "${2} did not take the release"
        echo "peers: released ${4} on ${2}" ;;
    *)
        json=false svc=""
        for a in "$@"; do if [[ "$a" == --json ]]; then json=true; else svc="$a"; fi; done
        all="$(fleet_offers "$svc")" || die "the fleet_registry at ${EXIST_FLEET_URL}/fleet did not answer"
        if $json; then jq -s -c . <<<"$all"; exit 0; fi
        [[ -n "$all" ]] || { echo "No host offers ${svc:-anything} (reports from the last 15 minutes)."; exit 0; }
        jq -r '[.host, .service, .url, (if .lease then "lease " + .lease + "/<client>"
            elif .start then "start " + .start else "-" end)] | @tsv' <<<"$all" |
            while IFS=$'\t' read -r h s u how; do printf '%-16s %-8s %-40s %s\n' "$h" "$s" "$u" "$how"; done ;;
esac
