---
sidebar_position: 6
---

# Voice and Photos

Voice memos never played back. A photo of a whiteboard you'll never find again. These turn what
you recorded or photographed into text in `workspace/ai/text/`, under the file's own path, where
search and every agent can find it.

Both start from a file landing anywhere in the workspace but `ai/`: saved there, synced there,
or uploaded from your phone ([files from your phone](./one-place.md#files-from-your-phone)).

## Voice memos you actually read

Record a voice memo (mp3, m4a or wav). A transcript, with each speaker labelled, is saved for it.

```bash
./existential.sh service on whisperx
./existential.sh plugin on transcribe
docker compose up -d
```

Speaker labels need a free HuggingFace token: accept the model's terms at
https://huggingface.co/pyannote/speaker-diarization-community-1, and WhisperX's setup asks for
the token. Needs a GPU: [WhisperX](../ai/whisperx.md).

## Photograph it, and the text is yours

Photograph a receipt, a whiteboard or a page (jpg, png, webp or heic). Its text is saved a few
seconds after it lands. Every image is read, so keep images you don't want read, such as
generated ones, under `ai/`.

```bash
./existential.sh plugin on ocr
```

It reads with your vision model, `EXIST_MODEL_VISION`, at your model's address
([Configuration](../configuration.md#models)). With a local [Ollama](../ai/ollama.md),
`./existential.sh plugin on ollama_pull` pulls it. A scanner or a folder of old scans works too:
anything that writes into the workspace starts it.

How a file in the workspace becomes a job, and how to add your own step:
[File Handlers](../plugins/file-handlers.md).
