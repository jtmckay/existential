#!/usr/bin/env bash
# exist.test.sh — validate that ai-box-gate serves nothing without the fleet secret.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "ai-box" EXIST_IS_AI_AI_BOX
skip_if_disabled
load_env_exist

probe_service "ai-box-gate refuses a caller without the fleet secret" ai-box-gate 8188 / 401

finish
