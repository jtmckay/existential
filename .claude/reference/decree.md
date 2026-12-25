# decree in existential

decree itself (messages, machines, scripts, plugins, `decree check`, `emit`, `install`,
`status`) is the `/decree` skill (`.claude/skills/decree/`, the files `decree init` writes;
copy them from a fresh `decree init` on a version bump, never hand-edit them). This file is
only what existential adds on top. Every daemon runs decree **0.6.4**, pinned in
`services/automation/Dockerfile` (`DECREE_TAG`), which CI and a host's install steps
read too. The two APIs, automation-api and automation-host-api, are decree-go 0.6.4, which
queues through the daemon's socket, so a daemon it fronts runs 0.6.4 (0.6.3 works, without a
queued run's status and the rest that needs 0.6.4). A daemon runs `decree install` once when its
decree is a version it has not installed (the image's `entrypoint.sh`, and `host-daemon.sh run`
on a host with no container engine; `.decree/cache/installed-version`), as decree's upgrade asks, so `pull_existential` carries a
version bump to every host.

## The catalog, two projects

**Every machine, script, lib file, cron file and order file the repo ships is in the
catalog, `workspace.example/.decree/plugins/`**, and nowhere else. Each is a decree plugin
file. None of it is on: a plugin is on where `plugin on` copied it, a project's
`.decree/plugins/`, which `decree install` installs into `.decree/machines/<name>/`. Neither is
committed, the repo's own `.decree` included (but for its order files and their record,
below). The seed (`exist.initial.sh`) copies `workspace.example/` into a new workspace but
the catalog: only the defaults are copied in, by `plugin on`.

| `x-exist-project` | `automation` | `host` |
|---|---|---|
| copied into | `workspace/.decree` | the repo's own `.decree` |
| run by | the `automation` container | `automation-host` (on a host with no engine, `src/lib/host-daemon.sh run` in tmux) |
| runs | everything that reasons, routes, or calls a service API | what looks after the host, no AI: backups, `triage`, `notes_pull`, `workspace_sync`, `pull_existential`, `report_host`, `check_versions`, `lease_gpu`, `fleet_registry`, and the machines that develop this repo (`repo_develop`) |
| kernel (`plugin_kernel`) | `notify`, `skill`, `decree_prune` | `notify`, `decree_prune` |
| order files | each plugin's own (`order:`), run by decree's `decree_order` plugin | **the repo's**, tracked in `.decree/machines/repo_develop/order/` with `state/order.git.txt`; a host plugin carries none (validate conventions) |

One daemon per project: `automation-host` serves the repo's `daemon.sock`, which
`automation-host-api` queues through (503 while it is down). A machine more than one project
runs (`notify`) is one catalog file, copied into each.

**The tag is the wall.** `automation` hands what it reads to a model, so what it can read
or write is what a prompt injection can. Three things keep it from the host's:

- **The repo is mounted only into `automation-host`** (read-write at its own path, which
  `pull_existential` needs, and read-only at `/repo`). `automation` mounts the workspace and
  `/secrets`, and nothing else of the repo.
- **A project gets only what is tagged for it** (`plugin_closure`), and what a plugin
  `needs:` must carry each of its own tags (validate conventions), so turning something on
  never pulls an automation-only plugin into the repo's `.decree`.
- **`plugin export` reads from the most privileged project that runs the plugin** (the
  repo's `.decree` before the workspace). An edit in the workspace can only ever be exported
  into a plugin that only `automation` runs.

## Plugins

**A plugin is a file**: `workspace.example/.decree/plugins/<name>.md`, decree's plugin file (`name`, `extends`,
`needs`, `machine`, `scripts`, `cron`, `state`, `order`) with existential's keys beside them, each
`x-exist-<key>`, which decree ignores and `decree export` keeps (`project`, `lib`, `handlers`,
`when`, `endpoints`, `skills`; `src/utils/plugin.sh` says what each is). Validate
conventions fails any other key. With no `machine` (and no `extends`) it is lib others need
(`model`, `agent`, `pi` with `departments/`, `firecrawl`, `rss`, `fleet`, `repo`). A `decree_*` name in `needs:` or `extends:` is
one of decree's official plugins, which `plugin on` adds with `decree install <name>`. There are no
flow files: a flow is a section of a Guide page in `site/docs/flows/`, the `service on` and
`plugin on` lines for one job, and a plugin a person turns on (a machine nothing needs) must have
its `plugin on` line on some docs page (validate conventions).

