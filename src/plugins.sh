#!/usr/bin/env bash
# plugins.sh — the repo's plugins, on and off, in each decree project.
#
#   ./existential.sh plugin [list]
#   ./existential.sh plugin on|off <name>...
#   ./existential.sh plugin update [--shipped] [name...]
#   ./existential.sh plugin export <name>
#
# workspace.example/.decree/plugins/ is the catalog (src/utils/plugin.sh). on copies
# a plugin, and all it needs, into the project its x-exist-project names: the
# workspace's (workspace/.decree) or the repo's own .decree (backup and host), adds
# what decree does not install (lib, endpoints, skills), runs `decree install`, and
# prints every file it touched. off takes the same away. Nothing else here changes
# an installed plugin: update shows what the catalog's copy would change, and
# replaces it when you say so. export writes an installed one back to the catalog.
#
# A machine of your own is a plugin file in workspace/.decree/plugins/, installed with
# `decree install <name>` there; `plugin on <name>` gives it what decree does not.
# existential.sh runs this inside adhoc, where yq and decree are; on a host with
# neither docker nor podman, on the host, with the host's own.
set -euo pipefail

REPO_DIR="${REPO_DIR:-/repo}"
# shellcheck source=utils/plugin.sh
. "${REPO_DIR}/src/utils/plugin.sh"

# A project's root, the folder whose .decree/ it is: the workspace, or the repo (backup, host).
root_of() {  # <project>
    case "$1" in
        automation) echo "${REPO_DIR}/workspace" ;;
        backup|host) echo "${REPO_DIR}" ;;
        *) echo "plugin: no project '$1' (automation, backup or host)" >&2; exit 2 ;;
    esac
}
# The projects a plugin goes to, one per folder: backup and host share the repo's.
projects_of() {  # <file>
    local t; t="$(plugin_tags "$1")"
    if grep -qxF automation <<<"$t"; then echo automation; fi
    if grep -qxF backup <<<"$t"; then echo backup; elif grep -qxF host <<<"$t"; then echo host; fi
}
tty_yes() {  # <question>: yes without a terminal (asked for by name), else ask
    [[ -t 0 ]] || return 0
    local a; read -r -p "$1 [y/N] " a; [[ "$a" =~ ^[Yy] ]]
}

