#!/usr/bin/env bash
# exist.test.sh — validate that navidrome is serving, with its account made.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "navidrome" EXIST_IS_SERVICES_NAVIDROME
skip_if_disabled

probe_service "navidrome ping" navidrome 4533 /ping 200

# The Subsonic API, as a phone app calls it, with the login entrypoint.sh made: a server
# with no account serves its setup page to whoever opens it first, and this fails.
load_env_exist
U="${NAVIDROME_ADMIN_USER:-}"
P="${NAVIDROME_ADMIN_PASSWORD:-}"
PING=$(curl -sS --max-time 5 -G "http://navidrome:4533/rest/ping.view" \
    --data-urlencode "u=${U}" --data-urlencode "p=${P}" -d v=1.16.1 -d c=exist-test -d f=json 2>/dev/null || true)
if printf '%s' "$PING" | grep -q '"status":"ok"'; then
    ok "navidrome subsonic login"
else
    fail "navidrome subsonic login" "ping.view: ${PING:-no answer}" \
         "docker logs navidrome | grep '\[navidrome\]'; services/navidrome/.env"
fi

finish