- **`./existential.sh plugin on <name>...`** (`src/plugins.sh`) copies it, its project's
  kernel and all they `needs:` from the catalog into each project it is tagged for, where the
  project lacks them (`plugin_add`); adds what decree does not install (`plugin_extras`: its
  `x-exist-lib` to `.decree/lib/`, its endpoints to `.decree/decree-go.yml`, in the workspace
  its skills, and `note_watch`'s `emits` for one with `x-exist-when`); runs `decree install`
  on what it added; queues one `decree_order` run when an order file has not run; and prints
  every file it touched. A plugin file of yours in `workspace/.decree/plugins/` turns on the
  same way. **Opt-in is the rule**: a new workspace gets `PLUGIN_DEFAULTS` once (`plugin
  seed`, from `exist.initial.sh`, when the project has no plugin and no machine): `note_watch`,
  `reconcile`, `service_health`, `pi`, `file_advise`, `you_were_here` and `ollama_pull`. Everything else, in
  every project, is off until a person turns it on.
- **`plugin off <name>`** takes away its file, what it added, and (by a bare `decree install`)
  its machine; its `state/` and the store stay. What it needed stays on, named if nothing else
  needs it now.
- **Nothing changes an installed plugin unasked.** `./existential.sh` never does: a person's
  edit to an installed plugin, or a `git pull` that changes the catalog, leaves it as it is.
  **`plugin update [name...]`** shows `diff -u` against the catalog's copy (with `note_watch`'s
  emits as on put them) and replaces it when told (no terminal: when named), decree archiving
  the installed copy in `.decree/archive/<name>/`; then it installs what the new copy needs.
- **`plugin` (exit 3)** lists the catalog, `on` where it is copied. The services a flow uses
  are `./existential.sh service on`, a separate step.
- **A plugin turns on its own automations**: validate conventions fails one whose cron or
  order file runs a machine it does not need.
- **`plugin export <name>`** is `decree export` in the source project, with `note_watch`'s
  emits as the catalog has them: change it live, export, commit, and each install gets it with
  `plugin update`.
- **`lib/` is ours, not decree's.** decree 0.6 has no `.decree/lib/` and no `$DECREE_LIB`; it
  lets a project keep a folder of its own, and this one does: each plugin's `x-exist-lib`, the
  gate failing two plugins shipping one path. A script reaches it as `.decree/lib/<path>` (a
  script runs in the project root); a lib file reaches another beside it by its own path.
  code-server reads `model.sh`, `pi.sh` and `capture/` from `/workspace/.decree/lib/`. What runs
  beside the daemon is the image's (`/usr/local/lib/exist/`: `file-handlers.ts`,
  `attention-notify.sh`), from `services/automation/`.
