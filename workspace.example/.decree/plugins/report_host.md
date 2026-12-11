---
name: report_host
x-exist-topic: host
x-exist-project: host
machine:
  description: Report this host to the Loki its controller names - free disk space, CPU, RAM and VRAM use, the decree machines, plugins and crons installed, the containers running - and keep alloy shipping every decree run there live.
  state_files:
    loki: The Loki address reports go to; notify-relay reads it. report writes it.
    alloy-loki: The Loki address the running alloy was started with; a new one restarts it. report reads and writes it.
    alloy: alloy's own state, its read position in each run's files. alloy writes it.
    cpu: The /proc/stat CPU counters at the last report, so the next one averages over the time between. report reads and writes it.
  initial: report
  states:
    report:
      invoke: report
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
scripts:
  report.sh: |
    #!/usr/bin/env bash
    # report — this host, to the Loki its controller names.
    #
    # Runs in the host project (the repo's own .decree), so it runs in the repo and every
    # decree project on the box is in reach. EXIST_CONTROLLER in .env.shared is the
    # controller's domain: reports go to https://model-gateway.<that>, its Caddy, which hands them
    # to its gateway, which takes the fleet secret. Blank, with Loki on, this host is the
    # controller and reports the same way, to its own gateway: its Loki is on loopback, which
    # automation-host and its alloy cannot reach. Neither is not a failure:
    # nothing is sent and the run ends done.
    #
    # One push, labelled {job="exist", host, kind}: kind=disk per disk, kind=load
    # (CPU, RAM, VRAM) once, kind=machine per installed decree machine, kind=plugin
    # per installed plugin, kind=cron per active cron, kind=container per running
    # container, kind=lease per lease holding or waiting for a resource a decree_lease
    # machine here shares. Each run is alloy's, below, as {job="decree"} and
    # {job="decree_script"}. What a host plugin offers the others goes to the controller's
    # fleet_registry instead.
    #
    # On the host, so bash 3.2 and BSD tools on a Mac: no jq, no date +%N.
    set -euo pipefail
    repo="$(pwd)"
    store="${DECREE_STATE_DIR:-.decree/machines/report_host/state}"; mkdir -p "$store"
    env_get() { sed -n "s/^$1=//p" "${repo}/.env.shared" 2>/dev/null | head -1; }
    # The fleet secret, the key the controller's gateway asks for (its own Loki ignores it).
    # In a file of the store's, never on a command line, where any user's ps would see it.
    ( umask 077; printf 'Authorization: Bearer %s\n' "$(env_get EXIST_FLEET_SECRET)" > "${store}/loki-header"
      s="$(env_get EXIST_FLEET_SECRET)"; printf '%s\n' "${s:-none}" > "${store}/loki-token"
      # The offers' own key (fleet_registry's /fleet/offer), which no container but this one has.
      printf 'Authorization: Bearer %s\n' "$(env_get EXIST_FLEET_REPORT_SECRET)" > "${store}/report-header" )

    # This host's own services: on loopback, or from automation-host at EXIST_HOST_ADDRESS.
    me="${EXIST_HOST_ADDRESS:-127.0.0.1}"
    ctl="$(env_get EXIST_CONTROLLER)"
    if [[ "$ctl" =~ ^[0-9.]+$ ]]; then
        echo "reporting: EXIST_CONTROLLER=${ctl} is an address; set it to the controller's domain (its EXIST_DOMAIN), so reports go over HTTPS"; exit 1
    elif [[ -n "$ctl" ]]; then loki="https://model-gateway.${ctl}"
    elif grep -q '^EXIST_IS_HOSTING_LOKI=true' "${repo}/.env.shared" 2>/dev/null; then loki="https://model-gateway.$(env_get EXIST_DOMAIN)"
    else echo "reporting: no controller named (set EXIST_CONTROLLER to its domain), so nothing is sent"; exit 0; fi
    printf '%s\n' "$loki" > "${store}/loki"

    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

    # The disks are / and each mount under /mnt (/var/mnt on an atomic host). On
    # ostree, / is a read-only composefs image and the disk under it is /sysroot. From
    # automation-host, the host's / is EXIST_HOST_ROOT (/host).
    hr="${EXIST_HOST_ROOT:-}"
    root="${hr:-/}"; [[ -d "${hr}/sysroot/ostree" ]] && root="${hr}/sysroot"
    { df -Pk "$root" "${hr}"/mnt/* 2>/dev/null || true; } | awk -v root="$root" -v hr="$hr" 'NR > 1 {
        m = $6; for (i = 7; i <= NF; i++) m = m " " $i
        if (m == root) m = "/"
        else if (hr != "" && index(m, hr "/") == 1) m = substr(m, length(hr) + 1)
        if ((m != "/" && m !~ "^(/var)?/mnt/") || seen[m]++) next
        printf "{\"mount\":\"%s\",\"device\":\"%s\",\"size_kb\":%s,\"avail_kb\":%s}\n", m, $1, $2, $4 }' > "${tmp}/disk"

    # CPU % is the average since the last report (/proc/stat, kept in the store);
    # a Mac, or a first report, takes a one-second sample. RAM used is total less
    # what the kernel says is available. VRAM is every GPU's, summed, when any.
    if [[ -r /proc/stat ]]; then
        cur="$(awk '/^cpu /{ t = 0; for (i = 2; i <= NF; i++) t += $i; print t, $5 + $6 }' /proc/stat)"
        prev="$(cat "${store}/cpu" 2>/dev/null || true)"
        if [[ -z "$prev" ]]; then
            prev="$cur"; sleep 1
            cur="$(awk '/^cpu /{ t = 0; for (i = 2; i <= NF; i++) t += $i; print t, $5 + $6 }' /proc/stat)"
        fi
        printf '%s\n' "$cur" > "${store}/cpu"
        cpu="$(echo "$prev $cur" | awk '{ dt = $3 - $1; printf "%.1f", (dt > 0 ? 100 * (1 - ($4 - $2) / dt) : 0) }')"
        mem="$(awk '/^MemTotal:/{ t = $2 } /^MemAvailable:/{ a = $2 } END { print t - a, t }' /proc/meminfo)"
    else
        cpu="$(top -l 2 -n 0 -s 1 | awk '/^CPU usage/{ v = $7 } END { sub("%", "", v); printf "%.1f", 100 - v }')"
        mem="$(vm_stat | awk -v t="$(sysctl -n hw.memsize)" '/page size of/{ p = $8 }
            /^Pages (wired down|active|occupied by compressor):/{ gsub("\\.", "", $NF); u += $NF }
            END { printf "%d %d\n", u * p / 1024, t / 1024 }')"
    fi
    vram=""
    engine="$(command -v podman || command -v docker || true)"
    # From automation-host, which has no card of its own: nvidia-smi in a one-off container of
    # its image, given the card (the engine puts nvidia-smi in), when the host has one.
    smi() {
        if [[ -z "${EXIST_HOST_ROOT:-}" ]]; then nvidia-smi "$@"; return; fi
        local g=(--gpus all); [[ "$engine" != *podman ]] || g=(--device nvidia.com/gpu=all)
        "$engine" run --rm "${g[@]}" --security-opt label=disable --entrypoint nvidia-smi existential/decree:local "$@"
    }
    if command -v nvidia-smi >/dev/null 2>&1 || [[ -n "${EXIST_HOST_ROOT:-}" && -e "${EXIST_HOST_ROOT}/dev/nvidiactl" && -n "$engine" ]]; then
        vram="$(smi --query-gpu=memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null \
            | awk -F', *' '{ u += $1; t += $2 } END { if (NR) printf ",\"vram_used_mb\":%d,\"vram_total_mb\":%d", u, t }')"
    elif ls /sys/class/drm/card*/device/mem_info_vram_total >/dev/null 2>&1; then
        vram="$(for d in /sys/class/drm/card*/device; do if [[ -r "$d/mem_info_vram_total" ]]; then echo "$(cat "$d/mem_info_vram_used") $(cat "$d/mem_info_vram_total")"; fi; done \
            | awk '{ u += $1; t += $2 } END { printf ",\"vram_used_mb\":%d,\"vram_total_mb\":%d", u / 1048576, t / 1048576 }')"
    fi
    echo "$mem" | awk -v c="$cpu" -v v="$vram" '{ printf "{\"cpu_pct\":%s,\"mem_used_kb\":%d,\"mem_total_kb\":%d%s}\n", c, $1, $2, v }' > "${tmp}/load"

    # Each project's machines, and its plugins: what decree installed there from
    # plugins/ (the ones turned on and the ones they need).
    : > "${tmp}/machine"; : > "${tmp}/plugin"; : > "${tmp}/cron"
    for p in automation:workspace/.decree host:.decree; do
        name="${p%%:*}" dir="${repo}/${p#*:}"
        [[ -d "$dir" ]] || continue
        for m in "$dir"/machines/*/machine.yml; do
            [[ -f "$m" ]] || continue
            printf '{"project":"%s","machine":"%s"}\n' "$name" "$(basename "$(dirname "$m")")" >> "${tmp}/machine"
        done
        for m in "$dir"/plugins/*.md; do
            [[ -f "$m" ]] || continue
            printf '{"project":"%s","plugin":"%s"}\n' "$name" "$(basename "$m" .md)" >> "${tmp}/plugin"
        done
        # Each active cron (each machine's cron/, what the daemon fires): the machine it runs,
        # by name (its own, or the machine: it names), and its schedule. The file's name is
        # not shown: decree's own plugins name theirs by cadence (weekly), which says nothing.
        for m in "$dir"/machines/*/cron/*.md; do
            [[ -f "$m" ]] || continue
            awk -v p="$name" -v s="$(basename "$(dirname "$(dirname "$m")")")" '
                NR == 1 && /^---/ { fm = 1; next }
                fm && /^---/ { exit }
                fm && /^cron:/ { sub(/^cron:[[:space:]]*/, ""); gsub(/["\047]/, ""); c = $0 }
                fm && /^machine:/ { sub(/^machine:[[:space:]]*/, ""); gsub(/["\047]/, ""); if ($0 != "") s = $0 }
                END { printf "{\"project\":\"%s\",\"machine\":\"%s\",\"schedule\":\"%s\"}\n", p, s, c }' "$m" >> "${tmp}/cron"
        done
    done

    # The containers running here that are meant to stay up: a restart policy (every
    # service has one; an adhoc run or a `docker run --rm` has none), or the label
    # exist.watch=true (decree-go, under tmux); exist.watch=false never. Whichever engine
    # the stack uses (podman first, as adhoc picks). The controller's Grafana pages when
    # one that was is gone.
    : > "${tmp}/container"
    for e in podman docker; do
        command -v "$e" >/dev/null 2>&1 || continue
        ids="$("$e" ps -q 2>/dev/null || true)"
        # shellcheck disable=SC2086  # ids, split on purpose
        [[ -z "$ids" ]] || { "$e" inspect --format '{{.Name}} {{.Config.Image}} {{.HostConfig.RestartPolicy.Name}} {{index .Config.Labels "exist.watch"}}' $ids 2>/dev/null || true; } \
            | awk 'NF && $4 != "false" && ($4 == "true" || ($3 != "" && $3 != "no")) { sub(/^\//, "", $1); printf "{\"name\":\"%s\",\"image\":\"%s\"}\n", $1, $2 }' > "${tmp}/container"
        break
    done

    # What this host offers the others: each host machine's scripts/offers.sh prints one
    # JSON object per line ({"service", "url", ...}), localhost meaning this host, which is
    # swapped for the address the others reach it by. Sent to the controller's fleet_registry
    # (below), where the fleet lib, the model gateway and `./existential.sh run peers` read them.
    host="$(hostname -s 2>/dev/null || hostname)"
    # The address the others reach it by: its tailnet name, else the address ./existential.sh found.
    addr="$(env_get EXIST_TAILNET_NAME)"; [[ -n "$addr" ]] || addr="$(env_get EXIST_LOCAL_HOST_IP)"
    [[ -n "$addr" ]] || addr="$host"
    : > "${tmp}/offer"
    for m in "${repo}"/.decree/machines/*/scripts/offers.sh; do
        [[ -f "$m" ]] || continue
        { bash "$m" 2>/dev/null || true; } | grep '^{.*}$' \
            | sed -e "s#//localhost\([:/\"]\)#//${addr}\1#g" -e "s#//127\.0\.0\.1\([:/\"]\)#//${addr}\1#g" >> "${tmp}/offer" || true
    done

    # Each resource a decree_lease machine here shares (lease_gpu's card): one line per lease
    # that holds it or waits (or one, state free, when none does), with the card's mode and
    # the holder the lease names. decree_lease needs jq, so a host with a lease has
    # it. The Hosts dashboard shows it; the controller's /gpu page has it live.
    : > "${tmp}/lease"
    for r in "${repo}"/.decree/machines/*/state/status/resources/*.json; do
        [[ -f "$r" ]] || continue
        m="${r#"${repo}"/.decree/machines/}"
        cat "${r%/resources/*}"/leases/*.json 2>/dev/null | jq -cs --arg m "${m%%/*}" --slurpfile r "$r" '
            (map({key: .run, value: .holder}) | from_entries) as $who | $r[0]
            | {machine: $m, resource, mode: (.mode // "none")} as $card
            | if (.holders + .queue) == [] then $card + {state: "free"} else
                (.holders[] | $card + {lease, holder: $who[.lease], wants: .mode, state, until: .expires}),
                (.queue[] | $card + {lease, holder: $who[.lease], wants: .mode, state: "waiting", since: .asked}) end' >> "${tmp}/lease" 2>/dev/null || true
    done

    # Every run, live: alloy tails the same projects' runs/ into the same Loki
    # (lib/reporting/decree.alloy). Its read positions are in the store, so a run that
    # ends while it is down is sent once it is back. A new Loki address restarts it.
    # From automation-host it is a container of its own (report-host-alloy, the image
    # hosting/loki runs), which the engine restarts; on a host without one (a Mac), the
    # host's alloy in a tmux session.
    # shellcheck source=/dev/null
    . "${repo}/services/automation/tmx.sh"
    if [[ -n "${EXIST_HOST_ADDRESS:-}" && -n "$engine" ]]; then
        c=report-host-alloy
        if [[ "$(cat "${store}/alloy-loki" 2>/dev/null || true)" != "$loki" ]]; then
            "$engine" rm -f "$c" >/dev/null 2>&1 || true
            printf '%s\n' "$loki" > "${store}/alloy-loki"
        fi
        mkdir -p "${store}/alloy"
        if [[ -z "$("$engine" ps -q --filter "name=^${c}\$" 2>/dev/null)" ]]; then
            "$engine" rm -f "$c" >/dev/null 2>&1 || true
            # It writes its read positions as you: keep-id under rootless podman, else your uid.
            u=(--user "$(id -u):$(id -g)"); [[ "$engine" != *podman ]] || u=(--userns keep-id)
            sdir="$(cd "${store}/alloy" && pwd)"
            # Qualified: podman resolves no short name without a terminal.
            img="$(sed -n 's/^ *image: *\(grafana\/alloy:[^ ]*\).*/\1/p' "${repo}/hosting/loki/docker-compose.exist.yml" | head -n 1)"
            "$engine" run -d --restart always --name "$c" "${u[@]}" --security-opt label=disable \
                --add-host host.docker.internal:host-gateway --memory 256m \
                -v "${repo}:${repo}:ro" -v "${sdir}:${sdir}" \
                -e EXIST_REPO="$repo" -e EXIST_HOST="$host" -e EXIST_LOKI="${loki%/}/loki/api/v1/push" \
                -e EXIST_LOKI_TOKEN="$(cd "$store" && pwd)/loki-token" \
                "docker.io/${img}" \
                run "${repo}/.decree/lib/reporting/decree.alloy" --storage.path="$sdir" \
                --server.http.listen-addr=127.0.0.1:12346 --disable-reporting >/dev/null
        fi
        runs="runs shipped live by alloy (${engine##*/} logs ${c})"
    elif command -v alloy >/dev/null 2>&1; then
        if [[ "$(cat "${store}/alloy-loki" 2>/dev/null || true)" != "$loki" ]]; then
            tmux kill-session -t "=reporting-alloy" 2>/dev/null || true
            # alloy takes the session's hangup as "reload" and lives on, holding its port.
            pkill -f "alloy run .decree/lib/reporting/decree.alloy" 2>/dev/null || true
            printf '%s\n' "$loki" > "${store}/alloy-loki"
        fi
        mkdir -p "${store}/alloy"
        tmx -d reporting-alloy "EXIST_REPO='${repo}' EXIST_HOST='${host}' EXIST_LOKI='${loki%/}/loki/api/v1/push' EXIST_LOKI_TOKEN='$(cd "$store" && pwd)/loki-token' exec alloy run '.decree/lib/reporting/decree.alloy' --storage.path='$(cd "${store}/alloy" && pwd)' --server.http.listen-addr=127.0.0.1:12346 --disable-reporting"
        runs="runs shipped live by alloy (tmux attach -t reporting-alloy)"
    else
        runs="no runs shipped: alloy is not on PATH"
    fi

    # The controller, with ntfy on: what another host's notify pushed to Loki
    # ({job="exist", kind="notify"}), published to this ntfy, in tmux as
    # notify-relay (lib/reporting/relay.sh). It reads the Loki address from the
    # store each time, so a new one needs no restart.
    if [[ -z "$ctl" ]] && grep -q '^EXIST_IS_SERVICES_NTFY=true' "${repo}/.env.shared" 2>/dev/null; then
        tmx -d notify-relay "exec bash '.decree/lib/reporting/relay.sh' '$(cd "$store" && pwd)' '${repo}'"
    fi

    # One Loki push: a stream per kind, each line a JSON string. The timestamp is
    # now plus a nanosecond per line, so no two lines of a stream share one.
    now="$(date +%s)"
    {
        printf '{"streams":['
        sep=""
        for kind in disk load machine plugin cron container lease; do
            [[ -s "${tmp}/${kind}" ]] || continue
            printf '%s{"stream":{"job":"exist","host":"%s","kind":"%s"},"values":[' "$sep" "$host" "$kind"
            sed 's/\\/\\\\/g; s/"/\\"/g' "${tmp}/${kind}" \
                | awk -v s="$now" '{ printf "%s[\"%s%09d\",\"%s\"]", (NR > 1 ? "," : ""), s, NR, $0 }'
            printf ']}'
            sep=","
        done
        printf ']}'
    } > "${tmp}/body"

    curl --proto =http,https -fsS --max-time 20 -H 'Content-Type: application/json' -H @"${store}/loki-header" \
        --data-binary @"${tmp}/body" "${loki%/}/loki/api/v1/push" >/dev/null

    # The offers, to the controller's fleet_registry (its automation-host-api): every report
    # while there are any, so they stay fresh, and once more when there are none, to clear them.
    # A failure is said, never fatal: the next report tries again.
    reg="http://${me}:8801"; [[ -z "$ctl" ]] || reg="https://model-gateway.${ctl}"
    if [[ -s "${tmp}/offer" || -s "${store}/offered" ]]; then
        { [[ -s "${tmp}/offer" ]] && cat "${tmp}/offer" || echo '[]'; } > "${tmp}/offers"
        if curl --proto =http,https -fsS --max-time 20 -H @"${store}/report-header" \
            --data-binary @"${tmp}/offers" "${reg}/fleet/offer/$(tr 'A-Z_.' 'a-z--' <<<"$host")" >/dev/null; then
            cp "${tmp}/offer" "${store}/offered"
        else
            echo "reporting: the offers did not reach ${reg}/fleet (fleet_registry, on the controller); the next report tries again"
        fi
    fi
    echo "reporting: ${host} to ${loki}: $(wc -l < "${tmp}/disk" | tr -d ' ') disks, $(cat "${tmp}/load"), $(wc -l < "${tmp}/machine" | tr -d ' ') machines, $(wc -l < "${tmp}/plugin" | tr -d ' ') plugins, $(wc -l < "${tmp}/cron" | tr -d ' ') crons, $(wc -l < "${tmp}/container" | tr -d ' ') containers, $(wc -l < "${tmp}/offer" | tr -d ' ') offers, ${runs}"
x-exist-lib:
  reporting/relay.sh: |
    #!/usr/bin/env bash
    # notify-relay <store> <repo> — on the controller: every message another host's
    # notify pushed to Loki ({job="exist", kind="notify"}, a JSON line of topic,
    # title, priority, tags and body), published to this host's ntfy as the shared
    # publisher. report starts it in tmux (notify-relay). Its place is
    # <store>/relay-cursor, so a message sent while it is down is published once it
    # is back; one ntfy refuses is tried again, in order. Needs jq.
    #
    # On the host, so bash 3.2 and BSD tools on a Mac: no date +%N.
    set -uo pipefail
    store="$1" repo="$2"
    # ntfy publishes itself on the host's loopback; from automation-host it is a container away.
    ntfy="http://127.0.0.1:44680"; [[ -z "${EXIST_HOST_ADDRESS:-}" ]] || ntfy="http://ntfy"
    command -v jq >/dev/null 2>&1 || { echo "notify-relay: needs jq on this host"; exit 1; }
    env_get() { sed -n "s/^$1=//p" "${repo}/.env.shared" 2>/dev/null | head -1; }
    cursor="${store}/relay-cursor"
    [[ -s "$cursor" ]] || echo "$(date +%s)000000000" > "$cursor"
    while :; do
        loki="$(cat "${store}/loki" 2>/dev/null || true)"
        if [[ -n "$loki" ]] && out="$(curl -fsSG --max-time 10 -H @"${store}/loki-header" "${loki%/}/loki/api/v1/query_range" \
                --data-urlencode 'query={job="exist", kind="notify"}' --data-urlencode "start=$(( $(cat "$cursor") + 1 ))" \
                --data-urlencode direction=forward --data-urlencode limit=200)"; then
            printf '%s' "$out" | jq -c '[.data.result[] | .stream.host as $h | .values[]
                    | {ts: .[0], host: $h, m: ((.[1] | fromjson?) // {})}] | sort_by(.ts) | .[]' |
            while IFS= read -r e; do
                if [[ -z "$(jq -r '.m.body // ""' <<<"$e")" ]]; then jq -r .ts <<<"$e" > "$cursor"; continue; fi
                set -- -fsS --max-time 20 -u "$(env_get EXIST_NTFY_USER):$(env_get EXIST_NTFY_PASSWORD)"
                for h in Title:title Priority:priority Tags:tags Click:click; do
                    v="$(jq -r --arg k "${h#*:}" '.m[$k] // ""' <<<"$e" | tr -d '\r\n')"
                    [[ -z "$v" ]] || set -- "$@" -H "${h%%:*}: $v"
                done
                topic="$(jq -r '.m.topic // "" | if . == "" then "decree" else . end' <<<"$e")"
                # A topic is a name: anything else (a path, a query) goes to decree.
                [[ "$topic" =~ ^[A-Za-z0-9_-]{1,64}$ ]] || topic=decree
                if jq -r '.m.body // ""' <<<"$e" | curl "$@" --data-binary @- "${ntfy}/${topic}" >/dev/null; then
                    jq -r .ts <<<"$e" > "$cursor"
                    echo "notify-relay: $(jq -r .host <<<"$e") → ${topic}"
                else
                    echo "notify-relay: ntfy refused a message from $(jq -r .host <<<"$e"); trying again"; break
                fi
            done
        fi
        sleep 15
    done
  reporting/decree.alloy: |
    // Every decree run on this host, live, into the Loki its controller names.
    // report starts it (tmux session reporting-alloy) with EXIST_REPO, EXIST_HOST
    // and EXIST_LOKI set. decree 0.6 writes each run's record as
    // runs/<id>/events.jsonl and each script's output as
    // runs/<id>/<NNNN>-<state>-<script>.log; the event log is the telemetry.
    // The projects are existential's own, the ones report lists machines for.
    //
    // These labels are a contract: grafana's decree dashboards and the decree
    // alerts query them. Low cardinality only: run_id is metadata, never a label.

    loki.source.file "decree_events" {
    	targets = [
    		{ __path__ = sys.env("EXIST_REPO") + "/workspace/.decree/runs/*/events.jsonl", job = "decree", host = sys.env("EXIST_HOST"), project = "automation" },
    		{ __path__ = sys.env("EXIST_REPO") + "/.decree/runs/*/events.jsonl", job = "decree", host = sys.env("EXIST_HOST"), project = "host" },
    	]
    	forward_to = [loki.process.decree_events.receiver]
    	file_match {
    		enabled = true
    		// A run's files change only while it runs. Each tailed file polls 4 times a
    		// second, and a month of finished runs is ~30k files: a core, for nothing.
    		// A run that resumes after a day is read again from its start.
    		ignore_older_than = "24h"
    	}
    }

    loki.process "decree_events" {
    	forward_to = [loki.write.default.receiver]
    	stage.json {
    		expressions = { ts = "", type = "", machine = "", run_id = "" }
    	}
    	// decree's own timestamp, not the time alloy read the line.
    	stage.timestamp {
    		source = "ts"
    		format = "RFC3339"
    	}
    	stage.labels {
    		values = { type = "", machine = "" }
    	}
    	stage.structured_metadata {
    		values = { run_id = "" }
    	}
    	// filename names the run: a label per run is what run_id avoids.
    	stage.label_drop {
    		values = ["filename"]
    	}
    }

    // Each script's stdout+stderr, as <NNNN>-<state>-<script>.log, or
    // <NNNN>-<state>.log when the script is the state's own. Neither name can
    // contain "-", so the path regex is unambiguous.
    loki.source.file "decree_script_output" {
    	targets = [
    		{ __path__ = sys.env("EXIST_REPO") + "/workspace/.decree/runs/*/[0-9]*.log", job = "decree_script", host = sys.env("EXIST_HOST"), project = "automation" },
    		{ __path__ = sys.env("EXIST_REPO") + "/.decree/runs/*/[0-9]*.log", job = "decree_script", host = sys.env("EXIST_HOST"), project = "host" },
    	]
    	forward_to = [loki.process.decree_script_output.receiver]
    	file_match {
    		enabled = true
    		// A run's files change only while it runs. Each tailed file polls 4 times a
    		// second, and a month of finished runs is ~30k files: a core, for nothing.
    		// A run that resumes after a day is read again from its start.
    		ignore_older_than = "24h"
    	}
    }

    loki.process "decree_script_output" {
    	forward_to = [loki.write.default.receiver]
    	stage.regex {
    		source     = "filename"
    		expression = "/(?P<run_id>[^/]+)/(?P<n>\\d{4,})-(?P<state>[^-/.]+)(?:-(?P<script>[^/]+))?\\.log$"
    	}
    	stage.labels {
    		values = { script = "" }
    	}
    	stage.structured_metadata {
    		values = { run_id = "", state = "" }
    	}
    	stage.label_drop {
    		values = ["filename"]
    	}
    }

    loki.write "default" {
    	endpoint {
    		url = sys.env("EXIST_LOKI")
    		// The fleet secret, for the controller's gateway on your own network.
    		bearer_token_file = sys.env("EXIST_LOKI_TOKEN")
    	}
    }
cron:
  report_host.md: |
    ---
    machine: report_host
    cron: "*/5 * * * *"
    ---
---
# report_host

Every 5 minutes, this host's free space on `/` and each disk under `/mnt`, its average CPU %, RAM and GPU VRAM used and total, the decree machines, plugins and crons installed in each of its
projects, the containers running, what its host plugins offer the other hosts (to the controller's `fleet_registry`, read back by `./existential.sh run peers`), and every run that finished since the last report, sent to the Loki its controller
names. Grafana's **Hosts** dashboard shows every host that reports. `./existential.sh plugin on
report_host` turns it on. With `EXIST_CONTROLLER` set to the controller's domain, it reports to
`https://model-gateway.<domain>`, through the controller's Caddy; blank, this host is the controller, and
reports to its own Loki. See
/docs/hosting/controller-and-workers.
