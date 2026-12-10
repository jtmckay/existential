---
name: mealie
x-exist-project: automation
x-exist-lib:
  mealie.sh: |
    #!/usr/bin/env bash
    # mealie.sh — Mealie's API, with the token you made in Mealie.
    #
    # Sourced. Over the exist bridge, as you (MEALIE_API_TOKEN).
    #
    #   mealie_ready                  0 when a token is set; else says how to make one
    #   mealie <method> <path> [json] the reply's JSON; <path> after /api, e.g. /recipes
    #   mealie_link <recipe-slug>     the recipe's address in a browser

    MEALIE_URL="${MEALIE_URL:-http://mealie:9000}"

    mealie_ready() {
        [ -n "${MEALIE_API_TOKEN:-}" ] && return 0
        echo "mealie: no MEALIE_API_TOKEN. In Mealie: your profile → API Tokens → Generate; put it in services/mealie/.env, then ./existential.sh && docker compose up -d automation" >&2
        return 1
    }

    mealie() {
        curl -fsS --max-time 120 -X "$1" "${MEALIE_URL%/}/api$2" \
            -H "Authorization: Bearer ${MEALIE_API_TOKEN}" -H 'Content-Type: application/json' \
            ${3:+-d "$3"}
    }

    mealie_link() {
        printf '%s/g/%s/r/%s\n' "${MEALIE_BASE_URL%/}" "$(mealie GET /groups/self | jq -r .slug)" "$1"
    }
---
# mealie

Mealie's API for decree scripts, with your own API token (.decree/lib/mealie.sh).
