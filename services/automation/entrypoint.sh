#!/usr/bin/env bash
set -euo pipefail

# EXIST_PUID/PGID is only known at container start, not at build — /etc/passwd
# ships with no entry for it, and OpenSSH's getpwuid() refuses to run at all
# ("No user exists for uid N") without one, breaking notes_pull's ssh/rsync
# path. The Dockerfile makes /etc/passwd world-writable for exactly this.
if ! getent passwd "$(id -u)" >/dev/null 2>&1; then
  echo "decree:x:$(id -u):$(id -g):decree:${HOME:-/home/decree}:/bin/bash" >> /etc/passwd
fi

# The host's container engine (automation-host, and pull_existential's one-off that
# recreates it): its socket is mounted, and the client that speaks to it is linked into
# /usr/local/lib/exist/bin, first on PATH, so `podman`, `docker` and their compose are the
# host's, whichever it runs, in every run and every `docker exec`.
if [[ -S /run/podman/podman.sock ]]; then
  ln -sf /usr/local/lib/exist/podman/* /usr/local/lib/exist/bin/
elif [[ -S /var/run/docker.sock ]]; then
  ln -sf /usr/local/lib/exist/docker/* /usr/local/lib/exist/bin/
fi

# A one-off command (`docker run localhost/existential/decree:local decree check`).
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

# After the host rebooted (its boot time, /proc/stat's btime, is new), a decree_lease
# machine's last mode is gone with the services that held it: a lease for that same mode
# would skip the swap that starts it. Unknown makes the next lease swap. Not on a plain
# restart of this container, when those services still run.
if [[ -n "${EXIST_HOST_ROOT:-}" && -d .decree/machines ]]; then
  booted="$(awk '/^btime/ {print $2}' /proc/stat 2>/dev/null || true)"
  if [[ -n "$booted" && "$booted" != "$(cat .decree/.host-booted 2>/dev/null || true)" ]]; then
    for m in .decree/machines/*/state/leases/*/mode; do [[ -f "$m" ]] && : > "$m"; done
    echo "$booted" > .decree/.host-booted
  fi
fi

# A run's .lock names the daemon stepping it, which here is this script's PID: 1, or the
# init's child under `init: true`. decree counts a lock held while its PID lives. In a new
# container this script is about to be the daemon, so a lock naming its PID is the last
# container's, and so is one naming 1 (the old daemon's, before the init; under one, PID 1
# is the init, which lives for good): a run it was stepping when the
# container was made again would stay active for good, past retry and cancel. Without
# the lock, decree sees it interrupted.
if [[ ( $$ == 1 || $PPID == 1 ) && -d .decree/runs ]]; then
  while IFS= read -r -d '' lock; do
    read -r pid _ < "$lock" || true
    [[ "${pid:-}" == 1 || "${pid:-}" == "$$" ]] && rm -f "$lock"
  done < <(find .decree/runs -name .lock -print0)
fi

# pi's provider and MCP servers (lib/pi.sh), rewritten every boot so a
# changed chat endpoint or a disabled add-on follows. Only where pi is installed:
# the repo's own .decree (automation-host) may have none.
if [[ -f .decree/lib/pi.sh ]]; then
  ( . .decree/lib/pi.sh && pi_configure ) || echo "[entrypoint] pi not configured" >&2
fi

# A new decree (the image's) installs once before its daemon starts, as decree's upgrade
# asks: decree install takes this version's official plugins, which decree-go checks against,
# and installs each plugin on its new base. Only on a change of version, so a restart leaves
# what is installed alone.
v="$(decree --version 2>/dev/null || true)"
if [[ -n "$v" && -d .decree/plugins && "$v" != "$(cat .decree/cache/installed-version 2>/dev/null || true)" ]]; then
  if decree install --no-color </dev/null 2>&1 | grep -v '^installed '; [[ ${PIPESTATUS[0]} == 0 ]]; then
    mkdir -p .decree/cache && echo "$v" > .decree/cache/installed-version
  else
    echo "[entrypoint] decree install failed for ${v}; the daemon starts on what was installed" >&2
  fi
fi

# The daemon runs each machine's order files at start (decree's `decree_order` plugin),
# in order, each one waiting on the service it targets in its own wait_for_*
# state. A plugin is installed by `./existential.sh plugin on`, or `decree install`
# in the workspace.
exec decree daemon --no-color --interval 2s
