#!/usr/bin/env bash
# exist.test.sh — validate the decree daemons' supporting state and the two APIs.
#
# Read-only by design: an inbox file is something a daemon *executes*, so this
# observes each project and never queues a message, and the API gets no
# authenticated POST — only /healthz and the rejection paths.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "automation" EXIST_IS_SERVICES_AUTOMATION
skip_if_disabled

# ── 1. Rendered state ────────────────────────────────────────────────────────

file_present "decree inbox present" /repo/workspace/.decree/inbox
file_present "first note present" /repo/workspace/notes/my-first-note.md
# entrypoint.sh writes it on the daemon's first start.
file_present "decree skill for claude present" /repo/workspace/.claude/skills/decree/SKILL.md

if [[ "${EXIST_IS_SERVICES_AUTOMATION_BACKUP:-false}" == true ]]; then
    # Its project is the repo's own .decree; nothing in it runs until a backup plugin is on.
    file_present "automation-backup inbox present" /repo/.decree/inbox
fi

# ── 2. The automation API (automation-api) ─────────────────────────────────

# Its listen port is decree-go's own default, which the compose file and caddy's
# Caddyfile name too.
API="http://automation-api:8801"

http_probe "API /healthz" "${API}/healthz" 200
# The same endpoint through caddy, so "API down" stays distinguishable from
# "caddy/pihole routing broken".
probe_caddy "API /healthz" automation /healthz 200

# Each of these consumes one slot of the failure rate limiter (rate_fail_max in
# workspace/.decree/decree-go.yml, default 10 per 60s): in memory, self-healing
# within the window, and why this stays at three requests. decree-go's own suite
# covers the rest. 429 is accepted beside the specific code: a rerun inside one
# window exhausts the budget, and a rejected request is still rejected.

http_probe_any "unauthenticated POST rejected" "${API}/notify" '^(401|429)$' 5 \
    -X POST --data-binary 'exist.test.sh probe'

http_probe_any "bad bearer token rejected" "${API}/notify" '^(401|429)$' 5 \
    -X POST --data-binary 'exist.test.sh probe' \
    -H 'Authorization: Bearer not-the-real-secret'

http_probe_any "unknown path 404s" "${API}/exist-test-no-such-endpoint" '^(404|429)$' 5 \
    -X POST --data-binary 'exist.test.sh probe'

# ── 3. The host API (automation-host-api) ────────────────────────────────────

# An authenticated POST queues work for the host daemon, so only /healthz and a refusal.
if [[ "${EXIST_IS_SERVICES_AUTOMATION_HOST_API:-false}" == true ]]; then
    http_probe "host API /healthz" "http://automation-host-api:8801/healthz" 200
    # A path it serves (an unknown one is a 404 before the key is asked): the controller's
    # fleet_registry, else a GPU box's lease_gpu.
    if [[ -f "${REPO_DIR:-/repo}/.decree/plugins/fleet_registry.md" ]]; then p=/fleet/offers m=GET; else p=/gpu/llm/exist-test m=POST; fi
    http_probe_any "host API refuses a request without the fleet secret" \
        "http://automation-host-api:8801${p}" '^(401|429)$' 5 -X "$m"
fi

finish
