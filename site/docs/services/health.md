---
service: services/health
sidebar_position: 12
---

# Health

- Source: https://www.postgresql.org/ (the store), with the `health_ingest` plugin
- License: [PostgreSQL](https://www.postgresql.org/about/licence/)

What your phone records about you, kept on your own server: heart rate from your watch, steps,
sleep and its stages, exercise and the day's totals, through Android's Health Connect, and screen
time by app. A companion app on the phone,
[Life Dashboard](https://github.com/owen282000/life-dashboard-companion-app), posts it to a webhook here, and
[Grafana](../hosting/grafana.md) charts it. The phone reaches the webhook through
[Caddy](../hosting/caddy.md); both are add-ons that ship off.

## Containers

| Container | Role |
|---|---|
| `health-postgres` | Postgres, the `health` database (internal) |

## The webhook

`health_ingest` takes each upload at the [automation API](../decree/api.md)'s
`/health/ingest`, with a secret of its own, `AUTOMATION_HEALTH_SECRET` in
`services/automation/.env`, that can post health data and nothing else. (Anything that holds
the MCP secret can post too, through the `health_ingest` tool.)

- An app that sends headers: `POST https://automation.<domain>/health/ingest` with
  `Authorization: Bearer <secret>`.
- An app that takes only a URL: `https://automation.<domain>/health/ingest/<secret>`. Caddy
  checks the secret, sends it on as the header and drops it from the path, so no log holds it.

`automation.<domain>` resolves to this server's address on the home network (or its Tailscale
address, when Tailscale is up), so the phone reaches it at home or through a VPN, and must trust
[Caddy's CA](../hosting/caddy.md#trust-its-ca-once-per-device). The API takes a
body of up to 64 MiB (`limits` in `workspace/.decree/decree-go.yml`), for a history upload.

## What is kept

- **Every upload as it came**, in `workspace/.health/raw/<date>/` (the UTC date it arrived),
  never rewritten. `.health` is hidden, so search never indexes it; a backup of the workspace
  (`volume_backup`) includes it.
- **Every record in the database**, one table per kind: `heart_rate`, `steps`, `sleep` and
  `sleep_stages`, `exercise`, `daily_totals`, `screen_time`, `screen_time_apps`,
  `screen_time_slots`, and `payloads` (each upload, with the app's own diagnostics). A record
  sent again replaces itself by its id, so a re-sent history adds nothing twice. An array the
  plugin does not know yet is kept whole in `other_records`, once for each upload that carries
  it.
- **A summary for each day**, `workspace/.health/daily/<date>.md` (heart rate, steps, sleep,
  exercise, screen time), and the last week, `workspace/.health/recent.md`, in the phone's time
  zone. The `daily` view is the same table, which the Health dashboard charts.

The database is rebuilt from the raw uploads, so it needs no backup of its own:

```bash
docker exec -i automation decree emit --machine health_ingest --param reingest=true </dev/null
```

## Reading it

- **Grafana:** the Health dashboard (`/d/health`): heart rate, steps, sleep, screen time by day
  and by app, and exercise. A day there is midnight to midnight in the phone's current time
  zone; single readings show in the browser's. It reads the `Health` datasource, provisioned,
  which logs in as `health_reader`, granted `SELECT` only. Its password is
  `HEALTH_READER_PASSWORD` in `services/health/.env`.
- **Agents:** code-server's agents read `workspace/.health/` (`recent.md`, `daily/<date>.md`).
- **Over HTTP:** `GET /health/recent` and `GET /health/day/{date}` on the automation API, the
  same Markdown, with `AUTOMATION_API_SECRET`. Neither is an MCP tool (the MCP's tools only
  start runs), so Open WebUI cannot read them yet.

## On or off

```bash
./existential.sh service on health
./existential.sh plugin on health_ingest
docker compose up -d
```

## Telemetry

Postgres has none.
