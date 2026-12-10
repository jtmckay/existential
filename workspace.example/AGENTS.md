# Instructions for every agent in this workspace

## Stay in the workspace

Work only inside `/workspace`. Never read, write or run anything outside it: not
`/`, `/etc`, `/home`, the stack's own repo, other containers or the host computer.
Don't try to reach them either (`docker`, `ssh`, `sudo`, `systemctl`). Running a
tool that is on your PATH (`decree`, `git`, `search`) is fine. If a task needs
something outside the workspace, stop and tell the person what to do on the host.
`README.md` says which folders here are special.

## How decree runs here

- The decree daemon runs in its own container, `automation`, not in this terminal.
  It starts when that container starts and never stops. From here you can't see
  its process, restart it or read its log, and you don't need to.
- It runs from `/workspace` too, on the same `.decree/`, every 2 seconds, so a
  path relative to `/workspace` means the same in a machine's script as here. Never
  start `decree daemon` yourself: a second daemon would run everything twice.
- A new automation is one file, `.decree/plugins/<name>.md`. Install it with
  `decree install <name>`, then run `decree check`. The running daemon picks it
  up on its own, with no restart. Change one the same way: edit the plugin file and
  install again. Never edit `.decree/machines/` by hand.
- Keep `decree check` clean: a daemon that starts while any machine fails the
  check runs nothing at all.
- Run one now: `echo | decree emit --machine <name>`. See what happened:
  `decree status`, `decree status <run-id>`, `decree tail`. Failed runs and
  runs waiting on a person are in `.decree/attention/` (`decree retry`,
  `decree reply`).
- Restarting the containers changes nothing in `.decree/`. The stack's own
  plugins are installed from the host, which never touches a plugin file
  whose name isn't one of its own.
