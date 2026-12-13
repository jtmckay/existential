---
name: pull_existential
x-exist-topic: host
x-exist-project: host
needs:
  - repo_lease
machine:
  description: Follow this checkout's upstream - pull it fast-forward only, then run ./existential.sh, which installs every plugin you have on at its new version, then docker compose up -d.
  state_files:
    stopped.txt: The last "Update stopped" sent, so the same failure is told once, not every run.
    updated.txt: When this checkout was last up to date with its upstream (epoch seconds), so a checkout someone is working in is news only after a day of it.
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
    # No engine is a worker: it pulls, nothing more.
    adhoc_find_runtime || DOCKER_CMD=""
    tell() {  # <title> <body>: to your phone, through the stack's own notify
        [[ -n "$DOCKER_CMD" ]] || return 0
        printf '%s\n' "$2" | $DOCKER_CMD exec -i automation decree emit --machine notify --param ntfy_topic=host \
            --param ntfy_title="$1" --param ntfy_tags=arrows_counterclockwise >/dev/null 2>&1 || true
    }
    stopped="${DECREE_STATE_DIR}/stopped.txt"
    stop() {  # <why>: told once, until it changes
        [[ "$1" == "$(cat "$stopped" 2>/dev/null)" ]] || tell "Update stopped" "$1"
        printf '%s\n' "$1" > "$stopped"
        echo "update: $1" >&2; exit 1
    }
    # Someone working in the checkout is not a failure: the run succeeds, quietly, until the
    # checkout has gone a day without updating; then it fails once, and is quiet again until
    # it updates.
    updated="${DECREE_STATE_DIR}/updated.txt"
    [[ -s "$updated" ]] || date +%s > "$updated"
    in_use() {  # <why>
        if (( $(date +%s) - $(cat "$updated") < 86400 )) || grep -q '^a day without updating' "$stopped" 2>/dev/null; then
            echo "update: skipped, $1"; exit 0
        fi
        stop "a day without updating: $1"
    }
    # The checkout is this run's until it ends (lib/repo_lease.sh), and left on main, clean.
    # shellcheck source=/dev/null
    . .decree/lib/repo_lease.sh
    trap repo_lease_release EXIT
    rc=0; repo_lease_take 2> "${DECREE_RUN_DIR}/lease.err" || rc=$?
    why="$(sed 's/^repo_lease: //' "${DECREE_RUN_DIR}/lease.err")"
    case "$rc" in 0) ;; 2) in_use "$why" ;; *) stop "$why" ;; esac
    before="$(git rev-parse HEAD)"
    if ! out="$(git fetch --quiet 2>&1 && git merge --ff-only '@{u}' 2>&1)"; then
        # git's reason, without its "Aborting" and "Updating a..b" noise.
        stop "$(printf '%s\n' "$out" | grep -vE '^(Aborting|Updating [0-9a-f]+\.\.[0-9a-f]+)$' | sed 's/^fatal: //; s/^error: //' | head -8)"
    fi
    rm -f "$stopped"; date +%s > "$updated"
    if [[ "$(git rev-parse HEAD)" == "$before" ]]; then echo "update: up to date"; exit 0; fi
    ./existential.sh </dev/null
    # A host with an engine but no services (a worker) has no docker-compose.yml.
    self=""
    if [[ -n "$DOCKER_CMD" && -f docker-compose.yml ]]; then
        # Run in automation-host, recreating it would end this run halfway (a compose stops
        # it before it makes the new one): every other service now, and it last, below.
        if [[ -z "${EXIST_HOST_ADDRESS:-}" ]]; then $DOCKER_CMD compose up -d
        else
            self=automation-host
            others="$($DOCKER_CMD compose config --services | grep -vx "$self" || true)"
            # shellcheck disable=SC2086  # service names
            [[ -z "$others" ]] || $DOCKER_CMD compose up -d $others
        fi
        # Once every container is on its new image, an image none uses is an old version
        # (a moved pin keeps its old tag, so it is never "dangling"); and the decree image's
        # old build layers, which no prune of images reaches. With automation-host still to
        # be made again, not yet: where nothing else runs the decree image, its new version
        # is unused until then, and pruning now would delete it.
        if [[ -z "$self" ]]; then
            $DOCKER_CMD image prune -af >/dev/null || true
            $DOCKER_CMD builder prune -af >/dev/null 2>&1 || true
        fi
    fi
    tell "Updated" "Now at $(git log -1 --format='%h %s') ($(git log --oneline "${before}..HEAD" | wc -l | tr -d ' ') new)."
    echo "pull_existential: $(git log --oneline "${before}..HEAD" | wc -l) commits, now $(git log -1 --format=%h)"
    # automation-host itself, from a one-off container of its image that outlives it: made again
    # on its new definition and image (podman-compose makes a container again only for a new
    # definition, so --force-recreate). Recreating it kills every step running in it (a GPU swap
    # left a lease stuck for hours), so the queue is paused first and it waits for them to end;
    # a step still going after 30 minutes keeps the old container until the next update.
    if [[ -n "$self" ]]; then
        sock="$($DOCKER_CMD inspect "$self" --format '{{range .Mounts}}{{if or (eq .Destination "/run/podman/podman.sock") (eq .Destination "/var/run/docker.sock")}}{{.Source}}:{{.Destination}}{{end}}{{end}}')"
        u=(--user "$(id -u):$(id -g)" --group-add "$(stat -c %g /var/run/docker.sock 2>/dev/null || echo 0)")
        [[ "$DOCKER_CMD" != podman ]] || u=(--userns keep-id)
        $DOCKER_CMD rm -f "${self}-update" >/dev/null 2>&1 || true
        $DOCKER_CMD run -d --rm --name "${self}-update" "${u[@]}" --security-opt label=disable \
            -v "$sock" ${CONTAINER_HOST:+-e CONTAINER_HOST="$CONTAINER_HOST"} -v "${repo}:${repo}" -w "$repo" \
            -e D="$DOCKER_CMD" -e S="$self" localhost/existential/decree:local bash -c '
                decree pause -m "pull_existential: automation-host is recreated once its running steps end" >/dev/null
                waited=0
                until [ "$(decree status --format json | jq ".runs.active | length")" = 0 ]; do
                    [ "$waited" -lt 1800 ] || { decree resume >/dev/null; exit 0; }
                    sleep 5; waited=$((waited + 5))
                done
                $D compose up -d --force-recreate "$S"
                decree resume >/dev/null
                $D image prune -af >/dev/null || true
                $D builder prune -af >/dev/null 2>&1 || true' >/dev/null
    fi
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

The whole run holds the checkout (`repo_lease`), so a fleet order never runs during it, and
gives it back on `main` with nothing uncommitted. A checkout someone is working in (another
branch, uncommitted changes, a commit of its own) is never touched, and is not a failure: the
run skips it quietly. Only once it has gone a whole day without updating does the run fail,
once, and your phone hears why; it is quiet again until the checkout updates.

It runs in the host's own decree project, the repo's own `.decree`, in `automation-host`
(`./existential.sh` says so while it is off), which it brings up to date last, once its run is over. `./existential.sh plugin on pull_existential`
turns it on.
