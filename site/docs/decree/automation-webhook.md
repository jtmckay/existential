---
service: services/automation-webhook
sidebar_position: 2
---

# Automation Webhook

`automation-webhook` ([decree-go](https://github.com/jtmckay/decree-go)) turns an
authenticated HTTP POST into a message in the `automation` daemon's inbox. It runs no work
itself and writes nothing: it queues through the daemon's socket, and decree runs it.

It is an add-on, not part of Core: `EXIST_IS_SERVICES_AUTOMATION_WEBHOOK=true` (`./existential.sh service on automation-webhook`).

```bash
EXIST_IS_SERVICES_AUTOMATION_WEBHOOK=true
```

Then `./existential.sh && docker compose up -d` from the repo root.

## Endpoints

The endpoints are `workspace/.decree/decree-go.yml`, copied once from
`automation/decree-go.exist.yml`. Each [plugin](../plugins/index.md) you have on adds its own
(`endpoints:`) and takes them away when it goes off. Edits are picked up without a restart, and
`GET /openapi.json` lists them all, and the [Run page](#the-run-page)
(`https://automation-webhook.<domain>/`) turns that list into a form for each. Among them:

| Endpoint | Runs |
|---|---|
| `/capture` | `capture`: a line in the [capture stream](../flows/one-place.md#everything-you-typed-to-an-ai) |
| `/you-were-here` | `you_were_here`: [the digest](../flows/pick-up-the-thread.md#where-you-were-every-morning), now |
| `/look-back`, `/look-back/{period}`, `/look-back/{period}/{scope}` | `look_back`: [a look back](../flows/pick-up-the-thread.md#what-did-i-even-do-this-year) |
| `/recipe-find`, `/meal-plan`, `/meal-plan/{start}/{days}` | `recipe_find`, `meal_plan`: [dinner](../flows/home.md#dinner) |
| `/notify`, `/notify/{title}`, `/notify/{priority}/{title}` | `notify`: an ntfy push, high priority unless one is named (`min`, `low`, `default`, `high`, `urgent`) |

Every request carries `Authorization: Bearer <secret>`. The default secret is
`AUTOMATION_WEBHOOK_SECRET` in `services/automation-webhook/.env`.

```bash
curl -X POST https://automation-webhook.<domain>/notify/backup \
  -H "Authorization: Bearer $AUTOMATION_WEBHOOK_SECRET" --data-binary 'The backup finished.'
```

Containers reach it at `http://automation-webhook:8801`; a browser or phone needs the
[Caddy](../hosting/caddy.md) add-on for `https://automation-webhook.<domain>`.

## The Run page

`https://automation-webhook.<domain>/` (`hosting/caddy/run.html`, which Caddy serves there, and
where every [Grafana](../hosting/grafana.md) dashboard's Run link goes) is a form for each
machine the webhook can start: finding a recipe, planning meals, a look back. It is built from
`/openapi.json`, so a plugin's endpoints appear there when it is on: one form per machine, under
the machine's own description (the top of its plugin file, which Caddy serves read-only at
`/about/`), with a field per path parameter (a list when its pattern is words, `a|b|c`, split in
two when each is `<group>-<rest>`, like comfy's `image-…` and `video-…`), and it runs the
endpoint whose parameters are the fields filled in. It asks for `AUTOMATION_WEBHOOK_SECRET` once
and keeps it in the browser.

## For AI agents (MCP)

The same endpoints are MCP tools at `/mcp`, behind their own secret,
`AUTOMATION_WEBHOOK_MCP_SECRET`: one tool per endpoint (`/look-back/{period}` is
`look_back__period`), `run_status` for a run's progress, and what waits for you in
`attention/` as resources. [code-server](../services/code-server.md) hands it to `claude` and
`opencode` as `decree`. No tool answers an approval: `reply_machines` is left empty.

It is on when `workspace/.decree/decree-go.yml` has an `mcp:` key. A copy made before it
shipped has none: add `mcp: {}` and restart automation-webhook and code-server.

## Without it

Everything it triggers can also be started from code-server's terminal, over the work dir:

```bash
cd /workspace && echo | decree emit --machine you_were_here
```

## Check it

```bash
./existential.sh test automation-webhook
```

The test is read-only: it probes `/healthz` and the rejection paths, and never sends an
authenticated POST.
