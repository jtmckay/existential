---
sidebar_position: 3
---

# Wikipedia, searched by meaning

Built: [qmd-library](../ai/qmd-library.md), with every English Wikipedia article as Markdown,
indexed by keyword, and reached by the other hosts' agents through `ai-box-gate`. Still to
build: its vectors, for search by meaning, which qmd itself can't serve at this size.

## Why not qmd's own vectors

qmd compares a query with every stored vector (sqlite-vec, brute force). Measured on taylor5
(3090, 32 cores), with the 333,245 vectors of a 100,000-article trial and 50 real queries
embedded by qmd's model (embeddinggemma-300M, 768 dimensions):

| | warm search | recall@10 against qmd's exact |
|---|---|---|
| qmd (sqlite-vec, exact) | 478 ms; about 50 s at all of Wikipedia | 100% |
| Qdrant HNSW, float32, ef 128 | 3.6 ms | 93.2% |
| Qdrant HNSW, int8, ef 128, rescored | 2.2 ms | 97.6% |
| Qdrant HNSW, binary, ef 128, rescored ×4 | 1.5 ms | 95.4% |
| pgvector HNSW, halfvec, ef 64 | 1.9 ms | 95.8% |
| pgvector HNSW, halfvec, ef 128 | 2.9 ms | 97.2% |

Embedding a query on the CPU takes 19 ms warm, the model's load 2.6 s once. Cutting the vectors
to 512 or 256 dimensions (Matryoshka) keeps only 81% or 68% of the exact top 10: keep 768.

## All of Wikipedia: about 36 million vectors

At qmd's 3.33 chunks an article for 10.9 million articles. Raw: 111 GB as float32, 56 GB as
float16, 28 GB as int8, 3.5 GB as binary; the HNSW graph (m 16) about 5 GB more.

- **Qdrant**, float16 originals on disk and int8 copies in RAM: about 90 GB of disk and 33 GB
  of RAM; binary in RAM instead, about 9 GB of RAM for 95% recall. Points are upserted, so a
  changed article is a few points replaced, never a rebuild.
- **pgvector**: about 57 GB of table and 70 GB of index, which wants the whole index in RAM for
  millisecond search, and a build that needs about that much `maintenance_work_mem` (55 s for
  the trial's 333,245).

**The pick: Qdrant**, int8 in RAM (binary if RAM runs short), as a `qmd-library-vectors`
container in `ai/qmd-library`, its data a `db: true` volume.

## Embedding it

Measured with a lease of the 3090, on chunks like qmd's (about 530 tokens):

- qmd's own `qmd embed` (node-llama-cpp): about 70 chunks/s, the GPU idle half the time.
- One llama.cpp `llama-server --embedding` on the same GGUF: about 57 chunks/s, the GPU at
  30%: its single main thread (tokenizing) is the limit, on a busy host.
- **Four `llama-server`s on the one card: 144 chunks/s, 74,000 tokens/s, the GPU at 100%.**
  Its vectors match qmd's (cosine 0.9998 for the same text).

So all of Wikipedia is about 19 billion tokens: **about 71 hours of the card**, against about
6 days through qmd. Embedding only each article's first chunk would be about 11 million
vectors and 20 hours.

The run: a lease-started `qmd-library-embed` of four llama-servers and a chunker that writes
straight into Qdrant, each point's id from the article's hash and the chunk's number, so a
stopped lease goes on where it was, an unchanged article is never embedded again, and a
changed one replaces its own points. `qmd_library` asks for 30-minute `embed` leases while any
article has none, so the LLMs and ComfyUI wait at most 30 minutes (and a model swap) for the
card. Search is then one `library` tool that merges qmd's keyword results with Qdrant's
(reciprocal rank fusion) and answers with qmd's paths, so `get` still reads the article.
