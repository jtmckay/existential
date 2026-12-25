#!/usr/bin/env bash
# qmd-library's entrypoint, in one of its roles, all on the one index in /cache:
#   serve  (qmd-library) keyword-index the library on a loop and serve MCP over HTTP, on
#          the CPU: it never holds the GPU, so search answers whoever has the card.
#   search (qmd-library-search) the `library` MCP server: qmd's keyword results and Qdrant's
#          nearest chunks, merged (library.ts); `vectors <until>` and `pending` there are
#          what qmd_library runs while its lease holds the card, and asks before.
# A top-level folder of /library is a collection, named for it, only once it is opted in:
# listed in QMD_LIBRARY_COLLECTIONS (comma-separated). Other folders are left alone.
# `<folder>/.context`, one line, tells a client what the collection is. A collection also in
# QMD_LIBRARY_KEYWORDS_ONLY gets no vectors: found by keyword alone, and never pending.
set -uo pipefail

LIB=/library
CFG="$XDG_CONFIG_HOME/qmd/index.yml"
[[ -n "${QMD_EMBED_MODEL:-}" ]] || unset QMD_EMBED_MODEL

log() { echo "[qmd-library] $*" >&2; }

write_config() {
  local tmp="$CFG.tmp" dir name ctx names
  IFS=', ' read -ra names <<< "${QMD_LIBRARY_COLLECTIONS:-}"
  mkdir -p "$(dirname "$CFG")"
  {
    echo "collections:"
    for name in "${names[@]}"; do
      [[ -n "$name" ]] || continue
      [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || { log "skipped ${name}: a collection's name is letters, digits, - and _"; continue; }
      dir="$LIB/$name/"
      [[ -d "$dir" ]] || { log "skipped ${name}: no folder ${dir}"; continue; }
      echo "  ${name}:"
      echo "    path: ${dir%/}"
      echo "    pattern: \"**/*.md\""
      ctx="$(head -n 1 "${dir}.context" 2>/dev/null)"
      [[ -z "$ctx" ]] || printf '    context:\n      "/": "%s"\n' "${ctx//\"/\\\"}"
    done
  } > "$tmp"
  mv "$tmp" "$CFG"
}

# Free GB where the index is: a pass that would fill the disk is not started.
free_gb() { df -Pk /cache | awk 'NR == 2 { print int($4 / 1048576) }'; }

case "${1:-serve}" in
  serve)
    export QMD_FORCE_CPU=1
    write_config
    # The server reads the collection list once, at start; a new folder needs a restart.
    # A pass runs at the lowest CPU and disk priority: a whole Wikipedia's first takes a day.
    ( while :; do
        write_config
        if (( $(free_gb) < ${QMD_LIBRARY_MIN_FREE_GB:-50} )); then
          log "INDEX UPDATE SKIPPED: $(free_gb) GB free in /cache, under QMD_LIBRARY_MIN_FREE_GB (${QMD_LIBRARY_MIN_FREE_GB:-50})"
          echo "low-disk $(date -u +%FT%TZ) $(free_gb)GB" > /cache/refresh.status
        elif out=$(ionice -c 3 nice -n 19 qmd update 2>&1); then echo "ok $(date -u +%FT%TZ) pending $(pending)" > /cache/refresh.status
        else log "INDEX UPDATE FAILED: $out"; echo "update-failed $(date -u +%FT%TZ)" > /cache/refresh.status; fi
        sleep "${QMD_LIBRARY_REFRESH_SECONDS:-3600}"
      done ) &
    exec qmd mcp --http --host 0.0.0.0 --port 8181
    ;;
  # The library MCP server (library.ts), which merges keyword and vector results.
  search) export QMD_FORCE_CPU=1; exec node /opt/zim/library.ts serve ;;
  # What qmd_library runs while its lease holds the card, and asks before it takes one.
  vectors) exec nice -n 10 node /opt/zim/library.ts embed "${2:-}" ;;
  pending) exec node /opt/zim/library.ts pending 2>/dev/null ;;
  *) log "unknown role: $1 (serve, search, vectors or pending)"; exit 2 ;;
esac
