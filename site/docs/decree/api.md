---
sidebar_position: 2
---

# Automation API

The automation API ([decree-go](https://github.com/jtmckay/decree-go)) turns an authenticated
HTTP POST into a message in the `automation` daemon's inbox. It is its own container,
`automation-api`, on wherever automation is. It runs no work itself and writes nothing: it
queues through the daemon's socket, and decree runs it. The host has one too, the
[host API](./host-api.md).

## Endpoints

The endpoints are `workspace/.decree/decree-go.yml`, copied once from
`workspace.example/.decree/decree-go.yml`. Each [plugin](../plugins/index.md) you have on adds its own
(`x-exist-endpoints:`) and takes them away when it goes off. Edits are picked up without a restart, and
`GET /openapi.json` lists them all, and the [Run page](#the-run-page)
(`https://automation.<domain>/`) turns that list into a form for each. Among them:

| Endpoint | Runs |
|---|---|
| `/capture` | `capture`: a line in the [capture stream](../flows/one-place.md#everything-you-typed-to-an-ai) |
| `/you-were-here` | `you_were_here`: [the digest](../flows/pick-up-the-thread.md#where-you-were-every-morning), now |
| `/look-back`, `/look-back/{period}`, `/look-back/{period}/{scope}` | `look_back`: [a look back](../flows/pick-up-the-thread.md#what-did-i-even-do-this-year) |
| `/learn` | `learn`: [a syllabus](../flows/pick-up-the-thread.md#learn-something-new) for what the body names |
| `/recipe-find`, `/meal-plan`, `/meal-plan/{start}/{days}`, `/grocery-list`, `/grocery-list/{start}/{days}` | `recipe_find`, `meal_plan`, `grocery_list`: [dinner](../flows/home.md#dinner) |
| `/nutrition`, `/nutrition/{slug}` | `nutrition`: [a dry run](../flows/home.md#nutrition-for-each-recipe) of every recipe's nutrition, or one recipe's |
| `/health/ingest` (POST, its own secret), `/health/recent`, `/health/day/{date}` (GET) | `health_ingest`: [the phone's health data](../services/health.md) in, the summaries out |
| `/notify`, `/notify/{title}`, `/notify/{priority}/{title}` | `notify`: an ntfy push, normal priority unless one is named (`min`, `low`, `default`, `high`, `urgent`) |

Every request carries `Authorization: Bearer <secret>`. The default secret is
`AUTOMATION_API_SECRET` in `services/automation/.env`.

```bash
curl -X POST https://automation.<domain>/notify/backup \
  -H "Authorization: Bearer $AUTOMATION_API_SECRET" --data-binary 'The backup finished.'
```

Containers reach it at `http://automation-api:8801`; a browser or phone needs the
[Caddy](../hosting/caddy.md) add-on for `https://automation.<domain>`.

## The Run page

`https://automation.<domain>/` (`services/automation/run.html`, which Caddy serves there, and
where every [Grafana](../hosting/grafana.md) dashboard's Run link goes) is a form for each
machine the API can start: finding a recipe, planning meals, a look back. It is built from
`/openapi.json`, so a plugin's endpoints appear there when it is on: one form per machine, under
the machine's own description (the top of its plugin file, which Caddy serves read-only at
`/about/`), with a field per path parameter (a checkbox when its pattern is `true|false`, a list when it is words, `a|b|c`, split in
two when each is `<group>-<rest>`, like comfy's `image-…` and `video-…`), and it runs the
endpoint whose parameters are the fields filled in. It asks for `AUTOMATION_API_SECRET` once
and keeps it in the browser.

## For AI agents (MCP)

Endpoints a person would ask for are MCP tools at `/mcp`, behind their own secret,
`AUTOMATION_MCP_SECRET`: one tool per endpoint that sets `mcp: true` (`/look-back/{period}` is
`look_back__period`, `/health/recent` reads the health summary), `run_status` for a run's
progress, queued or running, and what waits for you in `attention/` as resources. What another
program posts to (`/health/ingest`, the fleet's and plugins' endpoints) is not a tool: the
MCP secret would reach it past its own. [code-server](../services/code-server.md) hands it to `claude` and
`opencode` as `decree`, and [Open WebUI](../ai/open-web-ui.md#decree-from-a-chat) offers it in
a chat. No tool answers an approval: `reply_machines` is left empty.

It is on when `workspace/.decree/decree-go.yml` has an `mcp:` key. A copy made before it
shipped has none: add `mcp: {}` and restart automation and code-server. One made before
decree-go 0.6.4 lists no tools: add `mcp: true` to each `/notify` endpoint there, and
`./existential.sh plugin update` brings the plugins' endpoints with theirs.

## From a terminal

Everything it starts can also be started from code-server's terminal, over the work dir:

```bash
cd /workspace && echo | decree emit --machine you_were_here
```

## Check it

```bash
./existential.sh test automation
```

The test is read-only: for the API it probes `/healthz` and the rejection paths, and never
sends an authenticated POST.
