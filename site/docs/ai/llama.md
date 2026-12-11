---
service: ai/llama
sidebar_position: 3
---

# llama.cpp

- Source: https://github.com/ggml-org/llama.cpp
- License: MIT
- Alternatives: Ollama, Strata

`llama-server` in **router mode**: one OpenAI-compatible `/v1` at `http://llama:8080/v1` in front of
every model in `ai/llama/presets.ini`, each loaded on its first request (one at a time,
`--models-max 1`). More control than [Ollama](./ollama.md) over each model's flags, the KV cache
above all.

## Setup

`EXIST_IS_AI_LLAMA=true` in `.env.shared`, then `./existential.sh && docker compose up -d llama`.
`./existential.sh` makes `ai/llama/presets.ini` from `presets.exist.ini`: one `[section]` per
model, its keys `llama-server` flags without the `--`, `[*]` for all of them. A model's GGUF
downloads to `volumes/llama_models_cache` on its first request. Extra router flags go in
`LLAMA_ARGS` (`ai/llama/.env`). Calls take the stack's key (`EXIST_FLEET_SECRET`).

Point the stack at it with `EXIST_MODEL_URL=http://llama:8080/v1` and `EXIST_MODEL_CHAT` set to a
section name. Presets, the V-cache rule and a dedicated GPU box:
[AI box → llama.cpp in router mode](../hosting/ai-box.md#llamacpp-in-router-mode).
