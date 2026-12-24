# Existential

**Your best brain day now accessible.**

Can't remember what you've forgotten? Change your environment to remember for you. Existential is that environment: a portable workspace with durable workflows, and an always-on AI assistant that works offline.

Take notes the way you already do. When you notice a process worth keeping, capture it once, and from then on it runs at the right time without you starting it. The more you use it, the more it does for you.

Everything else on your phone surfaces what someone else decided needs your attention. This
surfaces what you decided. What you're building is your Diagram: the plan from your best day,
followed on the rest.

```mermaid
flowchart TB
    you["You<br/>phone · laptop · your voice"]
    outside["The outside world<br/>bank email · calendars · the web"]

    subgraph house["Your house — one computer or several, one private network"]
        ex["Existential<br/>your apps · your storage<br/>your automations · the AI you choose"]
    end

    you <--> ex
    outside -. "pulled in when you ask" .-> ex

    classDef me fill:#e8f4fd,stroke:#027bcb,stroke-width:2px,color:#111
    classDef core fill:#027bcb,stroke:#014d80,stroke-width:2px,color:#fff
    classDef ext fill:#f4f4f4,stroke:#999,stroke-dasharray:4 3,color:#333
    class you me
    class ex core
    class outside ext
    style house fill:#fcfcfc,stroke:#027bcb,stroke-width:2px,color:#014d80
```

- **Written down, not remembered.** A decision is a file. It runs whether or not you remember
  making it.
- **Plain files.** Everything you build is a file you can read. Nothing is locked inside an
  app you'll move on from.
- **Yours, physically.** It runs on hardware you own. No account to lose, no subscription
  required, nobody who can lock you out.

Underneath it is a curated set of open-source apps run as one system on your own hardware, with
an AI of your choice that can act on everything in it.

## 🚀 Quick start

