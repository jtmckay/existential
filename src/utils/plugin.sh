#!/usr/bin/env bash
# plugin.sh — the repo's plugins, copied into a decree project when a person turns
# one on. Sourced only (src/plugins.sh, the tests); run from the project root, the
# folder whose .decree/ it is.
#
# workspace.example/.decree/plugins/ is the catalog: every plugin the repo ships,
# none of it on. A plugin is on in a project when its file is in that project's
# .decree/plugins/, installed by `decree install`; nothing else records it, and
# nothing here ever rewrites one that is there but `plugin update`, when asked.
#
# A plugin is a decree plugin file (name, machine, scripts, cron, state, order,
# needs), with existential's keys beside decree's, which decree ignores:
#   x-exist-project   where it is copied: automation (workspace/.decree), or the repo's
#                     own .decree, run by automation-backup (backup) or by the host's
#                     daemon (host); a list when more than one. A project takes only
#                     what is tagged for it, so the workspace never decides what the
#                     host runs
#   x-exist-lib       <path>: <its text>, each to .decree/lib/<path>
#   x-exist-handlers  file-change triggers, [{match, changes, quiet}], read from the
#                     installed plugin by the watcher (services/automation/file-handlers.ts)
#   x-exist-when      the kind of note that starts it: note_watch emits to it
#   x-exist-topic     the ntfy topic a failed or waiting run of it is told on
#   x-exist-endpoints decree-go endpoints, added to .decree/decree-go.yml
#   x-exist-skills    {<name>: <SKILL.md>}, to .claude/skills/<name>/ (workspace only)
# A plugin with no machine is lib others need (model, pi, fleet...). A decree_*
# name in needs: or extends: is one of decree's official plugins, which `decree
# install <name>` adds; a needs: entry may be {<need>: <plugin>}.

CATALOG="${REPO_DIR:?}/workspace.example/.decree/plugins"
REST=".decree/decree-go.yml"
# What a new workspace project is given, beside its kernel: what every install does
# without being asked.
# shellcheck disable=SC2034  # read by src/plugins.sh, which sources this file
PLUGIN_DEFAULTS="note_watch reconcile service_health pi file_advise you_were_here"

# What a project has whatever is on: notify (every machine tells you things; a host
# plugin tells you through the automation container's), skill (the decree skill, in
# the workspace) and decree's own prune.
plugin_kernel() {  # <project>
    case "$1" in
        automation) echo "notify skill decree_prune" ;;
        backup) echo "notify decree_prune" ;;
        host) echo "decree_prune" ;;
    esac
}

# plugin_tags <file>: the projects that run it, one per line (none: automation).
plugin_tags() { yq --front-matter=extract -r '[.["x-exist-project"] // "automation"] | flatten | .[]' "$1"; }

# plugin_for <file> <project>: true when it is copied into that project. backup and
# host are one folder, the repo's .decree, so either tag puts it there.
plugin_for() {
    local t
    [[ "$2" == none ]] && return 0
    t="$(plugin_tags "$1")"
    case "$2" in
        automation) grep -qxF automation <<<"$t" ;;
        *) grep -qxE 'backup|host' <<<"$t" ;;
    esac
}

