---
machine: repo_develop
---
# Staying up to date without thinking about it

## Overview

A system you have to remember to upgrade gets left behind. Three host plugins keep the
install, its images and an Ubuntu host current, and say so only when something needs the person.

## Outcome

- `pull_existential`: every 15 minutes, fast-forward only, it pulls, runs `./existential.sh`
  (which installs the new version of every plugin that is on) and `docker compose up -d`, then
  deletes images no container uses. The phone hears an update, and a pull that could not
  fast-forward, which changes nothing. A checkout someone is working in is skipped as a
  success, untold, until it has gone a day without updating: then the run fails once and the
  phone hears why, once, and it is quiet again until the checkout updates.
- `check_versions`: Fridays at noon, one notification listing every pinned image or base image
  with a newer version upstream (`./existential.sh run check-versions`).
- An Ubuntu host patches itself: the docs give the `unattended-upgrades` lines (every update,
  a reboot only when one is required); nothing in the stack needs root for it.
- Both are host plugins (`x-exist-project: host`), off until `plugin on`, run by
  `automation-host`, each with `x-exist-topic: host`. `pull_existential` recreates
  `automation-host` last, from a one-off container, once its own run is over.
- Guide: *It Looks After Itself*, Staying up to date; Technical: *Updates*.

## Constraints

- Without them, upgrading is `git pull && ./existential.sh && docker compose up -d`.
- A pull never rewrites local history: fast-forward or nothing.

## Acceptance Criteria

- **Given** `./existential.sh test update`
  **Then** it exits 0
- **Given** `./existential.sh validate conventions`
  **Then** it passes: each of the three has its `plugin on` line on a docs page
