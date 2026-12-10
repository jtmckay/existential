# workspace/

Your folder, shared with every agent the stack runs (pi and Claude, in
code-server and in automation, all at `/workspace`). Everything here is ordinary
content — notes, plans, reference material — except:

- **`notes/`** — your notes, plain markdown. Start with `my-first-note.md`.
- **`.decree/`** — your automations: the decree project the `automation`
  daemon runs. `machines/<name>/graph.md` draws each machine, and
  `store/<name>/` holds what it keeps (yours to edit: feeds, departments).
  A new automation is one file in `.decree/plugins/<name>.md`, installed with
  `decree install <name>` from a terminal here.
- **`.claude/`** — the decree skill, so `claude` started here knows how to
  write a machine.
- **`ai/`** — automation output, not yours to write to. See `ai/README.md`,
  and `ai/decree/` for what decree can run and how to ask it to.

Nothing regenerates this file — delete it once you have your bearings.
