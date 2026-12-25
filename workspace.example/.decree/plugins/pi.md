---
name: pi
x-exist-project: automation
needs:
  - model
x-exist-lib:
  pi.sh: |
    #!/usr/bin/env bash
    # pi.sh — pi (https://pi.dev) on the stack's own chat model, with tools.
    #
    # Sourced, never run. model.sh is one answer from the chat role's /v1 URL;
    # agent.sh is Claude Code; this is the third way to reach a model: an agent
    # with tools that answers from the local model, so nothing leaves the box.
    #
    #   source ".decree/lib/pi.sh"
    #
    #   pi_configure                       write pi's provider and MCP servers (entrypoints)
    #   pi_run <department> <system> <prompt>   the answer on stdout; "" = every tool
    #
    # A department is a file in store/agent_task/departments/ (see its README): the tools and MCP
    # servers it gets. pi is baked into the decree image, so code-server's terminal
    # has the same CLI, configured by the same pi_configure.

    # shellcheck source=model.sh
    source "$(dirname "${BASH_SOURCE[0]}")/model.sh"

    # Departments are yours: data in the store, not code in lib/.
    PI_DEPARTMENTS="${PI_DEPARTMENTS:-$(dirname "${BASH_SOURCE[0]}")/../store/agent_task/departments}"

    # pi_configure — the "existential" provider (the chat role's URL and tag) in
    # models.json, and the MCP servers of every enabled add-on in mcp.json. Both are
    # merged into what is there, so a provider or server a person adds survives; ours
    # are rewritten every boot, so a changed endpoint or a disabled add-on follows.
    # pi_library_url — the MCP URL of a qmd-library a host offers the fleet, or nothing.
    pi_library_url() {
        declare -F fleet_offers >/dev/null && fleet_on || return 0
        fleet_offers library 2>/dev/null | head -n 1 | jq -r '.url // empty' 2>/dev/null || true
    }

    pi_configure() {
        local dir="${PI_CODING_AGENT_DIR:-${HOME}/.pi/agent}" f
        mkdir -p "$dir"
        for f in models.json mcp.json settings.json; do
            [[ -s "$dir/$f" ]] || echo '{}' > "$dir/$f"
        done

        local model key; model="$(model_tag chat)"; key="$(model_key)"
        jq --arg url "$(model_url)" --arg model "$model" \
           --arg key "${key:-none}" \
           --argjson ctx "${EXIST_MODEL_CHAT_NUM_CTX:-65536}" '
            .providers.existential = {
                baseUrl: $url, api: "openai-completions", apiKey: $key,
                models: [{id: $model, input: ["text", "image"], contextWindow: $ctx}]
            }' "$dir/models.json" > "$dir/models.json.tmp" && mv "$dir/models.json.tmp" "$dir/models.json"

        # direct: each tool declared like a built-in. A local model calls a declared
        # tool far more reliably than it writes a codemode script to find one.
        # library: the qmd-library another host offers (behind its gate, the fleet secret as
        # the bearer, which pi reads from the environment at each request).
        jq --arg fc "${EXIST_IS_AI_FIRECRAWL:-false}" \
           --arg pw "${EXIST_IS_AI_PLAYWRIGHT:-false}" --arg qmd "${EXIST_IS_AI_QMD:-false}" \
           --arg lib "$(pi_library_url)" '
            def server(on; s): if on then s + {exposure: "direct"} else null end;
            .mcpServers = ((.mcpServers // {}) + {
                firecrawl:  server($fc == "true"; {url: "http://firecrawl-mcp:3003/mcp"}),
                playwright: server($pw == "true"; {url: "http://playwright:8931/mcp"}),
                qmd:        server($qmd == "true"; {url: "http://qmd:8181/mcp"}),
                library:    server($lib != ""; {url: $lib, headers: {Authorization: "Bearer ${EXIST_FLEET_SECRET}"},
                    description: "Reference text (Wikipedia and more), by keyword: query with lex sub-queries only"})
            } | with_entries(select(.value != null)))
            ' "$dir/mcp.json" > "$dir/mcp.json.tmp" && mv "$dir/mcp.json.tmp" "$dir/mcp.json"

        # Telemetry ships off; the stack's model is the default for a bare `pi`.
        jq --arg model "$model" '.enableInstallTelemetry = false
            | .defaultProvider //= "existential" | .defaultModel //= $model' \
            "$dir/settings.json" > "$dir/settings.json.tmp" && mv "$dir/settings.json.tmp" "$dir/settings.json"
    }

    # One key of a department file. Flat keys on purpose, so grep is enough.
    _pi_dept_key() {
        grep -m1 "^${2}:" "$1" | sed "s/^${2}:[[:space:]]*//; s/[[:space:]]*$//"
    }

    # pi_run <department> <system> <prompt> — one pi run in the workspace, no session
    # kept. An empty department gets pi's default tools and every MCP server.
    pi_run() {
        local dept="$1" system="$2" prompt="$3" def tools mcp s
        local -a args=()
        if [[ -n "$dept" ]]; then
            def="${PI_DEPARTMENTS}/${dept}.yml"
            if [[ ! -f "$def" ]]; then
                echo "pi: no department '${dept}' (store/agent_task/departments/${dept}.yml)" >&2
                return 1
            fi
            tools="$(_pi_dept_key "$def" tools | tr -d ' ')"
            mcp="$(_pi_dept_key "$def" mcp | tr -d ' ')"
            for s in ${mcp//,/ }; do tools+="${tools:+,}mcp__${s}__*"; done
            if [[ -z "$tools" ]]; then args+=(--no-tools); else args+=(--tools "$tools"); fi
            # --tools keeps every MCP tool unless it names one, so none means off.
            [[ -z "$mcp" ]] && args+=(--no-mcp)
        fi
        # The fleet's model service, under its lease for the whole run: pi gets a copy of its config
        # pointed there. No host offers llm: the configured provider, as before.
        local dir="${PI_CODING_AGENT_DIR:-${HOME}/.pi/agent}" run_dir="" rc=0
        model_base chat || return 1
        if [ -n "${FLEET_TOKEN:-}" ]; then
            run_dir="$(mktemp -d)"
            cp -R "$dir/." "$run_dir/"
            jq --arg url "$MODEL_BASE" --arg key "${EXIST_FLEET_SECRET:-none}" '.providers.existential.baseUrl = $url
                | .providers.existential.apiKey = $key' "$dir/models.json" > "$run_dir/models.json"
        fi
        ( cd "${AUTOMATIONS_WORKSPACE:-/workspace}" \
            && PI_CODING_AGENT_DIR="${run_dir:-$dir}" timeout "${PI_TIMEOUT:-900}" pi -p --no-session --offline \
                --provider existential --model "$(model_tag chat)" "${args[@]}" \
                --append-system-prompt "$system" -- "$prompt" ) || rc=$?
        [ -z "$run_dir" ] || rm -rf "$run_dir"
        [ -z "$MODEL_SERVICE" ] || fleet_done "$MODEL_SERVICE"
        return "$rc"
    }
---
# pi

pi with tools on the stack's own chat model, nothing leaving the box: pi_run and pi_configure (.decree/lib/pi.sh). A department, departments/<name>.yml, is what one run may reach; the two here are examples, copied once to yours.
