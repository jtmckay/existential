---
name: note_connect
x-exist-project: automation
needs:
  - pi
machine:
  description: For each new or changed note, ask pi in a department that can search your notes (qmd) for a couple of clear connections and a couple of novel ones to what you already know.
  data:
    CONNECT_DEPARTMENT: {type: string, default: research}
    CONNECT_MIN_SCORE: {type: int, default: 7}
    CONNECT_MAX_NOTES: {type: int, default: 20}
    # One run with this on scans the existing tree instead of recording it as seen.
    CONNECT_BOOTSTRAP: {type: bool, default: false}
    CONNECT_DRY_RUN: {type: bool, default: false}
    # Copy each writeup back beside its source note, e.g. nextcloud:Notes.
    CONNECT_OUTPUT_RCLONE_DEST: {type: string, default: ""}
  initial: connect
  states:
    connect:
      invoke: note_connect
      transitions: {done: done}
      emits: [notify]
    done: {final: true}
    failed: {final: true}
scripts:
  note_connect.sh: |
    #!/usr/bin/env bash
    # note_connect — watch your knowledge base for connections to what you already know.
    #
    # Scans NOTES_DIR for notes that are new or changed since the last run, hands each one to a
    # pi department that can search your notes (qmd), and asks for at most two clear connections
    # (the same problem, project or person; an earlier answer) and two novel ones (an insight
    # from a link you would not have made). Only a self-scored connection at or above
    # CONNECT_MIN_SCORE is kept, never the same pairing twice, and each note is one push at most.
    #
    # NOTES_DIR defaults to /workspace — the same tree qmd already indexes — precisely
    # so this needs nothing beyond qmd and the chat model to work.
    # Point it at /data/notes instead to scan a note-triage-style vault mirror there.
    #
    # Different job from note-triage: triage asks "is this worth acting on" and is stingy on
    # purpose because most notes are a grocery list. This asks a narrower question of every new
    # or changed note instead — "does anything you already know actually connect to this, in a
    # way you would not have thought of yourself" — and is just as stingy about the answer. A
    # topical match ("both mention coffee") does not clear the bar; a real connection does.
    #
    # The search itself needs qmd, which is a tool, not a plain completion — so this
    # routine hands the note to pi in a department that carries `mcp: qmd`
    # (CONNECT_DEPARTMENT, default "research", see store/agent_task/departments/research.yml)
    # rather than the plain completion note-triage makes. The department
    # searches the qmd index, proposes at most one connection with a self-scored
    # interestingness, and this routine only acts when that score clears CONNECT_MIN_SCORE.
    #
    # A connection that clears the bar is written to OUTPUT_DIR (and, when
    # CONNECT_OUTPUT_RCLONE_DEST is set, copied beside the source note too) and a notification
    # goes out — the notification alone carries the full insight, so there is nothing else to
    # check for this to be useful out of the box. The same source-note-to-target pairing is never
    # surfaced twice — CONNECT_LEDGER remembers what has already been shown.
    #
    # First run is a no-op by design, same reason as note-triage: it records the tree as seen
    # without scanning, so turning this on over an existing knowledge base does not fire a call
    # per note. Set CONNECT_BOOTSTRAP=true for one run to scan the backlog.
    #
    # The CONNECT_* knobs a message can set are the machine's data
    # (automation/plugins/note_connect.md); the rest are container environment.
    #
    # By hand:
    #   docker exec automation decree emit --machine note_connect </dev/null

    set -euo pipefail

    # shellcheck source=../../lib/pi.sh
    source ".decree/lib/pi.sh"

    NOTES_DIR="${NOTES_DIR:-/workspace}"
    STATE_DIR="${STATE_DIR:-/data/note-connect}"
    OUTPUT_DIR="${OUTPUT_DIR:-/data/note-connect/output}"
    CONNECT_DEPARTMENT="$DECREE_DATA_CONNECT_DEPARTMENT"
    CONNECT_MAX_NOTES="$DECREE_DATA_CONNECT_MAX_NOTES"
    CONNECT_MAX_CHARS="${CONNECT_MAX_CHARS:-6000}"
    CONNECT_MIN_CHARS="${CONNECT_MIN_CHARS:-120}"
    CONNECT_MIN_SCORE="$DECREE_DATA_CONNECT_MIN_SCORE"
    CONNECT_BOOTSTRAP="$DECREE_DATA_CONNECT_BOOTSTRAP"
    CONNECT_TIMEOUT="${CONNECT_TIMEOUT:-300}"
    CONNECT_DRY_RUN="$DECREE_DATA_CONNECT_DRY_RUN"
    CONNECT_LEDGER="${CONNECT_LEDGER:-true}"
    CONNECT_NOTIFY="${CONNECT_NOTIFY:-true}"
    CONNECT_OUTPUT_RCLONE_DEST="$DECREE_DATA_CONNECT_OUTPUT_RCLONE_DEST"

    # --- Implementation ---

    # Byte-wise collation throughout: the manifest is compared with comm, which
    # rejects its input if the sort order does not match the ambient locale.
    export LC_ALL=C

    [ -d "$NOTES_DIR" ] || { echo "NOTES_DIR ${NOTES_DIR} does not exist — is /workspace mounted? Or point NOTES_DIR at a vault of your own" >&2; exit 1; }

    RCLONE_CONF="${RCLONE_CONF:-/secrets/rclone/rclone.conf}"
    MANIFEST="${STATE_DIR}/seen.tsv"
    LEDGER="${STATE_DIR}/connections.tsv"

    mkdir -p "$STATE_DIR"
    touch "$MANIFEST" "$LEDGER"

    # Finding a connection means searching the vault — a tool call, not a plain
    # completion — so each note is one pi run in CONNECT_DEPARTMENT.
    export PI_TIMEOUT="$CONNECT_TIMEOUT"

    # Build the current view of the vault: "<sha256>\t<relative path>"
    current="$(mktemp)"
    trap 'rm -f "$current" "${current}.new" 2>/dev/null || true' EXIT

    find "$NOTES_DIR" -type f -name '*.md' \
        -not -path '*/.obsidian/*' \
        -not -path '*/.trash/*' \
        -not -path '*/.git/*' \
        -print0 2>/dev/null \
    | while IFS= read -r -d '' f; do
        printf '%s\t%s\n' "$(sha256sum "$f" | awk '{print $1}')" "${f#"$NOTES_DIR"/}"
    done | sort > "$current"

    total=$(wc -l < "$current")

    if [ ! -s "$MANIFEST" ] && [ "$CONNECT_BOOTSTRAP" != "true" ]; then
        cp "$current" "$MANIFEST"
        echo "First run — recorded ${total} note(s) as seen without scanning for connections."
        echo "Set CONNECT_BOOTSTRAP=true for one run to scan the existing vault."
        exit 0
    fi

    changed="$(comm -23 "$current" <(sort "$MANIFEST") || true)"

    if [ -z "$changed" ]; then
        cp "$current" "$MANIFEST"
        echo "No new or changed notes (${total} tracked)."
        exit 0
    fi

    changed_count=$(printf '%s\n' "$changed" | grep -c . || true)
    echo "${changed_count} new or changed note(s) of ${total} tracked."

    SYSTEM="You are shown one personal note. Search the knowledge base available to you for
    existing notes it connects to in a way the author would want to know about, of two kinds:

    CLEAR: a direct link: the same problem, decision, project or person, or an earlier answer to
    what this note is working on. Worth it because the author may have forgotten it exists.
    NOVEL: a non-obvious link that produces an insight the author would not have made by just
    remembering the other note existed.

    At most two of each; fewer is better. A shared topic or keyword alone is not a connection.
    Never list the note itself.

    Reply with one line per connection, exactly this shape, and nothing else:

    CLEAR | <1-10: how glad the author would be to be told> | <vault path of the other note> | <one sentence: what connects them>
    NOVEL | <1-10> | <vault path of the other note> | <one or two sentences: the insight>

    or, if nothing is worth pointing out, reply with exactly:

    NONE"

    trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; printf '%s' "${s%"${s##*[![:space:]]}"}"; }

    examined=0
    surfaced=0
    deduped=0

    while IFS=$'\t' read -r hash rel; do
        if [ -z "${rel:-}" ]; then continue; fi
        if [ "$examined" -ge "$CONNECT_MAX_NOTES" ]; then
            echo "Reached CONNECT_MAX_NOTES (${CONNECT_MAX_NOTES}) — the rest will be picked up next run."
            break
        fi

        path="${NOTES_DIR}/${rel}"
        [ -f "$path" ] || continue

        body="$(head -c "$CONNECT_MAX_CHARS" "$path")"
        if [ "${#body}" -lt "$CONNECT_MIN_CHARS" ]; then
            echo "skip (too short): ${rel}"
            continue
        fi

        examined=$((examined + 1))

        answer="$(pi_run "$CONNECT_DEPARTMENT" "$SYSTEM" "Note path: ${rel}

    ---
    ${body}" || true)"

        if [ -z "$answer" ]; then
            echo "WARN: no answer for ${rel} — leaving it unseen so the next run retries" >&2
            awk -F'\t' -v h="$hash" -v r="$rel" '!($1 == h && $2 == r)' "$current" > "${current}.new" \
                && mv "${current}.new" "$current"
            continue
        fi

        if printf '%s\n' "$answer" | grep -qi '^NONE\b'; then
            echo "pass  ${rel}"
            continue
        fi

        lines="$(printf '%s\n' "$answer" | grep -iE '^[[:space:]]*(CLEAR|NOVEL)[[:space:]]*\|' || true)"
        if [ -z "$lines" ]; then
            echo "WARN: unparseable answer for ${rel} — leaving it unseen so the next run retries" >&2
            echo "  ${answer}" >&2
            awk -F'\t' -v h="$hash" -v r="$rel" '!($1 == h && $2 == r)' "$current" > "${current}.new" \
                && mv "${current}.new" "$current"
            continue
        fi

        # Each kept connection: "<CLEAR|NOVEL>\t<score>\t<target>\t<insight>".
        found=""
        kept_clear=0
        kept_novel=0
        while IFS='|' read -r kind score target insight; do
            kind="$(trim "$kind" | tr '[:lower:]' '[:upper:]')"
            score="$(trim "$score" | sed 's/[^0-9].*//')"
            target="$(trim "$target")"
            target="${target#qmd://workspace/}"
            insight="$(trim "$insight")"
            [ -n "$score" ] && [ -n "$target" ] || continue
            case "$target" in *"$rel") continue ;; esac
            if [ "$kind" = CLEAR ] && [ "$kept_clear" -ge 2 ]; then continue; fi
            if [ "$kind" = NOVEL ] && [ "$kept_novel" -ge 2 ]; then continue; fi
            if [ "$score" -lt "$CONNECT_MIN_SCORE" ]; then
                echo "pass  ${rel} — ${kind} ${target} scored ${score}/10, below CONNECT_MIN_SCORE (${CONNECT_MIN_SCORE})"
                continue
            fi
            if [ "$CONNECT_LEDGER" = "true" ] && grep -qF -- "$(printf '%s\t%s' "$rel" "$target")" "$LEDGER"; then
                echo "dup   ${rel} <-> ${target} — already surfaced"
                deduped=$((deduped + 1))
                continue
            fi
            echo "FOUND ${kind} ${rel} <-> ${target} (${score}/10) — ${insight}"
            found+="${kind}"$'\t'"${score}"$'\t'"${target}"$'\t'"${insight}"$'\n'
            if [ "$kind" = CLEAR ]; then kept_clear=$((kept_clear + 1)); else kept_novel=$((kept_novel + 1)); fi
        done <<< "$lines"

        if [ -z "$found" ] || [ "$CONNECT_DRY_RUN" = "true" ]; then
            continue
        fi

        # Record before writing, so a crash mid-write cannot surface the same
        # pairing twice on the next run.
        while IFS=$'\t' read -r _ _ target _; do
            [ -n "$target" ] && printf '%s\t%s\n' "$rel" "$target" >> "$LEDGER"
            surfaced=$((surfaced + 1))
        done <<< "${found%$'\n'}"

        note_name="$(basename "$rel")"
        mkdir -p "$OUTPUT_DIR/$(dirname "$rel")"
        out_rel="${rel}.connection.md"
        out_local="${OUTPUT_DIR}/${out_rel}"

        # "- **<target>**: <insight>" for each connection of one kind.
        list() { awk -F'\t' -v k="$1" '$1 == k { printf "- **%s**: %s\n", $3, $4 }' <<< "$found"; }
        clear_list="$(list CLEAR)"
        novel_list="$(list NOVEL)"

        {
            printf -- '---\n'
            printf 'generated_by: note-connect\n'
            printf 'generated_at: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
            printf 'source_note: %s\n' "$(jq -rn --arg v "$rel" '$v|@json')"
            printf 'connected_to:\n'
            awk -F'\t' 'NF { print $3 }' <<< "$found" | while IFS= read -r t; do
                printf '  - %s\n' "$(jq -rn --arg v "$t" '$v|@json')"
            done
            printf -- '---\n\n'
            printf '# Connections: %s\n' "$note_name"
            [ -n "$clear_list" ] && printf '\n## Clear\n\n%s\n' "$clear_list"
            [ -n "$novel_list" ] && printf '\n## Novel\n\n%s\n' "$novel_list"
        } > "$out_local"

        echo "Wrote ${out_local}"

        if [ -n "$CONNECT_OUTPUT_RCLONE_DEST" ]; then
            if [ -f "$RCLONE_CONF" ] && command -v rclone >/dev/null 2>&1; then
                rclone copyto --config "$RCLONE_CONF" \
                    "$out_local" "${CONNECT_OUTPUT_RCLONE_DEST%/}/${out_rel}"
            else
                echo "WARN: CONNECT_OUTPUT_RCLONE_DEST set but rclone or ${RCLONE_CONF} is missing" >&2
            fi
        fi

        if [ "$CONNECT_NOTIFY" = "true" ]; then
            decree emit --machine notify --param ntfy_topic=digest --param ntfy_title="Connections — ${note_name}" \
                --param ntfy_priority=default --param ntfy_tags=link >/dev/null <<< "$(printf '%s\n\n%s\n' "$clear_list" "$novel_list")"
        fi
    done <<< "$changed"

    cp "$current" "$MANIFEST"

    echo "Examined ${examined}, surfaced ${surfaced}, already known ${deduped}."
