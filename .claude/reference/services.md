# Services: lifecycle, privileges, coupling

## Core vs complementary

A service is **core** if something reaches it by bare container name over the `exist` bridge.
It is **complementary** if it is reached over a URL/protocol you could point anywhere (rclone
remote, S3 endpoint, DNS), or if nothing in the stack talks to it at all.

Complementary today: **NAS** (nextcloud, collabora — the core reaches these via rclone
remotes and their HTTP APIs), **immich** (nothing references it), **homeassistant** (nothing
references it either, and it is often bound to the host with the USB radios plugged in),
**pihole** (LAN DNS), **monitoring** (grafana/loki/prometheus/uptime-kuma
— they scrape, nothing depends on them).

A Caddy block and a Dashy tile do **not** make a service core — those are ingress and
navigation, and every complementary service has them. The test is a bare container name in
another service's config or env.

They all still join `exist` by default, which is fine on one host. The rule is about *not adding
new coupling*: **never introduce a bare-container-name dependency from the core stack into a
complementary service.** Reach it by configurable endpoint so it can move to another host —
the recommended shape is three stacks (NAS / core / standalone immich + pihole). When adding a
service, decide which side it is on and wire it accordingly.

## Lifecycle scripts

```
./existential.sh run:
  1. templates.sh     Render *.exist.* → live files
  2. exist.initial.sh Pre-startup, idempotent, every run. No sentinels — check state, skip if done.
docker compose up -d  (user runs)
  3. entrypoint.sh    Inside the container, before the service starts. Trues up config it owns.
  4. decree daemon    At start, runs each plugin's order files that have not run (decree's
                       `decree_order` plugin), in order, each waiting on its service (the automation daemon only)
On demand:
  exist.<action>.sh   ./existential.sh run <slug> <action> — interactive/manual, documented on the service's docs page
  exist.test.sh       ./existential.sh run <slug> test — read-only validation
```

