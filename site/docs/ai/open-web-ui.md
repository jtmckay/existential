---
service: ai/open-webui
sidebar_position: 5
---

# Open WebUI

- Source: https://github.com/open-webui/open-webui
- License: BSD-3-Clause-derived (branding restrictions apply)
- Alternatives: LibreChat
- UI: `https://open-webui.<domain>`

Chat interface for LLMs, talking straight to the stack's chat model and to [WhisperX](./whisperx.md)
for speech-to-text, with web search through [Firecrawl](./firecrawl.md).

## Enable

Not part of Core. The chat model already answers by voice (Home Assistant), from code-server's
terminal (`pi`, `opencode`), and from decree routines. Turn this on when you want a chat window in
a browser tab:

```bash
EXIST_IS_AI_OPEN_WEBUI=true
```

Then `./existential.sh && docker compose up -d` from the repo root. Admin credentials are
generated into `ai/open-webui/.env` (`OPEN_WEBUI_ADMIN_EMAIL` / `OPEN_WEBUI_ADMIN_PASSWORD`).

## Recommended Workflow

| Tool | Use for |
|---|---|
| Open WebUI | Day-to-day conversations |
| `pi` in [code-server](../services/code-server.md)'s terminal | The same model with tools: the workspace, search and reading the web |
| [decree](../decree/decree.md) routines | Work with nobody present — `agent_task` files the answer into `workspace/ai/` |

## Backend Wiring

| Container env var | Value |
|---|---|
| `OPENAI_API_BASE_URLS` | `EXIST_MODEL_URL` |
| `OPENAI_API_KEYS` | `EXIST_MODEL_KEY`, or `EXIST_FLEET_SECRET` when it is blank (`none` when both are) |
| `TOOL_SERVER_CONNECTIONS` | decree, through the automation API's MCP (`AUTOMATION_MCP_SECRET`) |
| `DEFAULT_MODEL_PARAMS` | Native tool calling, and a system prompt saying what each decree tool is for |
| `AUDIO_STT_OPENAI_API_BASE_URL` | `http://whisperx:8000/v1` |
| `WEB_SEARCH_ENGINE`, `SEARXNG_QUERY_URL` | `searxng`, [Firecrawl](./firecrawl.md)'s `http://firecrawl-searxng:8080/search` |
| `WEB_LOADER_ENGINE`, `FIRECRAWL_API_BASE_URL` | `firecrawl`, `http://firecrawl:3002`: the result pages are read through Firecrawl |

Open WebUI keeps these in its own database the first time it starts, and from then on its
database wins: a changed value reaches it only through **Admin Settings** (Connections,
External Tools, Models), not through `.env` and `docker compose up -d`.

## Decree from a chat

In a chat, **+ → Tools → decree** turns on the stack's automations as tools: one for each
endpoint of the [automation API](../decree/api.md) (`workspace/.decree/decree-go.yml`), and
`run_status`. Ask for what one does ("find a recipe for fried rice, no shrimp", "plan next
week's dinners", "make an image of a lighthouse at dusk") and the model starts it, answers with
the run id, and can tell you later how it went.

It is off in each new chat until you turn it on: Open WebUI 0.13 does not switch an MCP
server on from a model's default tools, either set for every model or attached to one.

- Only machines with an endpoint are tools. To offer another, add its endpoint to
  `decree-go.yml`, and a line for it to the system prompt in
  `ai/open-webui/docker-compose.exist.yml`.
- Coding and editing files are for `opencode` or `pi` in
  [code-server](../services/code-server.md), which have the same tools and the workspace.
- A `comfy` run saves its files in the workspace's `ai/comfy/`: open them in code-server. A
  picture attached to the chat can be its starting image: the model passes the attachment's file
  id, and the run copies the file from Open WebUI's uploads (mounted read-only in `automation`)
  into ComfyUI. A workspace file works too, by its path, `/workspace/notes/…`.
- The system prompt shipped in `ai/open-webui/docker-compose.exist.yml` changed after first
  boot reaches a running Open WebUI only through **Admin Settings → Models** (the default
  model's system prompt).
- The automation API's MCP needs `mcp: {}` in `decree-go.yml`. A copy made before it shipped
  has none: add it and restart `automation-api`. An endpoint is a tool only with `mcp: true`
  ([MCP](../decree/api.md#for-ai-agents-mcp)).

## Search the web

In a chat, **+ → Web Search** gives the model two tools: a search, which asks
[Firecrawl](./firecrawl.md)'s SearXNG (Google, Bing, Yahoo and DuckDuckGo) and answers the top
five results' titles, links and snippets, and a page reader, which reads a page the model
picks through Firecrawl. The model decides when to search, so ask for something it cannot know
("search the web for…"). It shows no images. It needs Firecrawl on here
(`EXIST_IS_AI_FIRECRAWL`); with Firecrawl off, web search answers with an error.

An install that booted before this shipped turns it on in **Admin Settings → Web Search**:
engine `searxng`, query URL `http://firecrawl-searxng:8080/search`, result count `5`, and web
loader `firecrawl` with base URL `http://firecrawl:3002` and timeout `30`.

## Admin Account

Set on first boot via `ai/open-webui/.env`:

```
OPEN_WEBUI_ADMIN_NAME
OPEN_WEBUI_ADMIN_EMAIL
OPEN_WEBUI_ADMIN_PASSWORD
```

These default to `EXIST_USERNAME` / `EXIST_EMAIL` / `EXIST_PASSWORD` from the root `.env.shared`.

## Debugging

```bash
docker compose logs open-webui
```
