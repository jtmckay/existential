---
name: fleet
x-exist-project:
  - automation
  - host
x-exist-lib:
  fleet.sh: |
    #!/usr/bin/env bash
    # fleet.sh — a GPU service another host offers, found by asking the controller and used
    # under that host's lease.
    #
    # Sourced, never run. Every host reports what it offers to its controller's fleet_registry
    # (GET /fleet/offers); a GPU box offers llm, comfy and tts, each with the address of its
    # lease (decree-go: POST to ask, GET the status, POST .../release). Here:
    #
    #   fleet_use <service>   sets FLEET_URL to where the service is now, holding its lease;
    #                         returns 3 when the fleet has none (use your own address), 1
    #                         when no host that offers it would lease it, or a lease it asked
    #                         for ended without being held (never 3 then: the host is there,
    #                         or was, and another address would not have its model)
    #   fleet_done <service>  this call is over
    #
    # The lease is this container's, shared by every call: the first fleet_use asks for it
    # and starts a keeper, later ones reuse it, and the keeper gives it back once no call
    # has been in flight for FLEET_IDLE seconds (default 5) and, for comfy, ComfyUI's queue
    # is empty. A burst of calls is one lease. Each new lease asks the controller again, so
    # a service moved to another host is found there on the next one.
    #
    #   fleet_offers [<service>]          every host's latest offers, one JSON object a line
    #   fleet_lease <offer> <holder>      ask, wait its turn until held, print the id (FLEET_WAIT s
    #                                     gives up sooner; unset, it waits as long as the line takes);
    #                                     2 when the lease was asked for and ended, or was given up,
    #                                     without being held; 1 when it could not be asked for
    #   fleet_answer <offer> <id> <release|renew>
    #
    # Env: EXIST_FLEET_SECRET (every host's decree-go takes it, the controller's too) and
    # EXIST_CONTROLLER (the controller's domain: its fleet_registry, which holds the offers, is
    # https://model-gateway.<that>/fleet; the stack sets EXIST_FLEET_URL instead), FLEET_HOLDER
    # (default this host's name), FLEET_STATE_DIR.
    # Needs curl and jq. bash 3.2: the host's `./existential.sh run peers` sources it too.

    FLEET_IDLE="${FLEET_IDLE:-5}"
    FLEET_STATE_DIR="${FLEET_STATE_DIR:-${TMPDIR:-/tmp}/fleet}"

    _fleet_url() { echo "${EXIST_FLEET_URL:-${EXIST_CONTROLLER:+https://model-gateway.${EXIST_CONTROLLER}}}"; }
    fleet_on() { [ -n "${EXIST_FLEET_SECRET:-}" ] && [ -n "$(_fleet_url)" ]; }

    # A host that has not reported for 15 minutes (three reports missed) is gone.
    fleet_offers() {
        local out
        out="$(curl --proto =http,https -fsS --max-time 15 -H "$(_fleet_auth)" "$(_fleet_url)/fleet/offers")" || return 1
        jq -c --arg s "${1:-}" --argjson now "$(date +%s)" \
            '.[] | select(.at > $now - 900 and ($s == "" or .service == $s)) | del(.at)' <<<"$out"
    }

    _fleet_auth() { printf 'Authorization: Bearer %s' "$EXIST_FLEET_SECRET"; }

    fleet_lease() {
        local offer="$1" holder="$2" url api host svc id st state key seen="" changed waited=0 gone=0 lost=0 offers
        url="$(jq -r '.lease // empty' <<<"$offer")"; api="$(jq -r '.api // empty' <<<"$offer")"
        host="$(jq -r '.host // empty' <<<"$offer")"; svc="$(jq -r '.service // empty' <<<"$offer")"
        [ -n "$url" ] && [ -n "$api" ] || return 1
        id="$(curl --proto =http,https -fsS --max-time 15 -X POST -H "$(_fleet_auth)" "${url}/${holder}" | jq -r '.id // empty')" || return 1
        [ -n "$id" ] || return 1
        echo "fleet: asked ${host} for its ${svc}, lease ${id}" >&2
        changed="$(date +%s)"
        # A busy card is a wait, never a failure: the line is the queue, and a person's hold
        # (up to 4h) keeps a lease's status the same for as long. But a host that cannot grant
        # is not a line: the wait ends when the host stops reporting (its offer gone from the
        # controller three minutes running, a quarter hour after its last report), or when the
        # lease's status has not moved for FLEET_STALL seconds (default 30m, the card's
        # max_wait) and the card (GET /gpu) no longer lists it, in line or holding, two
        # minutes running: a host that lost track of it. A swap is bounded on the host
        # (lease_gpu's swap timeout), which fails the lease.
        while [ -z "${FLEET_WAIT:-}" ] || [ "$waited" -lt "$FLEET_WAIT" ]; do
            st="$(curl --proto =http,https -fsS --max-time 10 -H "$(_fleet_auth)" "${api}/gpu/lease/${id}" 2>/dev/null || true)"
            state="$(jq -r '.state // empty' <<<"$st" 2>/dev/null || true)"
            case "$state" in
                granted|held) echo "$id"; return 0 ;;
                released|expired|failed|cancelled) echo "fleet: lease ${id} on ${host} ended: ${state}" >&2; return 2 ;;
            esac
            key="$(jq -c '[.state, .position]' <<<"$st" 2>/dev/null || true)"
            [ "$key" = "$seen" ] || { seen="$key"; changed="$(date +%s)"; }
            if [ "$waited" -gt 0 ] && [ $((waited % 60)) -eq 0 ] && [ "$state" != swapping ] &&
                [ $(( $(date +%s) - changed )) -ge "${FLEET_STALL:-1800}" ]; then
                # Only an answer that leaves it out counts: no answer is not that.
                case "$(curl --proto =http,https -fsS --max-time 10 -H "$(_fleet_auth)" "${api}/gpu" 2>/dev/null |
                    jq -r --arg id "$id" 'if ([.queue[]?.lease, .holders[]?.lease] | index($id)) then "listed" else "gone" end' 2>/dev/null)" in
                    gone) lost=$((lost + 1)) ;;
                    *) lost=0 ;;
                esac
                if [ "$lost" -ge 2 ]; then
                    fleet_answer "$offer" "$id" release
                    echo "fleet: lease ${id} on ${host}: its status has not moved for $(( ${FLEET_STALL:-1800} / 60 )) minutes (${state:-no answer}) and the card no longer lists it; given up" >&2
                    return 2
                fi
            fi
            if [ "$waited" -gt 0 ] && [ $((waited % 60)) -eq 0 ] && offers="$(fleet_offers "$svc" 2>/dev/null)"; then
                if jq -c --arg h "$host" 'select(.host == $h)' <<<"$offers" 2>/dev/null | grep -q .; then gone=0; else gone=$((gone + 1)); fi
                if [ "$gone" -ge 3 ]; then
                    fleet_answer "$offer" "$id" release
                    echo "fleet: lease ${id}: ${host} stopped reporting to the controller, so it cannot grant it; given up" >&2
                    return 2
                fi
            fi
            sleep 2; waited=$((waited + 2))
        done
        fleet_answer "$offer" "$id" release
        echo "fleet: lease ${id} not granted within ${FLEET_WAIT}s" >&2
        return 2
    }

    fleet_answer() {
        curl --proto =http,https -fsS --max-time 15 -X POST -H "$(_fleet_auth)" \
            "$(jq -r '.api' <<<"$1")/gpu/lease/${2}/${3}" >/dev/null 2>&1
    }

    # A lock per service: a folder holding its owner's pid, taken over when that pid is gone.
    _fleet_lock() {
        until mkdir "$1/lock" 2>/dev/null; do
            kill -0 "$(cat "$1/lock/pid" 2>/dev/null || echo 0)" 2>/dev/null || rm -rf "$1/lock"
            sleep 0.2
        done
        echo $$ > "$1/lock/pid"
    }
    _fleet_unlock() { rm -rf "$1/lock"; }

    # shellcheck disable=SC2034  # FLEET_URL is what the caller reads
    fleet_use() {
        local svc="$1" d offer id holder asked rc
        FLEET_URL="" FLEET_TOKEN=""
        fleet_on || return 3
        d="${FLEET_STATE_DIR}/${svc}"; mkdir -p "$d/inflight"
        _fleet_lock "$d"
        # The keeper beats every second; a lease whose keeper stopped beating is not reused.
        if [ ! -s "$d/id" ] || [ $(( $(date +%s) - $(cat "$d/beat" 2>/dev/null || echo 0) )) -gt 3 ]; then
            rm -f "$d/id" "$d/offer" "$d/url"
            holder="$(printf '%s-%s' "${FLEET_HOLDER:-$(hostname -s 2>/dev/null || hostname)}" "$svc" \
                | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_\n-' '-' | cut -c1-40)"
            id="" asked="" rc=0
            while IFS= read -r offer; do
                [ -n "$offer" ] || continue
                rc=0; id="$(fleet_lease "$offer" "$holder")" || rc=$?
                [ "$rc" -ne 0 ] || break
                [ "$rc" -ne 2 ] || asked=1
                id=""
            done < <(fleet_offers "$svc" 2>/dev/null || true)
            if [ -z "$id" ]; then
                _fleet_unlock "$d"
                [ -z "$asked" ] || return 1
                fleet_offers "$svc" 2>/dev/null | grep -q . && return 1
                return 3
            fi
            printf '%s\n' "$id" > "$d/id"; printf '%s\n' "$offer" > "$d/offer"
            jq -r .url <<<"$offer" > "$d/url"; date +%s > "$d/last"; date +%s > "$d/beat"
            # Its own session, so the run that asked can end without taking it along.
            export FLEET_STATE_DIR FLEET_IDLE EXIST_FLEET_SECRET EXIST_FLEET_URL EXIST_CONTROLLER
            if command -v setsid >/dev/null 2>&1; then
                setsid bash -c "$(declare -f _fleet_url fleet_offers _fleet_auth fleet_answer _fleet_lock _fleet_unlock fleet_keeper); fleet_keeper '$svc'" \
                    </dev/null >/dev/null 2>&1 &
            else
                ( fleet_keeper "$svc" ) </dev/null >/dev/null 2>&1 &
            fi
        fi
        FLEET_URL="$(cat "$d/url")"
        FLEET_TOKEN="$d/inflight/$$.${RANDOM}"
        : > "$FLEET_TOKEN"
        _fleet_unlock "$d"
    }

    fleet_done() {
        [ -n "${FLEET_TOKEN:-}" ] || return 0
        rm -f "$FLEET_TOKEN"
        date +%s > "${FLEET_STATE_DIR}/${1}/last"
        FLEET_TOKEN=""
    }

    # fleet_keeper <service> — holds the lease while calls come, renews it before it ends,
    # and gives it back FLEET_IDLE seconds after the last one.
    fleet_keeper() {
        local svc="$1" d="${FLEET_STATE_DIR}/${1}" offer id t busy now n=0 st exp
        offer="$(cat "$d/offer")"; id="$(cat "$d/id")"
        while :; do
            sleep 1; n=$((n + 1))
            date +%s > "$d/beat"
            busy=""
            for t in "$d"/inflight/*; do
                [ -e "$t" ] || continue
                t="${t##*/}"
                if kill -0 "${t%%.*}" 2>/dev/null; then busy=1; else rm -f "$d/inflight/$t"; fi
            done
            if [ -z "$busy" ] && [ "$svc" = comfy ] &&
                curl --proto =http,https -fsS --max-time 5 -H "$(_fleet_auth)" "$(cat "$d/url")/queue" 2>/dev/null |
                    jq -e '(.queue_running + .queue_pending) | length > 0' >/dev/null 2>&1; then
                busy=1; date +%s > "$d/last"
            fi
            now="$(date +%s)"
            if [ -z "$busy" ] && [ $((now - $(cat "$d/last" 2>/dev/null || echo 0))) -ge "${FLEET_IDLE:-5}" ]; then
                _fleet_lock "$d"
                if ! ls "$d"/inflight/* >/dev/null 2>&1; then
                    fleet_answer "$offer" "$id" release
                    rm -f "$d/id" "$d/offer" "$d/url" "$d/beat"
                    _fleet_unlock "$d"; return 0
                fi
                _fleet_unlock "$d"
            fi
            # Every 30 s: still held? Renew it in its last two minutes.
            if [ $((n % 30)) -eq 0 ]; then
                st="$(curl --proto =http,https -fsS --max-time 10 -H "$(_fleet_auth)" "$(jq -r .api <<<"$offer")/gpu/lease/${id}" 2>/dev/null || true)"
                case "$(jq -r '.state // empty' <<<"$st" 2>/dev/null)" in
                    granted|held)
                        exp="$(jq -r '.expires // empty' <<<"$st" | cut -c1-19)"
                        exp="$(date -u -d "$exp" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%S' "$exp" +%s 2>/dev/null || echo 0)"
                        [ "$exp" -eq 0 ] || [ $((exp - now)) -gt 120 ] || fleet_answer "$offer" "$id" renew ;;
                    "") ;;
                    *) _fleet_lock "$d"; rm -f "$d/id" "$d/offer" "$d/url" "$d/beat"; _fleet_unlock "$d"; return 0 ;;
                esac
            fi
        done
    }
x-exist-skills:
  gpu-leasing: |
    ---
    name: gpu-leasing
    description: How work in this stack (existential) uses a GPU on another host - the fleet's offers and leases (fleet_use, fleet_done, lease_gpu, automation-host-api). INVOKE when a machine or script calls a model, ComfyUI or TTS, when work should run on the GPU box, or when a model or image call waits, fails with "would lease it", or uses the wrong host.
    ---

    # GPU leasing: one card, taken in turns

    A GPU box serves several things on one card: the llama.cpp models (`llm`), ComfyUI
    (`comfy`), TTS (`tts`), Strata (`strata`) and WhisperX (`whisperx`). Only one fits at a time, so every user of
    the card takes a **lease** first, and the box frees the card for that mode (it unloads the
    models, waits for ComfyUI's queue, stops TTS, Strata or WhisperX). Work that does not ask uses the
    card anyway and collides with whoever holds it: **never call a GPU service on another host
    without its lease.**

    ## Who does what

    - **The box** runs `lease_gpu` in its host daemon (decree's `decree_lease`, one resource
      `gpu`) and `automation-host-api` (decree-go on `:8801`, behind `EXIST_FLEET_SECRET`) in front of it.
      Its `report_host` tells the controller what it offers: one offer per service,
      with the service's `url`, where to ask for the lease (`lease`) and the lease API (`api`).
    - **The controller** keeps the offers in its `fleet_registry` (`GET /fleet/offers`). Traffic
      never goes through it: it goes host to host.
    - **Every other host** finds and leases through the `fleet` lib, `.decree/lib/fleet.sh`.

    ## In a machine's script: almost always, do nothing

    `model_chat` and `model_gate` (`.decree/lib/model.sh`), `pi_run` (`.decree/lib/pi.sh`) and the
    `comfy` machine already lease: `model_base` finds the host whose offer lists the role's
    model, holds its lease for the call, and falls back to `EXIST_MODEL_URL` when no host offers
    it; a lease that fails fails the call, with no fallback. Call those, and the leasing is done.
    Never add a per-service or per-role model address.

    For a GPU service nothing wraps yet, lease it the same way they do:

    ```bash
    source .decree/lib/fleet.sh
    rc=0; fleet_use comfy || rc=$?          # in this shell, never in $(...): the lease's token lives here
    case "$rc" in
      0) base="$FLEET_URL" ;;                # where the service is now, under its lease
      3) base="http://comfyui:8188" ;;       # no fleet, or nobody offers it: this host's own
      *) echo "Error: no host that offers comfy would lease it"; exit 1 ;;
    esac
    trap 'fleet_done comfy' EXIT             # this call is over; the lease goes FLEET_IDLE (5) s later
    ```

    - A run of calls shares one lease: the first `fleet_use` asks, later ones reuse it, and a
      keeper renews it (leases last 10 minutes) and gives it back `FLEET_IDLE` seconds after the
      last call (for `comfy`, once ComfyUI's queue is empty too). Don't hold a lease across work
      that is not on the card.
    - Each new lease asks the controller again, so a service moved to another host is followed.
    - A fleet host takes the fleet's secret, not the model key: `Authorization: Bearer
      $EXIST_FLEET_SECRET`.
    - `rc=3` is normal on a single-host install: use your own address and no lease.

    ## Looking, and leasing by hand

    - What is offered: `source .decree/lib/fleet.sh && fleet_offers [<service>]`, one JSON
      object per host and service. On a host, `./existential.sh run peers` shows the same, and
      `./existential.sh run peers lease <host> <service> <client>` and `... release <host>
      <service> <id>` lease by hand.
    - The box's API, with `Authorization: Bearer $EXIST_FLEET_SECRET`: `POST /gpu/<mode>/<client>`
      asks (its `id` is the lease), `GET /gpu/lease/<id>` until `state` is `granted` or `held`,
      `POST /gpu/lease/<id>/release` (or `/renew`) after. `GET /gpu` is the card.
    - On the box itself: `decree emit --machine lease_gpu --param resource=gpu --param mode=<mode>
      --param holder=<who>`, then `decree reply <lease id> release`.

    ## When it goes wrong

    - **"no host that offers X would lease it"**: a host offers it but every lease failed; the
      line before it says why (`ended: failed`, `stopped reporting`, `has not moved`). Look at
      the box's `lease_gpu` runs (`decree status` in its repo's `.decree`) and its
      `automation-host-api` logs.
    - **A call waits a long time**: another holder has the card in another mode, or ComfyUI
      finishes work sent to it outside any lease first; `fleet_lease` waits its turn, however
      long (`FLEET_WAIT` seconds gives up sooner), unless the host stops reporting (a quarter
      hour, then three minutes) or the lease's status stops moving for `FLEET_STALL` (30
      minutes) and the card no longer lists it. `GET /gpu` on the box is the card's state.
    - **The wrong host, or no fleet**: `EXIST_FLEET_SECRET` blank, or no `EXIST_FLEET_URL` (set
      from `EXIST_CONTROLLER`), means no fleet, and every caller uses its own address.
    - **A host's offers are missing**: `GET /fleet/offers` on the controller lists every host
      and when it last reported (`at`); the controller's `fleet_registry` runs say what came.
    - The stack's own docs say more: search them with the qmd `query` tool and
      `"collections": ["existential"]` (`hosting/ai-box.md`, `decree/host-api.md`,
      `hosting/controller-and-workers.md`).
---
# fleet

A GPU service another host offers, found by asking the controller and used under that host's lease:
fleet_use and fleet_done (.decree/lib/fleet.sh). model_chat, pi_run and comfy use it. See
/docs/hosting/controller-and-workers#peers-what-the-other-hosts-offer.