cron:
  note-connect.md: |
    ---
    cron: "0 * * * *"
    machine: note_connect
    params:
      CONNECT_DEPARTMENT: research
      CONNECT_MIN_SCORE: 7
      CONNECT_MAX_NOTES: 20
      # CONNECT_OUTPUT_RCLONE_DEST: "nextcloud:Notes"   # copy the writeup back beside the vault
    ---

    Hourly scan of workspace/ (NOTES_DIR's default) for new or changed notes that connect to
    something already in your knowledge base: up to two clear connections and two novel ones.

    Different question than note_triage: not "is this worth acting on" but "does anything you
    already know connect to this". The search runs through pi in the `research`
    department (workspace/.decree/store/agent_task/departments/research.yml) so it can search your notes with qmd —
    a plain completion cannot search the knowledge base.

    The first run records the tree as seen WITHOUT scanning, so enabling this over an existing
    workspace does not fire a call per note. To scan the backlog once, run it by hand with
    CONNECT_BOOTSTRAP=true:

      docker exec automation decree emit --machine note_connect --param CONNECT_BOOTSTRAP=true </dev/null

    CONNECT_MIN_SCORE is the part worth tuning — raise it if too many topical-but-boring
    connections get through, lower it if nothing ever clears the bar. Try CONNECT_DRY_RUN=true
    for a few runs to see what it would have surfaced before it starts writing files and
    notifying.

    The same source-note-to-target pairing is never surfaced twice; editing the source note
    again can surface a new pairing, just not the same one.

    It needs qmd (part of Core) and a research department
    whose `mcp:` names qmd: one copied before 2026-11 names openviking, so change it. Point
    NOTES_DIR at /data/notes instead to scan a note-triage-style vault mirror there.
---
# note_connect

For each new or changed note, ask pi in a department that can search your notes (qmd) for a couple of clear connections and a couple of novel ones to what you already know.

It needs, on the stack that installs it:

- .decree/lib/pi.sh
