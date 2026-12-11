---
name: lease_gpu
x-exist-topic: host
extends: decree_lease
x-exist-project: host
# decree_lease's machine, whole (an extension replaces the machine, never merges it), with
# one change: the swap's timeout is 12h, not 30m. Keep it in step with decree_lease's.
machine:
  description: One mode per resource at a time, held by one lease (or up to the resource's holders, all in that mode) for a limited time; the next holder is picked to keep mode swaps rare. Ask with params resource and mode (and optionally callback, an address to POST the lease's status to once it is held); the lease is held from when it is granted (state granted, then held once its callback answered) until the expires of state/status/leases/<id>.json; give it back with decree reply <id> release.
  concurrency: 16
  data:
    resource:
      type: string
      default: ''
    mode:
      type: string
      default: ''
    duration:
      type: string
      default: ''
    holder:
      type: string
      default: ''
    callback:
      type: string
      default: ''
  state_files:
    leases: 'One folder per resource: queue (the leases waiting, with when each asked), holder (one line per lease that holds it, with its mode and expiry), mode (what the resource is set up for), mode_since (when that mode was swapped in, for max_wait), free_since (when it was last given back) and lock. turn, swap, renew and leave read and write it, each under flock.'
    status: 'What anyone may read to check on a lease or a resource, rewritten under the lock after every change: leases/<lease id>.json ({run, resource, mode, holder, asked, state, position, expires, ended}; state waiting, swapping, granted (set up for its mode; its callback, if any, being told), held, released, expired, failed or cancelled; kept a day after it ends) and resources/<resource>.json ({resource, mode, mode_since, free_since, holders, queue, updated}). Not committed.'
  initial: turn
  states:
    turn:
      description: 'Who goes next: checks the request, joins the line, and grants the resource when this lease is the one the rules pick (current mode first, linger, max_wait''s slice per mode); for a held lease, checks its expiry.'
      invoke: turn
      transitions:
        granted: swap
        wait: waiting
        held: held
        expired: done
    waiting:
      description: In line, looking at nothing. When the line or the holders change, the lease the rules would pick next is woken with again, and only that one; the deadline (lease.deadline, written by turn) is the next instant the pick can change by time alone (a holder's expiry, the linger's end, the mode's slice), for the lease the rules would pick then, else a backstop of a minute and up to 15 s more, so a lease whose run died never holds the line for long.
      invoke:
        reply:
          question: This lease waits in line for its resource. Give up its place, or ask to keep it longer once held?
          notify: tell
          timeout_at: lease.deadline
          attention: false
      transitions:
        again:
          target: turn
          description: The line or the holders changed; look again.
        release:
          target: done
          description: Give up this lease's place in line; it is never held.
        renew:
          target: renew
          description: Refused while the lease is not held yet; the log says so.
        error: turn
    swap:
      description: Puts the resource into this lease's mode with scripts/swap/<resource>.sh, a step with a timeout because unloading a model can take minutes; its failure fails the lease and leaves the mode unknown. In lease_gpu it may take 12h, not decree_lease's 30m, since leaving ComfyUI waits for its queue, work sent to it outside any lease included, and a busy card is a wait, never a failure. Then the hold starts.
      invoke:
        script:
          name: swap
          timeout: 12h
      transitions:
        done: callback
    callback:
      description: The hold starts. When the lease was asked for with a callback, POSTs its status (state/status/leases/<id>.json, state granted) there (a few tries, a few seconds each), so the asker can start at once; then, or at once with none, the lease is held. If no try is answered with a 2xx, the lease fails and gives the resource back, since nobody knows they hold it.
      invoke:
        script:
          name: callback
          timeout: 1m
      transitions:
        done: held
    held:
      description: The lease holds the resource until its expires (lease.deadline, and the expires of its status), the wait's deadline, so a lease nobody releases ends at its expiry with no looking in between. A renewal moves the deadline; a refused one leaves it.
      invoke:
        reply:
          question: This lease holds its resource. Give it back, or keep it for its duration again?
          notify: tell
          timeout_at: lease.deadline
          attention: false
      transitions:
        again:
          target: turn
          description: A wake meant for the line reached this lease after it was granted; turn finds it held.
        release:
          target: done
          description: Give the resource back now.
        renew:
          target: renew
          description: Keep the resource for this lease's duration again, from now; refused while a lease waits that could not join the holders.
        error:
          target: turn
          description: The deadline passed; turn ends the lease as expired.
    renew:
      description: Extends a held lease by its duration, unless a lease waits that could not join the holders (another mode, or the holders full); then it logs the refusal and keeps the expiry.
      invoke: renew
      transitions:
        held: held
        waiting:
          target: turn
          description: Not held yet; turn looks at the line again and sets when to look next.
        expired: done
    done:
      final: true
      onentry:
      - leave
    failed:
      final: true
      onentry:
      - leave
scripts:
  resources: |
    # A separate AI box's one card: one GPU-heavy service at a time.
    #   name  max_lease  linger  max_wait  modes         holders
    # Modes: llm (the llama.cpp router), comfy (ComfyUI), tts (the TTS server), strata
    # (Strata), whisperx (WhisperX) and free (none of them: the card is a person's); the swap
    # starts tts, strata and whisperx. Up to four leases share the card in one mode;
    # another mode waits for all of them.
    gpu     4h         5s      30m       llm,comfy,tts,strata,whisperx,free  4
  swap/gpu.sh: |
    #!/usr/bin/env bash
    # gpu.sh <from> <to>: free the card for <to> by stopping every other GPU user. <to> loads
    # on demand (llama.cpp, ComfyUI) or, for tts, strata and whisperx, is started here: each loads its
    # model when it starts, so the lease owns it, and the lease is granted once it answers.
    # A service that does not answer holds nothing. Addresses and the session name: .decree/.env.
    set -euo pipefail
    to="$2"
    llm="${AI_BOX_LLAMA_URL:-http://localhost:8080}"
    comfy="${AI_BOX_COMFYUI_URL:-http://localhost:8188}"
    tts="${AI_BOX_TTS_SESSION:-tts}"
    tts_url="${AI_BOX_TTS_URL:-http://localhost:8000}"
    free_llm() {  # unload every model the llama.cpp router has loaded or is loading
        local models m
        models="$(curl -fsS --max-time 10 "${llm}/models" 2>/dev/null |
            jq -r '.data[] | select(.status.value == "loaded" or .status.value == "loading") | .id')" ||
            { echo "llm: no answer at ${llm}"; return 0; }
        for m in $models; do
            jq -nc --arg m "$m" '{model: $m}' |
                curl -fsS --max-time 120 -X POST "${llm}/models/unload" -H 'Content-Type: application/json' -d @- >/dev/null
            echo "llm: unloaded ${m}"
        done
    }
    free_comfy() {  # its queue empties, then its models are unloaded
        curl -fsS --max-time 5 "${comfy}/queue" >/dev/null 2>&1 || { echo "comfy: no answer at ${comfy}"; return 0; }
        until curl -fsS --max-time 5 "${comfy}/queue" | jq -e '(.queue_running + .queue_pending) | length == 0' >/dev/null; do sleep 5; done
        curl -fsS --max-time 60 -X POST "${comfy}/free" -H 'Content-Type: application/json' \
            -d '{"unload_models": true, "free_memory": true}' >/dev/null
        echo "comfy: models unloaded"
    }
    # TTS: AI_BOX_TTS_COMMAND in a tmux session, run again if it exits: the swap runs only
    # when the mode changes, so nothing else would.
    start_tts() {
        : "${AI_BOX_TTS_COMMAND:?tts: set AI_BOX_TTS_COMMAND in .decree/.env, the command that runs your TTS server}"
        tmux has-session -t "=${tts}" 2>/dev/null ||
            tmux new-session -d -s "$tts" "cd ~ && while :; do ${AI_BOX_TTS_COMMAND}; sleep 5; done"
        # Held once it answers: a first start downloads the model.
        until [[ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$tts_url" 2>/dev/null)" != 000 ]]; do
            tmux has-session -t "=${tts}" 2>/dev/null || { echo "tts: the session ended while loading (tmux attach -t ${tts})" >&2; return 1; }
            sleep 5
        done
        echo "tts: serving"
    }
    free_tts() {  # its tmux session ends, and its CUDA context a moment after
        tmux has-session -t "=${tts}" 2>/dev/null || return 0
        tmux kill-session -t "=${tts}"
        for _ in $(seq 1 30); do tmux has-session -t "=${tts}" 2>/dev/null || break; sleep 1; done
        sleep 3
        echo "tts: stopped"
    }
    # Strata: the ai/strata service's image and model pack, in a container of the lease's own
    # (not compose, whose `up -d` would start it again behind the lease). Its downloads are
    # volumes/strata_cache, the service's, so a pack is fetched once.
    engine="$(command -v podman || command -v docker || true)"
    strata="${AI_BOX_STRATA_CONTAINER:-ai-box-strata}"
    strata_key="$(sed -n 's/^EXIST_FLEET_SECRET=//p' .env.shared 2>/dev/null | head -n 1)"
    strata_url="http://127.0.0.1:${AI_BOX_STRATA_PORT:-8081}"
    strata_up() { [[ -n "$engine" ]] && [[ -n "$("$engine" ps -q --filter "name=^${strata}\$" 2>/dev/null)" ]]; }
    free_strata() {
        strata_up || return 0
        "$engine" stop -t 120 "$strata" >/dev/null
        "$engine" rm -f "$strata" >/dev/null 2>&1 || true
        echo "strata: stopped"
    }
    start_strata() {
        local image gpu
        [[ -n "$engine" ]] || { echo "strata: no podman or docker here" >&2; return 1; }
        [[ -n "${AI_BOX_STRATA_FAMILY:-}" ]] || { echo "strata: set AI_BOX_STRATA_FAMILY (and AI_BOX_STRATA_MODEL) in .decree/.env" >&2; return 1; }
        if ! strata_up; then
            image="${AI_BOX_STRATA_IMAGE:-$(sed -n 's/^ *image: *\(ghcr\.io\/niko1221\/strata:[^ ]*-cuda[0-9]*\).*/\1/p' ai/strata/docker-compose.exist.yml | head -n 1)}"
            # podman: CDI for the card, and its bridge network, as compose uses (a plain rootless
            # run's pasta resets the IPv6 that localhost and the hostname resolve to first).
            gpu=(--gpus all); [[ "$engine" == *podman ]] && gpu=(--device nvidia.com/gpu=all --network podman)
            mkdir -p volumes/strata_cache
            # Its RAM cap, and the engine told it too, so it plans within it: Strata fills the RAM
            # it is given with cached experts. 64g serves the full context at full speed on a 24 GB card.
            mem="${AI_BOX_STRATA_MEMORY:-64g}" mib=""
            case "$mem" in *g|*G) mib=$(( ${mem%[gG]} * 1024 )) ;; *m|*M) mib="${mem%[mM]}" ;; esac
            "$engine" rm -f "$strata" >/dev/null 2>&1 || true
            # Restarted if it crashes: the swap runs only when the mode changes, so nothing else would.
            # exist.watch=false: it comes and goes with its lease, so its stopping is no alert.
            "$engine" run -d --restart on-failure --label exist.watch=false --name "$strata" "${gpu[@]}" --security-opt label=disable \
                --ulimit memlock=-1:-1 --shm-size 2g --memory "$mem" ${mib:+-e STRATA_MEMORY_LIMIT_MIB="$mib"} \
                -p "${AI_BOX_STRATA_PORT:-8081}:8080" -v "$(pwd)/volumes/strata_cache:/data" \
                -e FAMILY="$AI_BOX_STRATA_FAMILY" -e MODEL="${AI_BOX_STRATA_MODEL:-}" -e API_KEY="$strata_key" \
                -e CONTEXT="${AI_BOX_STRATA_CONTEXT:-65536}" "$image" >/dev/null
            echo "strata: started ${image}"
        fi
        # Held once it serves a model: a load takes minutes, a first download much longer.
        until curl -fsS --max-time 10 -H "Authorization: Bearer ${strata_key}" "${strata_url}/v1/models" 2>/dev/null |
                jq -e '.data | length > 0' >/dev/null 2>&1; do
            strata_up || { echo "strata: the container stopped while loading (${engine##*/} logs ${strata})" >&2; return 1; }
            sleep 5
        done
        # What it serves, for offers.sh while it is stopped.
        curl -fsS --max-time 10 -H "Authorization: Bearer ${strata_key}" "${strata_url}/v1/models" \
            > .decree/machines/lease_gpu/state/strata-models.json || true
        echo "strata: serving"
    }
    # WhisperX: the ai/whisperx service's image, in a container of the lease's own, as Strata's.
    # Its models download to volumes/whisperx_cache, its tasks to volumes/whisperx_db_data.
    whisperx="${AI_BOX_WHISPERX_CONTAINER:-ai-box-whisperx}"
    whisperx_url="http://127.0.0.1:${AI_BOX_WHISPERX_PORT:-8002}"
    whisperx_up() { [[ -n "$engine" ]] && [[ -n "$("$engine" ps -q --filter "name=^${whisperx}\$" 2>/dev/null)" ]]; }
    free_whisperx() {
        whisperx_up || return 0
        "$engine" stop -t 60 "$whisperx" >/dev/null
        "$engine" rm -f "$whisperx" >/dev/null 2>&1 || true
        echo "whisperx: stopped"
    }
    start_whisperx() {
        local image gpu
        [[ -n "$engine" ]] || { echo "whisperx: no podman or docker here" >&2; return 1; }
        if ! whisperx_up; then
            image="${AI_BOX_WHISPERX_IMAGE:-$(sed -n 's/^ *image: *\([^ ]*whisperx[^ ]*\).*/\1/p' ai/whisperx/docker-compose.exist.yml | head -n 1)}"
            gpu=(--gpus all); [[ "$engine" == *podman ]] && gpu=(--device nvidia.com/gpu=all --network podman)
            mkdir -p volumes/whisperx_cache volumes/whisperx_db_data
            "$engine" rm -f "$whisperx" >/dev/null 2>&1 || true
            # AI_BOX_WHISPERX_HF_TOKEN: transcribe labels speakers, which fails without it (ai/whisperx/.env.exist).
            "$engine" run -d --restart on-failure --label exist.watch=false --name "$whisperx" "${gpu[@]}" --security-opt label=disable \
                --memory "${AI_BOX_WHISPERX_MEMORY:-8g}" -p "${AI_BOX_WHISPERX_PORT:-8002}:8000" \
                -v "$(pwd)/volumes/whisperx_cache:/root/.cache" -v "$(pwd)/volumes/whisperx_db_data:/data/db" \
                -e WHISPER_MODEL="${AI_BOX_WHISPERX_MODEL:-large-v3}" -e DEVICE=cuda -e COMPUTE_TYPE="${AI_BOX_WHISPERX_COMPUTE_TYPE:-float16}" \
                -e DEFAULT_LANG=en -e HF_TOKEN="${AI_BOX_WHISPERX_HF_TOKEN:-}" -e DB_URL=sqlite:////data/db/records.db \
                -e PYANNOTE_METRICS_ENABLED=false -e HF_HUB_DISABLE_TELEMETRY=1 -e ENVIRONMENT=production -e DEV=false \
                "$image" >/dev/null
            echo "whisperx: started ${image}"
        fi
        # Held once it answers: it loads a model per task, so a first pull is the only wait.
        until curl -fsS --max-time 5 "${whisperx_url}/health" >/dev/null 2>&1; do
            whisperx_up || { echo "whisperx: the container stopped while starting (${engine##*/} logs ${whisperx})" >&2; return 1; }
            sleep 5
        done
        echo "whisperx: serving"
    }
    [[ "$to" == llm ]] || free_llm
    [[ "$to" == comfy ]] || free_comfy
    [[ "$to" == tts ]] || free_tts
    [[ "$to" == strata ]] || free_strata
    [[ "$to" == whisperx ]] || free_whisperx
    [[ "$to" != strata ]] || start_strata
    [[ "$to" != tts ]] || start_tts
    [[ "$to" != whisperx ]] || start_whisperx
    echo "lease_gpu: the GPU is free for ${to}"
  offers.sh: |
    #!/usr/bin/env bash
    # offers — what this box serves to the other hosts, for report_host to send to the
    # controller's fleet_registry: one JSON
    # object per line, `localhost` meaning this host (reporting puts in the address the others
    # reach it by). With a decree-go in front of the host's .decree, `lease` is where to
    # ask for the card: POST <lease>/<client>; the lease's status is GET <api>/gpu/lease/<id>,
    # and POST <api>/gpu/lease/<id>/release gives it back. llm, strata and tts carry `models`:
    # each model's id (and context, for the LLMs), read without loading anything.
    set -euo pipefail
    llm="${AI_BOX_LLAMA_URL:-http://localhost:8080}"
    comfy="${AI_BOX_COMFYUI_URL:-http://localhost:8188}"
    tts="${AI_BOX_TTS_URL:-http://localhost:8000}"
    strata="http://localhost:${AI_BOX_STRATA_PORT:-8081}"
    whisperx="http://localhost:${AI_BOX_WHISPERX_PORT:-8002}"
    rest=.decree/decree-go.yml api=""
    if [[ -f "$rest" ]] && grep -q 'path: /gpu/{mode}/{client}' "$rest"; then
        api="http://localhost:$(sed -n 's/^listen:[[:space:]]*[^#]*:\([0-9][0-9]*\).*/\1/p' "$rest" | head -n 1)"
    fi
    offer() {  # <service> <url> <models JSON, or ""> [<key> <value>]...
        local s="{\"service\":\"$1\",\"url\":\"$2\""
        [[ -z "$3" ]] || s="${s},\"models\":$3"
        shift 3
        while [[ $# -gt 1 ]]; do s="${s},\"$1\":\"$2\""; shift 2; done
        echo "${s}}"
    }
    # llama.cpp's router lists every model it can load, with the --ctx-size each starts with.
    llm_models() {
        curl -fsS --max-time 5 "${llm}/v1/models" 2>/dev/null | jq -c '[.data[] | {id,
            context: ((.status.args // []) as $a | ($a | index("--ctx-size")) as $i
                | if $i then ($a[$i + 1] | tonumber) else null end)}]' 2>/dev/null || echo '[]'
    }
    # Strata: what it served when the lease last started it, with the context it is set to.
    strata_models() {
        jq -c --argjson c "${AI_BOX_STRATA_CONTEXT:-65536}" '[.data[] | {id, context: $c}]' \
            .decree/machines/lease_gpu/state/strata-models.json 2>/dev/null || echo '[]'
    }
    # Comfy: with the comfy plugin on here too, the workflows its machine runs, as `workflows`, and `generate`,
    # where to POST <type>/<name> with the prompt as the body (GET <api>/comfy/run/<id> is its status).
    comfy_workflows() {
        local f out=()
        for f in .decree/lib/comfy/workflows/*.yml; do [[ -f "$f" ]] && out+=("$(basename "$f" .yml)"); done
        [[ ${#out[@]} -gt 0 ]] || { echo '[]'; return; }
        printf '%s\n' "${out[@]}" | jq -cR '{id: .}' | jq -cs .
    }
    # TTS: the model AI_BOX_TTS_COMMAND runs, its first org/name argument (the demo server
    # has no models endpoint).
    tts_models() {
        local a args
        read -ra args <<<"${AI_BOX_TTS_COMMAND:-}"
        for a in "${args[@]}"; do
            if [[ "$a" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then jq -cn --arg id "$a" '[{id: $id}]'; return; fi
        done
        echo '[]'
    }
    # AI_BOX_SERVICES: what this box offers (default llm,comfy,tts; add strata to offer it,
    # with AI_BOX_STRATA_FAMILY set, and whisperx). Taking one out moves it off
    # this box: its next report drops it, leases held now run out, and new ones go elsewhere.
    on() { [[ ",${AI_BOX_SERVICES:-llm,comfy,tts}," == *",$1,"* ]]; }
    if [[ -n "$api" ]]; then
        if on llm; then offer llm "${llm}/v1" "$(llm_models)" lease "${api}/gpu/llm" api "$api"; fi
        if on comfy; then
            if [[ -f .decree/machines/comfy/machine.yml ]]; then
                offer comfy "$comfy" "" lease "${api}/gpu/comfy" api "$api" generate "${api}/comfy" | jq -c --argjson w "$(comfy_workflows)" '. + {workflows: $w}'
            else
                offer comfy "$comfy" "" lease "${api}/gpu/comfy" api "$api"
            fi
        fi
        if on tts; then offer tts "$tts" "$(tts_models)" lease "${api}/gpu/tts" api "$api"; fi
        if on strata; then offer strata "${strata}/v1" "$(strata_models)" lease "${api}/gpu/strata" api "$api"; fi
        if on whisperx; then offer whisperx "$whisperx" "" lease "${api}/gpu/whisperx" api "$api"; fi
    else
        if on llm; then offer llm "${llm}/v1" "$(llm_models)"; fi
        if on comfy; then offer comfy "$comfy" ""; fi
    fi
  requirements: |
    # What lease_gpu's scripts need beyond decree, checked by decree_infra's `run.sh check`.
    # kind    name    version   source
    command   bash
    command   flock
    command   jq
    command   curl
    command   tmux
x-exist-endpoints:
  # Ask for the card, from another host: the answer's id is the lease. Ten minutes, renewed
  # by its holder while it works, so a holder that dies frees the card soon after.
  - path: /gpu/{mode}/{client}
    patterns: {mode: "llm|comfy|tts|strata|whisperx", client: "[a-z0-9_-]{1,40}"}
    body: optional
    message:
      machine: lease_gpu
      params: {resource: gpu, mode: "{{mode}}", holder: "{{client}}", duration: 10m}
  # The lease's status: state waiting, swapping, granted, held, released, expired...
  - path: /gpu/lease/{id}
    action: read
    patterns: {id: "[0-9A-Za-z._-]{1,80}"}
    read: {machine: lease_gpu, path: "status/leases/{{id}}.json"}
  # A person's hold, from the controller's GPU page: 30m to 4h (max_lease) in one mode (free:
  # nothing on the card), unless given back sooner, then the card is shared again as it is left.
  - path: /gpu/hold/{mode}/{duration}
    patterns: {mode: "llm|comfy|tts|strata|whisperx|free", duration: "30m|1h|2h|4h"}
    body: optional
    message:
      machine: lease_gpu
      params: {resource: gpu, mode: "{{mode}}", holder: manual, duration: "{{duration}}"}
  # Give it back, or keep it for its duration again.
  - path: /gpu/lease/{id}/{answer}
    action: reply
    patterns: {id: "[0-9A-Za-z._-]{1,80}", answer: "release|renew"}
    reply: {to: "{{id}}", event: "{{answer}}"}
  # The card: its mode, holders and line.
  - path: /gpu
    action: read
    read: {machine: lease_gpu, path: status/resources/gpu.json}
---
# lease_gpu

The card on a separate AI box, as decree's `decree_lease` with one resource, `gpu`, in mode
`llm`, `comfy`, `tts`, `strata`, `whisperx` or `free` (none of them). A lease in one mode stops the others first: the llama.cpp
router unloads its models, ComfyUI finishes its queue and unloads, the TTS session ends,
Strata's and WhisperX's containers stop. A `tts`, `strata` or `whisperx` lease starts its server
and is granted once it answers. It runs in the host daemon, so it reaches the services on `localhost` directly.

With a decree-go in front of the host's `.decree`, another host asks over HTTP:
`POST /gpu/<mode>/<client>` (the answer's `id` is the lease), `GET /gpu/lease/<id>` until its
`state` is `granted` or `held`, then `POST /gpu/lease/<id>/release`; `GET /gpu` is the card.
A person takes the card for 30m, 1h, 2h or 4h with `POST /gpu/hold/<mode>/<duration>` (holder `manual`), `free`
being a mode that runs none of the services, from the controller's GPU page
(`https://model-gateway.<domain>/gpu`).
`scripts/offers.sh` tells the others all this through `reporting` (`./existential.sh run peers`).

Ask on the host with
`decree emit --machine lease_gpu --param resource=gpu --param mode=<mode> --param holder=<who>`,
and give it back with `decree reply <lease id> release`. Only work that asks takes part: a
model call or a ComfyUI prompt that does not ask uses the card anyway.

Linux only (decree_lease needs `flock`). Set `AI_BOX_LLAMA_URL`, `AI_BOX_COMFYUI_URL` and
`AI_BOX_TTS_URL` in `.decree/.env` when they are not on `localhost:8080`, `:8188` and `:8000`,
and `AI_BOX_TTS_COMMAND` to the command that runs the TTS server. WhisperX serves on
`AI_BOX_WHISPERX_PORT` (8002), and needs `AI_BOX_WHISPERX_HF_TOKEN` for `transcribe`, which labels speakers.
