#!/usr/bin/env bash
# qmd-library's entrypoint, in one of two roles, both on the one index in /cache:
#   serve  (qmd-library) keyword-index the library on a loop and serve MCP over HTTP, on
#          the CPU: it never holds the GPU, so search answers whoever has the card.
#   embed  (qmd-library-embed) give every chunk its vector on the GPU, then wait for more.
#          lease_gpu starts it for an `embed` lease and stops it for another mode; stopped
#          mid-way, the next start goes on from what is still pending.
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

# The opted-in collections that get vectors: not keyword-only, and in the index.
embedded() {
  local names name k
  IFS=", " read -ra names <<< "${QMD_LIBRARY_COLLECTIONS:-}"
  for name in "${names[@]}"; do
    [[ -n "$name" && -d "$LIB/$name" ]] || continue
    k=",${QMD_LIBRARY_KEYWORDS_ONLY:-},"; k="${k// /}"
    [[ "$k" == *",${name},"* ]] || echo "$name"
  done
}

# Documents of those collections with no vectors yet (qmd status counts every collection).
pending() {
  local cols; cols="$(embedded | paste -sd, -)"
  [[ -n "$cols" ]] || { echo 0; return; }
  COLS="$cols" node -e '
    const { DatabaseSync } = require("node:sqlite");
    const c = process.env.COLS.split(",");
    const db = new DatabaseSync(`${process.env.XDG_CACHE_HOME}/qmd/index.sqlite`, { readOnly: true });
    console.log(db.prepare(`select count(*) n from documents d where d.active = 1 and d.collection in (${c.map(() => "?").join()})
      and not exists (select 1 from content_vectors v where v.hash = d.hash)`).get(...c).n);' 2>/dev/null || echo 0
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
  embed)
    while :; do
      n="$(pending)"
      if [[ "${n:-0}" != 0 ]]; then
        log "embedding ${n} pending document(s)"
        while read -r name; do
          qmd embed -c "$name" 2>&1 | tr '\r' '\n' | grep -v '^\s*$' | tail -n 3 >&2
        done < <(embedded)
      fi
      echo "$(pending) $(date -u +%FT%TZ)" > /cache/embed.status
      sleep 60
    done
    ;;
  # What qmd_library asks before it takes the card.
  pending) pending ;;
  *) log "unknown role: $1 (serve, embed or pending)"; exit 2 ;;
esac