| Script | Write when… |
|---|---|
| `exist.initial.sh` | Files/dirs/system config needed before container start. Idempotent. |
| `entrypoint.sh` | Config the service owns, seeds at first boot, and re-reads only at startup — see below. |
| image entrypoint hook | Setup that must run *inside* the container, at a moment only the image knows. |
| order file (a plugin's `order:`) | Post-startup setup (API calls, user creation, seeds). Runs once, and again if edited. |
| `exist.<action>.sh` | Interactive on-demand ops a user triggers. Document on the service's docs page, or on the Guide page (`site/docs/flows/`) that turns it on. |
| `exist.test.sh` | Every service with a container ships one. Also what triage and the order-file gate run. See `testing.md`. The one host-config folder (`hosting/docker-daemon`) has no container, no `EXIST_IS_*` flag and no test. |

**Entrypoint true-up.** A wrapper set as the service's `entrypoint:`, which does its work and
then `exec`s the image's real entrypoint. Reach for this when a setting is *derived from
`.env.shared`* but lives inside the service's own datastore, and all three of these hold:

1. the file does not exist until the service's own first boot, so a pre-startup host script has
   nothing to edit;
2. the service rewrites it on shutdown, so an edit made while it runs is discarded;
3. it is the only copy the service actually reads.

Together those close every other window — which is the whole argument for the entrypoint: it is
the one moment the file exists and nothing is holding it.

Without it the setting silently freezes at whatever the first boot saw, while the rest of the
stack follows `.env.shared` immediately (caddy reads `{$CADDY_DOMAIN}` at runtime; `dashy-conf.yml`
is `_ALWAYS_RENDER`). That asymmetry is the bug: `EXIST_DOMAIN`
becomes a one-way door and nothing says so.

In the stack today:

| Service | What it trues up | Why nothing else could |
|---|---|---|
| `services/homeassistant` | `.storage/http` — `use_x_forwarded_for`, `trusted_proxies` | HA serves `data.stable` only. It stages `configuration.yaml` into `data.pending` as `not_promoted` and never promotes it, not even across a restart, so proxied requests 400 forever. Restarts itself once when the file did not exist yet. |
| `nas/nextcloud` | `trusted_domains`, `overwrite*`, `trusted_proxies`; the `/workspace` Local mount and `allow_local_remote_servers` (via `before-starting` hooks) | The installer reads them once and then ignores the environment; `occ` exists only inside the container. |
| `services/ntfy` | the publishing user and its ACL | `ntfy user add` needs the auth DB the server creates on first boot. |
| `hosting/uptime-kuma` | the first admin account, only while none exists, and with it an ntfy notification (topic `host`) and the monitors `exist.initial.sh` lists | Only the running server can make it: it keeps `needSetup` in memory, so a row written into `kuma.db` would leave the setup page up. Sent over its own `setup` socket.io call. |

Rules. Keep the true-up **idempotent and quiet** — converge, then say nothing, so a normal start
is silent (nextcloud's hook logs only what changed). **`exec` the real entrypoint** so the image's
init keeps PID 1. If a restart is genuinely needed, **bound it**: gate it on a condition the
restart itself resolves, or it becomes a crash loop. And leave a deliberate choice alone — reconcile
only while the value still looks like something existential set (`pi_configure` rewrites only its
own provider and servers), so pointing a service at Anthropic or an external host is respected.

**Entrypoint hooks.** Some images run scripts from a directory at defined points in their own
startup — nextcloud's `/docker-entrypoint-hooks.d/{pre-installation,post-installation,
before-starting}`, postgres' `/docker-entrypoint-initdb.d`. Reach for one when the work needs a
tool that only exists inside the container (`occ`, `psql`) *and* a moment only the image can
identify ("every start, once installed"). A decree migration cannot do this: no decree daemon has a docker
socket, so a migration can only reach a service over the network.

Mount the hook directory specifically, not its parent, so the image's other hook folders survive:

```yaml
    volumes:
      - ./hooks/before-starting:/docker-entrypoint-hooks.d/before-starting:ro,z
```

Two rules. The scripts need the **exec bit** (`755`) — nextcloud's runner skips any that lack it,
silently. And they must **exit 0 on every path**: a hook that fails can abort the install it was
meant to finish. Guard the body and log a warning instead. See
`nas/nextcloud/hooks/before-starting/02-workspace.sh`.

Scripts self-elevate into `existential-adhoc` when they need its tooling (`if [[ -z
"$IN_CONTAINER" ]]; then exec docker compose run …`). Init order (`run_initials`):
`hosting → nas → ai → services → automation`.

## Container user & privileges

Least privilege is the default. An app container runs as the **host** user
(`user: "${EXIST_PUID:-1000}:${EXIST_PGID:-1000}"`), so bind-mount files stay deletable without
root **unless it structurally needs root** — in which case say why in a comment next to the
omission (see open-webui's note). **Never hardcode the literal `1000:1000`** — always the
`${EXIST_PUID:-1000}:${EXIST_PGID:-1000}` form (enforced by `validate conventions`).
`EXIST_PUID`/`EXIST_PGID` are auto-detected from the host (`id -u`/`id -g`) by `existential.sh`'s
`_ensure_host_ids`, written into `.env.shared`, and default to `1000` when absent — so the stack
works for a user who isn't `1000:1000` (LDAP, a second account, a server) without any config.

**Pick the right mechanism, not always `user:`:** images with an s6/`PUID`-style init (it starts
as root then drops) break under `user:` — set their `PUID`/`PGID` (or `UID`/`GID`,
…) **env** to `${EXIST_PUID:-1000}`/`${EXIST_PGID:-1000}` instead (none ships one today). Use plain `user:` only for images that tolerate an arbitrary uid — and
check the image really does drop: open-webui *looks* like this case and is not one (it is built
`USER 0:0` with a root-owned `/app` and never drops), so it stays root with a comment saying so.

**An image with its own baked non-root `USER` cannot read the service's rendered config.**
`src/templates.sh` writes every rendered file `0600`, owned by `EXIST_PUID`, on the assumption
that a container is either that uid or root. An image with its own `USER` cannot read that file,
and the failure is silent in the worst way: one `Permission denied` line at boot, upstream
defaults, and a green `/health` while every real call fails. The fix is that service's own
`exist.initial.sh` widening that one file (templates.sh names this escape hatch), plus a mode
assertion in its `exist.test.sh` so a re-render cannot undo it unnoticed. If you add a service
whose image has its own `USER`, check what it can read before trusting a green healthcheck.

A port-80 image whose entrypoint supports a non-root start should get one rather than root:
nextcloud runs as `EXIST_PUID` with `sysctls: [net.ipv4.ip_unprivileged_port_start=0]` (scoped
to its own network namespace), because it shares `workspace` with code-server and
decree and every writer has to be the same uid.

Root is expected for: privileged-port binders that can't take a cap (use `cap_add` over
`privileged: true` when possible — Caddy uses `cap_add: [NET_BIND_SERVICE]`; the only blanket
`privileged: true` in the repo lives in an `x-exist-gpu.amd` block, see *GPU vendor wiring*
below), pihole (NET_ADMIN),
portainer (docker.sock), GPU/supervisor images (ollama, comfyui), multi-process app images
managed by an internal supervisor, and images caching into
`/root` (whisperx — it is built with no `USER`, sets no `HF_HOME`, and so writes its
HuggingFace and torch model caches to `/root/.cache`, which is the volume it mounts).

## Telemetry ships off

Existential collects nothing and phones nothing home, and that holds for every upstream service
too. A new service ships with its telemetry, usage reporting, analytics and error reporting
**off**, using the upstream project's own setting (env var, flag or config key, with a one-line
comment saying what it sent). Check the image, not just the docs: a bundled library can report
on its own (pyannote inside whisperx). An update check that only downloads a version number may
stay; anything that sends usage, identifiers or content goes. No proxy or firewall rule stands
in for a missing setting: if upstream has none, the service's docs page says so in one line.
An AI provider the user configures is their choice and stays untouched.
`src/test/unit/test-no-phone-home.sh` asserts each setting.

## GPU vendor wiring

Templates declare the **nvidia** device reservation and nothing else. That is correct for the
majority of hosts, and `src/generate-compose.ts` rewrites it for everyone else from
`EXIST_GPU_VENDOR` (asked by `src/lib/models.sh` when the first GPU service is enabled — `src/utils/gpu-vendor.sh`):

| vendor   | what the generator does                                                        |
|----------|--------------------------------------------------------------------------------|
| `nvidia` | nothing, beyond dropping the `x-exist-gpu` key                                  |
| `amd`    | strips the nvidia reservation, merges `x-exist-gpu.amd`                         |
| `none`   | strips the nvidia reservation, merges `x-exist-gpu.none`; `EXIST_VRAM_GB` is 0  |
| `external` | strips the nvidia reservation, merges `x-exist-gpu.external`; ollama lives on another host |

The strip is not tidiness. Docker refuses to create a container whose device driver it cannot
satisfy (`could not select device driver … with capabilities: [[gpu]]`), and compose fails the
whole `up` — so one nvidia reservation on an AMD or CPU-only host takes down every other service
in the stack with it. A blank `EXIST_GPU_VENDOR` falls back to the older `EXIST_VRAM_GB == 0`
signal, so installs predating the question keep generating exactly what they did before.

When **both** are blank nothing has ever been answered — that is the shipped default, i.e. a
render that never reached the first-run question (a fresh clone, CI, the e2e harness) — and it resolves to
`none`, not nvidia. It has to: otherwise a fresh clone on an AMD or CPU host gets a reservation
docker cannot satisfy and loses the entire `up`. Guessing wrong the safe way costs an nvidia
host acceleration until it answers the question; the other way costs everyone else a stack that
will not start.

**What only rootless podman needs** goes in the same kind of block, `x-exist-engine.rootless-podman`,
applied when `existential.sh` finds rootless podman (`ROOTLESS_PODMAN`): automation-host-api's
`userns_mode: keep-id`, without which its `user:` is a sub-uid that cannot read `.decree`. Opt-in per
service: a blanket keep-id would change who owns the files of volumes that already exist.

**What a service is on an AI box** (`EXIST_IS_AI_AI_BOX=true`) goes in `x-exist-ai-box.on`: the
services `lease_gpu` starts for a lease and stops after (qwen3-tts, strata, whisperx) get
`profiles: [lease]`, so `up -d` never starts one behind a lease, and `exist.watch=false`, so
`report_host` doesn't count it gone. Naming one with its profile starts it (`docker compose --profile lease up -d qwen3-tts`: podman-compose ignores a profiled service named without it), and
`./existential.sh` pulls and builds with `--profile lease`, so their images stay current.

**Vendor config lives with the service**, as an `x-exist-gpu.<vendor>` block in its
`docker-compose.exist.yml` — never as a table of container names in the generator, which would
mean editing two places to add a GPU service:

```yaml
    x-exist-gpu:
      amd:
        privileged: true
        environment:
          OLLAMA_VULKAN: "1"
```

The merge is one level deep and last-wins, except `environment`, which is *merged* so a block can
set one variable without restating the rest (list form `- KEY=value` is normalised to map form
first, so either style in the template works). The key itself never reaches the output.

`privileged: true` inside an `x-exist-gpu.amd` block is the **one sanctioned use** of privileged
in this repo: it is how Vulkan reaches `/dev/dri`, and living in the overlay means it can only
ever apply on a host that answered *AMD*. Never put it in the service body.

Two things worth stating plainly when you add a block: a stripped reservation only makes a
container **start**, it does not make a CUDA-only workload work (whisperx pins `DEVICE: cpu` for
both non-nvidia vendors because CTranslate2 has no ROCm backend — without it the container starts
and then dies on the first request), and an `x-exist-gpu.<vendor>: {}` is a legitimate way to
record "considered, nothing to do" rather than leaving the case looking forgotten.

`automation-host` runs as the host user like everything else — the volume data it tars is
host-owned by the `volumes/` convention, so it needs no extra privilege. **DB/cache
images** (postgres, mariadb, mongo, redis) also run as the host user, but the data volume must be
owned by that uid first — pinning `user:` on a dir already initialized under the image's old
service uid breaks startup until the volume is `chown`-ed. Never use `user: "0:0"`.

## Decree image & daemons

The decree image is built **once** from `services/automation/Dockerfile` by
`existential-adhoc`, tagged `localhost/existential/decree:local`; both `automation` and `automation-host`
reference it via `image:` (not rebuild). `automation-host` runs from the checkout, mounted at the
path it has on the host (`${EXIST_REPO_DIR}`, which `generate-compose.ts` fills in), so a path it
hands the host's engine means the same there; `automation` runs from `/workspace`, as code-server
does. The image carries the engine clients (podman-remote and podman-compose, the docker CLI and its
compose plugin); the entrypoint puts the one whose socket is mounted first on `PATH`. The
entrypoint adds the passwd entry for `EXIST_PUID` and `exec`s `decree daemon`, which runs
migrations, the inbox and cron itself, under compose's `init: true` (podman-init reaps the
zombies a step leaves, which decree as PID 1 never did). Baked healthcheck: a process named `decree`
(`grep -qsx decree /proc/[0-9]*/comm`); `podman build` keeps it only as `BUILDAH_FORMAT=docker`.
Adhoc disables the healthcheck. What a machine is and how the two projects are laid out:
`decree.md`.

**There are at most two daemons, and services do not get their own.** Both are in one folder,
`services/automation` (`EXIST_IS_SERVICES_AUTOMATION`, Core everywhere and not in `service`'s
picker: decree is the glue), beside its two decree-go APIs. `automation` and `automation-api` are
Core; `automation-host` and `automation-host-api` are off by default, each under a flag of its
own (`EXIST_IS_SERVICES_AUTOMATION_HOST`, `..._HOST_API`): `generate-compose.ts` has a container
whose `<category>/<name>` is a flag follow that flag, and the rest follow the folder's, which is
on when any of them is. Each daemon is its own decree project:

- **`automation`** mounts the workspace at `/workspace` and runs there; its `.decree` is
  the user's project, so cron files, inbox messages and handlers written there run on the
  next tick. `services/automation/exist.initial.sh` installs the defaults into a new project
  once (`src/plugins.sh seed`), and never touches an installed plugin; everything else is
  `./existential.sh plugin on|off|update` (`.claude/reference/decree.md`). `lib/` is each
  installed plugin's `x-exist-lib`;
  `/secrets` (`services/automation/secrets/`) is mounted from the repo so nothing secret is
  ever written under `workspace/`; `.decree/.env` is the workspace's own, config only. With `FILE_HANDLERS=1` the entrypoint
  writes the decree skill a `decree init` writes to `workspace/.claude/skills/decree/`
  (the `existential` skill beside it is the `skill` plugin's `x-exist-skills`, written by `plugin on`),
  whenever the image's decree version or those notes change (stamped in `/data`). With
  `FILE_HANDLERS=1` it keeps `services/automation/file-handlers.ts` running (plain `node`, not
  `tsx`: it never exits, and tsx holds a second node beside it), which watches `/workspace`
  and emits the machines `handlers.yml` and the installed plugins' `x-exist-handlers` name; it
  and `attention-notify.sh` are the image's, in `/usr/local/lib/exist/`. A new workspace is `workspace.example/`, copied in by `exist.initial.sh` once, while there is neither a
  `workspace/README.md` nor a `workspace/.decree/decree-go.yml`: `README.md`, `notes/my-first-note.md`, `AGENTS.md` (every agent stays in the
  workspace; how the daemon runs), `CLAUDE.md` (`@AGENTS.md`) and `.decree/`'s `.gitignore`,
  `handlers.yml` and `decree-go.yml`. From then on each is the person's.
  `workspace/notes/` is mounted read-only over `/workspace`, so nothing it runs, Claude in
  `auto` mode included, changes a note; machines write under `workspace/ai/`.
- **`automation-host`** runs the repo's own `.decree`: every installed host plugin. It mounts
  the checkout read-write (`pull_existential` pulls it) and the host engine's socket
  (`x-exist-engine`: podman's under rootless podman, docker's, with its group, elsewhere), so it
  can do what the engine's socket can: your user's with rootless podman, root's with docker.
  So it shares nothing `automation` can write: not `decree_data` (its `/data` and `HOME` are
  `decree_host_data`), not `secrets/` (its `/secrets` is `secrets-host/`, read-only, where
  `run rclone` and `notes_pull`'s key go), not Claude's config. What it reads of
  `automation`'s (the workspace, `volumes/`) it copies, never runs. It reaches the host's ports at
  `host.docker.internal` (`EXIST_HOST_ADDRESS`, which plugins swap for `localhost`), sees the
  host's `/` read-only at `/host` (`EXIST_HOST_ROOT`), and is named for the host (`hostname:`).

| | `automation` | `automation-host` |
|---|---|---|
| Runs | routing, notes, file handlers, agent_task, **every order file** | the backups, `notify`, `prune`, **`triage`**, `notes_pull`, `workspace_sync`, `pull_existential`, `report_host`, `check_versions`, `lease_gpu`, `fleet_registry` (each opt-in) |
| Sees | `/workspace` read-write but `notes/` read-only, `decree_data`, Open WebUI's uploads (a chat's attachments) read-only at `/openwebui/uploads` | **the checkout** read-write and at `/repo` read-only, `volumes/` read-write, `/workspace` read-write, `secrets-host/` at `/secrets` read-only, `/host` read-only, the engine's socket, `decree_host_data` |
| Credentials | enumerated, only the keys its scripts use | the **master `.env`** via `env_file` |
| Model access | the role's OpenAI-compatible `/v1` URL (`lib/model.sh`), and pi on it with tools (`lib/pi.sh`) | none — nothing here reasons |

**Why `triage` is on the host side.** It reads the whole repo — every service's
`exist.test.sh` plus `.env.shared` — and the credentials those tests authenticate with. That is
the same bulk read access backups need, and it is the *only* thing that ever wanted `/repo`
mounted, so the mount followed it. Putting it in `automation` meant the container that runs
agent_task held the master `.env`, `.env.shared` and
`hosting/caddy/certs/internal-ca-key.pem` — the key that signs every `*.<domain>` cert. What a
prompt injection can read is what that container can read, so it now reads the workspace,
which holds no secrets.

Triage still qualifies for this daemon on its own terms: it observes and reports. No reasoning,
no routing, no AI call. It emits one `notify` message, and `notify` runs here too.

The one thing to know if you touch it: triage sets `EXIST_TEST_LIVENESS_ONLY=false` for each
test it runs, because this daemon sets it `true` for everything else's cheaper probes. Triage
wants the **full** check, Caddy routing included — a broken reverse proxy is much of what it
exists to catch. See `testing.md`.

The split is the whole design. Backups need every volume and every DB credential; nothing else
does, and the container that runs an agent with terminal access must not have them. So
`automation` gets breadth of *reach* (it talks to services over the bridge, which needs no volume
at all) and `automation-host` gets breadth of *data* and the host, and neither gets both.

This replaced a `<slug>-decree` sidecar per backup-eligible service. Those isolated each service
to its own volumes and creds, which was stricter — the trade was deliberate: ten sidecars meant a
`decree/` subdir, a `cron.example/`, five gitignored runtime dirs and ~30 lines of hand-maintained
volume and credential YAML **per service**, against a repo whose whole claim is that adding a
service is adding a folder. Now a new service's backup is one line in a backup plugin's cron files
(`workspace.example/.decree/plugins/volume_backup.md`, `db_backup.md`, `sqlite_backup.md`), which list every
service they know and skip one that is off here, because `volumes/` is mounted wholesale and its
dir appears there the moment `generate-compose.ts` creates it. **Do not add a new `*-decree` sidecar.**

**Order-file ordering.** There is no gate. An order file for a service runs a machine that starts
with a `wait_for_<service>` state (`script: { name: wait_for_<service>, timeout: 10m }`) that
polls until the service answers, so a slow starter holds back only what comes after it, in
order. An order file that fails stops the ones after it until `decree retry <id>` (or the next
daemon start). Add an order file for a new service and you add its `wait_for_*` script.

**The two APIs are decree-go containers** (its release image, pinned on `DECREE_TAG`'s minor),
each in front of one project, mounted read-only: `automation-api` the workspace's, and
`automation-host-api` the repo's own `.decree` (`automation-host`'s, on the host's `:8801` behind
the fleet secret). Each queues through its project's daemon socket, `.decree/daemon.sock`, and
writes nothing itself. Each endpoint in `workspace/.decree/decree-go.yml` (seeded from
`automation/`) turns an authenticated POST into a message for one fixed machine; edits load
without a restart, and `GET /openapi.json` lists them. Its keys start `DECREE_GO_`, which decree
strips before any script runs, so no script sees its secrets. Caddy serves it at
`automation.<domain>`, with the Run page (`services/automation/run.html`) at `/`. The container's
healthcheck is the decree daemon running and `decree-go -healthcheck`.

## Long-running processes outside compose: tmux

Anything started outside a compose service (an agent's `claude remote-control`, a host-run
model server, a GPU job decree starts and stops) runs in a **named tmux session**, so "is it
already running?" has one answer, `tmux has-session -t =<name>`, and a person can always
re-attach to see it. No pidfiles, no `nohup`, no bare `&`. Use `tmx`, whose one copy
is `services/automation/tmx.sh`, which the decree image installs as `/etc/profile.d/tmx.sh`,
so every login shell in it (code-server's terminal included) has `tmx`; on the host, source it
from your `~/.bashrc`.

`tmx -d <name> <cmd>` starts it detached only if `<name>` isn't running (idempotent, so safe
in an entrypoint or a decree script). `tmx <name> [cmd]` attaches, creating it if needed. The
`=` makes the name an exact match, so `claude` never matches `claude-2`. Stopping is
`tmux kill-session -t =<name>`.
