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
wrote. This searches what the world wrote, with the same keyword and neural search, its index
on this host's disk and its embedding on the GPU in turns.

## On or off

Off unless turned on: `./existential.sh service on qmd-library`. On an AI box, also
`./existential.sh plugin on qmd_library`, which asks [lease_gpu](../plugins/index.md) for the
card to embed. `./existential.sh run qmd-library test` checks it.

## Containers

| Container | Role |
|---|---|
| `qmd-library` | the keyword index (a pass every `QMD_LIBRARY_REFRESH_SECONDS`, an hour) and the MCP server (Streamable HTTP on port 8181), on the CPU |
| `qmd-library-embed` | the vectors, on the GPU: embeds what is pending, then waits for more |

On an AI box (`ai/ai-box` on) `qmd-library-embed` is behind compose's `lease` profile: `lease_gpu`
starts it for an `embed` lease and stops it when another mode takes the card. The
`qmd_library` plugin asks for a two-hour `embed` lease every half hour while any document has
no vectors, and gives it back as soon as none is pending, so ComfyUI and the models get the
card back at least every two hours. Stopped
mid-way, the embedder goes on from what is pending. Elsewhere `up -d` starts it and it runs
when there is anything to embed.

## The library

A top-level folder of the `qmd_library_data` volume is a collection, named for the folder,
**only once you opt it in**: add its name to `QMD_LIBRARY_COLLECTIONS` in `ai/qmd-library/.env`
(comma-separated, e.g. `wikipedia,manuals`), then `docker restart qmd-library`. A folder not
listed is never indexed. A
`.context` file in the folder, one line, tells an AI client what the collection is. A collection
also listed in `QMD_LIBRARY_KEYWORDS_ONLY` is never embedded: it is found by keyword (qmd's
`search`) alone, and `qmd_library` never asks for the card for it. That is the way for a whole
Wikipedia, whose vectors would take about six days of a 3090 and make a neural search scan
hundreds of millions of them; a pass of its keyword index takes about a day, so give it a
weekly `QMD_LIBRARY_REFRESH_SECONDS` (604800) and restart `qmd-library` after an extract.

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
articles) to take on the order of 230 GB: about 77 GB of Markdown and 150 GB of index.

## Access

- MCP: `http://qmd-library:8181/mcp` on the `exist` network, not published. Like qmd, it
  has no authentication and refuses any `Host` header but `qmd-library:8181`.
- From the other hosts: on an AI box, `ai-box-gate` serves it at port 8181 behind the fleet
  secret, and the box offers it to the fleet as `library`. code-server's agents (Claude Code,
  opencode) and pi find that offer at boot (`fleet_offers library`) and get it as the `library`
  MCP server; restart code-server or `automation` after the box first offers it. For a
  keyword-only collection, ask with `lex` sub-queries.
- REST: `POST http://qmd-library:8181/query` and `GET /health`, as [qmd's](qmd.md#access).

## Settings

`ai/qmd-library/.env`: `QMD_LIBRARY_COLLECTIONS` (the folders searched, none by default), `QMD_LIBRARY_KEYWORDS_ONLY` (those never
embedded), `QMD_LIBRARY_MIN_FREE_GB` (50), `QMD_LIBRARY_REFRESH_SECONDS`, `QMD_LIBRARY_EMBED_MODEL` (blank:
embeddinggemma-300M; another model re-embeds the whole library) and
`QMD_LIBRARY_EMBED_PARALLELISM` (embedding contexts at once on the GPU, 8).

Telemetry: none. The only outbound connection is the one-time model download.
