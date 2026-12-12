---
service: ai/ollama
sidebar_position: 2
---

# Ollama

Local model hosting: one of the servers `EXIST_MODEL_URL` can name, and what that URL points at
once Ollama is on. It is in Core, running the CPU tier's small model, `qwen3-vl:2b`, so a new
install works with no other model. With a hosted model instead, `./existential.sh service off
ollama`.

- Source: https://github.com/ollama/ollama
- License: [MIT](https://opensource.org/licenses/MIT)
- Alternatives: [llama.cpp](./llama.md), [Strata](./strata.md) (large MoE models beyond VRAM), vLLM, LocalAI, LM Studio

## Models

You do not pick models here. Model choice is global and lives in the *Model Selection* block of
`.env.shared`, filled in from a VRAM tier table by `./existential.sh run models` (Core starts on its CPU tier) — see
[Configuration → Models](../configuration.md#models).

The models are pulled for you: the `10-ollama-*`, `11-ollama-*` and `14-ollama-*` order files run as soon as
ollama answers `/api/tags`, once `ollama_pull` is on (a new install starts with it). Without it, pull manually:

```bash
./existential.sh run ollama pull-models
```

Migration `11` rebuilds the chat tag with `num_ctx=EXIST_MODEL_CHAT_NUM_CTX` (65536), because
ollama otherwise serves a much smaller default context and **truncates silently** — which reads
as the model forgetting its instructions rather than as an error. An agent's tool loop needs
64,000 tokens.

A running instance keeps the context it was loaded with, so after a rebuild evict it:

```bash
./existential.sh run ollama unload
```

## Where it runs

`EXIST_MODEL_URL` decides which server answers, as an OpenAI-compatible `/v1` URL, so the
models can live on a different
box — or a different server, such as llama.cpp — than the rest of the stack. Pulling, unloading
and the ollama probes run only while `EXIST_IS_AI_OLLAMA=true`. The `ollama.<domain>` Caddy
hostname is this host's ollama container. Details:
[Configuration → Endpoints](../configuration.md#endpoints--where-model-calls-go).

For GPU setup, see [Proxmox GPU](../hosting/proxmox.md).

## Diagnostics

```bash
./existential.sh run ollama test        # reachability, model presence, num_ctx, KV headroom
./existential.sh run ollama benchmark   # decode speed as context grows
```

