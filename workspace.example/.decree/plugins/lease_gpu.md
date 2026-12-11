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
  containers.sh: |
    #!/usr/bin/env bash
    # containers.sh — every GPU service on this box, each in a container this plugin runs (no
    # compose, whose `up -d` would start one again behind the lease; nothing else starts them).
    # Sourced by swap/gpu.sh; `containers.sh up` creates the long-running ones (ComfyUI,
    # llama.cpp), which restart always, so the engine brings them back at boot. ComfyUI pulls its
    # newer code each time it starts, llama.cpp its newer image when it is created. Settings:
    # .decree/.env, read by the daemon.
    # Every one is an ai/<name> service of this repo, its data in volumes/: nothing outside the
    # checkout. AI_BOX_SERVICES says which this box runs.
    #   ComfyUI   ai/comfyui, AI_BOX_COMFYUI_ARGS. Long-running; freed by unloading its models.
    #   llama     ai/llama (presets.ini), AI_BOX_LLAMA_ARGS. Long-running; freed by unloading.
    #   tts       ai/qwen3-tts, AI_BOX_TTS_COMMAND (optional). Started for its lease, stopped after.
    #   gliner    ai/gliner, on CPU: long-running, never leased.
    #   strata, whisperx  the ai/<name> service's image. Started for its lease, stopped after.
    # One left out of AI_BOX_SERVICES: your own, at its AI_BOX_*_URL, and only freed here.
    # Every path here is the host's: automation-host, which runs this, has the checkout at the
    # same path, and the engine it hands them to is the host's.
    #
    # None of them publishes a port: each is on the ai-box network, behind ai-box-gate (Caddy),
    # which publishes each one's port and lets through only the fleet secret: `Authorization:
    # Bearer <EXIST_FLEET_SECRET>`, or, from a browser, user `fleet` and that secret as the
    # password. None of these servers checks a key of its own (but Strata, with the same one).
    set -euo pipefail
    # localhost is this host; from automation-host it is EXIST_HOST_ADDRESS (host.docker.internal).
    here() { local h="${EXIST_HOST_ADDRESS:-}"; [[ -z "$h" ]] && echo "$1" || sed -E "s#//(localhost|127\.0\.0\.1)([:/]|\$)#//${h}\2#" <<<"$1"; }
    llm="$(here "${AI_BOX_LLAMA_URL:-http://localhost:8080}")"
    comfy="$(here "${AI_BOX_COMFYUI_URL:-http://localhost:8188}")"
    tts_url="$(here "${AI_BOX_TTS_URL:-http://localhost:8000}")"
    engine="$(command -v podman || command -v docker || true)"
    # The card (podman: CDI), and the gate's network, a bridge (a plain rootless run's pasta
    # resets the IPv6 that localhost and the hostname resolve to first).
    net=ai-box
    gpu=(--gpus all --network "$net"); [[ "$engine" == *podman ]] && gpu=(--device nvidia.com/gpu=all --network "$net")
    # The fleet secret: what the gate asks of every caller, these scripts included.
    key="$(sed -n 's/^EXIST_FLEET_SECRET=//p' .env.shared 2>/dev/null | head -n 1)"
    auth=(-H "Authorization: Bearer ${key}")
    port_of() { local p="${1##*:}"; echo "${p%%/*}"; }  # <url>
    running() { [[ -n "$engine" ]] && [[ -n "$("$engine" ps -q --filter "name=^${1}\$" 2>/dev/null)" ]]; }
    stop() {  # <container> [<seconds>]
        running "$1" || return 0
        "$engine" stop -t "${2:-60}" "$1" >/dev/null
        "$engine" rm -f "$1" >/dev/null 2>&1 || true
        echo "${1}: stopped"
    }
    run() {  # <container> <run args>...: started, unless it runs; restarted if it crashes
        # (restart=always for a long-running one: podman's podman-restart.service then starts it at
        # boot, while a leased one waits for its lease); exist.watch=false, since it comes and goes
        # with its lease; --init, so a server that is PID 1 (which ignores SIGTERM) still stops.
        local name="$1"; shift
        [[ -n "$engine" ]] || { echo "${name}: no podman or docker here" >&2; return 1; }
        running "$name" && return 0
        "$engine" rm -f "$name" >/dev/null 2>&1 || true
        "$engine" run -d --init --restart "${restart:-on-failure}" --label exist.watch=false --name "$name" "${gpu[@]}" \
            --security-opt label=disable "$@" >/dev/null
        echo "${name}: started"
    }
    answers() {  # <container> <url>: wait until it answers; its first start installs or downloads
        until [[ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "${auth[@]}" "$2" 2>/dev/null)" =~ ^[23] ]]; do
            running "$1" || { echo "${1}: stopped while starting (${engine##*/} logs ${1})" >&2; return 1; }
            sleep 5
        done
        echo "${1}: serving"
    }
    # Each service is its ai/<name> folder's: the image its docker-compose.exist.yml names first
    # (the nvidia one), built there when it has a `build:`, again when the folder's files change;
    # its data in volumes/<the volume it declares>, so the stack's service and this one share it.
    ai_image() {  # <service>: the image, pulled or built
        local dir="ai/$1" img sum
        img="$(sed -n 's/^ *image: *\([^ ]*\).*/\1/p' "${dir}/docker-compose.exist.yml" | head -n 1)"
        if grep -q '^ *build:' "${dir}/docker-compose.exist.yml"; then
            img="localhost/${img}"
            sum="$(cd "$dir" && git ls-files -co --exclude-standard | grep -v '^docker-compose\|^exist\.\|^\.env' | sort | xargs cat | sha256sum | cut -c1-16)"
            [[ "$("$engine" image inspect -f '{{index .Labels "exist.src"}}' "$img" 2>/dev/null)" == "$sum" ]] ||
                "$engine" build -q --label exist.src="$sum" -t "$img" "$dir" >/dev/null || return 1
        else
            [[ "${img%%/*}" == *[.:]* ]] || img="docker.io/${img}"
            "$engine" image inspect "$img" >/dev/null 2>&1 || "$engine" pull -q "$img" >/dev/null || return 1
        fi
        echo "$img"
    }
    # A service of this box's: in AI_BOX_SERVICES (default llm,comfy,tts), as offers.sh reads it.
    ours() { [[ ",${AI_BOX_SERVICES:-llm,comfy,tts}," == *",$1,"* ]]; }

    # ComfyUI: ai/comfyui's image; /root is the whole install (code, models, custom_nodes,
    # input/, output/, user/), volumes/comfyui_data.
    comfy_c="${AI_BOX_COMFYUI_CONTAINER:-ai-box-comfyui}"
    run_comfy() {
        ours comfy || return 0
        running "$comfy_c" && return 0
        local image; image="$(ai_image comfyui)" || return 1
        mkdir -p volumes/comfyui_data
        restart=always run "$comfy_c" -e HOME=/root -e CLI_ARGS="${AI_BOX_COMFYUI_ARGS:-}" \
            -e NVIDIA_DRIVER_CAPABILITIES=compute,utility,video,display \
            -v "$(pwd)/volumes/comfyui_data:/root" "$image"
    }
    start_comfy() { run_comfy; ! ours comfy || answers "$comfy_c" "${comfy}/system_stats"; }
    free_comfy() {  # its queue empties, then its models are unloaded
        curl -fsS --max-time 5 "${auth[@]}" "${comfy}/queue" >/dev/null 2>&1 || { echo "comfy: no answer at ${comfy}"; return 0; }
        until curl -fsS --max-time 5 "${auth[@]}" "${comfy}/queue" | jq -e '(.queue_running + .queue_pending) | length == 0' >/dev/null; do sleep 5; done
        curl -fsS --max-time 60 "${auth[@]}" -X POST "${comfy}/free" -H 'Content-Type: application/json' \
            -d '{"unload_models": true, "free_memory": true}' >/dev/null
        echo "comfy: models unloaded"
    }

    # llama.cpp: ai/llama's image, the router, loading a model of ai/llama/presets.ini (made
    # from presets.exist.ini when missing) on its first request; GGUFs in volumes/llama_models_cache.
    llm_c="${AI_BOX_LLAMA_CONTAINER:-ai-box-llama}"
    run_llm() {
        ours llm || return 0
        running "$llm_c" && return 0
        local image; image="$(ai_image llama)" || return 1
        [[ -f ai/llama/presets.ini ]] || cp ai/llama/presets.exist.ini ai/llama/presets.ini
        mkdir -p volumes/llama_models_cache
        # shellcheck disable=SC2086  # its args
        restart=always run "$llm_c" -e LLAMA_CACHE=/models \
            -v "$(pwd)/volumes/llama_models_cache:/models" -v "$(pwd)/ai/llama/presets.ini:/presets.ini:ro" \
            "$image" ${AI_BOX_LLAMA_ARGS:--ngl 99 -fa on --models-max 1} --models-preset /presets.ini --host 0.0.0.0 --port 8080
    }
    start_llm() { run_llm; ! ours llm || answers "$llm_c" "${llm}/models"; }
    free_llm() {  # unload every model the llama.cpp router has loaded or is loading
        local models m
        models="$(curl -fsS --max-time 10 "${auth[@]}" "${llm}/models" 2>/dev/null |
            jq -r '.data[] | select(.status.value == "loaded" or .status.value == "loading") | .id')" ||
            { echo "llm: no answer at ${llm}"; return 0; }
        for m in $models; do
            jq -nc --arg m "$m" '{model: $m}' |
                curl -fsS --max-time 120 "${auth[@]}" -X POST "${llm}/models/unload" -H 'Content-Type: application/json' -d @- >/dev/null
            echo "llm: unloaded ${m}"
        done
    }

    # TTS: ai/qwen3-tts's image (built there: Qwen3-TTS at a pinned commit), serving on 8000;
    # AI_BOX_TTS_COMMAND, when set, replaces its command (keep --port 8000). Models in
    # volumes/qwen3_tts_cache.
    tts_c="${AI_BOX_TTS_CONTAINER:-ai-box-tts}"
    start_tts() {
        local image; image="$(ai_image qwen3-tts)" || return 1
        mkdir -p volumes/qwen3_tts_cache
        # shellcheck disable=SC2086  # its command
        run "$tts_c" -v "$(pwd)/volumes/qwen3_tts_cache:/root/.cache/huggingface" "$image" ${AI_BOX_TTS_COMMAND:-}
        answers "$tts_c" "$tts_url"
    }
    free_tts() { stop "$tts_c" 30; }

    # GLiNER: ai/gliner's image, a CPU classifier (decree's typed router), so never leased: it
    # runs all the time, behind the gate on AI_BOX_GLINER_PORT (8090). Model in volumes/gliner_cache.
    gliner_c="${AI_BOX_GLINER_CONTAINER:-ai-box-gliner}"
    run_gliner() {
        ours gliner || return 0
        running "$gliner_c" && return 0
        local image gpu=(--network "$net"); image="$(ai_image gliner)" || return 1
        mkdir -p volumes/gliner_cache
        restart=always run "$gliner_c" --memory 4g -e HF_HOME=/cache/huggingface \
            -v "$(pwd)/volumes/gliner_cache:/cache/huggingface" "$image"
    }

    # Strata: the ai/strata service's image and model pack. Its downloads are
    # volumes/strata_cache, the service's, so a pack is fetched once.
    strata="${AI_BOX_STRATA_CONTAINER:-ai-box-strata}"
    strata_url="$(here "http://127.0.0.1:${AI_BOX_STRATA_PORT:-8081}")"
    start_strata() {
        local image mem mib=""
        [[ -n "${AI_BOX_STRATA_FAMILY:-}" ]] || { echo "strata: set AI_BOX_STRATA_FAMILY (and AI_BOX_STRATA_MODEL) in .decree/.env" >&2; return 1; }
        image="${AI_BOX_STRATA_IMAGE:-$(sed -n 's/^ *image: *\(ghcr\.io\/niko1221\/strata:[^ ]*-cuda[0-9]*\).*/\1/p' ai/strata/docker-compose.exist.yml | head -n 1)}"
        mkdir -p volumes/strata_cache
        # Its RAM cap, and the engine told it too, so it plans within it: Strata fills the RAM
        # it is given with cached experts. 64g serves the full context at full speed on a 24 GB card.
        mem="${AI_BOX_STRATA_MEMORY:-64g}"
        case "$mem" in *g|*G) mib=$(( ${mem%[gG]} * 1024 )) ;; *m|*M) mib="${mem%[mM]}" ;; esac
        run "$strata" --ulimit memlock=-1:-1 --shm-size 2g --memory "$mem" ${mib:+-e STRATA_MEMORY_LIMIT_MIB="$mib"} \
            -v "$(pwd)/volumes/strata_cache:/data" \
            -e FAMILY="$AI_BOX_STRATA_FAMILY" -e MODEL="${AI_BOX_STRATA_MODEL:-}" -e API_KEY="$key" \
            -e CONTEXT="${AI_BOX_STRATA_CONTEXT:-65536}" "$image"
        # Held once it serves a model: a load takes minutes, a first download much longer.
        until curl -fsS --max-time 10 "${auth[@]}" "${strata_url}/v1/models" 2>/dev/null |
                jq -e '.data | length > 0' >/dev/null 2>&1; do
            running "$strata" || { echo "${strata}: stopped while loading (${engine##*/} logs ${strata})" >&2; return 1; }
            sleep 5
        done
        # What it serves, for offers.sh while it is stopped.
        curl -fsS --max-time 10 "${auth[@]}" "${strata_url}/v1/models" \
            > .decree/machines/lease_gpu/state/strata-models.json || true
        echo "${strata}: serving"
    }
    free_strata() { stop "$strata" 120; }

    # WhisperX: the ai/whisperx service's image. Its models download to volumes/whisperx_cache,
    # its tasks to volumes/whisperx_db_data.
    whisperx="${AI_BOX_WHISPERX_CONTAINER:-ai-box-whisperx}"
    start_whisperx() {
        local image
        image="${AI_BOX_WHISPERX_IMAGE:-$(sed -n 's/^ *image: *\([^ ]*whisperx[^ ]*\).*/\1/p' ai/whisperx/docker-compose.exist.yml | head -n 1)}"
        mkdir -p volumes/whisperx_cache volumes/whisperx_db_data
        # AI_BOX_WHISPERX_HF_TOKEN: transcribe labels speakers, which fails without it (ai/whisperx/.env.exist).
        run "$whisperx" --memory "${AI_BOX_WHISPERX_MEMORY:-8g}" \
            -v "$(pwd)/volumes/whisperx_cache:/root/.cache" -v "$(pwd)/volumes/whisperx_db_data:/data/db" \
            -e WHISPER_MODEL="${AI_BOX_WHISPERX_MODEL:-large-v3}" -e DEVICE=cuda -e COMPUTE_TYPE="${AI_BOX_WHISPERX_COMPUTE_TYPE:-float16}" \
            -e DEFAULT_LANG=en -e HF_TOKEN="${AI_BOX_WHISPERX_HF_TOKEN:-}" -e DB_URL=sqlite:////data/db/records.db \
            -e PYANNOTE_METRICS_ENABLED=false -e HF_HUB_DISABLE_TELEMETRY=1 -e ENVIRONMENT=production -e DEV=false \
            "$image"
        # Held once it answers: it loads a model per task, so a first pull is the only wait.
        answers "$whisperx" "$(here "http://127.0.0.1:${AI_BOX_WHISPERX_PORT:-8002}")/health"
    }
    free_whisperx() { stop "$whisperx" 60; }

    # The gate: Caddy, the one container here that publishes a port, one per service this box
    # runs (<its port> <container> <port inside>), each to that container by name. Made again
    # when what it routes or the secret changes; a container of an earlier version that
    # published its own port is removed first, and made again behind it by its start.
    gate_c=ai-box-gate
    routes() {
        ! ours comfy || echo "$(port_of "$comfy") ${comfy_c} 8188"
        ! ours llm || echo "$(port_of "$llm") ${llm_c} 8080"
        ! ours tts || echo "$(port_of "$tts_url") ${tts_c} 8000"
        ! ours gliner || echo "${AI_BOX_GLINER_PORT:-8090} ${gliner_c} 8090"
        [[ -z "${AI_BOX_STRATA_FAMILY:-}" ]] || echo "${AI_BOX_STRATA_PORT:-8081} ${strata} 8080"
        echo "${AI_BOX_WHISPERX_PORT:-8002} ${whisperx} 8000"
    }
    run_gate() {
        [[ -n "$engine" ]] || { echo "${gate_c}: no podman or docker here" >&2; return 1; }
        [[ ${#key} -ge 32 ]] || { echo "${gate_c}: no EXIST_FLEET_SECRET in .env.shared: nothing is served without it" >&2; return 1; }
        local cf ports=() port c inner sum image live=""
        # One of an earlier version that published its own port: a leased one is removed (its
        # start makes it again, behind the gate); a long-running one only by `containers.sh up`
        # (GATE_TAKEOVER), never by a swap: until then it is left as it is, and not routed.
        while read -r port c inner; do
            if [[ -n "$("$engine" port "$c" 2>/dev/null)" ]]; then
                case " ${comfy_c} ${llm_c} ${gliner_c} " in
                    *" ${c} "*) if [[ -z "${GATE_TAKEOVER:-}" ]]; then
                                    echo "${c}: publishes its own port, so it is not behind ${gate_c} (containers.sh up puts it there)" >&2
                                    continue
                                fi ;;
                esac
                "$engine" rm -f "$c" >/dev/null; echo "${c}: removed, to start again behind ${gate_c}"
            fi
            live+="${port} ${c} ${inner}"$'\n'
        done < <(routes)
        cf=$'{\n\tadmin off\n\tauto_https off\n\tpersist_config off\n}'
        while read -r port c inner; do
            [[ -n "$port" ]] || continue
            ports+=(-p "${port}:${port}")
            cf+=$'\n'":${port} {"$'\n\t'"@key header Authorization \"Bearer {\$KEY}\""
            cf+=$'\n\t'"handle @key {"$'\n\t\t'"reverse_proxy ${c}:${inner}"$'\n\t'"}"
            cf+=$'\n\t'"handle {"$'\n\t\t'"basic_auth {"$'\n\t\t\t'"fleet {\$HASH}"$'\n\t\t'"}"
            cf+=$'\n\t\t'"reverse_proxy ${c}:${inner}"$'\n\t'"}"$'\n'"}"
        done <<<"$live"
        sum="$(printf '%s\n%s\n' "$cf" "$key" | sha256sum | cut -c1-16)"
        running "$gate_c" && [[ "$("$engine" inspect -f '{{index .Config.Labels "exist.gate"}}' "$gate_c" 2>/dev/null)" == "$sum" ]] && return 0
        "$engine" network inspect "$net" >/dev/null 2>&1 || "$engine" network create "$net" >/dev/null
        "$engine" rm -f "$gate_c" >/dev/null 2>&1 || true
        image="docker.io/library/$(sed -n 's/^ *image: *\(caddy:[^ ]*\).*/\1/p' hosting/caddy/docker-compose.exist.yml | head -n 1)"
        "$engine" run -d --restart always --init --name "$gate_c" --network "$net" --memory 128m \
            --label exist.gate="$sum" --label exist.watch=false "${ports[@]}" -e KEY="$key" -e CADDYFILE="$cf" \
            "$image" sh -c 'HASH="$(caddy hash-password --plaintext "$KEY")" && export HASH &&
                printf "%s\n" "$CADDYFILE" > /etc/caddy/Caddyfile && exec caddy run --config /etc/caddy/Caddyfile --adapter caddyfile' >/dev/null
        echo "${gate_c}: started (ports $(cut -d' ' -f1 <<<"$live" | xargs))"
    }

    if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == up ]]; then GATE_TAKEOVER=1 run_gate; run_comfy; run_llm; run_gliner; fi
  swap/gpu.sh: |
    #!/usr/bin/env bash
    # gpu.sh <from> <to>: free the card for <to> by freeing every other GPU user, then start
    # <to> (containers.sh): the lease is granted once it answers.
    set -euo pipefail
    to="$2"
    # shellcheck source=/dev/null
    . "$(dirname "$0")/../containers.sh"
    run_gate
    [[ "$to" == llm ]] || free_llm
    [[ "$to" == comfy ]] || free_comfy
    [[ "$to" == tts ]] || free_tts
    [[ "$to" == strata ]] || free_strata
    [[ "$to" == whisperx ]] || free_whisperx
    case "$to" in
        llm) start_llm ;; comfy) start_comfy ;; tts) start_tts ;;
        strata) start_strata ;; whisperx) start_whisperx ;;
    esac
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
        local u="$llm"; [[ -z "${EXIST_HOST_ADDRESS:-}" ]] || u="$(sed -E "s#//(localhost|127\.0\.0\.1)#//${EXIST_HOST_ADDRESS}#" <<<"$llm")"
        printf 'Authorization: Bearer %s\n' "$(sed -n 's/^EXIST_FLEET_SECRET=//p' .env.shared 2>/dev/null | head -n 1)" |
            curl -fsS --max-time 5 -H @- "${u}/v1/models" 2>/dev/null | jq -c '[.data[] | {id,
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
        read -ra args <<<"${AI_BOX_TTS_COMMAND:-qwen-tts-demo Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign}"  # containers.sh's default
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
router unloads its models, ComfyUI finishes its queue and unloads, the TTS, Strata and WhisperX
containers stop. A `tts`, `strata` or `whisperx` lease starts its server
and is granted once it answers. It runs in `automation-host`, which reaches the services
`localhost` names here at `host.docker.internal`, and the host's container engine through its socket.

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

Linux only (decree_lease needs `flock`). Every service runs in a container of the plugin's own
(`scripts/containers.sh`, which says what each reads from `.decree/.env`), from its `ai/<name>`
folder's image, its data in `volumes/`: nothing outside the checkout. ComfyUI (`ai/comfyui`),
llama.cpp (`ai/llama`, its `presets.ini`) and GLiNER (`ai/gliner`, CPU, never leased) run all the
time, the GPU ones freed by unloading their models: create them once with
`docker exec automation-host bash .decree/machines/lease_gpu/scripts/containers.sh up`, and they
restart always, so the container engine brings them back at boot; TTS (`ai/qwen3-tts`,
`AI_BOX_TTS_COMMAND` optional), Strata and WhisperX run only for their lease. `AI_BOX_SERVICES`
(default `llm,comfy,tts`) says which this box runs: add `gliner`, `strata`, `whisperx`. Addresses are
`AI_BOX_LLAMA_URL`, `AI_BOX_COMFYUI_URL` and `AI_BOX_TTS_URL` (`localhost:8080`, `:8188`, `:8000`)
and `AI_BOX_WHISPERX_PORT` (8002); WhisperX needs `AI_BOX_WHISPERX_HF_TOKEN` for `transcribe`,
which labels speakers.