# plugin_needs <file>: every plugin it relies on, one per line: what it extends,
# and each need, a {need: plugin} entry's both.
plugin_needs() {
    yq --front-matter=extract -r '[.extends // [], (.needs // [] | .[] | select(tag == "!!str")),
        (.needs // [] | .[] | select(tag == "!!map") | to_entries | .[] | [.key, .value])] | flatten | .[]' "$1"
}

# plugin_src <name>: the file a name is read from: the installed one, else the catalog's.
plugin_src() {
    if [[ -f ".decree/plugins/$1.md" ]]; then echo ".decree/plugins/$1.md"
    elif [[ -f "${CATALOG}/$1.md" ]]; then echo "${CATALOG}/$1.md"
    else return 1; fi
}

# plugin_closure <project> <name>...: each name and all it needs, each once, less what
# is not for this project (project none: whatever its tags). decree_* as named.
plugin_closure() {
    local project="$1" n src seen=" " queue=()
    shift
    queue=("$@")
    while [[ ${#queue[@]} -gt 0 ]]; do
        n="${queue[0]}"; queue=("${queue[@]:1}")
        [[ "$seen" == *" ${n} "* ]] && continue
        seen+="${n} "
        if [[ "$n" == decree_* ]]; then echo "$n"; continue; fi
        src="$(plugin_src "$n")" || { echo "plugin: no plugin ${n}" >&2; continue; }
        plugin_for "$src" "$project" || continue
        echo "$n"
        while IFS= read -r n; do [[ -n "$n" ]] && queue+=("$n"); done < <(plugin_needs "$src")
    done
}

# plugin_extras <name> <project>: what decree does not install, from the installed
# file: its lib, its endpoints and, in the workspace, its skills. Each file it
# writes is printed.
plugin_extras() {
    local n="$1" f=".decree/plugins/$1.md" k
    for k in $(yq --front-matter=extract -r '.["x-exist-lib"] // {} | keys | .[]' "$f"); do
        mkdir -p "$(dirname ".decree/lib/${k}")"
        printf '%s\n' "$(k="$k" yq --front-matter=extract -r '.["x-exist-lib"][strenv(k)]' "$f")" > ".decree/lib/${k}"
        if [[ "$(head -c2 ".decree/lib/${k}")" == '#!' ]]; then chmod 755 ".decree/lib/${k}"; else chmod 644 ".decree/lib/${k}"; fi
        echo "  + .decree/lib/${k}"
    done
    if [[ "$2" == automation || "$2" == none ]]; then
        for k in $(yq --front-matter=extract -r '.["x-exist-skills"] // {} | keys | .[]' "$f"); do
            [[ "$k" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || { echo "plugin: ${n}'s skill ${k} is not a skill name (a-z, 0-9, -)" >&2; continue; }
            mkdir -p ".claude/skills/${k}"
            printf '%s\n' "$(k="$k" yq --front-matter=extract -r '.["x-exist-skills"][strenv(k)]' "$f")" > ".claude/skills/${k}/SKILL.md"
            echo "  + .claude/skills/${k}/SKILL.md"
        done
    fi
    [[ "$(yq --front-matter=extract '.["x-exist-endpoints"] // [] | length' "$f")" != 0 ]] || return 0
    if [[ ! -f "$REST" ]]; then echo "plugin: ${n} has endpoints, and there is no ${REST}" >&2; return 0; fi
    yq --front-matter=extract '.["x-exist-endpoints"]' "$f" > "${TMPDIR:-/tmp}/exist-endpoints.yml"
    yq -i '.endpoints = ((.endpoints // []) + load("'"${TMPDIR:-/tmp}"'/exist-endpoints.yml") | unique_by(.path))' "$REST"
    echo "  ~ ${REST} (${n}'s endpoints)"
}

# plugin_unextras <name>: what plugin_extras wrote for it, read from its file, gone.
plugin_unextras() {
    local f=".decree/plugins/$1.md" k
    for k in $(yq --front-matter=extract -r '.["x-exist-lib"] // {} | keys | .[]' "$f"); do
        rm -f ".decree/lib/${k}" && echo "  - .decree/lib/${k}"
    done
    for k in $(yq --front-matter=extract -r '.["x-exist-skills"] // {} | keys | .[]' "$f"); do
        [[ ! -d ".claude/skills/${k}" ]] || { rm -rf ".claude/skills/${k}"; echo "  - .claude/skills/${k}/"; }
    done
    [[ -f "$REST" && "$(yq --front-matter=extract '.["x-exist-endpoints"] // [] | length' "$f")" != 0 ]] || return 0
    yq --front-matter=extract '[.["x-exist-endpoints"][] | .path]' "$f" > "${TMPDIR:-/tmp}/exist-paths.yml"
    yq -i 'del(.endpoints[] | select(([.path] - load("'"${TMPDIR:-/tmp}"'/exist-paths.yml") | length) == 0))' "$REST"
    echo "  ~ ${REST} (${1}'s endpoints)"
}

# plugin_when add|del <name>: note_watch emits to each plugin a note starts (its
# x-exist-when), which decree requires its state to list. Changed only here, when a
# plugin with one is turned on or off.
plugin_when() {
    local f=.decree/plugins/note_watch.md
    [[ -f "$f" && "$2" != note_watch ]] || return 0
    if [[ "$1" == add ]]; then
        [[ -n "$(yq --front-matter=extract -r '.["x-exist-when"] // ""' ".decree/plugins/$2.md")" ]] || return 0
        n="$2" yq --front-matter=process -i '.machine.states.watch.emits = ((.machine.states.watch.emits // []) + [strenv(n)] | unique)' "$f"
    else
        n="$2" yq -e --front-matter=extract '.machine.states.watch.emits // [] | contains([strenv(n)])' "$f" >/dev/null 2>&1 || return 0
        n="$2" yq --front-matter=process -i 'del(.machine.states.watch.emits[] | select(. == strenv(n)))' "$f"
    fi
    echo "  ~ ${f} (emits to $2)"
}

# Each machine's state/, in what a container mounts with machines/ read-only: a link
# to .decree/store/<name>/, which stays writable and is where a person edits a
# plugin's data. That is every plugin in the workspace, and the backup ones in the
# repo's .decree; the host's own keep the folder decree makes (repo_develop's is
# committed).
plugin_state_links() {  # <project>
    local f n
    mkdir -p .decree/store
    for f in .decree/plugins/*.md; do
        [[ -f "$f" ]] || continue
        n="$(basename "$f" .md)"
        [[ "$1" == automation || "$1" == none ]] || plugin_tags "$f" | grep -qxF backup || continue
        mkdir -p ".decree/machines/${n}" ".decree/store/${n}"
        if [[ -d ".decree/machines/${n}/state" && ! -L ".decree/machines/${n}/state" ]]; then
            cp -rn ".decree/machines/${n}/state/." ".decree/store/${n}/"; rm -rf ".decree/machines/${n}/state"
        fi
        [[ -L ".decree/machines/${n}/state" ]] || ln -s "../../store/${n}" ".decree/machines/${n}/state"
    done
}

# An order file that has not run waits for the next daemon start, so one run of
# `decree_order` is queued for it now.
plugin_order_queue() {
    local f m pending=false
    for f in .decree/machines/*/order/*.md; do
        [[ -f "$f" ]] || continue
        m="${f#.decree/machines/}"; m="${m%%/*}"
        grep -q "^$(basename "$f") " ".decree/machines/${m}/state/order.git.txt" 2>/dev/null || pending=true
    done
    $pending && [[ -f .decree/machines/decree_order/machine.yml ]] && ! grep -qlx 'machine: decree_order' .decree/inbox/*.md 2>/dev/null &&
        echo "Run the order files that have not run." |
        decree emit --machine decree_order >/dev/null && echo "plugin: order files are queued to run"
    return 0
}

# plugin_add <project> <name>...: each name, the project's kernel and all they need,
# copied from the catalog where the project lacks it, and installed. A plugin already
# there is left as it is (plugin update replaces it, when asked).
plugin_add() {
    local project="$1" n added="" official="" names out rc=0
    shift
    mkdir -p .decree/plugins .decree/lib
    # shellcheck disable=SC2046  # names
    names="$(plugin_closure "$project" $(plugin_kernel "$project") "$@" | xargs)"
    for n in $names; do
        if [[ "$n" == decree_* ]]; then [[ -f ".decree/plugins/${n}.md" ]] || official+="${n} "; continue; fi
        [[ ! -f ".decree/plugins/${n}.md" ]] || continue
        cp "${CATALOG}/${n}.md" ".decree/plugins/${n}.md"; chmod 644 ".decree/plugins/${n}.md"
        echo "  + .decree/plugins/${n}.md"
        added+="${n} "
    done
    for n in $added; do plugin_extras "$n" "$project"; done
    for n in $added; do plugin_when add "$n"; done
    [[ -n "${added}${official}" ]] || return 0
    plugin_state_links "$project"
    # shellcheck disable=SC2086,SC2046  # names
    out="$(decree install --no-color $official $added $( [[ -f .decree/plugins/note_watch.md ]] && echo note_watch) 2>&1)" || rc=1
    grep -v '^installed ' <<<"$out" || true
    plugin_state_links "$project"
    plugin_order_queue
    return $rc
}

# plugin_unpack <name>... <root>: the catalog's plugins, and all they need, installed
# in a scratch project there, whatever their tags: a test's or the gate's. A plugin's
# scripts are then <root>/.decree/machines/<name>/scripts/.
plugin_unpack() {
    local root="${!#}"
    mkdir -p "${root}/.decree"
    ( cd "$root" && { [[ -f "$REST" ]] || echo 'endpoints: []' > "$REST"; } && plugin_add none "${@:1:$#-1}" ) >/dev/null
}
