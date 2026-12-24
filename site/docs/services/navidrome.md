---
service: services/navidrome
sidebar_position: 8
---

# Navidrome

- Source: https://github.com/navidrome/navidrome
- License: [GPL-3](https://www.gnu.org/licenses/gpl-3.0.html)
- Alternatives: Jellyfin, Plex, Funkwhale, gonic

[Navidrome](https://www.navidrome.org/) plays your own music collection: in a browser, or on a
phone through any app that speaks the Subsonic API. It reads your files as they are, with
their tags, and keeps your playlists, favorites and plays.

## Containers

| Container | Role |
|---|---|
| `navidrome` | the server, its web player and the Subsonic API at `/rest` (port 4533, internal) |

## Access

- Browser: `https://navidrome.<domain>` through [Caddy](../hosting/caddy.md)
- Phone: a Subsonic app, with the server `https://navidrome.<domain>` and your login
- Containers: `http://navidrome:4533`; `/ping` is its health, `/rest/ping.view` the API's

## Getting started

```bash
./existential.sh service on navidrome
docker compose up -d
```

The first boot creates the admin account from `services/navidrome/.env`, which is your stack
login. Change it later in the UI, not in that file: the file is read only while no account
exists. It finds new music on its own, rescanning every hour.

With a NAS, turning it on asks for the folder that holds your music (`EXIST_NFS_SHARE_NAVIDROME`);
without one it is `volumes/navidrome_share`. It is mounted read-only, so the NAS folder only has
to be readable by `EXIST_PUID`.

## On your phone

[Tempus](https://github.com/eddyizm/tempus) is free and open source: add a server with the
address `https://navidrome.<domain>`, your username and password. It trusts a CA you install on
the phone, so install the stack's once ([Trust its CA](../hosting/caddy.md#trust-its-ca-once-per-device)).
[Symfonium](https://symfonium.app/) (paid, with a free trial) is the polished alternative, and
also plays your audiobooks from [Audiobookshelf](./audiobookshelf.md).

## Storage

| Volume | Holds |
|---|---|
| `navidrome_share` (`nfs: true`) | your music, mounted read-only at `/music`; on a NAS, `EXIST_NFS_SHARE_NAVIDROME`, readable by `EXIST_PUID` |
| `navidrome_data` (`db: true`) | its SQLite database (accounts, playlists, plays) and artwork and transcode caches |

The database is in `sqlite_backup`'s nightly and weekly lists. Turn its backup on with
`./existential.sh plugin on sqlite_backup` ([automation-host](../hosting/host-daemon.md)); if
it is already on, `./existential.sh plugin update sqlite_backup` adds it.

## Telemetry

Its daily anonymous usage report is off (`ND_ENABLEINSIGHTSCOLLECTOR`). So are its lookups on
Last.fm, Deezer and ListenBrainz (`ND_ENABLEEXTERNALSERVICES`), which send your artist and
album names out for pictures and bios; set `NAVIDROME_ARTIST_LOOKUPS=true` in
`services/navidrome/.env` to have them, then `docker compose up -d`. Album art in your files is shown either way.
