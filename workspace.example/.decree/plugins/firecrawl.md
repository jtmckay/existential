---
name: firecrawl
x-exist-project: automation
x-exist-lib:
  firecrawl.sh: |
    #!/usr/bin/env bash
    # firecrawl.sh — the web, read through the stack's own Firecrawl.
    #
    # Sourced. Firecrawl searches (through its own SearXNG) and scrapes each result in the
    # same call, so one web_search is a set of sources a model can read, not a list
    # of links. Over the exist bridge it needs no key (caddy gates only the LAN side).
    #
    #   firecrawl_on              true when Firecrawl is enabled (or FIRECRAWL_URL set)
    #   web_search <query> [n]    the top n results (default 5), each its page's text as
    #                             Markdown inside <source url="...">…</source> (pages have
    #                             headings of their own); nothing when nothing was found
    #   web_read <url>            one page as Markdown
    #   web_images <url> <folder> the images in the page's article, saved into folder:
    #                             each path, a tab, its alt text or caption
    #
    # Both fail, saying why, when Firecrawl is off or does not answer.

    FIRECRAWL_URL="${FIRECRAWL_URL:-}"
    [[ -z "$FIRECRAWL_URL" && "${EXIST_IS_AI_FIRECRAWL:-false}" == true ]] && FIRECRAWL_URL="http://firecrawl:3002"
    # Characters kept of each page: five pages fit any tier's context with room to spare.
    WEB_PAGE_CHARS="${WEB_PAGE_CHARS:-4000}"

    firecrawl_on() { [[ -n "$FIRECRAWL_URL" ]]; }

    _firecrawl() {  # _firecrawl <path> <json>
        firecrawl_on || { echo "firecrawl: not enabled (EXIST_IS_AI_FIRECRAWL=true turns it on)" >&2; return 1; }
        curl -fsS --max-time "${FIRECRAWL_TIMEOUT:-180}" -X POST "${FIRECRAWL_URL%/}$1" \
            -H "Content-Type: application/json" -d "$2" ||
            { echo "firecrawl: no answer from ${FIRECRAWL_URL}$1" >&2; return 1; }
    }

    web_search() {
        local reply
        reply="$(_firecrawl /v2/search "$(jq -n --arg q "$1" --argjson n "${2:-5}" \
            '{query: $q, limit: $n, scrapeOptions: {formats: ["markdown"], onlyMainContent: true}}')")" || return 1
        # Images are links a model cannot see: dropped, so the budget goes to text.
        jq -r --argjson max "$WEB_PAGE_CHARS" '.data.web[]? |
            ((.markdown // "") | gsub("\\[?!\\[[^\\]]*\\]\\([^)]*\\)(\\]\\([^)]*\\))?"; "") | gsub("\n\\s*\n(\\s*\n)+"; "\n\n")) as $text |
            "<source url=\"\(.url)\">\n# \(.title // .metadata.title // "untitled")\n\(.description // "")\n\n\($text[:$max])\n</source>\n"' <<<"$reply"
    }

    web_read() {
        local reply
        reply="$(_firecrawl /v2/scrape "$(jq -n --arg u "$1" '{url: $u, formats: ["markdown"], onlyMainContent: true}')")" || return 1
        jq -r '.data.markdown // ""' <<<"$reply"
    }

    # The browser (ai/playwright, when it is on): a page is scrolled so lazy
    # images load, and only the images it actually shows are kept, each at the largest
    # size its srcset offers.
    # That browser is kept off every internal address (ai/playwright's compose says how).
    PLAYWRIGHT_MCP_URL="${PLAYWRIGHT_MCP_URL:-http://playwright:8931/mcp}"
    _pw_sid=""
    _pw_rpc() {  # _pw_rpc <json-rpc body>: the reply's JSON (MCP over Streamable HTTP)
        local hdr; hdr="$(mktemp)"
        curl -fsS --max-time 120 -D "$hdr" -X POST "$PLAYWRIGHT_MCP_URL" \
            -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
            ${_pw_sid:+-H "Mcp-Session-Id: $_pw_sid"} -d "$1" | sed -n 's/^data: //p'
        [ -n "$_pw_sid" ] || _pw_sid="$(awk 'tolower($1) == "mcp-session-id:" {print $2}' "$hdr" | tr -d '\r')"
        rm -f "$hdr"
    }
    _pw() {  # _pw <tool> <arguments-json>: the tool's text answer
        _pw_rpc "$(jq -nc --arg n "$1" --argjson a "$2" \
            '{jsonrpc: "2.0", id: 2, method: "tools/call", params: {name: $n, arguments: $a}}')" |
            jq -r '.result.content[0].text // empty'
    }
    # The images a page shows, one URL per line; fails when the browser cannot be reached.
    _pw_images() {
        _pw_sid=""
        _pw_rpc '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"existential","version":"1"}}}' >/dev/null || return 1
        [ -n "$_pw_sid" ] || return 1
        _pw_rpc '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null || true
        _pw browser_navigate "$(jq -nc --arg u "$1" '{url: $u}')" >/dev/null || return 1
        # browser_evaluate answers in Markdown: the value is the line after "### Result",
        # a JSON string holding the JSON this function returns.
        _pw browser_evaluate '{"function": "async () => { for (let y = 0; y < document.body.scrollHeight && y < 30000; y += 800) { window.scrollTo(0, y); await new Promise(r => setTimeout(r, 250)); } await new Promise(r => setTimeout(r, 1500)); const main = document.querySelector(\"main, article, [role=main]\") || document.body; return JSON.stringify([...main.querySelectorAll(\"img\")].filter(i => i.naturalWidth >= 150 && i.naturalHeight >= 100).map(i => ({src: i.srcset ? new URL(i.srcset.split(\",\").pop().trim().split(\" \")[0], location.href).href : i.currentSrc, text: (i.alt || i.closest(\"figure\")?.querySelector(\"figcaption\")?.innerText || \"\").slice(0, 200)}))); }"}' |
            sed -n '/^### Result$/{n;p;q;}' | jq -r 'fromjson | .[] | "\(.src)\t\(.text | gsub("[\t\n\r]+"; " "))"' 2>/dev/null
        _pw browser_close '{}' >/dev/null 2>&1 || true
    }

    # Firecrawl and the browser list the images in a page's article (its <main>, not
    # the ads and related stories around it); curl saves each once. https only,
    # so a page cannot point curl at a service on the exist bridge; icons, logos and
    # tiny files dropped.
    web_images() {  # web_images <url> <folder>: each file saved, a tab, its alt text
        local list="" fc="" img text name n=0
        # Each finds what the other misses: the browser, images a script loads;
        # Firecrawl, the ones in the HTML that no scroll brings into view.
        if [ "${EXIST_IS_AI_PLAYWRIGHT:-false}" = true ]; then
            list="$(_pw_images "$1")" || list=""
        fi
        fc="$(_firecrawl /v2/scrape "$(jq -n --arg u "$1" '{url: $u, formats: ["images"], onlyMainContent: true}')" |
            jq -r '.data.images[]?')" || [ -n "$list" ] || return 1
        list="$(printf '%s\n%s\n' "$list" "$fc" | awk -F '\t' 'NF && !seen[$1]++')"
        mkdir -p "$2"
        while IFS=$'\t' read -r img text; do
            case "$img" in https://*) ;; *) continue ;; esac
            name="$(basename "${img%%[?#]*}")"
            name="$(printf '%s' "$name" | tr -c 'A-Za-z0-9._-' '_')"
            case "${name,,}" in ''|*.svg|*.ico|*badge*|*logo*|*icon*|*sprite*) continue ;; esac
            [ ! -e "$2/$name" ] || continue
            curl -fsSL --max-time 30 --max-filesize 20000000 -o "$2/$name" "$img" 2>/dev/null &&
                [ "$(wc -c <"$2/$name")" -ge "${WEB_IMAGE_MIN_BYTES:-10000}" ] ||
                { rm -f "$2/$name"; continue; }
            printf '%s\t%s\n' "$2/$name" "$text"
            n=$((n + 1)); [ "$n" -lt "${WEB_IMAGES_MAX:-20}" ] || break
        done <<<"$list"
    }
---
# firecrawl

web_search and web_read through Firecrawl, as Markdown a model can read (.decree/lib/firecrawl.sh).