# For file_advise: every machine the workspace could run, on or off, and what it does.
catalog_tsv() {
    local f n d
    for f in "$CATALOG"/*.md; do
        n="$(basename "$f" .md)"
        plugin_for "$f" automation || continue
        d="$(yq --front-matter=extract -r '.machine.description // ""' "$f")"
        [[ -n "$d" ]] || continue
        printf '%s\t%s\t%s\n' "$n" "$([[ -f ".decree/plugins/${n}.md" ]] && echo on || echo off)" "$d"
    done > .decree/plugins.tsv
}

check() {  # decree check, its failures said
    local out
    out="$(decree check --no-color 2>&1)" && return 0
    echo "plugin: decree check fails:" >&2; grep -v '^warning' <<<"$out" | head -20 >&2; return 1
}

# What an older ./existential.sh kept beside the plugins: its list of what was on,
# and the plugin system's own lib, now in the image. Plain files but the handlers.
legacy() {
    local f n
    # The sync copied each plugin's handlers into handlers.yml; the watcher reads them
    # from the plugin now, and a copy would outlive the plugin.
    if [[ -f .decree/plugins/.on && -f .decree/handlers.yml ]]; then
        for f in .decree/plugins/*.md; do
            [[ -f "$f" ]] || continue; n="$(basename "$f" .md)"
            yq --front-matter=extract '[.["x-exist-handlers"][]? | .match]' "$f" > "${TMPDIR:-/tmp}/exist-match.yml"
            n="$n" yq -i 'del(.[] | select(.machine == strenv(n) and ([.match] - load("'"${TMPDIR:-/tmp}"'/exist-match.yml") | length) == 0))' .decree/handlers.yml
        done
    fi
    if [[ -f .decree/lib/.shared ]]; then
        while IFS= read -r f; do [[ -n "$f" ]] && rm -f ".decree/lib/${f}"; done < .decree/lib/.shared
    fi
    rm -f .decree/plugins/.on .decree/plugins/.yours .decree/lib/.shared .decree/lib/.plugins .decree/lib/.skills
}

cmd="${1:-list}"; shift || true
case "$cmd" in
    list)
        for f in "$CATALOG"/*.md; do
            n="$(basename "$f" .md)"; mark="  "; where=""
            for p in $(projects_of "$f"); do
                where+="${where:+,}${p}"
                [[ ! -f "$(root_of "$p")/.decree/plugins/${n}.md" ]] || mark="on"
            done
            printf '  %-3s %-26s %-18s %s\n' "$mark" "$n" "$where" \
                "$(yq --front-matter=extract -r '.machine.description // (.extends | select(.) | "decree'"'"'s " + . + ", extended") // "lib, for the plugins that need it"' "$f" | cut -c1-80)"
        done
        echo ""
        echo "Turn one on:  ./existential.sh plugin on <name>   (what it needs comes with it)"
        echo "What each does, and what it wants beyond a plugin: https://existential.company/docs/flows"
        exit 3 ;;
    on)
        [[ $# -gt 0 ]] || { echo "usage: plugin on <name>..." >&2; exit 2; }
        rc=0
        for n in "$@"; do
            if [[ -f "${CATALOG}/${n}.md" ]]; then src="${CATALOG}/${n}.md"
            elif [[ -f "${REPO_DIR}/workspace/.decree/plugins/${n}.md" ]]; then src="${REPO_DIR}/workspace/.decree/plugins/${n}.md"
            else echo "plugin: no ${n} in the catalog (./existential.sh plugin list) or in workspace/.decree/plugins/" >&2; exit 1; fi
            for p in $(projects_of "$src"); do
                ( cd "$(root_of "$p")"
                  echo "${n} (${PWD}/.decree):"
                  plugin_add "$p" "$n"
                  if [[ "$src" != "$CATALOG"/* ]]; then   # yours: what decree does not install
                      plugin_extras "$n" "$p"; plugin_when add "$n"
                      w=""; [[ ! -f .decree/plugins/note_watch.md ]] || w=note_watch
                      # shellcheck disable=SC2086  # one name or none
                      decree install --no-color "$n" $w 2>&1 | grep -v '^installed ' || true
                  fi
                  [[ "$p" != automation ]] || catalog_tsv
                  check ) || rc=1
                case "$p" in
                    backup) grep -qx 'EXIST_IS_SERVICES_AUTOMATION_BACKUP=true' "${REPO_DIR}/.env.shared" 2>/dev/null &&
                                echo "  automation-backup runs it from its next start: docker restart automation-backup" ||
                                echo "  automation-backup runs it, and is off: ./existential.sh service on automation-backup" ;;
                    host) echo "  the host's decree daemon runs it: ./existential.sh run host-daemon install, if none runs" ;;
                esac
            done
        done
        echo "  What it needs beyond a plugin: https://existential.company/docs/flows"
        exit $rc ;;
    off)
        [[ $# -gt 0 ]] || { echo "usage: plugin off <name>..." >&2; exit 2; }
        rc=0
        for n in "$@"; do
            for p in automation host; do
                d="$(root_of "$p")"
                [[ -f "${d}/.decree/plugins/${n}.md" ]] || continue
                ( cd "$d"
                  echo "${n} (${PWD}/.decree):"
                  needs="$(plugin_needs ".decree/plugins/${n}.md" | xargs)"
                  plugin_unextras "$n"; plugin_when del "$n"
                  rm -f ".decree/plugins/${n}.md"; echo "  - .decree/plugins/${n}.md"
                  # Bare, it removes the machine of a plugin file that is gone.
                  decree install --no-color 2>&1 | grep -v '^installed ' || true
                  [[ "$p" != automation ]] || catalog_tsv
                  left=""
                  for m in $needs; do
                      [[ -f ".decree/plugins/${m}.md" && "$m" != decree_* ]] || continue
                      cat .decree/plugins/*.md | grep -qE "^  - ${m}\$|: ${m}\$|^extends: ${m}\$" || left+="${m} "
                  done
                  [[ -z "$left" ]] || echo "  still on, and nothing on needs it now: ${left}(plugin off them too, if you like)"
                  check ) || rc=1
            done
        done
        exit $rc ;;
    update)
        # --shipped: only a copy the repo once shipped (its blob is in the catalog's history,
        # here or at its old home, automation/plugins/), so one changed by hand stays as it is.
        rc=0 only_shipped=false
        if [[ "${1:-}" == --shipped ]]; then only_shipped=true; shift; fi
        shipped() {  # <installed file> <name>
            local b; b="$(git -C "$REPO_DIR" hash-object "$1" 2>/dev/null)" || return 1
            git -C "$REPO_DIR" log --all --format= --raw --no-abbrev -- \
                "workspace.example/.decree/plugins/$2.md" "automation/plugins/$2.md" 2>/dev/null |
                awk '{ print $4 }' | grep -qx "$b"
        }
        for p in automation host; do
            d="$(root_of "$p")"
            [[ -d "${d}/.decree/plugins" ]] || continue
            ( cd "$d"
              changed=""
              for f in .decree/plugins/*.md; do
                  [[ -f "$f" ]] || continue
                  n="$(basename "$f" .md)"
                  [[ $# -eq 0 || " $* " == *" ${n} "* ]] || continue
                  [[ -f "${CATALOG}/${n}.md" ]] || continue
                  want="$(mktemp)"; cp "${CATALOG}/${n}.md" "$want"
                  if [[ "$n" == note_watch ]]; then   # the emits on and off put there stay
                      yq --front-matter=extract '.machine.states.watch.emits' "$f" > "${want}.e"
                      e="${want}.e" yq --front-matter=process -i '.machine.states.watch.emits = load(strenv(e))' "$want"; rm -f "${want}.e"
                  fi
                  if cmp -s "$f" "$want"; then rm -f "$want"; continue; fi
                  if $only_shipped && ! shipped "${PWD}/${f}" "$n"; then
                      echo "${n} (${PWD}/.decree): changed by hand, left as it is; ./existential.sh plugin update ${n} shows the catalog's"
                      rm -f "$want"; continue
                  fi
                  echo "${n} (${PWD}/.decree): the catalog's copy differs"
                  diff -u "$f" "$want" | sed 1,2d || true
                  if tty_yes "Replace ${f} with it? (the one there is archived)"; then
                      plugin_unextras "$n"; mv "$want" "$f"; chmod 644 "$f"
                      echo "  ~ ${f}"; plugin_extras "$n" "$p"
                      changed+="${n} "
                  else rm -f "$want"; fi
              done
              [[ -n "$changed" ]] || exit 0
              # shellcheck disable=SC2086  # names
              { decree install --no-color $changed 2>&1 | grep -v '^installed ' || true; plugin_add "$p" $changed; }
              [[ "$p" != automation ]] || catalog_tsv
              check ) || rc=1
        done
        exit $rc ;;
    export)
        [[ -n "${1:-}" ]] || { echo "usage: plugin export <name>" >&2; exit 2; }
        n="$1"; dst="${CATALOG}/${n}.md"
        [[ -f "$dst" ]] || { echo "plugin: no ${n} in the catalog: a plugin of your own stays in workspace/.decree/plugins/" >&2; exit 1; }
        # The most privileged project that runs it: nothing changed in the workspace
        # is ever exported into what backup or the host runs.
        p="$(projects_of "$dst" | grep -vx automation | head -1 || true)"; p="${p:-automation}"
        cd "$(root_of "$p")"
        [[ -f ".decree/plugins/${n}.md" ]] || { echo "plugin: ${n} is not on in ${PWD}/.decree" >&2; exit 1; }
        decree export --no-color "$n" >/dev/null
        out="$(mktemp)"; cp ".decree/plugins/${n}.md" "$out"
        if [[ "$n" == note_watch ]]; then   # none of the machines on put there
            yq --front-matter=extract '.machine.states.watch.emits' "$dst" > "${out}.e"
            e="${out}.e" yq --front-matter=process -i '.machine.states.watch.emits = load(strenv(e))' "$out"; rm -f "${out}.e"
        fi
        mv "$out" "$dst"; chmod 644 "$dst"
        echo "Wrote ${dst#"${REPO_DIR}/"} from ${PWD}/.decree: commit it; each install gets it with plugin update." ;;
    seed)
        # ./existential.sh's own: a new workspace project gets its defaults, once;
        # every run, file_advise's list of what the catalog has.
        p="${1:-automation}"
        cd "$(root_of "$p")"; mkdir -p .decree/plugins
        legacy
        [[ "$p" == automation ]] || exit 0
        if ! ls .decree/plugins/*.md >/dev/null 2>&1 && ! ls -d .decree/machines/*/ >/dev/null 2>&1; then
            echo "The workspace's plugins, the defaults:"
            # shellcheck disable=SC2086  # names
            plugin_add automation $PLUGIN_DEFAULTS
        fi
        catalog_tsv ;;
    *) echo "usage: plugin [list | on <name>... | off <name>... | update [name...] | export <name>]" >&2; exit 2 ;;
esac
