#!/usr/bin/env bash
# ai-box — pre-startup: the ai-box network, which ai-box-gate and lease_gpu's GPU containers
# share. External to compose (lease_gpu's containers are not compose's), so made here, before
# `up`: a missing external network fails the whole stack's `docker compose up`. Idempotent.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "${SCRIPT_DIR}/../../src/utils/adhoc.sh"
adhoc_find_runtime || { echo "  ai-box: no docker or podman, so no ai-box network yet" >&2; exit 0; }
$DOCKER_CMD network inspect ai-box >/dev/null 2>&1 || $DOCKER_CMD network create ai-box >/dev/null
