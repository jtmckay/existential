#!/usr/bin/env bash
# exist.test.sh — validate that the Qwen3-TTS server answers.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "qwen3-tts" EXIST_IS_AI_QWEN3_TTS
skip_if_disabled

# The demo server answers / once its model is loaded; the first start downloads it.
probe_service "qwen3-tts /" qwen3-tts 8000 / 200

finish
