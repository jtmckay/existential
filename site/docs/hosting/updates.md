---
sidebar_position: 14
---

# Updates

An install can follow its branch on its own. The `pull_existential` [plugin](../plugins/index.md), on from setup on a
[worker](./controller-and-workers.md#add-a-worker) and off until you turn it on anywhere else, runs
every 15 minutes:

1. `git pull`, fast-forward only. A checkout someone is working in (not on `main`, with
   a tracked file changed or commits of its own; untracked files do not count) is left exactly
   as it is, quietly: that is you working, not a failure. Only once it has gone a whole day
   without updating does your phone say why, once. An upstream that was rewritten is left as
   it is too, and your phone says why at once.
2. `./existential.sh`, which moves your rendered compose files to every image the pull changed (in a terminal it asks first).
3. `docker compose up -d`, then `docker image prune -a`: every image no container uses, old
   versions included, is deleted, and so is the build cache the decree image leaves. A worker
   with neither docker nor podman skips this step.

The whole run holds the checkout (`repo_lease`, which fleet orders take too), so no two runs
work on it at once, and it ends on `main` with no tracked file changed. Nothing untracked is ever deleted.

Your phone hears each update, with the commit it landed on (an install with no engine has no
notify to tell it). The repo is the authority: what is
on its branch is what your install runs.

```bash
./existential.sh plugin on pull_existential
```

`pull_existential` is a host plugin: it runs in [`automation-host`](./host-daemon.md), which
`./existential.sh` offers to turn on. It brings `automation-host` itself up to date last: decree is
paused, and once every step running in it has ended, it is made again and decree resumes; only
then are the old images deleted, so its new image is never taken for an unused one. A step
still going after 30 minutes keeps the old container until the next update.

## Turning it off

```bash
./existential.sh plugin off pull_existential
```

Then you pull and run `./existential.sh` yourself, as before.

## Pinned images

Every image the stack runs is pinned to a tag in the repo, so nothing moves until the pin does.
`check_versions` says when one is behind: Fridays at noon it runs
`./existential.sh run check-versions`, which compares every pinned tag and base image against
upstream, and sends one notification listing each that has a newer version. Nothing is changed,
and a week with nothing behind is silent.

```bash
./existential.sh plugin on check_versions
```

It is a host plugin too. When a notification arrives:

```bash
./existential.sh run check-versions --update     # moves the pins in the templates
./existential.sh && docker compose up -d         # offers them to your rendered files, pulls, restarts
docker image prune -a && docker builder prune -a  # deletes the old versions, which keep their tags
```

For another day or time, edit `cron:` in `.decree/machines/check_versions/cron/check-versions.md`.

## Ubuntu

`pull_existential` keeps the stack current; Ubuntu keeps itself current with its own
`unattended-upgrades`, on by default, which installs the security updates daily. To have it
install every other package update too, and reboot when one needs it, add to
`/etc/apt/apt.conf.d/52existential-updates` (as root):

```
Unattended-Upgrade::Allowed-Origins { "${distro_id}:${distro_codename}-updates"; };
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:00";
```

It never does a release upgrade (`do-release-upgrade` is yours to schedule). What it did is in
`/var/log/unattended-upgrades/`. On a host whose work can't be interrupted, leave
`Automatic-Reboot` out. Nothing in the stack needs root for this, so nothing in it does it.
