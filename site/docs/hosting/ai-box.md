---
service: ai/ai-box
sidebar_position: 13
---

# A Separate AI Box

The stack does not have to share a machine with its GPU. Models, image generation and speech
can run on another box, `<ai-box>` below, and the stack reaches them over a URL. This page walks
through one real setup: a single 24 GB card, rootless podman with NVIDIA CDI, llama.cpp in
router mode, ComfyUI, Qwen3-TTS, and a GLiNER classifier on CPU.

On `<ai-box>` the stack runs what serves the card: its AI services, `automation-host` (the
lease) and `ai-box-gate` (`ai/ai-box`, below); the rest of the stack only ever sees the addresses
below. Which keys exist and how they fall back is in
[Configuration → Endpoints](../configuration.md#endpoints--where-model-calls-go).

## One card, taken in turns

One 24 GB card fits **one** GPU-heavy service at a time, and no service on the box knows another
is there: llama.cpp does not unload for ComfyUI, ComfyUI does not free memory for TTS, and a
service that cannot get its VRAM fails on its first request. `lease_gpu` makes the switch
for you. Turn it on in the box's own checkout (`./existential.sh plugin on lease_gpu`), and its host
daemon gets `lease_gpu`, decree's `decree_lease` with one resource, `gpu`, in mode `llm`,
`comfy`, `tts`, `strata`, `whisperx` or `free` (none of them: the card is yours). A lease in one mode frees
the card first: the llama.cpp router unloads its models, ComfyUI finishes its queue and
unloads, TTS, Strata and WhisperX stop. A `tts`, `strata` or `whisperx` lease then starts its server. Up to four
leases share it in one mode; another mode waits for them, and after 30 minutes in one mode a
lease for another is next. A busy card is a wait, never an error: a lease waits its turn
however long it takes, and switching away from ComfyUI waits (up to an hour) for its queue,
work sent to it outside any lease included; a ComfyUI that stops answering for two minutes
fails the swap instead of holding the card. A host that cannot grant is not a wait: a lease
whose host stops reporting, or that the card no longer lists after 30 minutes unchanged, is given up, and the
call fails saying why, with no other address tried; a news or meal plan run takes its model
step again after 5, 15 and 30 minutes. A lease that ends always says so in its status, even
when its host ran out of processes. A cron that uses the card and fires more often
than it may wait declares `queue: 1` on its machine, so the runs it fires while one waits are
skipped, not stacked.

```bash
decree emit --machine lease_gpu --param resource=gpu --param mode=comfy --param holder=me </dev/null
# ... the lease's id is printed; when its status says granted, use the card ...
decree reply <lease id> release
```

Only work that asks takes part. A chat request or a ComfyUI prompt sent straight to the box
still loads its model, so keep llama.cpp at `--models-max 1` (loading a model unloads the last)
and check `nvidia-smi` when a request fails for memory. `lease_gpu` needs Linux (`flock`) and
podman or docker.

**Every AI service on the box is its own `ai/<name>` service**, turned on the usual way, and
what the box has on is what it offers the other hosts. Each one's settings are in its own
`ai/<name>/.env` and rendered `docker-compose.yml`, the only place to change them. ComfyUI,
llama.cpp and GLiNER run all the time, and the lease frees the card by unloading their models;
TTS, Strata and WhisperX run only for their lease, which starts and stops them by name
(`docker compose --profile lease up -d qwen3-tts`). With the AI box on, those three are behind compose's `lease`
profile, so a plain `docker compose up -d` leaves them alone. `lease_gpu` runs in
[`automation-host`](./host-daemon.md), which reaches each service by its container name and the
box's engine through its socket.

None of them publishes a port. **`ai-box-gate`**, the `ai/ai-box` service, is a Caddy container
that publishes each one's port (8188, 8080, 8000, 8090, 8081, 8002, and 8181 for
[qmd-library](../ai/qmd-library.md)'s search) and lets a request through only with the fleet
secret, `Authorization: Bearer <EXIST_FLEET_SECRET>`. The stack's own calls send it. In a browser (ComfyUI's page), sign in as `fleet` with the secret as the password. Turn
it on with the services the box runs:

