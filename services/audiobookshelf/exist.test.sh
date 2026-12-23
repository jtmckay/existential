#!/usr/bin/env bash
# exist.test.sh — validate that audiobookshelf is serving, with its account made.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "audiobookshelf" EXIST_IS_SERVICES_AUDIOBOOKSHELF
skip_if_disabled

probe_service "audiobookshelf health" audiobookshelf 13378 /healthcheck 200

# A server with no root user serves its setup page to whoever opens it first:
# entrypoint.sh should have made the account, so that is a failure, not a state.
STATUS=$(curl -sS --max-time 5 "http://audiobookshelf:13378/status" 2>/dev/null || true)
if printf '%s' "$STATUS" | grep -q '"isInit":true'; then
    ok "audiobookshelf has its account"
else
    fail "audiobookshelf has its account" "GET /status: ${STATUS:-no answer}" \
         "docker logs audiobookshelf | grep '\[audiobookshelf\]'; services/audiobookshelf/.env"
fi

finish
