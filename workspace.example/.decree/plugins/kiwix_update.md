---
name: kiwix_update
x-exist-topic: host
x-exist-project: host
machine:
  description: Bring Kiwix's ZIM files (ai/kiwix, KIWIX_ZIMS) to the newest copy, checked against Kiwix's sha256 and served before the old copy is deleted.
  initial: update
  states:
    update:
      invoke:
        # English Wikipedia with pictures is ~119 GiB: a slow line takes a day.
        script: {name: update, timeout: 48h}
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
scripts:
  update.sh: |
    #!/usr/bin/env bash
    # kiwix_update: ai/kiwix/kiwix-update.sh, in the kiwix container, where the files
    # are (kiwix_data, on the NAS). It downloads only a copy newer than the one it has,
    # resumes one a run left half done, and refuses one that does not fit.
    #
    #   docker exec automation-host decree emit --machine kiwix_update </dev/null
    set -euo pipefail
    if [ "$(docker inspect -f '{{.State.Running}}' kiwix 2>/dev/null)" != true ]; then
        echo "kiwix_update: the kiwix container is not running here (EXIST_IS_AI_KIWIX=true, then docker compose up -d kiwix)" >&2
        exit 1
    fi
    docker exec kiwix sh /scripts/kiwix-update.sh
cron:
  kiwix-update.md: |
    ---
    cron: "30 3 * * 1"
    machine: kiwix_update
    ---

    Every Monday night, the newest copy of each of Kiwix's ZIM files: Kiwix publishes
    English Wikipedia about twice a year, so most weeks this only checks.

    `./existential.sh plugin on kiwix_update` turns it on.
---
# kiwix_update

Bring Kiwix's ZIM files (ai/kiwix, KIWIX_ZIMS) to the newest copy, checked against Kiwix's
sha256 and served before the old copy is deleted. The first run downloads the whole of them.