Prerequisites: [Docker](https://www.docker.com/get-started/) usable without sudo, on a computer
you can leave on. [Tailscale](https://tailscale.com/download) logged in on that computer is
optional: with it, Core is served over HTTPS on the computer's tailnet name; without it, on your
network over HTTP. No git? [Getting Started](https://existential.company/docs/getting-started)
clones it in a container.

```bash
git clone https://github.com/jtmckay/existential.git
cd existential

./existential.sh            # asks Core or not, and your login; prints where Core is
docker compose up -d
```

Core answers with a small model on the CPU, so everything works from the start. A smarter one
is recommended: either a hosted model (in `.env.shared`, `EXIST_MODEL_URL`, any
OpenAI-compatible `/v1` URL, with `EXIST_MODEL_KEY`; your existential controller's works too),
or a GPU in this computer (`./existential.sh run models`). Then run
`./existential.sh && docker compose up -d` again. `EXIST_MODEL_CHAT` picks the model; blank is
the first one the server lists.

`./existential.sh` renders each enabled service's templates and merges them into one
`docker-compose.yml` and one `.env` at the repo root. Always run compose from the root, never
from a service folder.

📖 **[Getting Started](https://existential.company/docs/getting-started)** for the full walkthrough.

## What Core installs

The first run builds **Core**: open the work dir, talk to an AI about it, have decree
automate it. One ordinary box, no GPU, reached over Tailscale's own HTTPS from every device you
log in, or over plain HTTP on your network without it.

| | |
|---|---|
| [code-server](https://existential.company/docs/services/code-server) | The work dir in a browser tab: editor, plus a terminal with `claude`, `opencode` and `pi` ready, and the decree skill |
| [Decree](https://existential.company/docs/decree/) | The automation daemon: machines run on a schedule, an inbox message or a call to its API |
| [ntfy](https://existential.company/docs/services/ntfy) | How an automation tells you it finished, failed or is waiting for you |
| [Search](https://existential.company/docs/ai/qmd) | qmd over the whole work dir, a tool every agent has |
| [Firecrawl](https://existential.company/docs/ai/firecrawl) | The web, searched and read, a tool every agent has |
| [Ollama](https://existential.company/docs/ai/ollama) | A small AI on the CPU, so it all works from the start. A smarter one is recommended: a hosted model, or a GPU |

Everything else is an add-on, one line away: Caddy hostnames, monitoring, Nextcloud for
capture, apps, bigger local AI, voice and the house.

## How it fits together

You work in one folder, `workspace/`: `notes/` (plain markdown, starting with
`my-first-note.md`), `.decree/` (your automations, as machines, scripts and cron files) and
`.capture/` (your agent prompts and anything else you capture, secrets redacted, once you turn capture on). code-server
opens it in a browser; start `claude` there and say what should happen, and it writes the
automation as one file for you to read, already knowing how from the decree skill in `.claude/`.
It installs it with `decree install <name>`, and decree runs what is in `.decree/`. Every morning (`you_were_here`, on by default) it writes `ai/you-were-here.md`: what is waiting on
you, what is holding steady and where you left off, pushed to your phone through ntfy. The
`look_back` plugin turns those days into what you did this week, month or year. Anything that needs a model reaches it through one OpenAI-compatible `/v1` URL,
served by ollama, llama.cpp or anything else, on this box or another one.

```mermaid
flowchart TB
    you["You<br/>browser · phone"]

    subgraph core["Core"]
        ts["Tailscale (host)<br/>real HTTPS, no reverse proxy"]
        cs["code-server<br/>editor + terminal · claude · opencode"]
        ws["workspace/<br/>notes/ · .decree/"]
        dec["decree<br/>runs workspace/.decree"]
        ntfy["ntfy<br/>tells you it finished"]
    end

    model["A model at an OpenAI-compatible /v1 URL<br/>ollama · llama.cpp · another box"]
    addons["Optional add-ons<br/>Caddy · monitoring · capture · apps · Local AI · Voice &amp; Home"]

    you --> ts
    ts --> cs
    ts --> ntfy
    cs <--> ws
    dec <--> ws
    dec --> ntfy
    cs -. "opencode" .-> model
    dec -. "workspace/.decree/lib/model.sh" .-> model
    addons -. "a line each" .-> core

    classDef me fill:#e8f4fd,stroke:#027bcb,stroke-width:2px,color:#111
    classDef hub fill:#027bcb,stroke:#014d80,stroke-width:2px,color:#fff
    classDef box fill:#f4f4f4,stroke:#999,color:#333
    classDef ext fill:#fff,stroke:#666,stroke-dasharray:4 3,color:#333
    class you me
    class ws hub
    class ts,cs,dec,ntfy box
    class model,addons ext
    style core fill:#fcfcfc,stroke:#027bcb,stroke-width:2px,color:#014d80
```

Every service is a folder. Its flag — `EXIST_IS_<CATEGORY>_<SLUG>` — is derived from the path,
so **adding a service is adding a folder**. Disabled services are skipped entirely: no
templates render, no secrets are generated, nothing lands on disk.

📖 **[How It's Built](https://existential.company/docs/how-it-works)** for the whole model.

## Optional add-ons

Everything else is an add-on: a service (`./existential.sh service on <slug>`) or a decree plugin
(`./existential.sh plugin on <name>`), and none of it is needed for Core to work.
[What It Does](https://existential.company/docs/flows/) says which to turn on for what.

### Local AI

| | |
|---|---|
| [Open WebUI](https://existential.company/docs/ai/open-web-ui) | Day-to-day chat |
| [llama.cpp](https://existential.company/docs/ai/llama) | A model server for a GPU: every model behind one `/v1` URL |
| [Strata](https://existential.company/docs/ai/strata) | Models too big for the card, spread across VRAM, RAM and SSD |
| [WhisperX](https://existential.company/docs/ai/whisperx) | Speech → text, with speaker diarization |
| [Chatterbox](https://existential.company/docs/ai/chatterbox) · [Qwen3-TTS](https://existential.company/docs/ai/qwen3-tts) | Text → speech |
| [ComfyUI](https://existential.company/docs/ai/comfyui) | Image and video generation |
| [GLiNER](https://existential.company/docs/ai/gliner) | A small CPU classifier that routes decree's decisions |
| [Playwright](https://existential.company/docs/ai/playwright) | A browser for agents |
| [AI box](https://existential.company/docs/hosting/ai-box) | A GPU computer that serves these to every other one, in turns |

### Voice & Home

| | |
|---|---|
| [Home Assistant](https://existential.company/docs/services/homeassistant) | Home automation and voice |
| [wyoming-whisper](https://existential.company/docs/ai/wyoming-whisper) · [wyoming-piper](https://existential.company/docs/ai/wyoming-piper) | What Home Assistant listens and speaks with |

### Files

| | |
|---|---|
| [Nextcloud](https://existential.company/docs/storage/nextcloud) | File sync and sharing, or a Nextcloud elsewhere that `workspace/` syncs with |
| [Collabora](https://existential.company/docs/storage/collabora) | Document editing in the browser |
| [Kiwix](https://existential.company/docs/ai/kiwix) | Wikipedia offline, read and searched in a browser |
| [Obsidian](https://existential.company/docs/services/obsidian) | The desktop app for `workspace/notes/` (not a container) |

### More apps and tools

| | |
|---|---|
| [Immich](https://existential.company/docs/services/immich) | Photos and video |
| [Health](https://existential.company/docs/services/health) | Your phone's heart rate, sleep and screen time, charted |
| [Actual Budget](https://existential.company/docs/services/actual-budget) | Budgeting |
| [Audiobookshelf](https://existential.company/docs/services/audiobookshelf) | Podcasts and audiobooks |
| [Mealie](https://existential.company/docs/services/mealie) | Recipes and meal planning |
| [Navidrome](https://existential.company/docs/services/navidrome) | Music |
| [Dashy](https://existential.company/docs/services/dashy) | A start page for everything that's on |
| [IT-Tools](https://existential.company/docs/services/it-tools) | Developer odds and ends |
| [Caddy](https://existential.company/docs/hosting/caddy) | A hostname for each add-on, `https://<slug>.<domain>` |
| [pi-hole](https://existential.company/docs/hosting/pihole) | LAN DNS and ad blocking |
| [Grafana](https://existential.company/docs/hosting/grafana) · [Loki](https://existential.company/docs/hosting/loki) · [Prometheus](https://existential.company/docs/hosting/prometheus) · [Uptime Kuma](https://existential.company/docs/hosting/uptime-kuma) | Monitoring: logs, metrics, uptime |
| [Portainer](https://existential.company/docs/hosting/portainer) | Container management |
| [Docker log rotation](https://existential.company/docs/hosting/docker) | Caps container logs on the host |

Considered and rejected alternatives, with reasons:
[Alternatives](https://existential.company/docs/graveyard/).

## What it does with all that

One page per problem, each with the lines that turn it on:

- [Pick Up the Thread](https://existential.company/docs/flows/pick-up-the-thread) — yesterday every morning, the week and the year in review, the note you already wrote
- [Everything in One Place](https://existential.company/docs/flows/one-place) — what you capture, wherever you capture it, lands in `workspace/` and is searchable
- [Tell It Once](https://existential.company/docs/flows/tell-it-once) — write "next time…", and it offers to automate it
- [Voice and Photos](https://existential.company/docs/flows/voice-and-photos) — recordings and photos become searchable text
- [Money, Photos and the House](https://existential.company/docs/flows/home) — the rest of life, on the same hardware and in the same files
- [It Looks After Itself](https://existential.company/docs/flows/looks-after-itself) — it says when something needs you, and otherwise stays quiet

📖 **[What It Does](https://existential.company/docs/flows/)**

## Docs

Two halves: the **Guide** is what it does for you, the **Technical** docs how it's built.

| | |
|---|---|
| [What It Is](https://existential.company/docs/intro) | What this is and what it does for you |
| [Getting Started](https://existential.company/docs/getting-started) | One evening of setup |
| [What It Does](https://existential.company/docs/flows/) | One problem at a time, and the lines that turn each on |
| [How It's Built](https://existential.company/docs/how-it-works) | What's actually running and how it fits |
| [Plugins](https://existential.company/docs/plugins) | Write your own automation, or reach the stack over HTTP |

## Third-party software

This project runs multiple open source projects under their respective licenses. See
[Open Source Notices](https://existential.company/docs/open-source-notices) and the
[licensing audit](https://existential.company/docs/licensing).
