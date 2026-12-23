---
service: services/audiobookshelf
sidebar_position: 13
---

# Audiobookshelf

- Source: https://github.com/advplyr/audiobookshelf
- License: [GPL-3](https://www.gnu.org/licenses/gpl-3.0.html)
- Alternatives: Jellyfin, Plex, Booksonic

[Audiobookshelf](https://www.audiobookshelf.org/) keeps your podcasts and audiobooks on your
own server. It downloads new episodes of the podcasts you follow on its own, and remembers
where you stopped in each episode and book, on every device you listen on.

## Containers

| Container | Role |
|---|---|
| `audiobookshelf` | the server and its web player (port 13378, internal) |

## Access

- Browser: `https://audiobookshelf.<domain>` through [Caddy](../hosting/caddy.md)
- Containers: `http://audiobookshelf:13378`; `/status` says whether its account exists
- Phone: Audiobookshelf's own app, or [Symfonium](https://symfonium.app/) (paid, with a free
  trial), which plays audiobooks from Audiobookshelf beside your music, keeping each book's
  chapter and speed. For podcasts, use Audiobookshelf's app. Either needs the stack's CA
  installed on the phone once ([Trust its CA](../hosting/caddy.md#trust-its-ca-once-per-device)).

## Getting started

```bash
./existential.sh service on audiobookshelf
docker compose up -d
```

The first boot creates the admin account from `services/audiobookshelf/.env`, which is your stack
login. Change it later in the UI, not in that file: the file is read only while no account
exists.

With a NAS, turning it on asks for the folder that holds your audiobooks and podcasts
(`EXIST_NFS_SHARE_AUDIOBOOKSHELF`); without one it is `volumes/audiobookshelf_share`. Make a
folder in it for each kind, such as `audiobooks` and `podcasts`. Then, once, in
**Settings → Libraries**, add a library for each: `/media/audiobooks` (type *Books*) and
`/media/podcasts` (type *Podcasts*). A podcast is added from the Podcasts library's
search, and new episodes download on the schedule you set there.

## Storage

| Volume | Holds |
|---|---|
| `audiobookshelf_share` (`nfs: true`) | your audiobooks and podcasts, at `/media`; on a NAS, `EXIST_NFS_SHARE_AUDIOBOOKSHELF`, writable by `EXIST_PUID` so podcasts can download |
| `audiobookshelf_config_data` (`db: true`) | its SQLite database: accounts, libraries, where you stopped |
| `audiobookshelf_metadata_data` | covers, its own backups, logs, and transcode scratch |

The database is in `sqlite_backup`'s nightly and weekly lists. Turn its backup on with
`./existential.sh plugin on sqlite_backup` ([automation-host](../hosting/host-daemon.md)); if
it is already on, `./existential.sh plugin update sqlite_backup` adds it.

## Telemetry

The server sends none. Next.js's usage reporting, for the web client it serves, is off
(`NEXT_TELEMETRY_DISABLED`). It connects out only for what you ask it to: podcast feeds and
episodes, and book metadata and covers when you match a book.
