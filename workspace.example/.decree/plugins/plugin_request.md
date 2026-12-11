---
name: plugin_request
x-exist-project: automation
machine:
  description: Ask another stack for one of its machines, or with no machine for the list of them; what it sends comes back to plugin_offer.
  data:
    from: {type: string, default: ""}
    machine: {type: string, default: ""}
  initial: request
  states:
    request:
      invoke: request
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
scripts:
  request.sh: |
    #!/usr/bin/env bash
    # POST <PLUGIN_PEER_<FROM>>/plugins/[<machine>/]share/<PLUGIN_SHARE_NAME>, with
    # PLUGIN_PEER_<FROM>_TOKEN as its bearer if set (all in services/automation/secrets/plugin-share.env).
    set -euo pipefail
    # The stacks this one trades with, their addresses and tokens: in /secrets, which no
    # run can change, never in the workspace, where an automation could redirect a token.
    [[ ! -f /secrets/plugin-share.env ]] || . /secrets/plugin-share.env
    f="${DECREE_DATA_FROM:-}" m="${DECREE_DATA_MACHINE:-}" me="${PLUGIN_SHARE_NAME:-}"
    [[ "$f" =~ ^[a-z0-9_-]{1,40}$ ]] || { echo "plugin_request: '${f}' is not a stack name" >&2; exit 1; }
    [[ -z "$m" || "$m" =~ ^[a-z][a-z0-9_]{0,40}$ ]] || { echo "plugin_request: '${m}' is not a machine name" >&2; exit 1; }
    [[ "$me" =~ ^[a-z0-9_-]{1,40}$ ]] || { echo "plugin_request: set PLUGIN_SHARE_NAME in services/automation/secrets/plugin-share.env to this stack's name, as ${f} knows it" >&2; exit 1; }
    var="PLUGIN_PEER_$(tr 'a-z-' 'A-Z_' <<<"$f")"; tok="${var}_TOKEN"
    [[ -n "${!var:-}" ]] || { echo "plugin_request: no ${var} in services/automation/secrets/plugin-share.env, the address of ${f}'s automation API" >&2; exit 1; }
    auth=(); [[ -z "${!tok:-}" ]] || auth=(-H "Authorization: Bearer ${!tok}")
    curl -fsS --max-time 30 --retry 3 -X POST "${!var%/}/plugins/${m:+${m}/}share/${me}" "${auth[@]}" >/dev/null
    echo "plugin_request: asked ${f} for ${m:-the list of its machines}"
x-exist-endpoints:
  - path: /request/plugins/{from}
    patterns: {from: "[a-z0-9_-]{1,40}"}
    body: optional
    message:
      machine: plugin_request
      params: {from: "{{from}}"}
  - path: /request/plugins/{from}/{machine}
    patterns: {from: "[a-z0-9_-]{1,40}", machine: "[a-z][a-z0-9_]{0,40}"}
    body: optional
    message:
      machine: plugin_request
      params: {from: "{{from}}", machine: "{{machine}}"}
---
# plugin_request

Ask another stack for one of its machines, or with no machine for the list of them; what it sends comes back to plugin_offer.