- **A skill ships with the plugin it explains.** A plugin's `x-exist-skills`
  (`{<name>: <SKILL.md>}`) are written, in the workspace project only, to
  `workspace/.claude/skills/<name>/`, where Claude Code and opencode both read them (`fleet`'s
  `gpu-leasing`, `skill`'s `existential`). The stack's own docs are qmd's `existential`
  collection (`site/docs`, mounted read-only, searched only when a query names it), and the
  automation API (decree-go) serves MCP at `/mcp`, which code-server hands both CLIs as
  `decree` (Claude asks before each call).
- **Yours is in the store.** Data a person edits (the news plugin's `feeds.txt` and `taste.md`,
  pi's departments) is a plugin's `state:`, written once, never overwritten, removed or
  exported. In the workspace, each machine's `state/` is a link to `.decree/store/<name>/`
  (`plugin_state_links`), so a container that mounts `machines/` read-only still writes it. A
  host plugin's `state/` is a folder (`repo_develop`'s is committed; one made by the old backup
  daemon stays a link, which works the same). Code a person tunes is still code: changed in its
  plugin file. The workspace's config is seeded once from `workspace.example/.decree/`
  (`handlers.yml`, `decree-go.yml`).
- **Triggers are plugin keys.** `cron:` (a cron file, `machines/<name>/cron/`),
  `x-exist-handlers` (read from the installed plugin by the file watcher, beside
  `.decree/handlers.yml`, which is the person's) and `x-exist-when` (the kind of note that
  starts it: `note_watch` reads it from `.decree/plugins/`, and `plugin on` adds the machine to
  `note_watch`'s `emits`). There is no `.decree/cron/`: a schedule of yours is a plugin with
  only `cron:`, such as the `gmail_transactions` that `exist.gmail-transactions-cron.sh`
  offers. decree installs a plugin's cron files once, so an edited copy is kept; `decree
  install --cron <name>` installs them again.
- **The kernel is `notify`, decree's `decree_prune`, and in `automation` `skill`**
  (`plugin_kernel`), copied in with the first plugin turned on in a project. `skill` extends
  `decree_skill` to write the decree skill to `/workspace/.claude/skills/decree` (not `/work`,
  the project root) at each daemon start; the entrypoint writes this project's `existential`
  skill beside it. Trading plugins with another stack (`plugin_share`, `plugin_offer`,
  `plugin_request`, with their API endpoints) is off until asked for; `plugin_share` sends
  the plugin file a machine was installed from. There is no machine that installs a plugin.
- **decree's official plugins are `decree_*`, used as they are or extended, never forked.**
  decree installs each from the binary, and `check` fails an edited one: a change to one is a
  plugin here that `extends:` it under its own name and holds only the files it changes,
  installed over the base (which is installed too, idle). `plugin on` installs its plugins by
  name, so decree adds each official one they need, and `plugin off`'s bare install removes it
  when nothing needs it any more; `decree_order` must never outlive the `repo` plugin on a
  host, or it would run the repo's order files at boot.
  Used: `decree_order` (order files), `decree_ai` (`agent.sh`'s `ai`), `decree_prune`
  (the kernel's); extended: `decree_lease` (on a GPU box's host, `lease_gpu`: its `resources`
  and `swap/gpu.sh` are scripts, so they install read-only; modes `llm`, `comfy`, `tts`, `strata`, `whisperx`, its swap unloading llama.cpp's router and
  ComfyUI, and stopping or starting the qwen3-tts, strata and whisperx compose services by name; a separate host-only plugin, so a host that also runs the stack
  never has two queues for one card; its lease is served over decree-go's emit, read and
  reply endpoints, no release machine; that decree-go is the box's `automation-host-api`
  service, pulled as an image and run by Compose, never started from the host), `decree_skill`
  (`skill`) and `decree_develop` (`repo_develop`). Not
  `decree_registry` (the model endpoint resolvers do that) nor `decree_news` (its
  feeds are scripts in decree 0.6, and here they are data a person edits in the store).
- **Your own plugins** (`site/docs/plugins/offer-and-accept.md`): `workspace/.decree` is
  writable in every container that mounts it, so a plugin file in `.decree/plugins/` and `decree
  install <name>` there is a machine; `./existential.sh plugin on <name>` gives it the catalog
  plugins it needs and what decree does not install. Nothing here removes or rewrites it.
  `workspace_sync` still filters `plugins/`, `machines/` and `lib/` out both ways. What the stack
  builds on its own is an **offer** in `workspace/ai/proposed/<name>.md`: `develop` builds one
  from an accepted spec (`notes/automations/<name>.md`, handed over by `reconcile`), installs it
  into a scratch copy of the project to pass `decree check` (`try_install`), and writes it;
  `plugin_offer` writes one another stack sent. Each tells the person where to read it and the
  `mv` + `decree install` that installs it. No machine installs.
- **The repo's own `.decree` is the host project.** Its `repo_develop` (`decree_develop`
  with the gate `.githooks/pre-push`, `conventions.md` from CLAUDE.md's rules and the
  declarative order files, and the `requirements` its precheck checks) is a host plugin like
  `pull_existential`, off until `plugin on repo_develop`; it needs the `repo`
  plugin, which needs `decree_order`. The repo's desired state is order files,
  `.decree/machines/repo_develop/order/`: the infrastructure numbered first (`00-`…`04-`), then
  one file per feature, named for it, run in byte order of filename. They are declarative:
  `decree_order` runs each once and again when it is edited, and `decree_develop`'s `commit` records it in
  `state/order.git.txt` with the work. Tracked there: only those two and `.gitignore`. To
  change one of these machines, edit its plugin file or edit the installed copy and
  `plugin export`, which writes only what differs from the base.

## Rules

- **Names are snake_case.** A machine is `machines/<name>/machine.yml` and its scripts are in
  `machines/<name>/scripts/`. Cron, order and inbox files keep their kebab-case filenames; only
  `machine:` changes.
- **Start with the simplest machine:** one state that invokes the script, plus
  `done` and `failed`. Add states only when a real run shows the need.
- **Params are declared.** Every key a message passes under `params:` is in the
  machine's `data:` with a default, and the script reads `DECREE_DATA_<NAME>`.
  decree fails a run whose params are undeclared, so a producer (cron file,
  API endpoint, `decree emit`) can only send names the machine knows.
- **Chaining is `decree emit --machine X --param k=v`**, and the emitting state
  lists `emits: [X]` so `decree check` and `decree graph` see the chain.
- **A script starts `#!`**: decree installs a plugin's script executable only then.
- **Config, not secrets, goes in `workspace/.decree/.env`**, the workspace's own (the seeded
  `.gitignore` keeps it from syncing), which any automation can read and change. What must not
  be is in `/secrets` (`services/automation/secrets/`): keys, tokens, and the stacks plugins
  are traded with, addresses beside their tokens (`plugin-share.env`, sourced by
  `plugin_share` and `plugin_request`). Secrets also come from compose `environment:`. Shared code is library plugins'
  `x-exist-lib`, at `.decree/lib/`; state a machine keeps between runs is in
  `$DECREE_STATE_DIR`, declared under the machine's `state_files:`.
- **A wait no person answers is `attention: false`** (`decree_lease`'s line and hold), so it
  never reaches `.decree/attention/`.
- **An order file waits for its own service** in a first `wait_for_<service>` state.
  There is no gate: the entrypoint is `exec decree daemon`, whose `decree_order` plugin runs order
  files at start, in order, and a failed one stops the rest until `decree retry <id>`.
- **Two ways for a machine to reach AI:** `lib/model.sh` (`model_chat`,
  `model_gate`), one answer from the role's OpenAI-compatible `/v1` URL; and
  `lib/agent.sh` (`agent`, `agent_ready`), Claude Code with tools through `ai`, from decree's
  official `decree_ai` plugin (`.decree/machines/decree_ai/scripts/ai.sh`), which the `agent` plugin needs.
  `automation`'s image ships `claude` (pinned, updater and telemetry off). It shares
  code-server's login (`code_server_data/home/.claude`, mounted as its `CLAUDE_CONFIG_DIR`):
  `/login` once in code-server's terminal signs in both, or `AUTOMATION_ANTHROPIC_API_KEY` / `AUTOMATION_CLAUDE_CODE_OAUTH_TOKEN`.
  Headless calls use `AUTOMATION_CLAUDE_PERMISSION_MODE`, default `auto`; notes, which
  Claude may not change, are mounted read-only. The workspace's `develop` writes a
  machine with Claude when `agent_ready`, else with the chat model, and tells it about
  `agent` only then. `lib/pi.sh` is the third way: `pi_run` runs pi (baked
  into the decree image, pinned) on the chat role with a department's tools
  (`store/agent_task/departments/`); `pi_configure` writes its provider and MCP servers
  on every boot of the `automation` daemon and of code-server.

## Around the daemons

- **API:** decree-go, the `automation-api` container in front of the workspace project
  (services.md); everything it starts also runs from code-server's terminal. Endpoints are
  `workspace/.decree/decree-go.yml` (seeded from `automation/`); edits load
  without a restart.
- **Whoever can write `workspace/` can write messages, not code.** A cron file, an inbox
  message or a handler there starts a machine that is already installed, with the params it
  declares; an agent in code-server can add a plugin of its own (your own plugins,
  above). Keep secrets out of `workspace/` all the same.
- **File handlers:** `services/automation/file-handlers.ts`, kept running by the `automation`
  entrypoint, watches all of `/workspace` and emits `--param path= --param change=` for every
  entry in `workspace/.decree/handlers.yml` whose glob matches, after the file is `quiet`
  seconds unchanged (30 by default; a delete fires at once). `.git/` and anything `git
  check-ignore` ignores never fires, the same rule as `workspace_sync`; nothing else is
  filtered. A handler's machine must declare `path` and `change`, or `decree emit` refuses it
  and the watcher logs that. Claude learns this from the `existential` skill (`workspace.example/.decree/plugins/skill.md`).
  It is the only file trigger. Tested by
  `src/test/unit/test-file-handlers.sh`.
- **Telemetry is the event log.** Each host's alloy, which the `report_host` plugin keeps
  running, ships `runs/*/events.jsonl` and script logs of all three projects to Loki, live,
  labelled `host` and `project`; Grafana counts runs from those lines. A failed run in
  `host` (`automation-host`), or a backup with no `done` run in 48h, alerts through Grafana (`hosting/grafana/provisioning/alerting/decree.yaml`) to ntfy.
  There are no hooks. decree's `decree_prune` (in every project's kernel) deletes runs older than 30 days.
- **A run that needs you pages you:** `services/automation/attention-notify.sh`, looped by the
  `automation` entrypoint (`ATTENTION_NOTIFY=1`), turns each new file in
  `workspace/.decree/attention/` (failed, interrupted, waiting on a person, a hold) into one
  `notify` run, keyed per run, status and state in `/data/attention-notified`. It is not a
  decree run and never reports a `notify` run, so a broken ntfy cannot loop. Grafana's alert
  covers only `host`, so nothing is sent twice. A wait whose `reply` state has a
  `timeout` is not sent: it ends without you (`plugin_share` asks you itself). Tested by
  `src/test/unit/test-attention-notify.sh`.
- **A cron is active when it is in a machine's `cron/`**, installed with its plugin (yours
  included). Cron files are re-read every tick, so no restart. `automation-host`
  is off by default; when on, it schedules only what is on.
