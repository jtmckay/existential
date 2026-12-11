---
name: transcribe
x-exist-project: automation
needs:
  - fleet
# A recording you add anywhere in the workspace but ai/ (what automations write).
x-exist-handlers:
  - match: "**/*.[Mm][Pp]3"
    changes: [created, modified]
    quiet: 30
  - match: "**/*.[Mm]4[Aa]"
    changes: [created, modified]
    quiet: 30
  - match: "**/*.[Ww][Aa][Vv]"
    changes: [created, modified]
    quiet: 30
machine:
  description: Transcribe a recording added to the workspace with WhisperX, each speaker labelled, to workspace/ai/text/<the recording's path>.txt, where search and every agent find it.
  data:
    path: {type: string, default: ""}
    change: {type: string, default: ""}
  initial: transcribe
  states:
    transcribe:
      invoke: transcribe
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
scripts:
  transcribe.sh: |
    #!/usr/bin/env bash
    # transcribe — a recording, by WhisperX with speaker labels, to ai/text/<its path>.txt.
    # Optional env: WHISPERX_MODEL, WHISPERX_MIN_SPEAKERS, WHISPERX_MAX_SPEAKERS (whisperx-transcribe.ts).
    set -euo pipefail
    path="${DECREE_DATA_PATH:?run by the file handler, with a path}"
    case "$path" in ai/*) echo "transcribe: $path is the stack's own; skipped"; exit 0 ;; esac
    [ -f "$path" ] || { echo "transcribe: $path is gone"; exit 0; }

    # The host that offers whisperx, under its lease: the recording is uploaded to it, and the
    # task it leaves there is deleted once read (whisperx-transcribe.ts). No fleet: this host's own.
    # shellcheck source=/dev/null
    source .decree/lib/fleet.sh
    rc=0; fleet_use whisperx || rc=$?
    case "$rc" in
      0) export WHISPERX_URL="$FLEET_URL" WHISPERX_DEVICE=cuda ;;
      3) ;;
      *) echo "transcribe: no host that offers whisperx would lease it" >&2; exit 1 ;;
    esac
    trap 'fleet_done whisperx' EXIT

    text="$(FILE_PATH="$path" .decree/lib/node_modules/.bin/tsx .decree/lib/whisperx-transcribe.ts)"
    out="ai/text/${path}.txt"
    mkdir -p "$(dirname "$out")"
    printf '%s\n' "$text" > "$out"
    echo "transcribe: $out"
x-exist-lib:
  whisperx-transcribe.ts: |
    // Transcribes an audio file via WhisperX-FastAPI with speaker diarization and
    // prints a speaker-labelled transcript to stdout. Called by the transcribe machine.
    //
    // WhisperX-FastAPI is asynchronous: upload the file to /speech-to-text
    // (which runs the full transcribe → align → diarize pipeline), then poll
    // /task/{id} until it completes. Diarization (pyannote) requires the service's
    // HF_TOKEN to be set — without it the task fails.
    //
    // Required env:
    //   FILE_PATH             the audio file, read here and uploaded
    //
    // Optional env:
    //   WHISPERX_URL          base URL (default http://whisperx:8000)
    //   WHISPERX_MODEL        whisper model (default large-v3; match the service env)
    //   WHISPERX_LANGUAGE     ISO 639-1 language hint (default en)
    //   WHISPERX_DEVICE       cuda | cpu (default: derived from EXIST_GPU_VENDOR)
    //   WHISPERX_COMPUTE_TYPE int8 | float16 | float32 (default int8)
    //   WHISPERX_MIN_SPEAKERS / WHISPERX_MAX_SPEAKERS  diarization speaker bounds
    //   WHISPERX_TIMEOUT_SEC  max seconds to wait for the task (default 1800)
    //   WHISPERX_POLL_SEC     poll interval in seconds (default 5)

    import { readFileSync } from "node:fs";
    import { basename } from "node:path";

    type Segment = { start: number; end: number; text: string | null; speaker: string | null };

    const env = process.env;
    const base = (env.WHISPERX_URL ?? "http://whisperx:8000").replace(/\/$/, "");
    const filePath = env.FILE_PATH ?? "";
    const model = env.WHISPERX_MODEL || env.WHISPER_MODEL || "large-v3";
    const language = env.WHISPERX_LANGUAGE || "en";
    const timeoutSec = Number(env.WHISPERX_TIMEOUT_SEC ?? 1800);
    const pollSec = Number(env.WHISPERX_POLL_SEC ?? 5);

    // WhisperX's async endpoints do NOT read the service's DEVICE/COMPUTE_TYPE env —
    // those only reach the OpenAI-compatible /v1 path. Every WhisperModelParams field
    // is a query param with a hardcoded default (device=cuda, compute_type=float16),
    // so not sending them means a GPU-less host fails every task with "CUDA driver
    // version is insufficient for CUDA runtime version" while /health still says ok.
    // As in src/generate-compose.ts: only nvidia is cuda; a blank vendor (never asked) is CPU.
    const vendor = (env.EXIST_GPU_VENDOR ?? "").trim().toLowerCase();
    const isNvidia = vendor === "nvidia";
    // CTranslate2 has CUDA and CPU backends and no ROCm one, so amd is CPU here too —
    // the same reason ai/whisperx/docker-compose.exist.yml's x-exist-gpu.amd sets DEVICE=cpu.
    const device = env.WHISPERX_DEVICE || (isNvidia ? "cuda" : "cpu");
    // int8 is the only compute type valid on both backends, and matches the service's
    // own COMPUTE_TYPE. float16 on CPU errors outright.
    const computeType = env.WHISPERX_COMPUTE_TYPE || "int8";

    const sleep = (s: number) => new Promise((r) => setTimeout(r, s * 1000));

    // Collapse consecutive same-speaker segments into one "[SPEAKER_xx] text" line.
    function formatTranscript(segments: Segment[]): string {
      const lines: string[] = [];
      let speaker = "";
      let buffer: string[] = [];
      const flush = () => {
        if (buffer.length) {
          lines.push(`[${speaker || "SPEAKER_?"}] ${buffer.join(" ").replace(/\s+/g, " ").trim()}`);
        }
        buffer = [];
      };
      for (const seg of segments) {
        const text = (seg.text ?? "").trim();
        if (!text) continue;
        const who = seg.speaker ?? speaker; // null speaker → continuation of current
        if (who !== speaker) {
          flush();
          speaker = who;
        }
        buffer.push(text);
      }
      flush();
      return lines.join("\n");
    }

    (async () => {
      if (!filePath) {
        console.error("FILE_PATH is required");
        process.exit(1);
      }

      // Kick off the async diarized pipeline. model/language/device/compute_type and
      // the speaker bounds are query params; the audio is the multipart form's file.
      const qs = new URLSearchParams({ model, language, device, compute_type: computeType });
      if (env.WHISPERX_MIN_SPEAKERS) qs.set("min_speakers", env.WHISPERX_MIN_SPEAKERS);
      if (env.WHISPERX_MAX_SPEAKERS) qs.set("max_speakers", env.WHISPERX_MAX_SPEAKERS);

      const form = new FormData();
      form.append("file", new Blob([readFileSync(filePath)]), basename(filePath));

      // The fleet secret: a GPU box's WhisperX is behind its gate (lease_gpu), which asks for it.
      const headers: Record<string, string> = env.EXIST_FLEET_SECRET ? { authorization: `Bearer ${env.EXIST_FLEET_SECRET}` } : {};
      const submit = await fetch(`${base}/speech-to-text?${qs.toString()}`, {
        method: "POST",
        headers,
        body: form,
      });
      if (!submit.ok) {
        console.error(`WhisperX submit error (${submit.status}): ${await submit.text()}`);
        process.exit(1);
      }
      const { identifier } = (await submit.json()) as { identifier?: string };
      if (!identifier) {
        console.error("WhisperX returned no task identifier");
        process.exit(1);
      }

      // Poll until the task finishes or we hit the timeout.
      // The task, and its transcript, are deleted from WhisperX's database once read: the
      // transcript lives in ai/text/, so nothing piles up on the host that ran it.
      const forget = () => fetch(`${base}/task/${identifier}/delete`, { method: "DELETE", headers }).catch(() => {});

      const deadline = Date.now() + timeoutSec * 1000;
      while (Date.now() < deadline) {
        await sleep(pollSec);
        // A busy server can drop a poll's connection (loading a model holds its loop): ask again.
        const poll = await fetch(`${base}/task/${identifier}`, { headers }).catch(() => null);
        if (!poll) continue;
        if (!poll.ok) {
          console.error(`WhisperX poll error (${poll.status}): ${await poll.text()}`);
          process.exit(1);
        }
        const task = (await poll.json()) as {
          status: string;
          result?: { segments?: Segment[]; transcript?: { segments?: Segment[] } };
          error?: string;
        };

        if (task.status === "completed") {
          const segments = task.result?.segments ?? task.result?.transcript?.segments ?? [];
          process.stdout.write(formatTranscript(segments));
          await forget();
          return;
        }
        if (task.status === "failed") {
          console.error(`WhisperX task failed: ${task.error ?? "unknown error"}`);
          await forget();
          process.exit(1);
        }
        // queued | processing → keep polling
      }

      console.error(`WhisperX task ${identifier} did not finish within ${timeoutSec}s`);
      process.exit(1);
    })();
---
# transcribe

A recording you add to the workspace (outside `ai/`) is transcribed by WhisperX, each speaker
labelled, to `workspace/ai/text/<the recording's path>.txt`. With a fleet, it runs on the host
that offers `whisperx` (a GPU box's `lease_gpu`), under its lease: the recording is uploaded to
it, and the task is deleted there once the transcript is read. With none, this host's own
`ai/whisperx`.
