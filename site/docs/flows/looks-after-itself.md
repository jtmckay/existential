---
sidebar_position: 8
---

# It Looks After Itself

A system you have to maintain is one more thing to forget. This one says when something needs
you, and otherwise stays quiet.

## When something breaks, your phone says so

**On by default.** A routine that fails, or needs an answer from you, sends one notification:
what happened, and the command that continues it. Every 15 minutes the stack also checks that
notifications themselves still get through.

All of it goes to [ntfy](../services/ntfy.md): install its phone app and subscribe to the topics
on that page. More: [When a run needs you](../decree/decree.md#when-a-run-needs-you).
The 15-minute check is `./existential.sh plugin off service_health` if you'd rather not.

## Every service checked

Each service you have on carries its own check. This runs them all on a schedule and tells your
phone when one breaks, and again when it recovers. Nothing to configure: what is on is what is
checked.

```bash
./existential.sh service on automation-host
./existential.sh plugin on triage
```

To check by hand: `./existential.sh test services`.

## Backups

Every service's files and databases, nightly and weekly, to a place you choose: another disk,
a NAS, or cloud storage.

```bash
./existential.sh service on automation-host
./existential.sh plugin on volume_backup db_backup sqlite_backup
./existential.sh run rclone           # where the backups go
```

Restore with `./existential.sh run backup-restore`. Core ships no backups: until you turn these
on, or put `workspace/` under git with a remote of your own, your workspace is on one
disk. More: [The Host Daemon](../hosting/host-daemon.md).

## Staying up to date

Both run in [the host daemon](../hosting/host-daemon.md), which `./existential.sh` offers to
turn on.

- **Follow the release**: every 15 minutes, pull what's new and restart what changed.
  `./existential.sh plugin on pull_existential` ([Updates](../hosting/updates.md)).
- **Know when an app is behind**: Fridays at noon, one notification listing every app with a
  newer version upstream. `./existential.sh plugin on check_versions`
  ([Pinned images](../hosting/updates.md#pinned-images)).
- **Keep an Ubuntu host patched**: Ubuntu does that itself, with three lines of its own settings
  ([Ubuntu](../hosting/updates.md#ubuntu)).

Without them, upgrading is `git pull && ./existential.sh && docker compose up -d`.

## One command, every host

Something every host should do once, like updating a plugin after a release, is one file on
the controller, not a terminal on each host. Write a bash script in
`.decree/machines/fleet_order/state/orders/<name>.sh` there, and within five minutes each host
runs it once, from its own checkout, and again when you edit it. A `# hosts: taylor5` line keeps
one to the hosts it names. Each host's run is in Grafana like any other, and a failed order
tells you once. On every host, the controller too: `./existential.sh plugin on fleet_order`
([Fleet orders](../hosting/controller-and-workers.md#fleet-orders)).

## What your other hosts would change

A host that runs into something the stack should do differently, on its own or in an agent's
session there, can say so: it sends the controller one item through the
[model gateway](../ai/model-gateway.md#feedback) (what broke, what was expected, the evidence).
On the controller, `./existential.sh plugin on feedback` collects them each morning into
`workspace/ai/feedback.md`, the same report from several hosts as one entry, and the morning
digest says it is waiting on you. You run a Claude session on it by hand, review what it
changed and commit it yourself, then answer `handled`. Nothing a host sends runs on its own.