- **Gate:** `./existential.sh test decree` assembles each project (automation,
  host) from every plugin tagged for it, installed by decree, with every shipped order file
  and example queued, and runs `decree check`, then checks each plugin alone with only what
  its `needs:` reach.

**Offers (peers).** A host plugin that serves the other hosts ships `scripts/offers.sh`, one
JSON object per line (`service`, `url`, and `lease`/`api` or `start`/`stop`), `localhost`
meaning this host. `report_host` POSTs them to the controller's `fleet_registry` (a host
plugin, behind its `automation-host-api`: `POST /fleet/offer/<host>`, one run that writes
`state/hosts/<host>.json` and `state/offers.json`), with `localhost` swapped for
`EXIST_TAILNET_NAME` (else `EXIST_LOCAL_HOST_IP`, else the hostname). Readers take
`GET /fleet/offers`, a decree-go `action: read` of `offers.json` (no run, no daemon), and skip
an offer whose `at` is over 15 minutes old: the fleet lib's `fleet_offers` (in containers through
`EXIST_FLEET_URL`), the model gateway, the GPUs page and `src/lib/peers.sh`. Workers reach it
at `https://model-gateway.<domain>/fleet/*`, which Caddy sends to the host API. It is a host
plugin because offers decide where every host's model calls and the fleet secret go: nothing
`automation` can write may change them. Offers are not in Loki.
**Fleet orders** go the other way, by the same route: `fleet_order` (a host plugin on every host,
cron every five minutes) lists the controller's `state/orders/*.sh` at `GET /fleet/orders` and runs
each whose sha256 its `ran.txt` lacks (bash, from the checkout); both read endpoints take
`EXIST_FLEET_REPORT_SECRET` (`secret_env`), so only `automation-host` reads them, and none writes one.
**Before writing an order**, read the checklist in the orders folder's README (`fleet_order`'s `orders/README.md`).
decree_lease's truth is `state/leases/<resource>/{holder,queue,mode}`
(under `flock lock`); `status/*.json` is a view it rewrites on every change.
The controller's model gateway serves the fleet lib as a plain decree plugin
(`GET https://model-gateway.<domain>/plugins/fleet_gpu.md`, built from the repo's
`workspace.example/.decree/plugins/fleet.md` it mounts read-only; nothing of the host's `.decree` is read), so a decree project of your own
installs it with `curl ... | decree install -`.
The controller only answers the question; traffic goes host to host.
The **fleet** lib (`plugins/fleet.md`, `fleet_use`/`fleet_done`) is how the stack leases a GPU
service another host offers: `model_chat`/`pi_run` (`llm`) and `comfy` call it, a keeper per
container holds one lease for a run of calls and releases it `FLEET_IDLE` (5) seconds after the
last (comfy: after ComfyUI's queue empties too), and a new lease asks the controller again, so
a service moved between hosts is followed. Leases are 10 minutes, renewed by the keeper.
**A busy card is a wait, never a failure:** `fleet_lease` waits its turn with no deadline
(`FLEET_WAIT` only to give up sooner); **a host that cannot grant is not a wait**: it gives up
(return 2) when the host's offer is gone from the controller three minutes running, or the
lease's status has not moved for `FLEET_STALL` (30m) and the card's `GET /gpu` no longer lists
it (a person's 4h hold is a long wait whose status does not move), and `fleet_use` then
returns 1, never 3, so `model_base` fails with no `EXIST_MODEL_URL` fallback. A scheduled model
step safe to take again retries with `attempts: ["0", "5m", "15m", "30m"]` and `model_backoff`
(news `write`, meal_plan `plan`). `lease_gpu` extends `decree_lease` with no machine of its own: its
`resources` line gives the card a 70m `swap_timeout` (swap/gpu.sh gives up at `LEASE_SWAP_LIMIT`,
1h, saying what it waited for), since leaving ComfyUI waits for its queue. A GPU cron that can fire while its last run still waits
declares decree's `queue: 1` on its machine: a firing into a full queue is skipped, which is
the no-catch-up rule.
With `comfy` on in a GPU box's host project (`comfy` and `fleet` are tagged `automation` and
`host`), its offer gains `generate` and `workflows`, the box's `automation-host-api` takes
`POST /comfy/<type>/<name>`, and a run writes `state/status/runs/<id>.json`, read by `GET /comfy/run/<id>`.
`EXIST_FLEET_SECRET` (the same on every host) is every GPU box's `automation-host-api` secret and the model
gateway's key; blank, or no
offer, and callers use their own addresses with no lease. `peers.sh` sources the same lib.
