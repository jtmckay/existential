---
service: ai/qmd-library
sidebar_position: 13
---

# qmd-library (reference search)

- Source: https://github.com/tobi/qmd, and [libzim](https://github.com/openzim/node-libzim) to read Kiwix files
- License: [MIT](https://github.com/tobi/qmd/blob/main/LICENSE) (qmd); GPL-3.0 (node-libzim)
- Alternatives: [qmd](qmd.md) itself (one index for both, which this keeps apart), Kiwix's own full-text search (keyword only)

A second qmd, for reference text too big to sit beside your notes: Wikipedia from a Kiwix ZIM
file, and any other folder of Markdown you put in its library. [qmd](qmd.md) searches what you
wrote. This searches what the world wrote, by keyword (qmd) and by meaning (Qdrant) at once,
its indexes on this host's disk and its embedding on the GPU in turns.

## On or off

Off unless turned on: `./existential.sh service on qmd-library`. On an AI box, also
`./existential.sh plugin on qmd_library`, which asks [lease_gpu](../plugins/index.md) for the
card to embed. `./existential.sh run qmd-library test` checks it.

## Containers

| Container | Role |
|---|---|
| `qmd-library` | the keyword index (a pass every `QMD_LIBRARY_REFRESH_SECONDS`, an hour) and the MCP server (Streamable HTTP on port 8181), on the CPU |
| `qmd-library-search` | the `library` MCP server (port 8182): qmd's keyword results and Qdrant's nearest chunks, merged by reciprocal rank fusion, as qmd paths; the vectors' feeder runs here |
| `qmd-library-vectors` | Qdrant: each chunk's vector, float16 on disk, an int8 copy in RAM |
| `qmd-library-embed` | four llama.cpp servers of qmd's embedding model (embeddinggemma-300M), on the GPU |

On an AI box (`ai/ai-box` on) `qmd-library-embed` is behind compose's `lease` profile: `lease_gpu`
starts it for an `embed` lease and stops it when another mode takes the card. The
[`qmd_library`](../plugins/index.md) plugin asks for a 30-minute `embed` lease every ten
minutes while any article has no vectors, and while it is held feeds the servers with each
article's chunks (about 2,000 characters each) and writes the vectors into Qdrant. It renews the
lease while nobody else waits, so ComfyUI and the models wait at most 30 minutes for the card.
An article is embedded once, again only when its text changes, and a stopped lease goes on from
what has none yet (`/cache/vectors.sqlite` records which have). A feeder that fails having
embedded nothing fails the run, with its error, so the failed-run alert says so. Four servers keep a 3090 busy
where one could not (its own thread tokenizes): 144 chunks a second, about 71 hours for all of
Wikipedia.

## The library

A top-level folder of the `qmd_library_data` volume is a collection, named for the folder,
**only once you opt it in**: add its name to `QMD_LIBRARY_COLLECTIONS` in `ai/qmd-library/.env`
(comma-separated, e.g. `wikipedia,manuals`), then `docker restart qmd-library`. A folder not
listed is never indexed. A
`.context` file in the folder, one line, tells an AI client what the collection is. A collection
also listed in `QMD_LIBRARY_KEYWORDS_ONLY` is never given vectors: it is found by keyword alone.
A pass of a whole Wikipedia's keyword index takes about a day, so give it a weekly
`QMD_LIBRARY_REFRESH_SECONDS` (604800) and restart `qmd-library` after an extract; its vectors
follow the index as it grows.

A Kiwix file becomes a collection with

```bash
./existential.sh run qmd-library extract wikipedia_en_all_maxi_2026-08.zim          # → wikipedia/
./existential.sh run qmd-library extract wikipedia_en_all_maxi_2026-08.zim wikipedia 100000   # a trial
```

The file is read from `kiwix_share` (on a NAS, `EXIST_NFS_SHARE_KIWIX`). Each article is one
Markdown file, its headings kept and the rest plain text (no pictures, footnotes, navigation
boxes or reference lists). Pages that only link to a section of another article are skipped.
Run it again on a newer file: only the articles whose text changed are written, and the ones
gone are deleted, so the next index pass and the next leases redo only those. Stopped part-way, it goes on from
where it was when run again on the same file; it runs at the lowest CPU and disk priority, and
stops when the disk is down to `QMD_LIBRARY_MIN_FREE_GB` (50), where an index pass also waits.

The index (`qmd_library_cache`) is SQLite in WAL mode, so it stays on this host's disk, never
on NFS. Plan for the text and keyword index of a whole English Wikipedia (about 10.9 million
articles) to take on the order of 320 GB: about 77 GB of Markdown, 150 GB of keyword index and
90 GB of vectors (some 36 million), and Qdrant about 33 GB of RAM for its int8 copies.

## Access

- MCP: `http://qmd-library-search:8182/mcp` on the `exist` network, not published: the
  `library` server, with `search` (keyword and meaning at once) and `get` (one article). No
  authentication of its own. qmd's own MCP server stays at `http://qmd-library:8181/mcp`.
- From the other hosts: on an AI box, `ai-box-gate` serves `library` at port 8181 behind the fleet
  secret, and the box offers it to the fleet as `library`. code-server's agents (Claude Code,
  opencode) and pi find that offer at boot (`fleet_offers library`) and get it as the `library`
  MCP server; restart code-server or `automation` after the box first offers it.
- REST: `POST http://qmd-library-search:8182/search` (`{"query": …, "limit": 10}`), and qmd's
  `POST http://qmd-library:8181/query`, as [qmd's](qmd.md#access).

## Settings

`ai/qmd-library/.env`: `QMD_LIBRARY_COLLECTIONS` (the folders searched, none by default), `QMD_LIBRARY_KEYWORDS_ONLY` (those never
embedded), `QMD_LIBRARY_MIN_FREE_GB` (50), `QMD_LIBRARY_REFRESH_SECONDS` and `QMD_LIBRARY_EMBED_MODEL` (leave blank: the vectors are
embeddinggemma-300M's).

Telemetry: qmd has none, Qdrant's is off (`QDRANT__TELEMETRY_DISABLED`). The only outbound
connections are the one-time model downloads.
