---
sidebar_position: 4
---

# Open Source Notices

This service is built from open-source software. This page provides attribution to those
projects and, where their licenses require it (notably the GNU **AGPL**, **MPL-2.0**, and
**SSPL**), the offer of **Corresponding Source**. It is the canonical notices page to link
from a hosted product's footer, Terms of Service, or "About" screen.

For the commercial-risk view of these same licenses, see the
[Licensing & Host-for-Profit Audit](./licensing.md).

## How this software is run

- **Unmodified upstream software.** Every component runs unmodified application source. We
  do not fork or patch it. Nearly every component also runs from its official upstream
  container image. The exceptions are code-server, qmd, GLiNER and Qwen3-TTS, each installed
  unmodified from its own release into an image this stack builds (its `Dockerfile` is in the
  repository): the software offered as source below is identical either way.
- **Versions are pinned and public.** The exact image tag of every component is recorded in
  that service's `docker-compose.yml` in the public source repository:
  **https://github.com/jtmckay/existential**
- **Our configuration is public too.** Deployment configuration, templates, and any
  automation live in that same public repository, so the complete source needed to build and
  run this stack is openly available.

## Offer of Corresponding Source (AGPL / MPL / SSPL)

For every component under a network-copyleft license, the **Corresponding Source of the
exact version operated here** is the upstream project listed below, at the image tag pinned
in our public repository. Because these components are run **unmodified**, the upstream
source *is* the Corresponding Source.

If you would like the source on physical media or cannot access the links below, send a
written request and we will provide it: **[insert contact email]**.

### Network-copyleft components (source offered)

| Component | License | Source |
|---|---|---|
| Nextcloud | AGPL-3.0 | https://github.com/nextcloud/server |
| Immich | AGPL-3.0 | https://github.com/immich-app/immich |
| Mealie | AGPL-3.0 | https://github.com/mealie-recipes/mealie |
| Grafana | AGPL-3.0 | https://github.com/grafana/grafana |
| Loki | AGPL-3.0 | https://github.com/grafana/loki |
| Alloy | Apache-2.0 | https://github.com/grafana/alloy |
| Collabora Online (CODE) | MPL-2.0 | https://github.com/CollaboraOnline/online |
| Redis (`redis:8.12.2-alpine3.23`) | AGPLv3 *(option selected)* | https://github.com/redis/redis |
| Firecrawl | AGPL-3.0 | https://github.com/firecrawl/firecrawl |
| SearXNG (via Firecrawl) | AGPL-3.0 | https://github.com/searxng/searxng |
| RabbitMQ (via Firecrawl) | MPL-2.0 | https://github.com/rabbitmq/rabbitmq-server |
| Proxmox VE (host hypervisor) | AGPL-3.0 | https://git.proxmox.com |

## Permissive components (attribution)

Provided under permissive licenses (MIT, Apache-2.0, BSD, zlib, GPL, PostgreSQL). No source
offer is required; attribution is given here.

| Component | License | Source |
|---|---|---|
| Actual Budget | MIT | https://github.com/actualbudget/actual |
| Audiobookshelf | GPL-3.0 | https://github.com/advplyr/audiobookshelf |
| Dashy | MIT | https://github.com/Lissy93/dashy |
| Home Assistant | Apache-2.0 | https://github.com/home-assistant/core |
| IT-Tools | GPL-3.0 | https://github.com/CorentinTh/it-tools |
| Kiwix (kiwix-serve) | GPL-3.0 | https://github.com/kiwix/kiwix-tools |
| Navidrome | GPL-3.0 | https://github.com/navidrome/navidrome |
| Ntfy | Apache-2.0 / GPL-2.0 | https://github.com/binwiederhier/ntfy |
| Chatterbox TTS | MIT | https://github.com/devnen/Chatterbox-TTS-Server |
| ComfyUI | GPL-3.0 | https://github.com/comfyanonymous/ComfyUI |
| pi (coding agent) | MIT | https://github.com/earendil-works/pi |
| qmd | MIT | https://github.com/tobi/qmd |
| GLiNER2 | Apache-2.0 | https://github.com/fastino-ai/GLiNER2 |
| Qwen3-TTS | Apache-2.0 | https://github.com/QwenLM/Qwen3-TTS |
| llama.cpp | MIT | https://github.com/ggml-org/llama.cpp |
| Playwright MCP | Apache-2.0 | https://github.com/microsoft/playwright-mcp |
| Ollama | MIT | https://github.com/ollama/ollama |
| Strata | MIT | https://github.com/Niko1221/Strata |
| WhisperX (whisperX-FastAPI) | MIT | https://github.com/pavelzbornik/whisperX-FastAPI |
| wyoming-piper | MIT | https://github.com/rhasspy/wyoming-piper |
| wyoming-whisper (wyoming-faster-whisper) | MIT | https://github.com/rhasspy/wyoming-faster-whisper |
| code-server | MIT | https://github.com/coder/code-server |
| Open WebUI | BSD-3 + branding clause | https://github.com/open-webui/open-webui |
| Caddy | Apache-2.0 | https://github.com/caddyserver/caddy |
| Docker Engine / Moby | Apache-2.0 | https://github.com/moby/moby |
| Pi-hole | EUPL-1.2 | https://github.com/pi-hole/pi-hole |
| Portainer CE | zlib | https://github.com/portainer/portainer |
| Prometheus | Apache-2.0 | https://github.com/prometheus/prometheus |
| Uptime Kuma | MIT | https://github.com/louislam/uptime-kuma |
| PostgreSQL | PostgreSQL License | https://github.com/postgres/postgres |
| MariaDB | GPL-2.0 | https://github.com/MariaDB/server |
| Valkey | BSD-3 | https://github.com/valkey-io/valkey |

## Branding & trademarks

- **Open WebUI** branding is retained intact, as required by its license for deployments
  exceeding fifty users.
- **Obsidian** is proprietary software and the one deliberate exception in this stack (see
  [Obsidian](./services/obsidian.md)). It is free to use without limits, for personal and
  commercial use alike — free, but not open source, so no source offer applies to it. The
  Obsidian name, logo and app icon are trademarks of Dynalist Inc.; they are used here for
  identification only, and the Obsidian logo and app icon are not used as brand assets of
  this project.
- **Nextcloud**, **Immich**, and all other product names and logos are trademarks of their
  respective owners and are used here for identification only. No affiliation or
  endorsement is implied.

## Per-component detail

Each service's own documentation page carries its individual `Source` and `License` line —
see the [AI](./ai/index.md), [Services](./services/index.md), [Storage](./storage/index.md), and
[Hosting](./hosting/index.md) sections.
