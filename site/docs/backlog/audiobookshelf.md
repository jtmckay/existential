---
sidebar_position: 2
---

# Audiobookshelf and Symfonium

Two tasks, not started.

## Consider Audiobookshelf

[Audiobookshelf](https://www.audiobookshelf.org/) is a self-hosted server for podcasts and
audiobooks. It downloads podcast episodes on its own and remembers where you stopped in each
episode and book, on every device. If it is added, it would be a new service folder,
`services/audiobookshelf`, which ships off like every other add-on.

Questions to settle first:

- Where the library lives: a `_share` volume, possibly `nfs: true` from the NAS, or a folder in
  the workspace.
- How it overlaps with `news`, which already follows a podcast feed (How I Built This) for its
  text. Audiobookshelf would be for listening, not a second copy of that feed.
- Its login, and whether it sits behind Caddy at `audiobookshelf.<domain>` like the other add-ons.
- Its telemetry setting, if it has one.

## Symfonium as the recommended client

[Symfonium](https://symfonium.app/) is an Android player app, only a client: nothing runs in the
stack for it. It would be one line on the service's docs page, naming it as the app to use.
Before recommending it, check that it can play from Audiobookshelf, or which server it would need
instead. Audiobookshelf has its own app as well.
