---
service: services/code-server
sidebar_position: 11
---

# code-server

- Source: https://github.com/coder/code-server
- License: [MIT](https://opensource.org/licenses/MIT)
- Alternatives: Openvscode-server, JupyterLab, Gitpod

VS Code in the browser, over the workspace, from any device.

## Access

- Browser: `https://<machine>.<tailnet>.ts.net` over Tailscale (Core), or
  `https://code-server.EXIST_DOMAIN` with the Caddy add-on
- Password: `CODE_SERVER_PASSWORD` in `services/code-server/.env`

## Enable

Part of Core, so it ships on. If you turned it off:

```bash
EXIST_IS_SERVICES_CODE_SERVER=true
```

Then `./existential.sh && docker compose up -d` from the repo root.

- First boot installs code-server and five extensions: a couple of minutes, `unhealthy` until
  done. `claude`, `opencode` and `pi` are in the image.
- About 210 MB idle; 1.3 GB peak during the first install. The 2 GB limit is headroom.

## Shared workspace

It mounts `workspace/`, the same tree the `automation` daemon's agents see, so you and an agent
can edit the same files at once.

## Seeing your machines

Open any machine's `.decree/machines/<name>/graph.md` and run **Markdown: Open Preview** to see it as a diagram
([Mermaid extension](https://open-vsx.org/extension/bierner/markdown-mermaid), installed on
boot).

## AI in the terminal

The terminal has `claude`, `opencode` and `pi`. Talking to one is how you make new
automations: it writes one as a file in `.decree/plugins/` and
[installs it](../plugins/offer-and-accept.md) with `decree install <name>`. `/login` once in `claude` signs in the automations too: [Decree](../decree/decree.md#claude-for-machines).
All three reach the stack's model (`EXIST_MODEL_URL`), and Claude and opencode get search (qmd)
and the web (Firecrawl) as tools, as pi does.

**`claude`** is Claude Code. Log in once; to keep the conversation going from your phone, start
a remote-control session in tmux:

```bash
tmx -d claude claude remote-control   # starts it, unless one is already running
tmx claude                            # attach to it
```

`tmx` never starts a second copy.

**`opencode`** is pointed at the stack's chat model on every boot (`EXIST_MODEL_URL` and
`EXIST_MODEL_CHAT`). Your `~/.config/opencode/opencode.json` is merged over it.

**What the agents know about the stack.** `claude` and `opencode` both read the skills in
`workspace/.claude/skills/`: decree's own, and one for each plugin on that carries one
(`existential` for writing a machine here, `gpu-leasing` for anything on the GPU box). With
the [Search](../ai/qmd.md) add-on they can also search this site, the `existential`
collection. With [automation-webhook](../decree/automation-webhook.md) on, both get its MCP
server, `decree`: a tool per webhook endpoint, which starts that machine, and each run's
status. Claude asks before each `decree` call, since each one queues real work.

**pi** is set up on the stack's model (the `pi` plugin, on by default). **With `capture` on**
(`./existential.sh plugin on capture`), what you type into `claude` and `opencode` is captured to
`workspace/.capture/` (secrets redacted, never responses). `CODE_SERVER_CAPTURE=false` turns capture off. See
[Capture](../flows/one-place.md#everything-you-typed-to-an-ai).

**No telemetry.** code-server runs with `--disable-telemetry`, Claude Code with
`DISABLE_TELEMETRY` and `DISABLE_ERROR_REPORTING`, opencode with sharing off. Your conversation
goes to the AI provider you use, under its terms.

**`pi`** is [pi](../ai/pi.md), baked into the image and pointed at the same chat model on every
boot, with the MCP servers of every add-on that is on (qmd, Firecrawl, Playwright):

```bash
pi                                            # the TUI
pi -p "what is still open in notes/plan.md?"  # one answer
```

It is the same CLI and the same configuration (`workspace/.decree/lib/pi.sh`) decree's `agent_task`
runs. `/login` to a hosted provider if you want one too; it is kept beside the stack's own.

**Installs and logins persist** on the `code_server_data` volume: npm's global prefix,
`~/.config`, `~/.local`, `~/.cache`, Claude Code's config and pi's all live there.

A tool that keeps state elsewhere (`~/.mytool/`, `~/mytool.json`) needs one step before you log
in:

```bash
docker exec code-server mkdir -p /code-server-data/home/.mytool
docker exec code-server touch   /code-server-data/home/mytool.json
```

Anything in `/code-server-data/home/` is linked into `$HOME` on every boot.

This container mounts `workspace/`, not the repo. Edit the stack on the host.

## Notes

- Runs on the shared `existential/decree:local` image, with the same toolchain as the
  automation containers.
- `code_server_data` (installs, extensions, logins) isn't backed up; losing it means reinstalling
  and logging in again.
- One shared password, `CODE_SERVER_PASSWORD`. Its shell can read and write all of `workspace/`
  and reach every model and MCP server, so treat it as root-equivalent.
