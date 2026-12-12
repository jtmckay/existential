---
name: repo_lease
x-exist-project: host
x-exist-lib:
  repo_lease.sh: |
    #!/usr/bin/env bash
    # repo_lease.sh — the checkout, held by one run at a time, so a pull and a fleet order
    # never work on it at once. Sourced, never run, from the checkout's root. Local only: a
    # lock in .decree/cache/, no API.
    #
    #   repo_lease_take     wait for the lease (REPO_LEASE_WAIT seconds, default 1800), then
    #                       hold it. Refused (returns 2, the reason on stderr, nothing held)
    #                       when the checkout is not main, has a tracked file changed, or has
    #                       commits upstream lacks: someone is working here, and nothing
    #                       of theirs is ever touched. Returns 1 when it gave up waiting. Untracked files are not a change:
    #                       a checkout gathers them (old data folders), and they stay.
    #   repo_lease_release  give it back, the checkout left as a lease found it: main, no
    #                       tracked file changed, no commit upstream lacks, so the next pull
    #                       fast-forwards. What the holder changed in tracked files is
    #                       dropped, and nothing untracked is ever deleted; a pull it made
    #                       stays (release never fetches: a newer main would skip that pull's
    #                       ./existential.sh). A no-op when not held. Call it on EXIT.
    #
    # A lease whose holder died (its pid gone, or older than REPO_LEASE_WAIT) is taken over.
    # On the host, so bash 3.2 and BSD tools on a Mac: mkdir is the lock, not flock.
    repo_lease_dir=".decree/cache/repo.lease"
    repo_lease_head=""

    repo_lease_take() {
        local waited=0 limit="${REPO_LEASE_WAIT:-1800}" pid age
        mkdir -p .decree/cache
        until mkdir "$repo_lease_dir" 2>/dev/null; do
            pid="$(cat "${repo_lease_dir}/pid" 2>/dev/null || true)"
            age=$(( $(date +%s) - $(cat "${repo_lease_dir}/since" 2>/dev/null || date +%s) ))
            if [[ -n "$pid" ]] && ! kill -0 "$pid" 2>/dev/null || (( age > limit )); then
                echo "repo_lease: taking over from ${pid:-a holder} ($(cat "${repo_lease_dir}/who" 2>/dev/null || echo unknown), ${age}s), which is gone" >&2
                rm -rf "$repo_lease_dir"; continue
            fi
            (( waited < limit )) || { echo "repo_lease: held by $(cat "${repo_lease_dir}/who" 2>/dev/null) for ${age}s; gave up after ${waited}s" >&2; return 1; }
            sleep 5; waited=$(( waited + 5 ))
        done
        echo $$ > "${repo_lease_dir}/pid"; date +%s > "${repo_lease_dir}/since"
        echo "${DECREE_MACHINE:-${0##*/}} ${DECREE_MESSAGE_ID:-}" > "${repo_lease_dir}/who"
        local why=""
        [[ "$(git symbolic-ref -q --short HEAD || true)" == main ]] || why="it is not on main"
        [[ -n "$why" || -z "$(git status --porcelain -uno)" ]] || why="it has uncommitted changes: $(git status --porcelain -uno | head -3 | tr '\n' ' ')"
        [[ -n "$why" || -z "$(git rev-list '@{u}..HEAD' 2>/dev/null)" ]] || why="it has commits upstream does not"
        if [[ -n "$why" ]]; then
            rm -rf "$repo_lease_dir"
            echo "repo_lease: the checkout is someone's, so nothing here touches it: ${why}" >&2
            return 2
        fi
        repo_lease_head="$(git rev-parse HEAD)"
    }

    repo_lease_release() {
        [[ -n "$repo_lease_head" ]] || return 0
        git checkout -q -f main
        # A pull the holder made stays; anything else it committed goes.
        git merge-base --is-ancestor HEAD '@{u}' 2>/dev/null || git reset -q --hard "$repo_lease_head"
        git reset -q --hard HEAD
        rm -rf "$repo_lease_dir"; repo_lease_head=""
    }
---
# repo_lease

The checkout, held by one run at a time: `pull_existential` and `fleet_order` take it before
they pull, run `./existential.sh` or run an order, so none of them works on top of another.
Giving it back leaves the checkout on `main` with no tracked file changed and no commit
upstream lacks, ready for the next pull. A checkout someone is working in (another branch, a
changed tracked file, a local commit) is never touched: the lease is refused, and the run says
why. Untracked files are neither a reason to refuse nor ever deleted.

A library, local to the host: it comes on with the plugins that need it.
