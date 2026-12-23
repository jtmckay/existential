---
sidebar_position: 2
---

# Changes wanted in decree

What existential has run into in decree and decree-go, each with the evidence, until it is
fixed upstream or worked around here for good. Line references are to decree's source at
0.5.0-beta.4 (the copy on taylor5); the failures were seen on 0.6.3.

## One bad line in a past run stops the daemon

**Seen:** taylor5, 2026-12-19. The host hung at 03:50:24 UTC mid-run; line 906 of
`.decree/runs/20261219T010007.109698Z-89dbd1/events.jsonl` came back as 2,280 bytes starting
with 1,976 NUL bytes. From then on `decree daemon` exited 1 at every start ("expected value at
line 1 column 1"): 2,607 restarts, no runs, no fleet report, until the run folder was moved out.

**Why:** startup recovery reads every run's events (`src/interpreter/recover.rs:231`), and
`read_events` (`src/events.rs:312`) collects the lines into one `Result`, so a single line that
does not parse fails the whole read, and the daemon. Appends are single `O_APPEND` writes with
no `fsync` (`src/events.rs:32`), so a power loss or hang can leave such a line.

**Want:** a run whose log does not parse is marked failed (and named in `.decree/attention/`)
while the daemon goes on; and an `fsync` after each event that ends a state.

## decree as PID 1 never reaps orphans

**Seen:** taylor5, 2026-12-20 18:12 UTC. `automation-host` ran out of pids: 2,032 zombies
(1,915 `bash`, 80 `sleep`, 36 `sort`, 1 `find`), all children of decree as PID 1, against
podman's 2048-pid container limit; every fork failed, and at 18:39 podman itself crashed in a
lease swap.

**Why:** a step that leaves a background child (`<(...)`, a `sleep` loop) orphans it to PID 1,
and decree has no `SIGCHLD` handling or `waitpid(-1)` (nothing in `src/`).

**Worked around:** compose's `init: true` on both decree containers (commit 752534a).
**Want:** decree reaps what it inherits (`PR_SET_CHILD_SUBREAPER` and `waitpid(-1, WNOHANG)`
each tick), or its docs say it needs an init.
