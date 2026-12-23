---
name: qmd_library
x-exist-topic: host
x-exist-project: host
needs: [lease_gpu]
machine:
  description: While qmd-library has documents without vectors, ask lease_gpu for the card in embed mode for two hours, unless a lease of its own already waits or holds it, and give it back as soon as none is pending.
  initial: ask
  states:
    ask:
      invoke:
        # Up to lease_gpu's 30m wait for the card, then the lease's two hours.
        script: {name: ask, timeout: 3h}
      transitions: {done: done}
      emits: [lease_gpu]
    done: {final: true}
    failed: {final: true}
scripts:
  ask.sh: |
    #!/usr/bin/env bash
    # ask — one embed lease at a time for qmd-library (ai/qmd-library), in turns: a lease of two
    # hours, given back as soon as nothing is pending, after which the card goes to whoever
    # waits (ComfyUI, the LLMs) and the next half-hour's run asks again. qmd-library-embed,
    # which the lease starts, goes on from what is still pending. Runs in automation-host, in
    # the checkout, with the host's engine.
    set -euo pipefail
    engine="$(command -v podman || command -v docker || true)"
    [[ -n "$engine" ]] || { echo "qmd_library: no container engine"; exit 0; }
    leases=.decree/machines/lease_gpu/state/status/leases
    # Documents without vectors: blank when qmd-library does not answer, 0 when its status has
    # no Pending line (qmd prints one only while some are).
    pending() {
        local s n
        s="$("$engine" exec qmd-library qmd status 2>/dev/null)" && grep -q 'Total:' <<< "$s" || return 0
        n="$(sed -n 's/^ *Pending: *\([0-9]*\).*/\1/p' <<< "$s")"
        echo "${n:-0}"
    }
    state() { jq -r '.state // "waiting"' "${leases}/${1}.json" 2>/dev/null || echo waiting; }
    n="$(pending)"
    [[ "${n:-0}" -gt 0 ]] || { echo "qmd_library: nothing to embed"; exit 0; }
    for f in "${leases}"/*.json; do
        [[ -f "$f" ]] || continue
        if jq -e '.holder == "qmd_library" and (.state | IN("waiting", "swapping", "granted", "held"))' "$f" >/dev/null 2>&1; then
            echo "qmd_library: ${n} document(s) pending; lease $(basename "$f" .json) is already $(state "$(basename "$f" .json)")"
            exit 0
        fi
    done
    id="$(echo | decree emit --machine lease_gpu --param resource=gpu --param mode=embed --param holder=qmd_library --param duration=2h | tail -n 1)"
    echo "qmd_library: ${n} document(s) pending; asked for the card (lease ${id})"
    # Held until nothing is pending, then given back; a lease that ends first ends this run.
    while :; do
        case "$(state "$id")" in
            held|granted)
                n="$(pending)"
                if [[ "$n" == 0 ]]; then
                    decree reply "$id" release >/dev/null
                    echo "qmd_library: every document has vectors; lease ${id} given back"
                    exit 0
                fi ;;
            waiting|swapping) ;;
            *) echo "qmd_library: lease ${id} $(state "$id"); ${n:-?} document(s) still pending"; exit 0 ;;
        esac
        sleep 60
    done
  requirements: |
    # kind    name    version   source
    command   bash
    command   jq
cron:
  qmd-library.md: |
    ---
    cron: "*/30 * * * *"
    machine: qmd_library
    ---

    Every half hour: if qmd-library has documents without vectors, an embed lease of two hours.
---
# qmd_library

Embeds `ai/qmd-library`'s documents on the GPU in turns. Every half hour, while any document has
no vectors, it asks `lease_gpu` for the card in `embed` mode for two hours (holder
`qmd_library`), unless a lease of its own already waits or holds it. The lease starts
`qmd-library-embed`, and the run gives it back as soon as nothing is pending; when it ends, the
card goes to whoever waits, and the next run asks again, so a ComfyUI job or a model call waits
at most two hours. A host plugin, in the repo's own `.decree`, beside `lease_gpu`:
`./existential.sh plugin on qmd_library`.
