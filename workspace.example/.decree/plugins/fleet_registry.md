---
name: fleet_registry
x-exist-topic: host
x-exist-project: host
machine:
  description: On the controller, what every host offers the others (its GPU services, their models, where to lease them), as that host's report_host last sent it, kept for every host to read at /fleet/offers.
  data:
    host: {type: string, default: ""}
  state_files:
    hosts: Each host's offers, hosts/<host>.json, as it last sent them, each stamped with when (at, in seconds). record writes them.
    offers.json: Every host's offers in one list, sorted by host and service, what GET /fleet/offers serves. record writes it.
  initial: record
  states:
    record:
      invoke: record
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
scripts:
  record.sh: |
    #!/usr/bin/env bash
    # record — one host's offers (the body: one JSON object a line, as report_host gathers
    # them), kept as hosts/<host>.json, then offers.json rebuilt from every host's. Each offer
    # is stamped with when it came (at), so a reader skips a host that stopped reporting.
    # A host is named by the path, never by its offers. On the host, so bash 3.2 on a Mac.
    set -euo pipefail
    h="${DECREE_DATA_HOST:-}"
    [[ "$h" =~ ^[a-z0-9-]{1,63}$ ]] || { echo "fleet_registry: '${h}' is not a host name" >&2; exit 1; }
    command -v jq >/dev/null 2>&1 || { echo "fleet_registry: needs jq on the controller" >&2; exit 1; }
    d="${DECREE_STATE_DIR:?}"; mkdir -p "${d}/hosts"
    awk 'NR==1 && /^---$/{f=1; next} f && /^---$/{f=0; next} !f' "$DECREE_MESSAGE" \
        | jq -cs --arg h "$h" --argjson at "$(date +%s)" 'map(objects | . + {host: $h, at: $at})' > "${d}/hosts/${h}.json.tmp"
    mv "${d}/hosts/${h}.json.tmp" "${d}/hosts/${h}.json"
    # A host silent for a day is forgotten.
    find "${d}/hosts" -name '*.json' -mtime +0 -exec rm -f {} +
    jq -cs 'add // [] | sort_by(.host, .service)' "${d}"/hosts/*.json > "${d}/offers.json.tmp"
    mv "${d}/offers.json.tmp" "${d}/offers.json"
    echo "fleet_registry: ${h} offers $(jq length "${d}/hosts/${h}.json")"
x-exist-endpoints:
  # A host's offers, from its report_host every five minutes: the body is one JSON object a line.
  # Its own secret: the fleet secret is in automation, which a prompt can steer, and an offer
  # is where every host sends its calls (and that secret).
  - path: /fleet/offer/{host}
    secret_env: EXIST_FLEET_REPORT_SECRET
    patterns: {host: "[a-z0-9-]{1,63}"}
    body: required
    message:
      machine: fleet_registry
      params: {host: "{{host}}"}
  # Every host's offers, read from the file with no run: skip one whose at is over 15 minutes old.
  - path: /fleet/offers
    action: read
    read: {machine: fleet_registry, path: "offers.json"}
---
# fleet_registry

The controller's list of what every host offers the others: each host's GPU services (llama.cpp,
Strata, ComfyUI, TTS), the models they serve and where to lease the card. Each host's
`report_host` sends its offers every five minutes; anything with the fleet secret reads them all
at `https://model-gateway.<domain>/fleet/offers`. The fleet lib (`fleet_offers`), the model
gateway and the GPUs page read it there, and skip a host whose offers are over 15 minutes old.

`./existential.sh run fleet controller` turns it on, with `automation-host-api`, which serves it.
