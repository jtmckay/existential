---
sidebar_position: 2
---

import Tabs from '@theme/Tabs';
import TabItem from '@theme/TabItem';

# Getting Started

One evening of setup, then it runs.

## What you need

- A computer to leave on: Linux, or a Mac with Docker Desktop. On Windows, run everything
  inside WSL2, with the repo cloned on the Linux side (not under `/mnt/c`).
- [Docker](https://www.docker.com/get-started/), usable without sudo
  (`sudo usermod -aG docker "$USER"`, then reboot). Docker Desktop: turn on *Start Docker Desktop
  when you sign in*, so the stack starts with the computer.
- Optional, and worth it: [Tailscale](https://tailscale.com/download), logged in on that computer
  and on your phone and laptop. It gives every device a private, trusted address for the stack,
  at home or away.

## Install

**1. Get the code.** Pick **one** tab and run only its command.

<Tabs groupId="clone">
<TabItem value="git" label="You have git" default>

```bash
git clone https://github.com/jtmckay/existential.git
```

</TabItem>
<TabItem value="docker" label="No git, Docker">

```bash
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD":/w -w /w docker.io/alpine/git:v2.56.1 clone https://github.com/jtmckay/existential.git
```

</TabItem>
<TabItem value="podman" label="No git, Podman">

```bash
podman run --rm --userns keep-id -e HOME=/tmp -v "$PWD":/w -w /w docker.io/alpine/git:v2.56.1 clone https://github.com/jtmckay/existential.git
```

</TabItem>
</Tabs>

Without git, updates still work: they run in a container too.

**2. Set it up and start it**, whichever tab you used:

```bash
cd existential
./existential.sh
docker compose up -d
```

The first run asks `Set up with Core? [Y/n]`:

- **Y** (Enter): [Core](./intro.md#what-core-installs) and nothing more. It asks for a
  username (Enter keeps `admin`) and a password (Enter generates one), prints both at the end,
  and keeps them in `.env.shared`.
- **n** makes a worker: for when you have more than one computer, set up as
  [Controller and Workers](./hosting/controller-and-workers.md) describes. Not for your first.

Every answer is kept as soon as you give it, and anything the computer is missing is offered
for install with the command shown: Enter installs it and setup goes on. Every run ends with
where to open it: with Tailscale, `https://<computer>.<tailnet>.ts.net`; without,
`http://<address-with-dashes>.nip.io:42080`.

That is code-server, your workspace in a browser tab. Start `claude` in its terminal and `/login`
once; that signs in the automations too.

## Give it a smarter model (recommended)

Core comes with a small model running on this computer's processor, so every routine works
from the start, slowly and simply. A smarter one makes them all better. Either:

- **A hosted model.** In `.env.shared`, set `EXIST_MODEL_URL` (its address, ending `/v1`),
  `EXIST_MODEL_KEY` (its API key) and `EXIST_MODEL_CHAT` and `EXIST_MODEL_VISION` (its model).
  Your [controller](./hosting/controller-and-workers.md)'s address works too, and lends out a GPU
  host.
- **A GPU in this computer.** `./existential.sh run models` asks which card and picks the
  biggest model that fits.

Then `./existential.sh && docker compose up -d`. [Configuration](./configuration.md#models).

## Get notifications on your phone

Install the [ntfy](./services/ntfy.md) app and subscribe to the address the run printed. That is
how the stack reaches you: the morning digest, a routine that needs an answer, something broken.

## Use Firefox and Tampermonkey on your phone

Some of what the stack does happens on other sites, in your phone's browser: walking the week's
groceries at Target one search after another, a *Send grocery list* button in Mealie. Those are
userscripts, small scripts you install once and can read before you do. On Android, use
**Firefox** with the **Tampermonkey** add-on (*Menu → Add-ons*); Chrome on Android can't run them.
On iPhone, the **Userscripts** app, turned on for Safari.

To install one, open its link and tap *Install*. With [Dashy](./services/dashy.md#userscripts) on,
they are its *Userscripts* tiles. Which ones there are, and what each does, is on the page of the
flow that uses it, like [Dinner](./flows/home.md#shopping-for-it-at-target).

## Turn on what you want

[What It Does](./flows/index.md) is the list: each problem, and the lines that turn it on. A
few are on from the start. The two kinds of line:

```bash
./existential.sh service on whisperx     # an app; then docker compose up -d
./existential.sh plugin on news    # a routine, installed at once
```

Bare `./existential.sh service` is a picker. `service off` and `plugin off` turn one off.

## Back it up

Core ships no backups. Turn on [Backups](./flows/looks-after-itself.md#backups), or put
`workspace/` under git with a remote you choose.

## Upgrade

```bash
git pull && ./existential.sh && docker compose up -d
```

Your settings and edits are never overwritten: new settings are added to your `.env` files and
listed, and newer app versions are listed and applied if you say yes. Or have it
[update itself](./flows/looks-after-itself.md#staying-up-to-date).

## If something isn't right

- **Is everything working?** `./existential.sh test services`: every app you have on checks
  itself.
- **Tailscale couldn't serve yet:** the run says what is missing, usually *MagicDNS* and *HTTPS
  Certificates* in the [admin console](https://login.tailscale.com/admin/dns), or
  `sudo tailscale set --operator=$USER` once.
- **Apps beyond Core** have names like `https://<app>.<domain>`, which need Caddy:
  [Networking](./networking.md).
- **A GPU:** the first app that wants one asks which you have, once. Change the answer with
  `./existential.sh run models`. [Configuration](./configuration.md#gpu-vendor).
- **More than one computer:** [Controller and Workers](./hosting/controller-and-workers.md).
