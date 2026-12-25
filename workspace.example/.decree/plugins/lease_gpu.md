---
name: lease_gpu
x-exist-topic: host
extends: decree_lease
x-exist-project: host
scripts:
  resources: |
    # A separate AI box's one card: one GPU-heavy service at a time.
    #   name  max_lease  linger  max_wait  modes         holders  swap_timeout
    # Modes: llm (llama.cpp's router), comfy (ComfyUI), tts (Qwen3-TTS), strata (Strata),
    # whisperx (WhisperX), embed (qmd-library's embedding) and free (none of them: the card is a
    # person's); the swap starts tts, strata, whisperx and embed. Up to four leases share the
    # card in one mode; another mode waits for all of them. A swap may take 70m: swap/gpu.sh
    # gives up at 1h (LEASE_SWAP_LIMIT), saying what it waited for, since leaving ComfyUI waits
    # for its queue; 70m stops one that cannot.
    gpu     4h         5s      30m       llm,comfy,tts,strata,whisperx,embed,free  4  70m
  containers.sh: |
    #!/usr/bin/env bash
    # containers.sh — this box's AI services, sourced by swap/gpu.sh and offers.sh. Each is an
    # ai/<name> compose service, on here when its flag is (EXIST_IS_AI_<NAME> in .env.shared),
    # its settings its own (ai/<name>/.env, its rendered docker-compose.yml), none repeated here.
    #   llm       ai/llama      runs all the time; freed by unloading its models
    #   comfy     ai/comfyui    runs all the time; freed once its queue empties, by unloading
    #   tts       ai/qwen3-tts  started for its lease, stopped for another mode
    #   strata    ai/strata     the same
    #   whisperx  ai/whisperx   the same
    #   embed     ai/qmd-library  qmd-library-embed, the same; it has no server, so it is held once it runs
    # The last four are behind compose's `lease` profile on an AI box (x-exist-ai-box), so
    # `up -d` leaves them alone and only `docker compose --profile lease up -d <name>` here starts one.
    # It runs in automation-host, in the checkout, on the exist network: each service is reached
    # by its container name, with the fleet secret, which llama.cpp and Strata check.
    set -euo pipefail
    engine="$(command -v podman || command -v docker || true)"
    # In a swap, the instant it gives up (swap/gpu.sh sets it); a wait past it fails the swap.
    in_time() {  # <what is waited for>
        [[ -z "${SWAP_DEADLINE:-}" || "$(date +%s)" -lt "$SWAP_DEADLINE" ]] && return 0
        echo "swap: gave up after $(( ${LEASE_SWAP_LIMIT:-3600} / 60 )) minutes waiting for $1" >&2
        return 1
    }
    key="$(sed -n 's/^EXIST_FLEET_SECRET=//p' .env.shared 2>/dev/null | head -n 1)"
    auth=(-H "Authorization: Bearer ${key}")
    llm=http://llama:8080 comfy=http://comfyui:8188
    # A mode's compose service, and whether it is on here.
    svc_of() { case "$1" in llm) echo llama ;; comfy) echo comfyui ;; tts) echo qwen3-tts ;; embed) echo qmd-library-embed ;; *) echo "$1" ;; esac; }
    ours() { local f; f="$(svc_of "$1")"; [[ "$1" != embed ]] || f=qmd-library
        grep -q "^EXIST_IS_AI_$(tr 'a-z-' 'A-Z_' <<< "$f")=true" .env.shared 2>/dev/null; }
    running() { [[ -n "$engine" && -n "$("$engine" ps -q --filter "name=^${1}\$" 2>/dev/null)" ]]; }
    up() {  # <mode> <url>: started unless it runs, then held until the url answers (a first
            # start downloads or builds, so it may take long)
        local s; s="$(svc_of "$1")"
        ours "$1" || { echo "$1: ${s} is off here: ./existential.sh service on ${s}" >&2; return 1; }
        running "$s" || "$engine" compose --profile lease up -d --no-deps "$s" >/dev/null
        until [[ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "${auth[@]}" "$2" 2>/dev/null)" =~ ^[23] ]]; do
            running "$s" || { echo "${s}: stopped while starting (${engine##*/} logs ${s})" >&2; return 1; }
            in_time "${s} to answer" || return 1
            sleep 5
        done
        echo "${s}: serving"
    }
    down() {  # <mode> <seconds>
        local s; s="$(svc_of "$1")"
        running "$s" || return 0
        "$engine" compose --profile lease stop -t "$2" "$s" >/dev/null
        echo "${s}: stopped"
    }

    start_llm() { up llm "${llm}/models"; }
    free_llm() {  # unload every model the router has loaded or is loading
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

    start_comfy() { up comfy "${comfy}/system_stats"; }
    free_comfy() {  # its queue empties, then its models are unloaded
        curl -fsS --max-time 5 "${auth[@]}" "${comfy}/queue" >/dev/null 2>&1 || { echo "comfy: no answer at ${comfy}"; return 0; }
        # A busy queue is waited for, up to the swap's limit; a ComfyUI that stops answering is
        # not busy, and two minutes of that fails the swap instead of holding the card.
        local q miss=0
        while :; do
            if q="$(curl -fsS --max-time 5 "${auth[@]}" "${comfy}/queue" 2>/dev/null)"; then
                miss=0
                jq -e '(.queue_running + .queue_pending) | length == 0' <<< "$q" >/dev/null && break
            else
                miss=$((miss + 1))
                (( miss < 24 )) || { echo "comfy: no answer at ${comfy} for 2 minutes" >&2; return 1; }
            fi
            in_time "ComfyUI's queue to empty" || return 1
            sleep 5
        done
        curl -fsS --max-time 60 "${auth[@]}" -X POST "${comfy}/free" -H 'Content-Type: application/json' \
            -d '{"unload_models": true, "free_memory": true}' >/dev/null
        echo "comfy: models unloaded"
    }

    start_tts() { up tts http://qwen3-tts:8000; }
    free_tts() { down tts 30; }

    start_whisperx() { up whisperx http://whisperx:8000/health; }
    free_whisperx() { down whisperx 60; }

    # qmd-library-embed embeds whatever is pending, then waits for more: held once it runs.
    start_embed() {
        local s; s="$(svc_of embed)"
        ours embed || { echo "embed: qmd-library is off here: ./existential.sh service on qmd-library" >&2; return 1; }
        running "$s" || "$engine" compose --profile lease up -d --no-deps "$s" >/dev/null
        sleep 5
        running "$s" || { echo "${s}: stopped while starting (${engine##*/} logs ${s})" >&2; return 1; }
        echo "${s}: embedding"
    }
    free_embed() { down embed 30; }

    # Strata loads its model when it starts: held once it serves one, which takes minutes. What
    # it serves is kept for offers.sh, to offer while it is stopped.
    start_strata() {
        up strata http://strata:8080/health
        until curl -fsS --max-time 10 "${auth[@]}" http://strata:8080/v1/models 2>/dev/null |
                jq -e '.data | length > 0' >/dev/null 2>&1; do
            running strata || { echo "strata: stopped while loading (${engine##*/} logs strata)" >&2; return 1; }
            in_time "strata to load its model" || return 1
            sleep 5
        done
        curl -fsS --max-time 10 "${auth[@]}" http://strata:8080/v1/models \
            > .decree/machines/lease_gpu/state/strata-models.json || true
    }
    free_strata() { down strata 120; }
  swap/gpu.sh: |
    #!/usr/bin/env bash
    # gpu.sh <from> <to>: free the card for <to> by freeing every other GPU user, then start
    # <to> (containers.sh): the lease is granted once it answers.
    set -euo pipefail
    to="$2"
    # Every wait in it ends here (containers.sh's in_time): a swap that cannot finish fails the
    # lease, saying what it waited for, and the asker is told, not kept waiting.
    export SWAP_DEADLINE=$(( $(date +%s) + ${LEASE_SWAP_LIMIT:-3600} ))
    # shellcheck source=/dev/null
    . "$(dirname "$0")/../containers.sh"
    for m in llm comfy tts strata whisperx embed; do
        [[ "$to" == "$m" ]] || ! ours "$m" || "free_${m}"
    done
    [[ "$to" == free ]] || "start_${to}"
    echo "lease_gpu: the GPU is free for ${to}"
  offers.sh: |
    #!/usr/bin/env bash
    # shellcheck disable=SC2154  # auth, llm and engine are containers.sh's, sourced below
    # offers — what this box serves to the other hosts, for report_host to send to the
    # controller's fleet_registry: one JSON object per line, each AI service on here (its
    # EXIST_IS_AI_* flag) at the port ai-box-gate publishes for it, `localhost` meaning this host
    # (reporting puts in the address the others reach it by). Nothing without the gate: nobody
    # else could reach it. With a decree-go in front of the host's .decree, `lease` is where to
    # ask for the card: POST <lease>/<client>; the lease's status is GET <api>/gpu/lease/<id>,
    # and POST <api>/gpu/lease/<id>/release gives it back. llm, strata and tts carry `models`:
    # each model's id (and context, for the LLMs), read without loading anything.
    set -euo pipefail
    grep -q '^EXIST_IS_AI_AI_BOX=true' .env.shared 2>/dev/null || exit 0
    # shellcheck source=/dev/null
    . "$(dirname "$0")/containers.sh"
    # The port the gate publishes for a service's own: the rendered ai/ai-box file is where it is set.
    gate() { local p; p="$(sed -n "s/^ *- \"\([0-9]*\):$1\".*/\1/p" ai/ai-box/docker-compose.yml 2>/dev/null | head -n 1)"; echo "http://localhost:${p:-$1}"; }
    rest=.decree/decree-go.yml api=""
    if [[ -f "$rest" ]] && grep -q 'path: /gpu/{mode}/{client}' "$rest"; then
        api="http://localhost:$(sed -n 's/^listen:[[:space:]]*[^#]*:\([0-9][0-9]*\).*/\1/p' "$rest" | head -n 1)"
    fi
    offer() {  # <mode> <url> <models JSON, or ""> [<key> <value>]...
        local m="$1" s="{\"service\":\"$1\",\"url\":\"$2\""
        [[ -z "$3" ]] || s="${s},\"models\":$3"
        shift 3
        while [[ $# -gt 1 ]]; do s="${s},\"$1\":\"$2\""; shift 2; done
        [[ -z "$api" ]] || s="${s},\"lease\":\"${api}/gpu/${m}\",\"api\":\"${api}\""
        echo "${s}}"
    }
    # llama.cpp's router lists every model it can load, with the --ctx-size each starts with.
    llm_models() {
        curl -fsS --max-time 5 "${auth[@]}" "${llm}/v1/models" 2>/dev/null | jq -c '[.data[] | {id,
            context: ((.status.args // []) as $a | ($a | index("--ctx-size")) as $i
                | if $i then ($a[$i + 1] | tonumber) else null end)}]' 2>/dev/null || echo '[]'
    }
    # Strata: what it served when a lease last started it, with the context it runs with.
    strata_models() {
        local c
        c="$("$engine" inspect strata --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null | sed -n 's/^CONTEXT=//p')"
        jq -c --argjson c "${c:-65536}" '[.data[] | {id, context: $c}]' \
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
    # TTS: the model its command runs (the rendered compose file's, else the image's VoiceDesign):
    # its first org/name argument, since the demo server has no models endpoint.
    tts_models() {
        local a args
        read -ra args <<<"$(sed -n 's/^    command: *//p' ai/qwen3-tts/docker-compose.yml 2>/dev/null | head -n 1)"
        [[ ${#args[@]} -gt 0 ]] || args=(Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign)
        for a in "${args[@]}"; do
            if [[ "$a" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then jq -cn --arg id "$a" '[{id: $id}]'; return; fi
        done
        echo '[]'
    }
    if ours llm; then offer llm "$(gate 8080)/v1" "$(llm_models)"; fi
    if ours comfy; then
        if [[ -n "$api" && -f .decree/machines/comfy/machine.yml ]]; then
            offer comfy "$(gate 8188)" "" generate "${api}/comfy" | jq -c --argjson w "$(comfy_workflows)" '. + {workflows: $w}'
        else
            offer comfy "$(gate 8188)" ""
        fi
    fi
    # qmd-library's search, on the CPU, for the other hosts' agents: no lease, so no lease URL.
    if ours embed; then echo "{\"service\":\"library\",\"url\":\"$(gate 8181)/mcp\"}"; fi
    # A lease starts these three, so they are offered only where one can be asked for.
    [[ -n "$api" ]] || exit 0
    if ours tts; then offer tts "$(gate 8000)" "$(tts_models)"; fi
    if ours strata; then offer strata "$(gate 8081)/v1" "$(strata_models)"; fi
    if ours whisperx; then offer whisperx "$(gate 8002)" ""; fi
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
`llm`, `comfy`, `tts`, `strata`, `whisperx`, `embed` or `free` (none of them). A lease in one mode
stops the others first: the llama.cpp router unloads its models, ComfyUI finishes its queue and
unloads, Qwen3-TTS, Strata, WhisperX and qmd-library's embedder stop. A `tts`, `strata` or
`whisperx` lease starts its server and is granted once it answers; an `embed` lease starts
`qmd-library-embed` (`ai/qmd-library`), which `qmd_library` asks for while vectors are pending.
Each is the box's `ai/<name>` compose service, on where its flag is in `.env.shared`: the box
offers what it has on. It runs in `automation-host`, which reaches each by its container name
and starts and stops them with the host's engine, through its socket.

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

None of them publishes a port: **turn on `ai/ai-box` on the box** (`EXIST_IS_AI_AI_BOX=true`,
which turns Ollama off: llama.cpp serves the models here), whose compose service `ai-box-gate`
publishes each one's port (8188, 8080, 8000, 8090, 8081, 8002) behind the fleet secret. With it
on, the services a lease starts are behind compose's `lease` profile, so `up -d` leaves them
alone.

Linux only (decree_lease needs `flock`). ComfyUI, llama.cpp (`ai/llama`, its `presets.ini`) and
GLiNER (CPU, never leased) run all the time, as compose starts them; Qwen3-TTS, Strata,
WhisperX and qmd-library-embed only for their lease. Each one's settings are its own service's (`ai/<name>/.env`, its
rendered `docker-compose.yml`): WhisperX needs `WHISPERX_HF_TOKEN` for `transcribe`, which labels
speakers, and Strata `STRATA_FAMILY`. A port changed in `ai/ai-box`'s rendered
`docker-compose.yml` is what the box offers.
