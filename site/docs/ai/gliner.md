---
service: ai/gliner
sidebar_position: 3
---

# GLiNER

- Source: https://github.com/fastino-ai/GLiNER2
- Model: [fastino/GLiNER2.5-Decide](https://huggingface.co/fastino/GLiNER2.5-Decide)
- License: Apache-2.0
- Alternatives: a small LLM constrained by a reply schema

A small classifier on the CPU: given a text and a set of labels, it picks one, with a
confidence. decree can use it as a **typed router** (`router:` on a model decision), which cannot
answer outside the options and costs no GPU time.

```bash
curl -s http://gliner:8090/classify -H 'Content-Type: application/json' \
  -d '{"text": "the build is red on main", "labels": {"fix": "something is broken", "plan": "new work"}}'
# {"label": "fix", "confidence": 0.93}
```

## Setup

`EXIST_IS_AI_GLINER=true` in `.env.shared`, then `./existential.sh && docker compose up -d --build gliner`.
The image is built here from `ai/gliner` (its `server.py`); the model (~1 GB) downloads to
`volumes/gliner_cache` on the first start. `GLINER_MODEL` and `GLINER_THREADS` in `ai/gliner/.env`
change the model and the CPU threads.

On an [AI box](../hosting/ai-box.md#gliner-on-cpu), `lease_gpu` runs it instead, behind its gate.
