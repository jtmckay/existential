---
machine: repo_develop
---
# Voice memos and photos become text

## Overview

A voice memo is never played back; a photo of a whiteboard is never found again. What was
recorded or photographed becomes text in `workspace/ai/text/`, where search and every agent
find it.

## Outcome

- Each is a machine its file handlers start: a file added anywhere in the workspace but `ai/`,
  however it got there (saved, synced, uploaded through Nextcloud), with no download step.
- `transcribe`: WhisperX transcribes a recording (mp3, m4a, wav), speakers labelled (a free
  HuggingFace token, which WhisperX's setup asks for), to `ai/text/<its path>.txt`. The file is
  uploaded to WhisperX, which fetches nothing. Needs a GPU.
- `ocr`: the vision model (`EXIST_MODEL_VISION`, at the model address) reads an image (jpg,
  png, webp, heic) to `ai/text/<its path>.txt`. `ollama_pull` pulls a model by role, or
  rebuilds it with a context window, for a local Ollama.
- Guide: *Voice and Photos*; Technical: *File Handlers*.

## Constraints

- They write only under `workspace/ai/`, never over the original and never in `notes/`, and
  skip what is already under `ai/`, so their output never starts another run.

## Acceptance Criteria

- **Given** `./existential.sh test file-handlers`
  **Then** it exits 0
- **Given** `./existential.sh validate conventions`
  **Then** it passes
