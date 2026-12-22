---
service: ai/comfyui
sidebar_position: 6
---

# ComfyUI

- Source: https://github.com/comfyanonymous/ComfyUI
- License: GPL-3.0
- Alternatives: Automatic1111, InvokeAI, Fooocus

Node-based Stable Diffusion UI for local GPU image generation. Workflows export as JSON and run over a REST API, so Decree can drive them.

## Overview

ComfyUI runs at `https://comfyui.EXIST_DOMAIN` (via Caddy) and `http://comfyui:8188` (container to container), on the local GPU.

The ComfyUI web frontend reports browser errors to Comfy's Sentry, and upstream offers no setting to turn that off.

## Using a ComfyUI you already run

Run it on a [GPU box](../hosting/ai-box.md), which offers it to the other hosts, and turn the
local one off with `EXIST_IS_AI_COMFYUI=false`. The `comfy` machine then leases it from that box
(with `EXIST_FLEET_SECRET` set), and uses the local container when no host offers one.

Then `./existential.sh && docker compose up -d`. Workflows stay in
`workspace/.decree/lib/comfy/workflows/` (the [comfy plugin](../plugins/index.md)'s); the checkpoints they name must exist on the other host.

## First Run

After `docker compose up -d`, open `https://comfyui.EXIST_DOMAIN`.

Download a checkpoint model using ComfyUI Manager (accessible from the menu in the top-right). Common starting points:

| Model | Use case |
|---|---|
| `sd_xl_base_1.0.safetensors` | SDXL — general purpose, 1024×1024 native |
| Flux.1-dev | High quality, requires separate text encoder + VAE |

The container's whole working tree is the `comfyui_data` volume: the image copies ComfyUI out to `/root` on first boot, so models, custom nodes,
generated images and saved workflows are all one mount. On the host that is `volumes/comfyui_data/ComfyUI/` — checkpoints in
`models/checkpoints/` (`models/diffusion_models`, `models/text_encoders`, `models/vae`, `models/loras` for the rest), generated images in
`output/`, saved workflows and settings in `user/`.

:::warning No authentication
ComfyUI has no login of its own, and nothing is put in front of it. Anyone who can reach
`https://comfyui.EXIST_DOMAIN` can queue workflows, read and write files under the volume, and install custom nodes — which is arbitrary Python
executed in the container. Keep it on your network or VPN; do not put it behind a public A record.
:::

## API

ComfyUI exposes a REST API on port 8188.

| Endpoint | Method | Purpose |
|---|---|---|
| `/prompt` | POST | Queue a workflow for generation |
| `/history/{prompt_id}` | GET | Poll generation status; includes output filenames when done |
| `/view` | GET | Download a generated image (`?filename=<f>&type=output`) |
| `/system_stats` | GET | GPU memory usage and system info |

The `/prompt` body is a workflow exported from the ComfyUI UI as JSON, wrapped in a small envelope:

```json
{
  "prompt": { ...workflow nodes... },
  "client_id": "any-string-to-group-your-requests"
}
```

## Using ComfyUI from Decree

Turn it on with `./existential.sh service on comfyui` and `./existential.sh plugin on comfy`.
ComfyUI ships with no models: each workflow names the files it needs and where they go.

The scripts are the comfy plugin's (`workspace.example/.decree/plugins/comfy.md`). They call ComfyUI's HTTP API using `curl`. The pattern is: POST a workflow, poll `/history` until the job finishes, then retrieve the output filename.

### The machine that ships

One machine, `comfy`, is already written. Its `type` parameter names a
workflow in `comfy/workflows/`, which the comfy [plugin](../plugins/index.md) installs into
`workspace/.decree/lib/`:

| `type` | Model | Needs |
|---|---|---|
| `image-text` | Flux2-dev | — |
| `image-text-image` | Flux2-dev | `input_image` |
| `image-qwen-angles` | Qwen-Image-Edit 2511 | `input_image`, and a list of items (below) |
| `video-i2v` | Wan 2.2 I2V 14B | `input_image` |
| `video-ltx-text` | LTX-2.5 | — |
| `video-ltx-image` | LTX-2.5 | `input_image` |
| `video-ltx-first-last` | LTX-2.5 | `input_image`, `last_image` |

Each workflow JSON carries the HuggingFace URL for every model it loads, so the download list is the file itself. The shipped graphs have their prompts blanked to `prompt text` — you always supply your own, so there is nothing to inherit.

There is a ready-made message per workflow in the comfy plugin's `x-exist-examples`
(`workspace.example/.decree/plugins/comfy.md`). Copy one into a file and edit it:

```bash
# the comfy-image-text example, saved as comfy-image-text.md
cp comfy-image-text.md workspace/.decree/inbox/
```

The message body is the prompt, and `output_prefix` is the filename prefix ComfyUI writes under.
Everything else a workflow exposes is a message param of the same name (under `params:`) — set one
to override the workflow's own value, leave it out to keep it:

| Parameter | Applies to |
|---|---|
| `width`, `height` | the Flux, Wan and LTX first/last flows — and an override on the other two LTX flows |
| `size` | every video flow, and `image-text` and `image-text-image`: `1280x720` (width and height) or an aspect ratio, `16:9` |
| `aspect_ratio`, `megapixels` | every flow `size` applies to: `video-ltx-text` and `video-ltx-image` pick the ratio in their `ResolutionSelector` (1:1, 2:3, 3:2, 3:4, 4:3, 9:16, 16:9, 21:9); the others get width and height from it at `megapixels` (1 for the Flux flows: 16:9 is 1328x752) |
| `duration` | every video flow, in seconds (`video-i2v` renders 16 frames a second) |
| `fps` | the LTX flows |
| `length` | `video-i2v`, in frames, instead of `duration` |
| `seed` | any flow with a sampler; randomized when unset |
| `enhance_prompt` | the LTX flows — rewrites the prompt through a local LLM before encoding |

`image-qwen-angles` is the batch flow: one input image, up to eight edits of it in a single
queue. Its body is a YAML list instead of prompt text, so a prompt sits next to the name its
output gets (`comfy`'s `comfy-image-qwen-angles` example):

```yaml
---
machine: comfy
params:
  type: image-qwen-angles
  input_image: example.png
---
- prompt: prompt text
  output: images/example-1
- prompt: prompt text
  output: images/example-2
```

Fewer than eight entries prunes the unused branches out of the submitted graph, so they cost no
GPU time. There is no size parameter for this flow — the output resolution follows `input_image`.
Long lists can live in a file instead of the body, via `items_file`. Or give the prompts one by
one, as `prompt_1` to `prompt_8`: each is saved as `<output_prefix>-<n>`, the number its prompt has,
which is how the [Run page](../decree/api.md#the-run-page) offers this flow (fields *Prompt 1* to
*Prompt 8*, filled in order).

An image parameter (`input_image`, `last_image`) is a file ComfyUI already has in its `input/`
(`hero/ref.png`), a file in the workspace, by its path there: `/workspace/notes/ref.png`, or a
picture attached to an [Open WebUI](open-web-ui.md) chat, by its file id (Open WebUI's uploads are
mounted read-only in `automation` for this, and go to `input/openwebui/`).
The run checks a workspace file before it takes the GPU (it must be inside the workspace,
links followed), then sends it to ComfyUI's `input/` under the same path
(`input/workspace/notes/ref.png`, replaced each run), through ComfyUI's own upload, so it reaches
ComfyUI on another host too.

Every flow is fire-and-forget: the script POSTs and exits on the HTTP code, and ComfyUI writes
the result into its own `output/`. To do something with the file afterwards, poll `/history/{id}`
until `outputs` appears and fetch it from `/view`.

## Running a batch of prompts

Every prompt against every reference image, with no new code. There is no separate
"working directory" to set up — ComfyUI's own `input/` folder **is** it, and on the host that
is a plain bind mount at `volumes/comfyui_data/ComfyUI/input/`. Anything you drop there,
ComfyUI knows by name immediately.

**1. Put your reference images somewhere under `input/`.** A subfolder keeps a project together:

```bash
mkdir -p volumes/comfyui_data/ComfyUI/input/hero
cp ~/refs/*.png volumes/comfyui_data/ComfyUI/input/hero/
```

**2. Write your prompts, one per line,** in a file anywhere — this one is not a decree message,
just a list. Blank lines are skipped:

```
a portrait on the front steps at golden hour
the same subject in heavy fog, wide shot
```

**3. Fan them out.** From the repo root, this writes one inbox message per
(prompt × image) — the cross product:

```bash
DIR=volumes/comfyui_data/ComfyUI/input/hero; STAMP=$(date +%H%M%S); n=0
while IFS= read -r p; do
  [ -z "$p" ] && continue
  for img in "$DIR"/*.png; do
    n=$((n+1))
    cat > "workspace/.decree/inbox/comfy-$STAMP-$n.md" <<EOF
---
machine: comfy
params:
  type: image-text-image
  input_image: "hero/$(basename "$img")"
  output_prefix: hero/out-$n
---
$p
EOF
  done
done < prompts.md
```

Drop the inner `for` loop, the `input_image` line, and `$DIR` for `type: image-text` — that flow
takes no reference image, so it is one message per prompt.

**4. Watch it go.** Results land in `volumes/comfyui_data/ComfyUI/output/hero/`, and the queue is
visible in ComfyUI's own UI.

```bash
docker logs -f automation
```

Two things to know before you point this at a large folder. The script POSTs and exits, so
twenty messages become twenty ComfyUI queue entries in about a second — the depth is ComfyUI's
problem, not decree's, and a few hundred is an unattended GPU night. And nothing here dedupes:
re-running the loop queues the whole cross product again, which is usually what you want (seeds
are randomized).

## Triggering over HTTP

The comfy plugin adds its endpoints to `workspace/.decree/decree-go.yml`, so anything that can POST
can queue a generation. The request body is the prompt:

```bash
# No reference image
curl -X POST https://automation.EXIST_DOMAIN/comfy/image-text/sunset \
  -H "Authorization: Bearer $SECRET" \
  -d 'a sunset over mountains'

# With one — "ref.png" must already be in ComfyUI's input/
curl -X POST https://automation.EXIST_DOMAIN/comfy/image-text-image/edit1/ref.png \
  -H "Authorization: Bearer $SECRET" \
  -d 'the same scene at night'

# Or a workspace file, its slashes encoded as %2F (the Run page does this for you)
curl -X POST https://automation.EXIST_DOMAIN/comfy/image-text-image/edit2/%2Fworkspace%2Fnotes%2Fref.png \
  -H "Authorization: Bearer $SECRET" \
  -d 'the same scene at night'

# With two — video-ltx-first-last anchors the first and last frames
curl -X POST https://automation.EXIST_DOMAIN/comfy/video-ltx-first-last/pan/a.png/b.png \
  -H "Authorization: Bearer $SECRET" \
  -d 'a slow camera push between the two frames'

# A video's length and size: /comfy/video/ before any video form, then seconds and a size
curl -X POST https://automation.EXIST_DOMAIN/comfy/video/video-ltx-text/rain/8/9:16 \
  -H "Authorization: Bearer $SECRET" \
  -d 'rain on a window at night'

# An image's size: /comfy/image/ before an image form, then a size (Flux flows only)
curl -X POST https://automation.EXIST_DOMAIN/comfy/image/image-text/poster/2:3 \
  -H "Authorization: Bearer $SECRET" \
  -d 'a mountain lake at dawn'

# image-qwen-angles' edits one by one: /comfy/edits/, then up to eight prompts, saved as
# comfy/hero-1, comfy/hero-2, … (no body; a prompt holds no "/")
curl -X POST "https://automation.EXIST_DOMAIN/comfy/edits/image-qwen-angles/hero/hero.png/$(jq -rn --arg p 'Move camera facing subject, close up angle' '$p|@uri')" \
  -H "Authorization: Bearer $SECRET"
```

The secret is `AUTOMATION_API_SECRET` in `services/automation/.env`.
Output goes to ComfyUI's `output/comfy/<name>/`, and the `comfy` machine saves a copy of each file
in the workspace's `ai/comfy/`, where code-server shows it.

The shape is dictated by two deliberate properties of the [automation API](../decree/api.md) (decree-go's SPEC.md):
**the body is never parsed** — it is opaque bytes copied into the message body verbatim — and
**the machine and its params are fixed per endpoint**. So the prompt is the body and everything else has to be a
path parameter. That has two consequences worth internalising:

- **A path parameter holds no `/` of its own**, so an image named by its place in ComfyUI's
  `input/` must sit directly there. A workspace file is the exception: `/workspace/…` with each
  `/` encoded as `%2F` stays one segment, and is decoded before its pattern is checked. Use the
  batch loop above for subfolders of `input/`.
- **There is no optional parameter**, which is why each image count is its own route, and a
  video's `duration` and `size` are a route of their own under `/comfy/video/` (the plain
  `/comfy/{type}/{name}/{duration}/{size}` would match the same requests as the two-image
  form), an image's `size` one under `/comfy/image/`, and each count of `image-qwen-angles`
  prompts one under `/comfy/edits/`. Any other knob (`fps`, `megapixels`, `seed`, …) would likewise be another path segment
  or another endpoint with the value baked in — for anything more elaborate, write the inbox
  message directly, as the batch loop above does.

Each route sets explicit `patterns:`. The default parameter charset is `[A-Za-z0-9_\-!]+`, which
has no `.`, so `ref.png` would be rejected with a `400` without one. Config edits load without a
restart; an invalid edit keeps the old endpoints serving and shows up in `/healthz`.

## Designing Workflows

Adding a flow to the `comfy` machine is adding two files to
`workspace/.decree/lib/comfy/workflows/` — a graph and a binding — then `./existential.sh
plugin export comfy` to keep them in the plugin. No shell is written:

1. Open `https://comfyui.EXIST_DOMAIN`, build the workflow visually, and run it once so you know
   it works.
2. Export it as **`Workflow → Export (API)`** — the flat node map `/prompt` accepts, distinct
   from the regular save format, which is UI layout. Subgraphs are flattened on the way out, so
   node ids in the export do not match the ids you see on the canvas. Save it into
   `workflows/`. (Copying the browser's `POST /api/prompt` request body out of devtools works
   too, and keeps the UI graph so generated files re-open as a working workflow.)
3. Write `workflows/<type>.yml` beside it, naming each parameter you want to control and the node
   and input it writes to. Copy the closest existing binding — `video-ltx-text.yml` for a plain
   flow, `image-qwen-angles.yml` for a batch one. A parameter no existing binding uses also
   needs a line in the comfy plugin's `machine.data:` (`workspace.example/.decree/plugins/comfy.md`), or decree rejects messages that
   set it.
4. `./existential.sh test unit` — `test-comfy-workflows.sh` checks every binding against its
   graph.

Node ids are the fragile part: re-exporting a workflow renumbers everything, and a binding that
points at a node which no longer exists would otherwise submit the untouched template and return
an image of somebody else's prompt. Both `patch.ts` and the unit test refuse a binding that does
not resolve, so a re-export fails loudly instead.

Seeds are randomized by default, so a re-run of the same message gives fresh images. Pass an
explicit `seed` when you want to reproduce one.

## Tips

- **Monitor GPU**: `curl -s http://comfyui:8188/system_stats | jq .`
- **Batch generation**: submit multiple `/prompt` requests — ComfyUI queues them and processes in order, each with its own `prompt_id`
- **Model persistence**: the `comfyui_data` volume keeps all downloaded models across `docker compose down`
- **Image retrieval**: `SaveImage` nodes write to `/root/ComfyUI/output/` inside the container; the `/view` endpoint serves them from there with no additional volume mount needed

## Debugging

```bash
docker compose logs comfyui
curl -s http://comfyui:8188/system_stats | jq .
```