```bash
./existential.sh service on ai-box llama comfyui qwen3-tts gliner   # and strata, whisperx
./existential.sh && docker compose up -d
```

Turning `ai-box` on turns Ollama off, and says so: llama.cpp serves the models here, and Ollama
would hold the card outside any lease. A port something else on the box already uses: change it
in `ai/ai-box/docker-compose.yml` (rendered); the box offers the port it says.

### From another host

With [decree-go](#leases-from-another-host) in front of the box's `.decree`, the
lease is served over HTTP too, each call with the bearer secret:

| Call | What it does |
|---|---|
| `POST /gpu/<mode>/<client>` | Ask for the card in mode `llm`, `comfy`, `tts`, `strata` or `whisperx`; the answer's `id` is the lease |
| `POST /gpu/hold/<mode>/<duration>` | A person's hold, as holder `manual`: `30m`, `1h`, `2h` or `4h` in any mode, `free` too, unless released. The controller's [GPUs page](../ai/model-gateway.md#the-gpus-page) is its button |
| `GET /gpu/lease/<id>` | The lease's status: its `state` is `granted` or `held` once it holds the card |
| `POST /gpu/lease/<id>/release` | Give it back (`/renew`: keep it for its duration again) |
| `GET /gpu` | The card: its mode, holders and line |

The box also tells the other hosts what it serves and where to lease it, in each report, so
they find it by asking the controller: `./existential.sh run peers` on any host
([Peers](./controller-and-workers.md#peers-what-the-other-hosts-offer)). The stack's own
model calls and ComfyUI runs lease it this way on their own ([Leases](./controller-and-workers.md#leases)).
What the box has on is what it offers: turn one off to
[move it to another host](./controller-and-workers.md#moving-a-service-to-another-host).
The `llm`, `strata` and `tts` offers list their `models` (tts: the one its command runs). A box
offers TTS, Strata and WhisperX only with its lease API on ([below](#leases-from-another-host)):
nothing else starts them.

### Images and video for any host

With the `comfy` plugin on too (`./existential.sh plugin on comfy`), the box runs the
[comfy machine](../ai/comfyui.md) itself, so a host with nothing but curl can use ComfyUI:

| Call | What it does |
|---|---|
| `POST /comfy/<type>/<name>` | Run workflow `<type>` with the body as the prompt (`/<image>` and `/<image>/<last>` for the image forms); the answer's `id` is the run |
| `GET /comfy/run/<id>` | `{state: waiting\|running\|done\|failed, files: [{filename, url, path}], error}`, each `url` ComfyUI's `/view` of one output to download and `path` its copy in the workspace's `ai/comfy/`; `waiting` while the GPU is busy |

The run takes the `comfy` lease itself. The box's `comfy` offer then carries `generate` (where to
POST, on its [host API](../decree/host-api.md)) and `workflows` (the types). It needs `node` (22.18 or later) or `tsx`, and `yq`, on the host
daemon's `PATH`.

## GPU containers: rootless podman with CDI

With the NVIDIA Container Toolkit installed, generate the CDI spec once
(`sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml`). After that a rootless container
gets the card with `--device nvidia.com/gpu=all`, without a daemon or root. Re-run the generate
step after a driver upgrade.

## llama.cpp in router mode

Started with no `-m`, `llama-server` runs as a **router**. It loads the model each request
names, from a preset file, in a child process of its own. Every model then sits behind one
OpenAI-compatible `/v1`. It is the [`ai/llama`](../ai/llama.md) service, its presets
`ai/llama/presets.ini` (yours to edit), its downloads in `volumes/llama_models_cache`, and
its router flags `--models-max 1 -ngl 99 -fa on`, plus `LLAMA_ARGS` in `ai/llama/.env`.

The presets are an INI file. Each section is a model name, and its keys are `llama-server`
flags without the leading `--`. `[*]` holds what every model shares:

```ini
[*]
flash-attn = on

[<chat-model>]
hf-repo = <org>/<repo>-GGUF:<quant>
ctx-size = 65536
cache-type-k = q8_0
cache-type-v = q8_0

```

**The V-cache type is set per model, never on the command line.** The router passes its own
command-line flags to every model it starts, so a flag there applies to all of them. A
quantized V cache only works with flash attention, and not every model supports that, so a
global `--cache-type-v` breaks those models. In the preset, each model keeps the cache that
suits it. The KV cache is also where a long context costs VRAM, which makes it the setting most
worth tuning for each model.

The section name is the model name the stack sends, so set the *Model Selection* keys to those
names:

```bash
EXIST_IS_AI_OLLAMA=false                  # nothing local to pull or serve
EXIST_MODEL_URL=http://<ai-box>:8080/v1
EXIST_MODEL_CHAT=<chat-model>             # a [section] in presets.ini
EXIST_MODEL_VISION=<chat-model>           # its section needs an mmproj = projector
```

The rules in [Configuration → Models](../configuration.md#models) still apply, the 64k context
floor included. Only ollama enforces them for you, so here they are yours to keep.

## ComfyUI

ComfyUI is the [`ai/comfyui`](../ai/comfyui.md) service. Its whole install (code, `models/`,
`custom_nodes/`, `input/`, `output/`, `user/`) is `volumes/comfyui_data`, unpacked there on the
first start; extra flags are `COMFYUI_ARGS` in `ai/comfyui/.env`.

It serves on `:8188` behind the gate. For `https://comfyui.<domain>`, point the controller's
Caddy at it: `CADDY_COMFYUI_UPSTREAM=<ai-box>:8188` in `hosting/caddy/.env` there, then
`./existential.sh && docker compose up -d caddy`; the browser then asks for the gate's login
(`fleet`, the fleet secret). The other hosts lease it; on each, `EXIST_IS_AI_COMFYUI=false` keeps
a local one from starting.

The workflows stay in this repo. The checkpoints they name must exist on the box, under
`volumes/comfyui_data/ComfyUI/models/`. See
[ComfyUI → Using a ComfyUI you already run](../ai/comfyui.md#using-a-comfyui-you-already-run).
A `comfy` lease frees the card first: `--models-max 1` keeps one model loaded, not zero.

## Strata, a fourth mode

[Strata](../ai/strata.md) serves a mixture-of-experts model too big for the card across VRAM,
RAM and SSD. Unlike llama.cpp it loads its model when it starts, so on an AI box the lease runs
it: a `strata` lease stops everything else and starts the `strata` service, and any other mode
stops it. Its pack is `STRATA_FAMILY` and `STRATA_MODEL` in `ai/strata/.env`, its context
`EXIST_MODEL_CHAT_NUM_CTX` (262144 for the model's full context), its downloads
`volumes/strata_cache`.

Strata fills the RAM it is given with cached experts, and plans from the host's RAM, so keep its
memory limit (96G in its `docker-compose.yml`) above what the pack needs. On a 24 GB card, about
64 GB serves the full 262144 context at full speed (about 100 tokens/s; a 250k-token prompt in
about 90 s). Less RAM means more reads from the SSD, not a failure. Its key is
`EXIST_FLEET_SECRET` from the box's `.env.shared`, the same on every host that calls it. A lease
that starts Strata is granted once it serves a model, which takes minutes; fetch a new pack first
(`docker compose --profile lease up -d strata` on the box, then `docker compose --profile lease stop strata`) so a download never
runs inside a lease. A host whose model calls should go to Strata sets its `EXIST_MODEL_CHAT` to
the id Strata serves (`./existential.sh run peers strata --json` lists it).

## WhisperX, for transcription

With the `whisperx` service on, the box transcribes for every host: a `whisperx` lease stops
everything else and starts it, and any other mode stops it. Its models download to
`volumes/whisperx_cache` on the first task. [`transcribe`](../flows/voice-and-photos.md) on any
host leases it, uploads the recording, and deletes the task on the box once it has the
transcript. `transcribe` labels speakers, so the box needs `WHISPERX_HF_TOKEN` in
`ai/whisperx/.env`: without it every task fails.

## TTS, a lease like the others

Qwen3-TTS needs most of the card while it runs, so it runs only under a `tts` lease. The lease
frees everything else, then starts the [`ai/qwen3-tts`](../ai/qwen3-tts.md) service (built on the
box from its Dockerfile, Qwen3-TTS at a pinned commit); it is granted once the server answers.
Any other mode stops it. Released, it stays up until another mode needs the card, so the next
TTS lease is granted at once.

It runs the VoiceDesign model, downloaded to `volumes/qwen3_tts_cache` the first time the server
starts (a few GB), so the first lease is slow. Another model or flags is its `command:` in
`ai/qwen3-tts/docker-compose.yml` (keep `--port 8000`; without FlashAttention 2, keep
`--no-flash-attn`). `VoiceDesign` makes a voice from a description; the README's other models
are `CustomVoice` (its named speakers) and `Base` (clones a voice from a sample). The server
answers on `:8000`, the Gradio UI and its API.

## Leases from another host

For another host to take a lease, the box needs its lease API, the [host API](../decree/host-api.md):
decree-go, pulled as an image and run by Compose, in front of the box's `.decree` on
`:8801` with the fleet's secret ([Leases](./controller-and-workers.md#leases)). One command turns
it on and starts it; it comes back with the container engine after every reboot, and each host
plugin adds its endpoints at each `./existential.sh`:

```bash
./existential.sh run fleet api
```

It only queues messages; the host daemon runs them.

Another host's decree scripts then take and give back leases through the `fleet` lib
([Leases](./controller-and-workers.md#leases)), or by hand:

```bash
id=$(./existential.sh run peers lease <ai-box> tts my-job)
# ... generate speech at http://<ai-box>:8000 ...
./existential.sh run peers release <ai-box> tts "$id"
```

**There is no stack key for TTS.** The stack's own speech is wyoming-piper on CPU
([Speech has no endpoint keys](../configuration.md#speech-has-no-endpoint-keys)), so whatever
calls Qwen3-TTS leases it and uses the box's address directly.

## Checking it works

With `automation-host` running and `lease_gpu` on:

1. `id=$(./existential.sh run peers lease <ai-box> tts check)` returns once TTS answers:
   `podman ps` on the box lists `qwen3-tts`, and `curl -I http://<ai-box>:8000/` answers.
2. `jq . .decree/machines/lease_gpu/state/status/resources/gpu.json` shows mode `tts` and one
   holder.
3. `./existential.sh run peers release <ai-box> tts "$id"`: the holders list is empty. A lease
   in another mode stops the container, and `nvidia-smi` shows the memory back.

A run that failed is in `decree status`, its log under `.decree/runs/<id>/`.

## GLiNER on CPU

The [GLiNER](../ai/gliner.md) classifier runs on the CPU, so it uses no VRAM and can stay up
next to everything else. A decree machine can use it as a typed router, a classifier that picks
one of the labels it is given. With the `gliner` service on, it runs behind the gate on `:8090`,
its model in `volumes/gliner_cache`. Like TTS, it has no stack key.

## Summary of stack keys

| Service on `<ai-box>` | Stack keys |
|---|---|
| llama.cpp router | `EXIST_MODEL_*` set to model ids it offers (leased), `EXIST_MODEL_URL` for apps that cannot lease |
| ComfyUI | `EXIST_IS_AI_COMFYUI=false` (leased) |
| Qwen3-TTS | none (lease it: `tts`) |
| GLiNER | none |

Then `./existential.sh && docker compose up -d`. `./existential.sh run peers` on any host lists what
each box offers.
