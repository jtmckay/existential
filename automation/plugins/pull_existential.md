---
name: pull_existential
x-exist-topic: host
x-exist-project: host
machine:
  description: Follow this checkout's upstream - pull it fast-forward only, then run ./existential.sh, which installs every plugin you have on at its new version, then docker compose up -d.
  state_files:
    stopped.txt: The last "Update stopped" sent, so the same failure is told once, not every run.
  initial: pull
  states:
    pull:
      invoke:
        script: {name: pull, timeout: 30m}
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
scripts:
  pull.sh: |
    #!/usr/bin/env bash
    # The repo is the authority: what lands on its branch is what this install
    # runs. A pull that cannot fast-forward (a local commit, a rewritten
    # upstream) changes nothing, and you are told. Runs in the host project
    # (the repo's own .decree), so it runs in the repo.
    set -euo pipefail
    repo="$(git rev-parse --show-toplevel)"
    cd "$repo"
    # shellcheck source=/dev/null
    . src/utils/adhoc.sh
    # No engine is a worker: it pulls and re-syncs its host plugins, nothing more.
    adhoc_find_runtime || DOCKER_CMD=""
    tell() {  # <title> <body>: to your phone, through the stack's own notify
        [[ -n "$DOCKER_CMD" ]] || return 0
        printf '%s\n' "$2" | $DOCKER_CMD exec -i automation decree emit --machine notify --param ntfy_topic=host \
            --param ntfy_title="$1" --param ntfy_tags=arrows_counterclockwise >/dev/null 2>&1 || true
    }
    before="$(git rev-parse HEAD)"
    stopped="${DECREE_STATE_DIR}/stopped.txt"
    if ! out="$(git fetch --quiet 2>&1 && git merge --ff-only '@{u}' 2>&1)"; then
        # git's reason, without its "Aborting" and "Updating a..b" noise; told once.
        why="$(printf '%s\n' "$out" | grep -vE '^(Aborting|Updating [0-9a-f]+\.\.[0-9a-f]+)$' | sed 's/^fatal: //; s/^error: //' | head -8)"
        [[ "$why" == "$(cat "$stopped" 2>/dev/null)" ]] || tell "Update stopped" "$why"
        printf '%s\n' "$why" > "$stopped"
        echo "update: ${out}" >&2; exit 1
    fi
    rm -f "$stopped"
    if [[ "$(git rev-parse HEAD)" == "$before" ]]; then echo "update: up to date"; exit 0; fi
    ./existential.sh </dev/null
    # A host with an engine but no services (a worker) has no docker-compose.yml.
    if [[ -n "$DOCKER_CMD" && -f docker-compose.yml ]]; then
        $DOCKER_CMD compose up -d
        # Every container is on its new image now, so an image none uses is an old
        # version (a moved pin keeps its old tag, so it is never "dangling").
        $DOCKER_CMD image prune -af >/dev/null || true
        # And the decree image's old build layers, which no prune of images reaches.
        $DOCKER_CMD builder prune -af >/dev/null 2>&1 || true
    fi
    tell "Updated" "Now at $(git log -1 --format='%h %s') ($(git log --oneline "${before}..HEAD" | wc -l | tr -d ' ') new)."
    echo "pull_existential: $(git log --oneline "${before}..HEAD" | wc -l) commits, now $(git log -1 --format=%h)"
cron:
  pull_existential.md: |
    ---
    machine: pull_existential
    cron: "*/15 * * * *"
    ---
---
# pull_existential

Keeps this install on its branch: every 15 minutes it pulls, fast-forward only, runs
`./existential.sh` (which installs the new version of every plugin you have on) and
`docker compose up -d`, then deletes the images no container uses any more. Your phone hears when it updated, and when a pull could not
fast-forward, which changes nothing.

It runs in the host's own decree project, the repo's own `.decree`, so a decree daemon has to be
running there, started at boot: `./existential.sh` says so while it is not. `./existential.sh plugin on pull_existential`
turns it on.
