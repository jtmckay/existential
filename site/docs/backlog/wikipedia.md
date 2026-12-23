---
sidebar_position: 3
---

# Wikipedia, searched by meaning

Reading Wikipedia offline is built: [Kiwix](../ai/kiwix.md), with its own full-text search.
Still to build: Wikipedia, and any other corpus, searched the way notes are, by meaning and by
exact words, through qmd, so Claude Code, pi and Open WebUI can ask it.

The plan, as checked against the repo:

- **A corpus is a folder.** Adding one is naming a folder of text: Wikipedia is the first,
  each article written out of the ZIM as Markdown. Only an article that changed is rewritten,
  so an update re-embeds only those. The text can live on the NAS beside the ZIM.
- **Its own index, not the notes'.** qmd's index is SQLite (`db: true`), which must never be on
  NFS, and English Wikipedia's would be roughly 60 to 80 GB: more than this host has free.
  So it sits on a GPU host's local disk, in a qmd of its own beside the notes'.
- **Embedding runs where the GPU is.** qmd 2.8.3 embeds only in its own process
  (node-llama-cpp; `QMD_LLAMA_GPU=cuda`), with no remote embedding endpoint, so the GPU host
  runs it, under `lease_gpu` leases of a few hours at a time so ComfyUI still gets turns.
  First a one-hour run on 100,000 articles, to measure speed, time left and index size; the
  estimate is 1 to 4 days of GPU time for all of it.
- **Reached through the AI box's gate**, `ai-box-gate`, like the box's other services, and
  added to the MCP servers Claude Code, pi and Open WebUI already use.

Blocked on:

- **The GPU host gets code only from git.** `pull_existential` fetches and fast-forwards
  from upstream, so the extractor, the second qmd, its gate route and the embedding plugin reach
  it only once they are committed and pushed.
