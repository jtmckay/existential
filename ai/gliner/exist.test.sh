#!/usr/bin/env bash
# exist.test.sh — validate that gliner loads its model and classifies.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "gliner" EXIST_IS_AI_GLINER
skip_if_disabled

# /health answers only once the model is loaded (the server loads it before listening).
probe_service "gliner /health" gliner 8090 /health 200

finish
