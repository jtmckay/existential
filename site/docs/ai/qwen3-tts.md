---
service: ai/qwen3-tts
sidebar_position: 3
---

# Qwen3-TTS

- Source: https://github.com/QwenLM/Qwen3-TTS
- License: Apache-2.0
- Alternatives: [Chatterbox](./chatterbox.md), [wyoming-piper](./wyoming-piper.md)

Expressive speech: a voice made from a description (`VoiceDesign`, the default), named speakers
(`CustomVoice`) or a voice cloned from a sample (`Base`). Its demo server serves a Gradio UI and
its API at `http://qwen3-tts:8000`. It needs most of a 24 GB card while it runs, and CUDA.

## Setup

`EXIST_IS_AI_QWEN3_TTS=true` in `.env.shared`, then `./existential.sh && docker compose up -d --build qwen3-tts`.
The image is built here from `ai/qwen3-tts/Dockerfile`, Qwen3-TTS at the commit its
`QWEN3_TTS_REF` pins (it publishes no image or releases). The model downloads to
`volumes/qwen3_tts_cache` on the first start (a few GB). Another model: the `command:` in its
compose file.

On an [AI box](../hosting/ai-box.md#tts-a-lease-like-the-others) it runs only under a `tts` lease.
