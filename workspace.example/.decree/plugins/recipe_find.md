---
name: recipe_find
x-exist-project: automation
needs:
  - mealie
  - firecrawl
  - model
machine:
  description: Find a recipe on the web for what the message asks, add it to Mealie, and send its link.
  initial: find
  states:
    find:
      invoke: find
      transitions: {done: done}
      emits: [notify]
    done: {final: true}
    failed: {final: true}
x-exist-endpoints:
  # The body says what you want: "fried rice, no shrimp".
  - path: /recipe-find
    mcp: true
    message:
      machine: recipe_find
scripts:
  find.sh: |
    #!/usr/bin/env bash
    # recipe_find's find: search the web for the message body ("fried rice, no
    # shrimp"), have the chat model rank the pages by how well they fit, and add the
    # first one Mealie can read, trying the rest after. With no model yet, the
    # search's own order.
    #
    #   docker exec -i automation decree emit --machine recipe_find <<<'fried rice'
    set -euo pipefail
    source ".decree/lib/mealie.sh"
    source ".decree/lib/firecrawl.sh"
    source ".decree/lib/model.sh"
    mealie_ready

    want="$(awk 'NR==1 && /^---$/{s=1; next} s && /^---$/{s=0; next} !s' "$DECREE_MESSAGE" | sed '/./,$!d')"
    [ -n "${want//[[:space:]]/}" ] || { echo "find: the message body says what you want, e.g. fried rice" >&2; exit 1; }

    sources="$(web_search "${want} recipe" 5)"
    urls="$(sed -n 's/^<source url="\([^"]*\)">$/\1/p' <<<"$sources")"
    [ -n "$urls" ] || { echo "find: the search found nothing for: ${want}" >&2; exit 1; }

    if model_ready; then
        ranked="$(model_chat "You help someone pick one recipe from web pages. Rank the pages by how well the recipe fits what they want. Reply with the pages' URLs only, one per line, best first; leave out a page that is not a single recipe." \
            "What I want: ${want}

    ${sources}" | grep -oE 'https?://[^ )>"]+' | grep -xFf <(printf '%s\n' "$urls") || true)"
        # Its picks first, then the rest, so a page Mealie cannot read is not the end.
        urls="$(printf '%s\n%s\n' "$ranked" "$urls" | awk 'NF && !seen[$0]++')"
    fi

    slug=""
    for url in $urls; do
        if slug="$(mealie POST /recipes/create/url "$(jq -n --arg u "$url" '{url: $u, includeTags: true}')" | jq -r .)" && [ -n "$slug" ]; then
            break
        fi
        echo "find: Mealie could not read a recipe from ${url}"
        slug=""
    done
    [ -n "$slug" ] || { echo "find: Mealie could read none of the pages found" >&2; exit 1; }

    name="$(mealie GET "/recipes/${slug}" | jq -r .name)"
    link="$(mealie_link "$slug")"
    echo "find: added ${name} from ${url}: ${link}"
    printf '%s\nfrom %s\n' "$name" "$url" | decree emit --machine notify --param ntfy_topic=meals \
        --param ntfy_title="Added to Mealie: ${name}" --param ntfy_click="$link" --param ntfy_tags=fork_and_knife >/dev/null
---
# recipe_find

Find a recipe on the web for what the message asks, add it to Mealie, and send its link.
