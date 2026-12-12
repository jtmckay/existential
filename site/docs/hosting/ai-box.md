---
service: ai/ai-box
sidebar_position: 13
---

# A Separate AI Box

The stack does not have to share a machine with its GPU. Models, image generation and speech
can run on another box, `<ai-box>` below, and the stack reaches them over a URL. This page walks
through one real setup: a single 24 GB card, rootless podman with NVIDIA CDI, llama.cpp in
router mode, ComfyUI, Qwen3-TTS, and a GLiNER classifier on CPU.

On `<ai-box>` the stack runs only what serves the card: `automation-host` (the lease) and
`ai-box-gate` (`ai/ai-box`, below); the rest of the stack only ever sees the addresses below. Which keys exist and how they fall back is in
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
however long it takes, and switching away from ComfyUI waits (up to 12 hours) for its queue,
work sent to it outside any lease included; a ComfyUI that stops answering for two minutes
fails the swap instead of holding the card. A cron that uses the card and fires more often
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
podman or docker: **every GPU service on the box is a container `lease_gpu` runs itself**
(`scripts/containers.sh`), nothing else. ComfyUI and llama.cpp run all the time and are freed by
unloading their models; TTS, Strata and WhisperX run only for their lease. Each is the image of
its `ai/<name>` service, its data in `volumes/`: the box needs this checkout and nothing else. It reads `.decree/.env` on the box, each section below naming
its keys; `AI_BOX_LLAMA_URL`, `AI_BOX_COMFYUI_URL` and `AI_BOX_TTS_URL` set the ports, when not
`localhost:8080`, `:8188` and `:8000`. It runs in [`automation-host`](./host-daemon.md), which
reaches the box's engine through its socket and its `localhost` at `host.docker.internal`.

