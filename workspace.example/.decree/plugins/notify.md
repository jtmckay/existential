---
name: notify
x-exist-project:
  - automation
  - backup
machine:
  description: Send the message body to ntfy.
  data:
    ntfy_topic: {type: string, default: decree}
    ntfy_title: {type: string, default: ""}
    ntfy_priority: {type: string, default: ""}
    ntfy_tags: {type: string, default: ""}
    ntfy_click: {type: string, default: ""}
  initial: send
  states:
    send:
      invoke: notify
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
scripts:
  notify.sh: |
    #!/usr/bin/env bash
    # Notify
    #
    # Sends the message body to ntfy, stripping frontmatter and whitespace.
    #
    #   decree emit --machine notify --param ntfy_title='My Alert' <<<'Something happened.'
    set -euo pipefail

    ntfy_url="${NTFY_URL:-http://ntfy:80}"
    ntfy_topic="$DECREE_DATA_NTFY_TOPIC"
    # ntfy denies every publish by default (auth-default-access: deny-all in
    # server.yml). The bot user is created by ntfy's entrypoint on first boot and
    # needs nothing from you.
    ntfy_user="${NTFY_USER:-}"
    ntfy_password="${NTFY_PASSWORD:-}"
    ntfy_title="$DECREE_DATA_NTFY_TITLE"
    ntfy_priority="$DECREE_DATA_NTFY_PRIORITY"
    ntfy_tags="$DECREE_DATA_NTFY_TAGS"
    ntfy_click="$DECREE_DATA_NTFY_CLICK"

    # These three become HTTP headers below. Params are attacker-influenceable
    # (email/API → inbox), so strip CR/LF to prevent header injection.
    strip_crlf() { printf '%s' "${1//[$'\r\n']/}"; }
    ntfy_title="$(strip_crlf "$ntfy_title")"
    ntfy_priority="$(strip_crlf "$ntfy_priority")"
    ntfy_tags="$(strip_crlf "$ntfy_tags")"
    ntfy_click="$(strip_crlf "$ntfy_click")"

    # Which host it is about: every host notification, and every one relayed through
    # the controller (any topic), carries this host's name in its title.
    tailnet="${EXIST_TAILNET_NAME:-}"
    host_name="${EXIST_HOST_NAME:-${tailnet%%.*}}"
    if [[ -n "$host_name" ]] && [[ "$ntfy_topic" == host || "$ntfy_url" == */loki/api/v1/push ]]; then
        ntfy_title="${host_name}${ntfy_title:+: $ntfy_title}"
    fi

    # Strip YAML frontmatter and leading/trailing whitespace
    body=$(awk 'NR==1 && /^---$/{skip=1; next} skip && /^---$/{skip=0; next} !skip' "$DECREE_MESSAGE" | sed '/./,$!d' | sed -e :a -e '/^[[:space:]]*$/{ $d; N; ba; }')

    if [ -z "$body" ]; then
        echo "Empty message body, skipping notification."
        exit 0
    fi

    # No ntfy on this host: NTFY_URL is the controller's Loki (generate-compose sets
    # it; on your own network its gateway, which takes the fleet secret), the message
    # goes there as {job="exist", kind="notify"}, and the
    # controller's notify-relay publishes it to its ntfy (workspace.example/.decree/plugins/report_host.md).
    if [[ "$ntfy_url" == */loki/api/v1/push ]]; then
        line="$(jq -nc --arg topic "$ntfy_topic" --arg title "$ntfy_title" --arg priority "$ntfy_priority" \
            --arg tags "$ntfy_tags" --arg click "$ntfy_click" --arg body "$body" '{topic: $topic, title: $title, priority: $priority, tags: $tags, click: $click, body: $body}')"
        jq -nc --arg host "${host_name:-automation}" --arg ts "$(date +%s%N)" --arg line "$line" \
            '{streams: [{stream: {job: "exist", kind: "notify", host: $host}, values: [[$ts, $line]]}]}' |
            curl -fsS --max-time 20 -H 'Content-Type: application/json' -H "Authorization: Bearer ${EXIST_FLEET_SECRET:-}" \
                --data-binary @- "$ntfy_url" || {
            echo "Loki at ${ntfy_url} did not take the message: is it reachable from here?" >&2; exit 1; }
        # The line Grafana's Notifications dashboard reads, as ntfy's own reply would be.
        jq -nc --arg topic "$ntfy_topic" --arg title "$ntfy_title" --arg message "$body" \
            '{event: "message", topic: $topic, title: $title, message: $message}'
        echo "Notification sent to ${ntfy_topic} through Loki (${ntfy_url}); the controller relays it"
        exit 0
    fi

    # --data-raw prevents curl from interpreting @ as a filename. -f matters as much
    # as -s: without it curl exits 0 on an HTTP error, so a publish ntfy rejected
    # would be reported as sent.
    args=(-fsS --data-raw "$body")
    if [ -n "$ntfy_user" ] && [ -n "$ntfy_password" ]; then
        args+=(-u "${ntfy_user}:${ntfy_password}")
    fi
    if [ -n "$ntfy_title" ]; then
        args+=(-H "Title: $ntfy_title")
    fi
    if [ -n "$ntfy_priority" ]; then
        args+=(-H "Priority: $ntfy_priority")
    fi
    if [ -n "$ntfy_tags" ]; then
        args+=(-H "Tags: $ntfy_tags")
    fi
    # Tapping the push opens this link (ntfy's Click header).
    if [ -n "$ntfy_click" ]; then
        args+=(-H "Click: $ntfy_click")
    fi

    # ntfy's reply, the message as one JSON line, goes to stdout on purpose: the run's
    # output is shipped to Loki, and Grafana's Notifications dashboard reads that line.
    if curl "${args[@]}" "${ntfy_url}/${ntfy_topic}"; then
        echo ""
        echo "Notification sent to ${ntfy_topic}"
    else
        echo "ntfy rejected the publish or is unreachable. A 403 here means no credential" >&2
        echo "reached this routine — check EXIST_NTFY_USER and EXIST_NTFY_PASSWORD in" >&2
        echo ".env.shared, then: docker compose up -d automation" >&2
        exit 1
    fi
---
# notify

Send the message body to ntfy.
