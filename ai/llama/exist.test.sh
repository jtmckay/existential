#!/usr/bin/env bash
# exist.test.sh — validate that the llama.cpp router answers with the stack's key.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "llama" EXIST_IS_AI_LLAMA
skip_if_disabled
load_env_exist

probe_service "llama /health" llama 8080 /health 200

# /v1/models lists presets.ini's models, loaded or not; a 401 is every model call's 401.
CODE=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 \
    -H "Authorization: Bearer ${EXIST_FLEET_SECRET:-}" http://llama:8080/v1/models 2>/dev/null || true)
case "$CODE" in
    200) ok "llama /v1/models with the stack's key" ;;
    401) fail "llama /v1/models with the stack's key" "401" \
              "llama and the stack disagree on EXIST_FLEET_SECRET (.env.shared): ./existential.sh && docker compose up -d llama" ;;
    *)   fail "llama /v1/models with the stack's key" "HTTP ${CODE:-none}" "docker logs llama" ;;
esac

finish
