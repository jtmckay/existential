---
name: sqlite_backup
x-exist-topic: host
x-exist-project: host
machine:
  description: Dump each listed SQLite database with sqlite3 .dump, upload it with rclone under the tier, and prune past retention.
  data:
    TIER: {type: string, enum: [nightly, weekly], default: nightly}
    # One entry per line; the format is in the sqlite_backup script, below.
    TARGETS: {type: string, default: ""}
  initial: backup
  states:
    backup:
      invoke: sqlite_backup
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
scripts:
  sqlite_backup.sh: |
    #!/usr/bin/env bash
    # sqlite_backup — dump each SQLite database listed in $TARGETS via sqlite3's
    # native .dump mechanism, rclone the compressed SQL to
    # `${EXIST_BACKUP_RCLONE_REMOTE}/<tier>/sqlite/<name>/`, prune old backups.
    #
    # Triggered by its own cron files, in .decree/machines/sqlite_backup/cron/ (the repo's own). TARGETS format
    # (one entry per line):
    #   <name> <path_relative_to_VOLUMES_ROOT>
    #   e.g.:  kuma  uptime_kuma_data/kuma.db
    #
    # Using sqlite3 .dump instead of tar ensures the backup is transaction-
    # consistent even while the service is running. Restore by piping the
    # decompressed SQL into a fresh sqlite3 database:
    #   rclone cat <remote>/<path> | gunzip | sqlite3 restored.db
    #
    # Manual invocation:
    #   docker exec automation-host decree emit --machine sqlite_backup \
    #       --param TIER=nightly --param TARGETS="..." </dev/null

    set -euo pipefail

    RCLONE_CONFIG="${RCLONE_CONFIG:-/secrets/rclone/rclone.conf}"
    VOLUMES_ROOT="${VOLUMES_ROOT:-/volumes}"


    # ── Config from the cron file's params ───────────────────────────────────────

    TIER="$DECREE_DATA_TIER"
    TARGETS="$DECREE_DATA_TARGETS"
    case "$TIER" in
        nightly) RETENTION_DAYS=7 ;;
        weekly)  RETENTION_DAYS=28 ;;
        *) echo "Unknown tier: $TIER (expected nightly|weekly)" >&2; exit 2 ;;
    esac

    [ -n "$TARGETS" ] || { echo "TARGETS is empty — set it in the cron file's params" >&2; exit 2; }

    REMOTE="${EXIST_BACKUP_RCLONE_REMOTE:-}"
    [ -n "$REMOTE" ] || { echo "EXIST_BACKUP_RCLONE_REMOTE is not set — run ./existential.sh run rclone" >&2; exit 1; }

    DATE=$(date -u +%Y%m%dT%H%M%SZ)
    rclone_cmd() { rclone --config "$RCLONE_CONFIG" "$@"; }

    # ── Dump each database ────────────────────────────────────────────────────────

    dumped=0
    skipped=0
    failed=0

    while read -r name rel_path; do
        [ -z "$name" ] && continue
        [[ "$name" =~ ^# ]] && continue

        db_file="${VOLUMES_ROOT}/${rel_path}"
        if [ ! -f "$db_file" ]; then
            echo "skip   $name (not found at $db_file)"
            skipped=$((skipped + 1))
            continue
        fi

        target="${REMOTE}/${TIER}/sqlite/${name}/${name}-${DATE}.sql.gz"
        echo "dump   $name → $target"
        if sqlite3 "$db_file" ".dump" | gzip | rclone_cmd rcat "$target"; then
            dumped=$((dumped + 1))
        else
            echo "  failed" >&2
            failed=$((failed + 1))
        fi
    done <<< "$TARGETS"

    # ── Retention ─────────────────────────────────────────────────────────────────

    echo "prune  ${REMOTE}/${TIER}/sqlite/ (older than ${RETENTION_DAYS}d)"
    rclone_cmd delete --min-age "${RETENTION_DAYS}d" "${REMOTE}/${TIER}/sqlite/" 2>/dev/null || true
    rclone_cmd rmdirs --leave-root "${REMOTE}/${TIER}/sqlite/" 2>/dev/null || true

    echo "done — dumped=${dumped} skipped=${skipped} failed=${failed} tier=${TIER}"
    [ "$failed" -eq 0 ]
cron:
  sqlite-backup-nightly.md: |
    ---
    cron: "0 3 * * *"
    machine: sqlite_backup
    params:
      TIER: nightly
      TARGETS: |
        kuma uptime_kuma_data/kuma.db
        audiobookshelf audiobookshelf_config_data/absdatabase.sqlite
        navidrome navidrome_data/navidrome.db
    ---

    Copy every SQLite database listed nightly, consistently, and rclone it to the backup
    remote. Files older than 7 days are pruned. One not on disk here is skipped.
  sqlite-backup-weekly.md: |
    ---
    cron: "0 4 * * SUN"
    machine: sqlite_backup
    params:
      TIER: weekly
      TARGETS: |
        kuma uptime_kuma_data/kuma.db
        audiobookshelf audiobookshelf_config_data/absdatabase.sqlite
        navidrome navidrome_data/navidrome.db
    ---

    The same databases weekly, kept 28 days.
---
# sqlite_backup

Dump each listed SQLite database with sqlite3 .dump, upload it with rclone under the tier, and prune past retention.
