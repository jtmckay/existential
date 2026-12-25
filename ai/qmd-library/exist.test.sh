#!/usr/bin/env bash
# exist.test.sh — validate that qmd-library answers, what it holds, and that the library search finds by keyword and by meaning.
#
# See .claude/reference/testing.md for the convention. Read-only: a status call and a search.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "qmd-library" EXIST_IS_AI_QMD_LIBRARY
skip_if_disabled

URL="${QMD_LIBRARY_URL:-http://qmd-library:8181}"
HOST=qmd-library:8181

# ── 1. Listening ─────────────────────────────────────────────────────────────
# Direct only: it has no Caddy hostname.
http_probe "qmd-library /health" "${URL}/health" 200

# ── 2. Index status (the MCP status tool, one SSE data: line) ────────────────
STATUS=$(curl -sS --max-time 30 "${URL}/mcp" -H "Host: ${HOST}" \
    -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"status","arguments":{}}}' 2>/dev/null \
    | sed -n 's/^data: //p' | jq -c '.result.structuredContent' 2>/dev/null || true)
DOCS=$(jq -r '.totalDocuments // empty' <<<"${STATUS:-null}" 2>/dev/null || true)

if [[ -z "${DOCS}" ]]; then
    fail "qmd-library index status" "no status from ${URL}/mcp" "docker logs qmd-library"
elif [[ "${DOCS}" == 0 ]]; then
    warn "qmd-library holds a collection" "0 documents" \
         "Extract one: ./existential.sh run qmd-library extract <zim file>"
else
    ok "qmd-library has indexed ${DOCS} document(s)"
fi
# The library server, keyword and vector results merged; the vectors are Qdrant's, which a
# whole Wikipedia takes days of leases to fill: an article without them is found by keyword.
SEARCH_URL="${QMD_LIBRARY_SEARCH_URL:-http://qmd-library-search:8182}"
http_probe "qmd-library-search /health" "${SEARCH_URL}/health" 200
if [[ "${DOCS:-0}" != 0 ]]; then
    BY=$(curl -sS --max-time 60 "${SEARCH_URL}/search" -H 'Content-Type: application/json' \
        -d '{"query":"history of science","limit":10}' 2>/dev/null \
        | jq -r '[.results[].by[]] | unique | join(" and ")' 2>/dev/null || true)
    case "${BY}" in
        *keyword*meaning*|*meaning*keyword*) ok "the library search finds by keyword and by meaning" ;;
        keyword) warn "the library search finds by meaning" "keyword results only: no vectors yet" \
                 "qmd_library gives the articles vectors in embed leases (decree status, on the host)" ;;
        *) fail "the library search answers" "no results from ${SEARCH_URL}/search" "docker logs qmd-library-search" ;;
    esac
fi

# ── 3. A keyword search answers (lex terms are prefixes: "e" matches nearly anything) ──
if [[ "${DOCS:-0}" != 0 ]]; then
    LEX_N=$(curl -sS --max-time 60 "${URL}/query" -H "Host: ${HOST}" -H 'Content-Type: application/json' \
        -d '{"searches":[{"type":"lex","query":"e"}],"limit":3,"rerank":false}' 2>/dev/null \
        | jq -r '.results | length' 2>/dev/null || echo 0)
    if [[ "${LEX_N:-0}" -gt 0 ]]; then
        ok "qmd-library keyword search answers"
    else
        fail "qmd-library keyword search answers" "no results for a one-letter keyword prefix" "docker logs qmd-library"
    fi
fi
