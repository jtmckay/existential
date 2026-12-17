---
service: hosting/uptime-kuma
sidebar_position: 8
---

# Uptime-Kuma

- Source: https://github.com/louislam/uptime-kuma
- License: [MIT](https://opensource.org/licenses/MIT)
- Alternatives: Prometheus + Grafana, UptimeRobot, StatusCake

Self-hosted monitoring tool for service availability.

## Your login

Uptime-Kuma comes up with its admin account made: your `EXIST_USERNAME` and
`EXIST_PASSWORD` (from `.env.shared`, through `hosting/uptime-kuma/.env`). Its
"create your admin account" page is gone within seconds of the first start:
the container's `entrypoint.sh` creates the account as soon as the server
answers, through the same call that page makes, and does nothing once an account exists, so one you made by
hand is left alone. Change the password later in **Settings → Security**, not
in `.env`. Uptime-Kuma refuses a password of only one kind of character
(`abcdefgh`): then the account is not made, and the container's log says why.
(The database-choice page before it is skipped too: the compose file pins
`UPTIME_KUMA_DB_TYPE=sqlite`.)

## Your monitors

The first start also adds a monitor for each service on here that has a
`https://<slug>.<domain>` address (the ones Dashy links), checked every minute;
a login page counts as up. Each one alerts the stack's ntfy on the `host` topic, as the
bot every service publishes as (`EXIST_NTFY_USER`); that notification is the
default for monitors you add later too. `./existential.sh` writes that list on every run, but
it is used only with the account: a monitor you delete stays deleted, and a
service you turn on later is yours to add in the UI. With Caddy off there are no
such addresses and nothing is added.

After that, monitors and notifications are UI-only: v2's API serves badges and
`/metrics`, not monitor CRUD.

## Backups

v2 removed *Settings → Backup & Restore*, so the whole configuration lives in
`volumes/uptime_kuma_data/kuma.db` and nowhere else. Turn its backup on with
`./existential.sh plugin on sqlite_backup` ([automation-host](../hosting/host-daemon.md)).
