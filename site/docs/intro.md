---
sidebar_position: 1
slug: /intro
---

# What It Is

:::info[Start here]
What it is and what it does for you. Then [What It Does](./flows/index.md), one problem at a
time.
:::

**Your best brain day now accessible.**

Can't remember what you've forgotten? Change your environment to remember for you. Existential is that environment: a portable workspace with durable workflows, and an always-on AI assistant that works offline.

Take notes the way you already do. When you notice a process worth keeping, capture it once, and from then on it runs at the right time without you starting it. The more you use it, the more it does for you.

Everything else on your phone surfaces what someone else decided needs your attention. This
surfaces what you decided. What you're building is your Diagram: the plan from your best day,
followed on the rest.

Underneath is a curated set of open-source apps (notes, photos, money, files, monitoring, home
automation) run as one system. Turn on what you want and it comes up wired together.

## What you get

- **Decisions run themselves.** A decision is a file, and it runs whether or not you remember it.
- **Plain files.** Everything you build is readable without Existential.
- **Your hardware.** No account, no subscription.

## What it looks like from outside

```mermaid
flowchart TB
    you["<b>You</b><br/><i>phone · laptop · your voice</i>"]
    outside["<b>The outside world</b><br/><i>bank email · calendars · the web</i>"]

    subgraph house["Your house — one computer or several, one private network"]
        ex["<b>Existential</b><br/>your apps · your storage<br/>your automations · the AI you choose"]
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

- **One system**, not twenty app addresses.
- **Nothing leaves** but what goes to the AI you chose, and what a routine you turned on sends.
- **Everything inside is plain files** on your disks.

## The AI

Everything reaches the same model:

| You want to… | You get… |
|---|---|
| **Ask for something out loud** | A conversation, anywhere in the house, in a voice you chose |
| **Hand off a piece of work** | An agent that reads your notes and the web and files the answer back in your workspace |
| **Not do a chore again** | A routine that runs on a trigger and only speaks up when it matters |

All three use one OpenAI-compatible URL. Point it at a bigger model and all three change.
Which projects provide each piece: [How It's Built](./how-it-works.md).

## What Core installs

The first `./existential.sh` builds **Core**. No GPU. Tailscale gives it HTTPS on every device
you log in; without it, it is on your network over HTTP.

| | |
|---|---|
| [code-server](./services/code-server.md) | Your work dir, `workspace/`, in a browser tab: editor, plus a terminal with `claude`, `opencode` and `pi` ready, and the decree skill |
| [Decree](./decree/decree.md) | Runs the automations in `workspace/.decree/` on a schedule, an inbox message or a call to its [API](./decree/api.md) |
| [ntfy](./services/ntfy.md) | How an automation tells you it finished, failed or is waiting for you |
| [Search](./ai/qmd.md) | qmd over the whole work dir, a tool every agent has |
| [Firecrawl](./ai/firecrawl.md) | The web, searched and read, a tool every agent has |
| [Ollama](./ai/ollama.md) | A small AI on the CPU, so it all works from the start. A smarter one is recommended: [a hosted model, or a GPU](./configuration.md#models) |

Everything else is off until you turn it on: [What It Does](./flows/index.md).

## Try it

Prerequisites: [Docker](https://www.docker.com/get-started/) usable without sudo and a computer
to host it. [Tailscale](https://tailscale.com/download) is optional: it gives Core HTTPS.

```bash
git clone https://github.com/jtmckay/existential.git
cd existential

./existential.sh            # asks Core or not, and your login; prints where Core is
docker compose up -d
```

It works with Core's small model from the start; a smarter one is the recommended next step.

Full walkthrough in [Getting Started](./getting-started.md).
