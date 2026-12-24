---
service: ai/kiwix
sidebar_position: 13
---

# Kiwix

- Source: https://github.com/kiwix/kiwix-tools
- License: [GPL-3](https://www.gnu.org/licenses/gpl-3.0.html)
- Alternatives: a Wikipedia dump with your own reader, XOWA

All of Wikipedia, with its pictures, on your own server: read and searched in a browser
with no network. It serves [ZIM files](https://wiki.openzim.org/wiki/ZIM_file_format), the
format Kiwix publishes Wikipedia and many other sites in.

## Containers

| Container | Role |
|---|---|
| `kiwix` | kiwix-serve, the reader and its full-text search (port 8080, internal) |

## Access

- Browser: `https://kiwix.<domain>` through [Caddy](../hosting/caddy.md)
- Containers: `http://kiwix:8080`; its search is
  `/search?content=<book>&pattern=<words>`, and `/catalog/v2/entries` lists the books

## Files

`KIWIX_ZIMS` in `ai/kiwix/.env` names the files to keep, as `<folder>/<name>` from
[download.kiwix.org/zim](https://download.kiwix.org/zim/): `wikipedia/wikipedia_en_all_maxi`,
English Wikipedia with pictures, by default. Space-separated, so another language, Wiktionary
or a smaller copy (`wikipedia_en_all_nopic`) is one more word.

The [kiwix_update](../plugins/index.md) host plugin, which runs in
[automation-host](../hosting/host-daemon.md), keeps each at its newest copy, early every Monday
morning. A new copy downloads beside the old one, resuming where a cut-off run stopped; it must
match the sha256 Kiwix publishes for it, or it is deleted and downloaded again; and it is
served before the old copy is deleted, so the library is never down for an update.

```bash
./existential.sh service on automation-host
./existential.sh plugin on kiwix_update
docker exec automation-host decree emit --machine kiwix_update </dev/null   # the first copy, now
```

## Storage

English Wikipedia with pictures is about 119 GiB (127 GB), and an update needs room for two
copies, so `kiwix_data` is `nfs: true`: a NAS folder of about 240 GB, named in
`EXIST_NFS_PATH_KIWIX_DATA`. The folder must be writable by `EXIST_PUID`. A copy that does
not fit is refused before anything downloads, so an install without a NAS fails plainly instead
of filling its disk.

## Telemetry

kiwix-serve has none; its only outbound connection is kiwix_update's download.
