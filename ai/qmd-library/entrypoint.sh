#!/usr/bin/env bash
# qmd-library's entrypoint, in one of two roles, both on the one index in /cache:
#   serve  (qmd-library) keyword-index the library on a loop and serve MCP over HTTP, on
#          the CPU: it never holds the GPU, so search answers whoever has the card.
#   embed  (qmd-library-embed) give every chunk its vector on the GPU, then wait for more.
#          lease_gpu starts it for an `embed` lease and stops it for another mode; stopped
#          mid-way, the next start goes on from what is still pending.
# A top-level folder of /library is a collection, named for it, only once it is opted in:
# listed in QMD_LIBRARY_COLLECTIONS (comma-separated). Other folders are left alone.
# `<folder>/.context`, one line, tells a client what the collection is.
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

# The pending count, from `qmd status`.
pending() { qmd status 2>/dev/null | sed -n 's/^ *Pending: *\([0-9]*\).*/\1/p'; }

case "${1:-serve}" in
  serve)
    export QMD_FORCE_CPU=1
    write_config
    # The server reads the collection list once, at start; a new folder needs a restart.
    ( while :; do
        write_config
        if out=$(qmd update 2>&1); then echo "ok $(date -u +%FT%TZ) pending $(pending)" > /cache/refresh.status
        else log "INDEX UPDATE FAILED: $out"; echo "update-failed $(date -u +%FT%TZ)" > /cache/refresh.status; fi
        sleep "${QMD_LIBRARY_REFRESH_SECONDS:-3600}"
      done ) &
    exec qmd mcp --http --host 0.0.0.0 --port 8181
    ;;
  embed)
    while :; do
      n="$(pending)"
      if [[ "${n:-0}" != 0 ]]; then
        log "embedding ${n} pending document(s)"
        qmd embed 2>&1 | tr '\r' '\n' | grep -v '^\s*$' | tail -n 3 >&2
      fi
      echo "$(pending) $(date -u +%FT%TZ)" > /cache/embed.status
      sleep 60
    done
    ;;
  *) log "unknown role: $1 (serve or embed)"; exit 2 ;;
esac
