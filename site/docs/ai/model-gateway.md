---
service: ai/model-gateway
sidebar_position: 4
---

# Model Gateway

The controller's model endpoint: one OpenAI-compatible `/v1` URL for every host. A call names a
model, and the gateway leases whichever GPU host offers it, holds the lease while calls come,
and gives it back a few seconds after the last one. Coding in opencode on any host takes the GPU
when it needs it and hands it back when you stop.

- Source: `ai/model-gateway/gateway.ts` (this repo)
- Telemetry: none; it sends nothing anywhere but to the GPU host it leases.

## Turn it on

On the controller, `./existential.sh run fleet controller` turns
it on with Loki. Then `docker compose up -d`. It is the fleet's API: besides `/v1` it serves
`GET /plugins/fleet_gpu.md`, the fleet lib as a decree plugin for a project of your own
([Controller and Workers](../hosting/controller-and-workers.md#a-decree-project-of-your-own)).
It serves the [GPUs page](#the-gpus-page) too, and fronts the controller's Loki for the hosts
on your own network (`/loki/api/v1/push`, `query_range`, `labels`, `status/buildinfo`), so
Loki itself, which has no login, never leaves loopback. Every path but `/health`, `/ready` and
the GPUs page itself takes the fleet secret, and a body is capped at 64 MB. It reads the fleet lib from the repo's own plugin file (`workspace.example/.decree/plugins/fleet.md`,
read-only), never the workspace's copy, which an automation or a synced device could change,
and nothing of the host's.

On every host that should use it, in `.env.shared`:

```
EXIST_MODEL_URL=https://model-gateway.<controller's domain>/v1
EXIST_MODEL_KEY=
```

`EXIST_MODEL_KEY` stays blank: the key is the fleet secret (`EXIST_FLEET_SECRET`), which every
host in the fleet has. `EXIST_MODEL_CHAT` blank means the first model the fleet offers.

## What it does with a call

| Call | |
|---|---|
| `GET /v1/models` | Every model a GPU host offers now (its `report_host` sends what its `lease_gpu` offers to the controller). |
| `POST /v1/feedback` | One host's [feedback](#feedback), into the controller's Loki. |
| `POST /v1/...` | Finds the host whose offer lists `model`, leases it (`fleet_use`, the same lib decree scripts use) and streams that host's answer back. |
| The GPU is busy | The call waits its turn in the host's line. A streamed chat (Open WebUI, opencode) that waits over 10 seconds is told so at the start of its reply (*Waiting for the GPU on &lt;host&gt;…*) and kept alive until its turn; a client that leaves leaves the line. |
| No host offers the model | 404, saying so; a streamed chat gets that as its reply, in words. |
| The host would not lease it | 503, saying why; a streamed chat gets that as its reply, in words. |

Calls in a burst share one lease, given back 5 seconds after the last (`FLEET_IDLE`). Decree
scripts on the controller lease the same way, so they wait their turn with your editor.

## The GPUs page

`https://grafana.<domain>/gpu` (the Hosts dashboard links to it; `/gpu` here sends you there)
shows every host whose offers carry a lease (an AI box with `lease_gpu` and its [host API](../decree/host-api.md)),
live: the mode its card is in, each lease that holds it and until when, and each that waits.
Its buttons take the card for 30 minutes, an hour, 2 hours or 4 hours, as chosen above them
(`POST /gpu/hold/<mode>/<duration>` on the box, holder `manual`), in a mode the box offers or
`free`, none of its services; **Release** gives back such a hold, and
only such a hold. A hold waits its turn in line like any lease, and when it ends the card is
shared again in the mode it was left in.

While a `comfy` lease holds the card, or ComfyUI has work, the card shows ComfyUI's running
and queued prompts. Work that took no lease shows too: when ComfyUI's queue is busy and no `comfy` lease holds the
card (prompts sent straight to ComfyUI, from its own page most often), the card says **In use,
no lease**, with a button for an Images hold, which makes the rest wait their turn while you use
ComfyUI by hand.

The page itself (`ai/model-gateway/gpu.html`, which Caddy serves) needs no key. It asks for the
fleet secret once and keeps it in the browser, and its calls take it. What it shows is decree's:
the hosts are the controller's `fleet_registry` (`/gpu/fleet/offers`), and each card, lease and
hold is that host's `lease_gpu`, through the gateway's one route to the hosts,
`/gpu/box/<host>/<path>` (and `/gpu/comfy/<host>`, ComfyUI's queue): a page served over HTTPS
cannot call a host on plain HTTP, so the gateway passes the call on, only to a host the registry
lists.

## Feedback

A host, or an agent working on one, tells the controller what the stack should change:

```bash
curl -fsS -H "Authorization: Bearer $EXIST_FLEET_SECRET" -H 'Content-Type: application/json' \
  https://model-gateway.<controller's domain>/v1/feedback \
  -d '{"host":"<this host>","component":"fleet lib","happened":"...","expected":"...","evidence":"..."}'
```

`host`, `component` and `happened` are required (64 KB in all); the answer is `202` with the
item's id. It is text for a person, never run: the controller's `feedback` plugin collects it
([It Looks After Itself](../flows/looks-after-itself.md#what-your-other-hosts-would-change)).

## Check it

```bash
./existential.sh run model-gateway test
curl -H "Authorization: Bearer $EXIST_FLEET_SECRET" https://model-gateway.<controller's domain>/v1/models
```
