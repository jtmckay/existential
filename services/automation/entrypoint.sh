#!/usr/bin/env bash
set -euo pipefail

# EXIST_PUID/PGID is only known at container start, not at build — /etc/passwd
# ships with no entry for it, and OpenSSH's getpwuid() refuses to run at all
# ("No user exists for uid N") without one, breaking notes_pull's ssh/rsync
# path. The Dockerfile makes /etc/passwd world-writable for exactly this.
if ! getent passwd "$(id -u)" >/dev/null 2>&1; then
  echo "decree:x:$(id -u):$(id -g):decree:${HOME:-/home/decree}:/bin/bash" >> /etc/passwd
fi

# A one-off command (`docker run existential/decree:local decree check`).
if [[ $# -gt 0 ]]; then
  exec "$@"
fi

# FILE_HANDLERS=1 (the `automation` daemon): a change to a workspace file starts
# the machine of every handler that matches it, in .decree/handlers.yml or an
# installed plugin (file-handlers.ts). It re-reads them itself; this loop
# only brings it back if it dies. Plain node, which strips the types itself:
# it never exits, and tsx would hold a second node and esbuild beside it.
if [[ "${FILE_HANDLERS:-}" == 1 ]]; then
  ( while :; do node /usr/local/lib/exist/file-handlers.ts || true; sleep 5; done ) &
fi

# ATTENTION_NOTIFY=1 (the `automation` daemon): each run that fails or waits on a
# person becomes one ntfy message (attention-notify.sh). It runs
# beside the daemon, not as a decree run, so its own failure leaves nothing to report.
if [[ "${ATTENTION_NOTIFY:-}" == 1 ]]; then
  ( while :; do bash /usr/local/lib/exist/attention-notify.sh || true; sleep 5; done ) &
fi

# pi's provider and MCP servers (lib/pi.sh), rewritten every boot so a
# changed chat endpoint or a disabled add-on follows. Only where pi is installed:
# automation-backup runs no agent.
if [[ -f .decree/lib/pi.sh ]]; then
  ( . .decree/lib/pi.sh && pi_configure ) || echo "[entrypoint] pi not configured" >&2
fi

# DECREE_TAG=backup (automation-backup): the repo's own .decree is shared with the
# host's daemon, and this one runs only the installed plugins tagged for it
# (x-exist-project), with decree's prune; the host's runs the rest. One daemon
# serves the project's socket, which the host API queues through, and the host's
# is the one that stays up: while host plugins are installed, this one gives it a
# minute to start first. Nothing tagged here yet: it waits for `plugin on`.
if [[ -n "${DECREE_TAG:-}" ]]; then
  tagged() {
    local f n
    for f in .decree/plugins/*.md; do
      [[ -f "$f" ]] || continue; n="$(basename "$f" .md)"
      [[ -f ".decree/machines/${n}/machine.yml" ]] || continue
      if [[ "$n" == decree_prune ]] || DECREE_TAG="$DECREE_TAG" yq --front-matter=extract -e \
          '[.["x-exist-project"] // "automation"] | flatten | contains([strenv(DECREE_TAG)])' "$f" >/dev/null 2>&1; then echo "$n"; fi
    done | paste -sd, -
  }
  until [[ -n "$(tagged)" ]]; do sleep 30; done
  for m in .decree/machines/*/machine.yml; do
    [[ -f "$m" && ",$(tagged)," != *",$(basename "$(dirname "$m")"),"* ]] || continue
    for _ in $(seq 60); do [[ -S .decree/daemon.sock ]] && break; sleep 1; done
    break
  done
  exec decree daemon --no-color --interval 2s --machine "$(tagged)"
fi

# The daemon runs each machine's order files at start (decree's `decree_order` plugin),
# in order, each one waiting on the service it targets in its own wait_for_*
# state. A plugin is installed by `./existential.sh plugin on`, or `decree install`
# in the workspace.
exec decree daemon --no-color --interval 2s
