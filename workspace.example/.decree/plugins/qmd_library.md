---
name: qmd_library
x-exist-topic: host
x-exist-project: host
needs: [lease_gpu]
machine:
  description: While qmd-library has articles without vectors, ask lease_gpu for the card in embed mode, 30 minutes at a time, and feed the vectors into Qdrant while it is held; renewed while nobody else waits, given back as soon as anybody does or nothing is pending.
  initial: ask
  states:
    ask:
      invoke:
        # Up to lease_gpu's 30m wait for the card, then up to 11h of renewed leases.
        script: {name: ask, timeout: 12h}
      transitions: {done: done}
      emits: [lease_gpu]
    done: {final: true}
    failed: {final: true}
scripts:
  ask.sh: |
    #!/usr/bin/env bash
    # ask — qmd-library's vectors (ai/qmd-library), in leases: a 30-minute `embed` lease, which
    # starts qmd-library-embed (the embedding servers); while it is held, the feeder in
    # qmd-library-search (library.ts embed) writes vectors into Qdrant until a minute before it
    # expires. Then the lease is renewed, which lease_gpu refuses while another lease waits: the
    # card goes to it (ComfyUI, the LLMs wait at most 30 minutes) and the next run asks again.
    # The feeder goes on from what has no vectors yet. Runs in automation-host, in the checkout,
    # with the host's engine.
    set -euo pipefail
    engine="$(command -v podman || command -v docker || true)"
    [[ -n "$engine" ]] || { echo "qmd_library: no container engine"; exit 0; }
    leases=.decree/machines/lease_gpu/state/status/leases
    # Articles without vectors: blank when qmd-library-search does not answer.
    pending() { "$engine" exec qmd-library-search /entrypoint.sh pending 2>/dev/null | grep -x '[0-9]*' || true; }
    state() { jq -r '.state // "waiting"' "${leases}/${1}.json" 2>/dev/null || echo waiting; }
    expires() { date -d "$(jq -r '.expires // empty' "${leases}/${1}.json" 2>/dev/null)" +%s 2>/dev/null || echo 0; }
    n="$(pending)"
    [[ "${n:-0}" -gt 0 ]] || { echo "qmd_library: nothing to embed"; exit 0; }
    for f in "${leases}"/*.json; do
        [[ -f "$f" ]] || continue
        if jq -e '.holder == "qmd_library" and (.state | IN("waiting", "swapping", "granted", "held"))' "$f" >/dev/null 2>&1; then
            echo "qmd_library: ${n} article(s) pending; lease $(basename "$f" .json) is already $(state "$(basename "$f" .json)")"
            exit 0
        fi
    done
    id="$(echo | decree emit --machine lease_gpu --param resource=gpu --param mode=embed --param holder=qmd_library --param duration=30m | tail -n 1)"
    echo "qmd_library: ${n} article(s) pending; asked for the card (lease ${id})"
    end=$(( $(date +%s) + 11 * 3600 ))
    while :; do
        case "$(state "$id")" in
            held|granted)
                # A card already in embed mode is granted without a swap, which is what starts it.
                [[ -n "$("$engine" ps -q --filter name='^qmd-library-embed$')" ]] \
                    || "$engine" compose --profile lease up -d --no-deps qmd-library-embed >/dev/null
                until=$(( $(expires "$id") - 60 ))
                was="$n"
                if out="$("$engine" exec qmd-library-search /entrypoint.sh vectors "$until" 2>&1)"; then
                    tail -n 3 <<<"$out"
                    n="$(pending)"
                else
                    n="$(pending)"
                    # A feeder that fails having embedded nothing fails again at once: the run
                    # fails (Grafana's failed-run alert), with the error's first lines, where
                    # node puts the message.
                    if [[ -n "$was" && "${n:-$was}" -ge "$was" ]]; then
                        decree reply "$id" release >/dev/null 2>&1 || true
                        echo "qmd_library: the feeder failed with nothing embedded; lease ${id} given back"
                        sed -n 1,40p <<<"$out"
                        exit 1
                    fi
                    echo "qmd_library: the feeder stopped early (${engine##*/} logs qmd-library-embed)"
                    tail -n 20 <<<"$out"
                fi
                if [[ "${n:-1}" == 0 ]]; then
                    decree reply "$id" release >/dev/null
                    echo "qmd_library: every article has vectors; lease ${id} given back"
                    exit 0
                fi
                if (( $(date +%s) > end )); then
                    decree reply "$id" release >/dev/null
                    echo "qmd_library: ${n} article(s) pending; lease ${id} given back after 11h, the next run asks again"
                    exit 0
                fi
                before="$(expires "$id")"
                decree reply "$id" renew >/dev/null 2>&1 || true
                sleep 5
                if [[ "$(expires "$id")" == "$before" ]]; then
                    echo "qmd_library: ${n} article(s) pending; another lease waits, so lease ${id} ends and the next run asks again"
                    decree reply "$id" release >/dev/null 2>&1 || true
                    exit 0
                fi ;;
            waiting|swapping) sleep 30 ;;
            *) echo "qmd_library: lease ${id} $(state "$id"); ${n:-?} article(s) still pending"; exit 0 ;;
        esac
    done
  requirements: |
    # kind    name    version   source
    command   bash
    command   jq
cron:
  qmd-library.md: |
    ---
    cron: "*/10 * * * *"
    machine: qmd_library
    ---

    Every ten minutes: if qmd-library has articles without vectors, an embed lease, fed until nothing is pending or another lease waits.
---
# qmd_library

Gives `ai/qmd-library`'s articles their vectors on the GPU in turns. Every ten minutes, while any
article has none, it asks `lease_gpu` for the card in `embed` mode for 30 minutes (holder
`qmd_library`), unless a lease of its own already waits or holds it. The lease starts
`qmd-library-embed`, four llama.cpp servers of the embedding model, and the run feeds them
(`library.ts embed`, in `qmd-library-search`) into Qdrant (`qmd-library-vectors`) until a minute
before the lease expires, then renews it. `lease_gpu` refuses the renewal while another lease
waits, so a ComfyUI job or a model call waits at most 30 minutes; the run then gives the card
back and the next one asks again, going on from what has no vectors yet. It gives the card back
as soon as nothing is pending. A host plugin, in the repo's own `.decree`, beside `lease_gpu`:
`./existential.sh plugin on qmd_library`.