None of these servers asks for a key, so none publishes a port: they share the `ai-box`
network behind **`ai-box-gate`**, the `ai/ai-box` service, a Caddy container that publishes
each one's port (8188, 8080, 8000, 8090, 8081, 8002) and lets a request through only with the
fleet secret, `Authorization: Bearer <EXIST_FLEET_SECRET>`. The stack's own calls send it. In a
browser (ComfyUI's page), sign in as `fleet` with the secret as the password. Turn it on on the
box, with the network it shares with the lease's containers:

```bash
./existential.sh service on ai-box   # EXIST_IS_AI_AI_BOX=true
docker compose up -d ai-box-gate
```

A port something else on the box already uses: change it in `ai/ai-box/docker-compose.yml`
(rendered) and in the address key below that names it.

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
`AI_BOX_SERVICES` in `.decree/.env` (default `llm,comfy,tts`) is what the box offers: take one
out to [move it to another host](./controller-and-workers.md#moving-a-service-to-another-host).
The `llm`, `strata` and `tts` offers list their `models` (tts: the one `AI_BOX_TTS_COMMAND` runs).

### Images and video for any host

With the `comfy` plugin on too (`./existential.sh plugin on comfy`), the box runs the
[comfy machine](../ai/comfyui.md) itself, so a host with nothing but curl can use ComfyUI:

| Call | What it does |
|---|---|
| `POST /comfy/<type>/<name>` | Run workflow `<type>` with the body as the prompt (`/<image>` and `/<image>/<last>` for the image forms); the answer's `id` is the run |
| `GET /comfy/run/<id>` | `{state: waiting\|running\|done\|failed, files: [{filename, url}], error}`, each `url` ComfyUI's `/view` of one output to download; `waiting` while the GPU is busy |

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
OpenAI-compatible `/v1`. `lease_gpu` runs it as `ai-box-llama`, the [`ai/llama`](../ai/llama.md) service's image,
its presets `ai/llama/presets.ini` (made from `presets.exist.ini` on first use, yours to edit)
and its downloads in `volumes/llama_models_cache`:

```bash
# .decree/.env on <ai-box>
AI_BOX_LLAMA_ARGS=-ngl 99 -fa on --models-max 1   # the router's own flags (this is the default)
```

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

ComfyUI runs on the box as `lease_gpu`'s container `ai-box-comfyui`, the
[`ai/comfyui`](../ai/comfyui.md) service's image. Its whole install (code, `models/`,
`custom_nodes/`, `input/`, `output/`, `user/`) is `volumes/comfyui_data`, the stack service's own
volume, unpacked there on the first start. Nothing to clone:

```bash
# .decree/.env on <ai-box>
AI_BOX_COMFYUI_ARGS=                      # extra ComfyUI flags, if any
```

Create ComfyUI's, llama.cpp's and GLiNER's containers once; they restart always, so the
container engine brings them back after every reboot:

```bash
docker exec automation-host bash .decree/machines/lease_gpu/scripts/containers.sh up
```

Run it again after removing one, to recreate it (with the image its `ai/` folder names now).

It serves on `:8188` behind the gate; on another port, set `AI_BOX_COMFYUI_URL` in `.decree/.env`.
For `https://comfyui.<domain>`, point the controller's Caddy at it: `CADDY_COMFYUI_UPSTREAM=<ai-box>:8188`
in `hosting/caddy/.env` there, then `./existential.sh && docker compose up -d caddy`; the browser
then asks for the gate's login (`fleet`, the fleet secret). The other hosts lease it; on
each, `EXIST_IS_AI_COMFYUI=false` keeps a local one from starting.

The workflows stay in this repo. The checkpoints they name must exist on the box, under
`volumes/comfyui_data/ComfyUI/models/`. See
[ComfyUI → Using a ComfyUI you already run](../ai/comfyui.md#using-a-comfyui-you-already-run).
A `comfy` lease frees the card first: `--models-max 1` keeps one model loaded, not zero.

## Strata, a fourth mode

[Strata](../ai/strata.md) serves a mixture-of-experts model too big for the card across VRAM,
RAM and SSD. Unlike llama.cpp it loads its model when it starts, so on an AI box the lease runs
it: a `strata` lease stops everything else and starts Strata, and any other mode stops it. It
is the `ai/strata` service's image and model pack, in a container of the lease's own
(`ai-box-strata`), so leave the `strata` service off on the box: compose's `up -d` would start
it again behind the lease. Its downloads stay in `volumes/strata_cache`.

```bash
# .decree/.env on <ai-box>
AI_BOX_SERVICES=llm,comfy,tts,strata
AI_BOX_STRATA_FAMILY=qwen
AI_BOX_STRATA_MODEL=IQ3_S
# AI_BOX_STRATA_PORT=8081   # where it listens on the box (8080 is llama.cpp's)
AI_BOX_STRATA_CONTEXT=262144  # the model's full context (default 65536)
# AI_BOX_STRATA_MEMORY=64g    # its RAM cap (the default)
```

Strata fills the RAM it is given with cached experts. On a 24 GB card, 64 GB serves the full
262144 context at full speed (about 100 tokens/s; a 250k-token prompt in about 90 s) and uses
about 57 GiB of it. Below about 64 GB Strata keeps more of its context in VRAM, which leaves
less room for experts and slows it down; more than 64 GB gains nothing. Less RAM means more reads
from the SSD, not a failure. Its key is `EXIST_FLEET_SECRET` from the box's `.env.shared`, the same on every host that calls
it. A lease that starts Strata is granted once it serves a model, which takes minutes; fetch a
new pack first (`ai/strata`'s own `docker compose up -d strata` on the box, then stop it) so a
download never runs inside a lease. A host whose model calls should go to Strata sets its
`EXIST_MODEL_CHAT` to the id Strata serves (`./existential.sh run peers strata --json` lists it).

## WhisperX, for transcription

With `whisperx` in `AI_BOX_SERVICES`, the box transcribes for every host: a `whisperx` lease stops
everything else and starts the `ai/whisperx` service's image in a container of the lease's own
(`ai-box-whisperx`, on `AI_BOX_WHISPERX_PORT`, default 8002), so leave the `whisperx` service off
on the box. Any other mode stops it. Its models download to `volumes/whisperx_cache` on the first
task. [`transcribe`](../flows/voice-and-photos.md) on any host leases it, uploads the recording, and deletes
the task on the box once it has the transcript. `transcribe` labels speakers, so the box needs
`AI_BOX_WHISPERX_HF_TOKEN` (the token `ai/whisperx` documents): without it every task fails.

## TTS, a lease like the others

Qwen3-TTS needs most of the card while it runs, so it runs only under a `tts` lease. The lease
frees everything else, then starts the `ai-box-tts` container, the [`ai/qwen3-tts`](../ai/qwen3-tts.md)
service's image (built on the box from its Dockerfile, Qwen3-TTS at a pinned commit, again when
that changes); it is granted once the server answers on `AI_BOX_TTS_URL`
(default `http://localhost:8000`). Any other mode stops the container. Released, it stays up
until another mode needs the card, so the next TTS lease is granted at once.

Nothing to clone or set: it runs the VoiceDesign model. The model downloads to
`volumes/qwen3_tts_cache` the first time the server starts (a few GB), and the first lease builds
the image too, so it is slow. Another model or flags replace its command, in `.decree/.env`
(keep `--port 8000`, the gate's; without FlashAttention 2, keep `--no-flash-attn`):

```bash
AI_BOX_TTS_COMMAND=qwen-tts-demo Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice --device cuda:0 --dtype bfloat16 --no-flash-attn --ip 0.0.0.0 --port 8000
```

`VoiceDesign` makes a voice from a description; the README's other models are `CustomVoice`
(its named speakers) and `Base` (clones a voice from a sample). The server answers on `:8000`,
the Gradio UI and its API.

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
   `podman ps` on the box lists `ai-box-tts`, and `curl -I http://<ai-box>:8000/` answers.
2. `jq . .decree/machines/lease_gpu/state/status/resources/gpu.json` shows mode `tts` and one
   holder.
3. `./existential.sh run peers release <ai-box> tts "$id"`: the holders list is empty. A lease
   in another mode stops the container, and `nvidia-smi` shows the memory back.

A run that failed is in `decree status`, its log under `.decree/runs/<id>/`.

## GLiNER on CPU

The [GLiNER](../ai/gliner.md) classifier runs on the CPU, so it uses no VRAM and can stay up
next to everything else. A decree machine can use it as a typed router, a classifier that picks
one of the labels it is given. Add `gliner` to `AI_BOX_SERVICES` and `containers.sh up` runs it
as `ai-box-gliner`, behind the gate on `:8090`, its model in
`volumes/gliner_cache`. Like TTS, it has no stack key.

## Summary of stack keys

| Service on `<ai-box>` | Stack keys |
|---|---|
| llama.cpp router | `EXIST_MODEL_*` set to model ids it offers (leased), `EXIST_MODEL_URL` for apps that cannot lease, `EXIST_IS_AI_OLLAMA=false` |
| ComfyUI | `EXIST_IS_AI_COMFYUI=false` (leased) |
| Qwen3-TTS | none (lease it: `tts`) |
| GLiNER | none |

Then `./existential.sh && docker compose up -d`. `./existential.sh run peers` on any host lists what
each box offers.
