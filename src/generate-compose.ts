#!/usr/bin/env tsx
/**
 * Generate a unified docker-compose.yml from all enabled services.
 *
 * Reads EXIST_IS_*=true entries from <repo>/.env.shared, finds the corresponding
 * docker-compose.yml for each enabled service, adjusts relative paths so they
 * resolve correctly from the repo root, then merges everything into one file.
 *
 * Usage (inside existential-adhoc container):
 *   tsx /src/generate-compose.ts /repo [output-filename]
 */

import { createHash } from 'crypto';
import * as fs from 'fs';
import * as path from 'path';
import * as yaml from 'js-yaml';

// ── .env parsing ──────────────────────────────────────────────────────────────

function loadEnv(filePath: string): Record<string, string> {
  const env: Record<string, string> = {};
  try {
    const content = fs.readFileSync(filePath, 'utf8');
    for (const raw of content.split('\n')) {
      const line = raw.trim();
      if (!line || line.startsWith('#') || !line.includes('=')) continue;
      const eqIdx = line.indexOf('=');
      const key = line.slice(0, eqIdx).trim();
      let value = line.slice(eqIdx + 1).trim();
      if ((value.startsWith('"') && value.endsWith('"')) ||
          (value.startsWith("'") && value.endsWith("'"))) {
        value = value.slice(1, -1);
      }
      env[key] = value;
    }
  } catch {
    // file not found — return empty
  }
  return env;
}

// ── Service discovery ──────────────────────────────────────────────────────────

const SKIP_DIRS = new Set(['.git', 'site', 'src', 'automation', 'node_modules', 'volumes', 'workspace', 'workspace.example', 'archive']);

// A volume that is a folder of its own at the repo root, not under volumes/: the
// person's workspace, where they will look for it.
const ROOT_VOLUMES = new Set(['workspace']);

function serviceEnvKey(relPath: string): string {
  return 'EXIST_IS_' + relPath.toUpperCase().replace(/[^A-Z0-9]/g, '_');
}

function findEnabledServices(repoRoot: string, env: Record<string, string>): string[] {
  const enabled: string[] = [];
  const topEntries = fs.readdirSync(repoRoot, { withFileTypes: true })
    .sort((a, b) => a.name.localeCompare(b.name));

  for (const top of topEntries) {
    if (!top.isDirectory() || SKIP_DIRS.has(top.name) || top.name.startsWith('.')) continue;
    const topPath = path.join(repoRoot, top.name);
    const subEntries = fs.readdirSync(topPath, { withFileTypes: true })
      .sort((a, b) => a.name.localeCompare(b.name));

    for (const sub of subEntries) {
      if (!sub.isDirectory()) continue;
      const composePath = path.join(topPath, sub.name, 'docker-compose.yml');
      if (fs.existsSync(composePath)) {
        const rel = `${top.name}/${sub.name}`;
        // Its flag, or the flag of one of its containers that has its own (see merge).
        const key = serviceEnvKey(rel);
        if (Object.entries(env).some(([k, v]) => (k === key || k.startsWith(key + '_')) && v.toLowerCase() === 'true')) {
          enabled.push(rel);
        }
      }
    }
  }
  return enabled;
}

// ── Path adjustment ────────────────────────────────────────────────────────────

type VolumeEntry = string | Record<string, unknown>;

interface VolumeContext {
  servicePrefix: string;
  volumeSpec: Record<string, VolumeSpec>;
  hostRepoRoot: string;
  /** EXIST_NFS_ADDRESS, '' when there is no NAS. */
  nfsAddress: string;
  env: Record<string, string>;
  /** Filled in as volumes are placed: NAS volume name → its folder on the export. */
  nfsPaths: Record<string, string>;
  repoRoot: string;
  /** EXIST_GPU_VENDOR — nvidia leaves templates alone; amd/none rewrite them. */
  gpuVendor: string;
  /** Rootless podman (ROOTLESS_PODMAN=true from existential.sh): applies x-exist-engine.rootless-podman. */
  rootlessPodman: boolean;
}

/**
 * A volume's declared properties, from a service's top-level `x-exist-volumes`
 * block. The block is the single record of what a volume *is*; the directory it
 * ends up in is derived from it, never the other way round.
 *
 *     x-exist-volumes:
 *       nextcloud_data:     { nfs: true }
 *       nextcloud_sql_data: { db: true }        # embedded DB — never NFS
 *       ollama_cache:       {}                  # regenerable, local
 *
 * `nfs: true` is the only thing that moves a volume off local disk, and only
 * when EXIST_NFS_ADDRESS is an address and EXIST_NFS_PATH_<NAME> is a path on
 * its export (not `none`). `db: true` records that the volume holds an
 * embedded database (SQLite/bbolt/TSDB/postgres data dir), which NFS corrupts —
 * validate conventions rejects `nfs: true` alongside it.
 */
/** A NAS volume's key: a `_share` (your own files) is EXIST_NFS_SHARE_<NAME>, anything else EXIST_NFS_PATH_<VOLUME>. */
function nfsKey(name: string): string {
  const up = name.toUpperCase().replace(/-/g, '_');
  return up.endsWith('_SHARE') ? `EXIST_NFS_SHARE_${up.slice(0, -'_SHARE'.length)}` : `EXIST_NFS_PATH_${up}`;
}

interface VolumeSpec {
  nfs?: boolean;
  db?: boolean;
}

const VOLUME_SPEC_KEY = 'x-exist-volumes';

// True when some `<name>.exist.<ext>` template renders to this exact path — i.e.
// the destination is a file existential writes, not a directory to pre-create.
// Mirrors _template_to_dst in src/templates.sh: `foo.exist.bar` -> `foo.bar`,
// and `foo.exist.foo` (same word either side) -> `foo`.
function hasTemplateFor(abs: string): boolean {
  const dir = path.dirname(abs);
  const base = path.basename(abs);
  let entries: string[];
  try {
    entries = fs.readdirSync(dir);
  } catch {
    return false;
  }
  return entries.some((name) => {
    const i = name.indexOf('.exist.');
    if (i < 0) return false;
    const before = name.slice(0, i);
    const after = name.slice(i + '.exist.'.length);
    const dst = before.toLowerCase() === after.toLowerCase() ? before : `${before}.${after}`;
    return dst === base;
  });
}

// Every mkdir below races the Docker daemon for the same path, and the daemon
// wins by creating it root:root (see ensureBindSource). Once it has, this
// process — which runs as the host uid:gid — cannot mkdir a sibling, and the
// raw EACCES surfaces as a Node stack trace in the middle of a render that has
// already half-written its output. The repair is a real command, so name it.
function mkdirOwned(abs: string): void {
  try {
    fs.mkdirSync(abs, { recursive: true });
  } catch (err) {
    const code = (err as NodeJS.ErrnoException).code;
    if (code !== 'EACCES' && code !== 'EPERM') throw err;
    process.stderr.write(
      `ERROR: cannot create '${abs}' — a parent directory is not owned by this user.\n` +
      `  The Docker daemon creates a missing bind-mount source as root:root, and from\n` +
      `  then on the render cannot write beside it.\n\n` +
      `  Repair it, then re-run:\n` +
      `    ./existential.sh run fix-permissions --dry-run   # review\n` +
      `    ./existential.sh run fix-permissions\n\n` +
      `  Bring the stack down first (docker compose down) — see that command's\n` +
      `  warning about services that own their data as root on purpose.\n`,
    );
    process.exit(1);
  }
}

// A relative bind-mount source that does not exist yet is a trap: `docker compose
// up` asks the daemon for a path that is not there, and the daemon creates it as
// an empty root:root directory. That shadows whatever the image had at the mount
// point and
// leaves behind a directory the host user cannot delete on the next render.
//
// Creating it here gets in first: this runs inside the adhoc container, which
// `run_adhoc` starts as the host uid:gid, so the daemon always finds an existing,
// correctly-owned directory. Only ever creates — never chowns, never touches
// anything that already exists. `./existential.sh run fix-permissions` is the
// repair path for a checkout that already has root-owned directories.
function ensureBindSource(rel: string, ctx: VolumeContext): void {
  // A source with a file extension is a file mount (a rendered .yml/.json/.conf).
  // Creating a directory there would make the container see an empty dir instead
  // of the file. Node reports '' for dot-leading names like '.venv', so those are
  // correctly treated as directories.
  if (path.extname(rel) !== '') return;

  // Never create outside the repo. A '../' chain that escapes the root is a
  // template bug, and silently materialising it elsewhere on the host hides it.
  const root = path.resolve(ctx.repoRoot);
  const abs = path.resolve(root, rel);
  if (abs !== root && !abs.startsWith(root + path.sep)) return;

  if (fs.existsSync(abs)) return;

  // Extension is not enough: hosting/caddy/Caddyfile is an extensionless SINGLE
  // FILE, rendered from Caddyfile.exist.Caddyfile. mkdir there mounts an empty
  // directory over caddy's config (it then fails to start) and blocks the next
  // render from writing the file. A sibling `<name>.exist.*` template is the
  // repo's own record that this destination is a rendered file, so ask it.
  if (hasTemplateFor(abs)) return;

  // `.env` is dot-leading like `.venv`, but it is always a file
  // (services/automation/.env → .decree/.env). A directory there fails `up` outright, so
  // get in first with the empty file the service's exist.initial.sh would make.
  if (/^\.env(\.|$)/.test(path.basename(abs))) {
    mkdirOwned(path.dirname(abs));
    fs.writeFileSync(abs, '');
    return;
  }

  mkdirOwned(abs);
}

function adjustVolume(vol: VolumeEntry, ctx: VolumeContext): VolumeEntry {
  if (typeof vol === 'object' && vol !== null) {
    const src = vol['source'] as string | undefined;
    if (src && !src.startsWith('/')) {
      const rel = path.normalize(path.join(ctx.servicePrefix, src));
      if (!src.startsWith('$')) ensureBindSource(rel, ctx);
      return { ...vol, source: rel };
    }
    return vol;
  }

  if (typeof vol !== 'string' || !vol.includes(':')) return vol;

  const parts = vol.split(':');
  const src = parts[0];

  // Env-var-rooted path — resolved by Docker, leave as-is.
  if (src.startsWith('$')) return vol;

  // Absolute path — leave unchanged.
  if (src.startsWith('/')) return vol;

  // Named volume — a bare name, optionally followed by a subpath into it
  // (`workspace/.decree`). Materialise as a host bind mount, placed by
  // its x-exist-volumes declaration.
  //
  // The subpath mounts part of one volume somewhere else, or with other
  // options: automation mounts workspace read-write and its notes/
  // read-only over it. Without it each part would have to be its own volume.
  if (!src.startsWith('.')) {
    const slash = src.indexOf('/');
    const name = slash === -1 ? src : src.slice(0, slash);
    const sub = slash === -1 ? '' : src.slice(slash + 1);
    const spec = ctx.volumeSpec[name];

    // An undeclared name is not a Docker-managed volume by default — that is the
    // one thing this repo never wants (opaque, re-inits from the image, wrong
    // UID on NFS). Fail loudly instead of silently creating one.
    if (!spec) {
      process.stderr.write(
        `ERROR: volume '${name}' is mounted by ${ctx.servicePrefix} but not declared.\n` +
        `  Add it to the '${VOLUME_SPEC_KEY}:' block in that service's docker-compose.exist.yml:\n` +
        `\n    ${VOLUME_SPEC_KEY}:\n      ${name}: {}\n\n` +
        `  See .claude/reference/volumes.md for the properties.\n`,
      );
      process.exit(1);
    }

    // A subpath is a path INTO the volume, never a way back out of it. Normalise
    // first so '.venv/../../etc' is caught rather than passed through.
    if (sub && (path.posix.normalize(sub).startsWith('..') || path.posix.isAbsolute(sub))) {
      process.stderr.write(
        `ERROR: volume subpath '${src}' in ${ctx.servicePrefix} escapes the volume.\n`,
      );
      process.exit(1);
    }

    // On the NAS: a named volume Compose mounts over NFS itself (see merge). The
    // folder is the person's, made by them; nothing here creates or checks it, so
    // a missing one stops the container instead of becoming a local directory.
    if (spec.nfs && !spec.db && ctx.nfsAddress) {
      const key = nfsKey(name);
      const nasPath = (ctx.env[key] ?? '').trim();
      if (!nasPath) {
        process.stderr.write(
          `ERROR: ${ctx.servicePrefix} mounts '${name}' from the NAS (EXIST_NFS_ADDRESS=${ctx.nfsAddress}),\n` +
          `  but ${key} is not set. In .env.shared, set it to the folder on the export,\n` +
          `  or to 'none' to keep it under volumes/. Run ./existential.sh in a terminal to be asked.\n`,
        );
        process.exit(1);
      }
      if (nasPath !== 'none') {
        if (sub) {
          process.stderr.write(`ERROR: ${ctx.servicePrefix} mounts a subpath of NAS volume '${name}'; mount the whole volume.\n`);
          process.exit(1);
        }
        const opts = parts.slice(2).join(',').split(',').filter(o => o === 'ro');
        if (ctx.rootlessPodman) {
          // Rootless podman cannot mount NFS (no NFS mount in a user namespace): the host
          // mounts the folder at /mnt/existential/<name> (existential.sh's _check_nas offers
          // it), bound here without a relabel (NFS takes none), rslave so a mount the host
          // makes after the container started still reaches it. Never created here: not
          // mounted, the container stops instead of writing to the local disk.
          return [`/mnt/existential/${name}`, parts[1], [...opts, 'rslave'].join(',')].join(':');
        }
        ctx.nfsPaths[name] = nasPath;
        // SELinux relabels are bind options; nocopy keeps the image's files off the NAS.
        return [name, parts[1], [...opts, 'nocopy'].join(',')].join(':');
      }
    }

    const dir = ROOT_VOLUMES.has(name) ? name : `volumes/${name}`;
    parts[0] = sub ? `${ctx.hostRepoRoot}/${dir}/${sub}` : `${ctx.hostRepoRoot}/${dir}`;
    mkdirOwned(path.join(ctx.repoRoot, dir, sub));
    return parts.join(':');
  }

  // Relative path — rewrite under service prefix, creating the source directory
  // so the Docker daemon never has to (see ensureBindSource above).
  const rel = path.normalize(path.join(ctx.servicePrefix, src));
  ensureBindSource(rel, ctx);
  parts[0] = './' + rel;
  return parts.join(':');
}

function adjustBuild(
  build: string | Record<string, unknown> | null | undefined,
  servicePrefix: string,
): typeof build {
  if (build == null) return build;
  if (typeof build === 'string') {
    return build.startsWith('/') ? build : './' + path.normalize(path.join(servicePrefix, build));
  }
  if (typeof build === 'object') {
    const ctx = build['context'] as string | undefined;
    if (ctx && !ctx.startsWith('/')) {
      return { ...build, context: './' + path.normalize(path.join(servicePrefix, ctx)) };
    }
  }
  return build;
}

function adjustEnvFile(
  ef: string | string[] | null | undefined,
  servicePrefix: string,
): typeof ef {
  if (ef == null) return ef;
  if (typeof ef === 'string') {
    return ef.startsWith('/') ? ef : path.join(servicePrefix, ef);
  }
  return ef.map(f => (typeof f === 'string' && !f.startsWith('/')) ? path.join(servicePrefix, f) : f);
}

/**
 * Remove GPU device reservations from a service.
 *
 * `deploy.resources.reservations.devices: [{driver: nvidia, capabilities: [gpu]}]`
 * is not a soft preference — on a host with no nvidia container runtime docker
 * refuses to create the container at all ("could not select device driver ...
 * with capabilities: [[gpu]]"), so a single GPU-reserving service takes down
 * `docker compose up` for the whole stack.
 *
 * That is what makes any non-nvidia host impossible without this: four services
 * declare the reservation (ollama, comfyui, whisperx, chatterbox) and ollama is
 * in Core. Stripping it here keeps the reservation in the templates — where it
 * is correct for the majority — rather than forking them per vendor.
 *
 * Applied for `none`, `amd` and `external` alike: an AMD card is no more able to
 * satisfy a `driver: nvidia` reservation than no card at all, and an `external`
 * host has no card to reserve because the models are on another machine. What
 * AMD gets instead comes from the service's own `x-exist-gpu.amd` block — see
 * applyOverlay.
 *
 * This only makes the containers *start*. A service whose whole job is GPU work
 * (comfyui; whisperx and chatterbox with their cuda settings) is still not
 * useful on a CPU-only host. Core includes none of them.
 */
function stripGpuReservations(svc: Record<string, unknown>): Record<string, unknown> {
  const deploy = svc['deploy'] as Record<string, unknown> | undefined;
  const resources = deploy?.['resources'] as Record<string, unknown> | undefined;
  const reservations = resources?.['reservations'] as Record<string, unknown> | undefined;
  const devices = reservations?.['devices'];
  if (!Array.isArray(devices)) return svc;

  const kept = devices.filter(d => {
    const dev = (d ?? {}) as Record<string, unknown>;
    const caps = dev['capabilities'];
    const isGpu = (Array.isArray(caps) && caps.includes('gpu')) || dev['driver'] === 'nvidia';
    return !isGpu;
  });
  if (kept.length === devices.length) return svc;

  // Prune the now-empty ancestors rather than leaving `reservations: {}` behind:
  // compose accepts it, but it reads as "something was meant to be here".
  const newReservations: Record<string, unknown> = { ...reservations };
  if (kept.length) newReservations['devices'] = kept;
  else delete newReservations['devices'];

  const newResources: Record<string, unknown> = { ...resources };
  if (Object.keys(newReservations).length) newResources['reservations'] = newReservations;
  else delete newResources['reservations'];

  const newDeploy: Record<string, unknown> = { ...deploy };
  if (Object.keys(newResources).length) newDeploy['resources'] = newResources;
  else delete newDeploy['resources'];

  const out = { ...svc };
  if (Object.keys(newDeploy).length) out['deploy'] = newDeploy;
  else delete out['deploy'];
  return out;
}

/** The per-service, per-vendor overlay key. */
const GPU_OVERLAY_KEY = 'x-exist-gpu';
const ENGINE_OVERLAY_KEY = 'x-exist-engine';
// x-exist-ai-box.on: what a service is on an AI box (EXIST_IS_AI_AI_BOX=true), where lease_gpu starts
// it for a lease and stops it after: a profile `up -d` leaves alone, and exist.watch=false.
const AI_BOX_OVERLAY_KEY = 'x-exist-ai-box';

/** Vendors this generator knows how to wire. Mirrors src/utils/gpu-vendor.sh. */
const GPU_VENDORS = ['nvidia', 'amd', 'none', 'external'] as const;

/**
 * Decide the GPU vendor from the environment.
 *
 * EXIST_GPU_VENDOR is authoritative once set. Blank, nothing has been answered: a
 * render that never reached the first-run question (a fresh clone, CI, the e2e
 * harness). Assuming nvidia there hands every non-nvidia host a reservation its
 * daemon cannot satisfy, and docker fails the whole `up`, not just the GPU
 * service. `none` is the only safe guess: it costs an nvidia host acceleration
 * until it answers the question.
 *
 * An unrecognised value is a typo, not a new vendor. Failing closed to nvidia
 * would silently hand an AMD host a reservation its daemon cannot satisfy, so
 * say so loudly and stop — a wrong compose file here breaks `up` for the whole
 * stack, and the error it produces points at docker, not at this typo.
 */
function resolveGpuVendor(env: Record<string, string>): string {
  const explicit = (env['EXIST_GPU_VENDOR'] ?? '').trim().toLowerCase();
  if (!explicit) return 'none';
  if (!(GPU_VENDORS as readonly string[]).includes(explicit)) {
    process.stderr.write(
      `ERROR: EXIST_GPU_VENDOR='${explicit}' is not one of: ${GPU_VENDORS.join(', ')}.\n` +
      '  Fix it in .env.shared, or re-run: ./existential.sh run models\n',
    );
    process.exit(1);
  }
  return explicit;
}

/**
 * Apply a service's `x-exist-gpu.<vendor>` block, and drop the key either way.
 *
 * Vendor-specific wiring lives with the service rather than in a lookup table
 * here, because "adding a service is adding a folder" — a table of container
 * names in this file would make that sentence less true, and every new GPU
 * service would need an edit in two places.
 *
 * Shape, in a service's docker-compose.exist.yml:
 *
 *     x-exist-gpu:
 *       amd:
 *         privileged: true
 *         environment:
 *           OLLAMA_VULKAN: "1"
 *
 * The merge is one level deep and last-wins, with `environment` merged rather
 * than replaced so an overlay can set one variable without restating the rest.
 * A list-form `environment:` (`- KEY=value`) is normalised to map form first,
 * so a template can use either style and an overlay still lands correctly.
 *
 * nvidia is deliberately not an overlay: it is what the templates already say.
 *
 * `x-exist-engine.rootless-podman` is the same merge, keyed by the container engine: what a
 * service needs only under rootless podman (`userns_mode: keep-id`, which docker refuses);
 * `x-exist-engine.docker`, under any other engine. `volumes` are appended, like
 * `environment`, so an overlay adds a mount (an engine's own socket) without restating the rest.
 */
function applyOverlay(svc: Record<string, unknown>, key: string, variant: string): Record<string, unknown> {
  const overlay = svc[key] as Record<string, unknown> | undefined;
  const out = { ...svc };
  delete out[key];
  if (!overlay || typeof overlay !== 'object') return out;

  const block = overlay[variant] as Record<string, unknown> | undefined;
  if (!block || typeof block !== 'object') return out;

  for (const [key, value] of Object.entries(block)) {
    if (key === 'environment') {
      out['environment'] = { ...toEnvMap(out['environment']), ...toEnvMap(value) };
    } else if (key === 'volumes' && Array.isArray(value)) {
      out['volumes'] = [...((out['volumes'] as unknown[] | undefined) ?? []), ...value];
    } else {
      out[key] = value;
    }
  }
  return out;
}

/**
 * Normalise compose's two `environment:` spellings to map form.
 *
 * A list entry with no `=` ("PATH") means "inherit from the host" in compose,
 * which is a null value in map form — not an empty string, which would instead
 * set the variable to nothing.
 */
function toEnvMap(env: unknown): Record<string, unknown> {
  if (!env) return {};
  if (Array.isArray(env)) {
    const map: Record<string, unknown> = {};
    for (const entry of env) {
      if (typeof entry !== 'string') continue;
      const eq = entry.indexOf('=');
      if (eq === -1) map[entry] = null;
      else map[entry.slice(0, eq)] = entry.slice(eq + 1);
    }
    return map;
  }
  if (typeof env === 'object') return { ...(env as Record<string, unknown>) };
  return {};
}

/**
 * `${EXIST_REPO_DIR}` in a service's volumes, working_dir or environment is this checkout's
 * path on the host, filled in here rather than by compose (no .env has it): automation-host
 * mounts the checkout at the path it has on the host, so a path it hands the engine is the same.
 */
const REPO_DIR_TOKEN = '${EXIST_REPO_DIR}';
function repoDir(svc: Record<string, unknown>, hostRepoRoot: string): Record<string, unknown> {
  const fill = (v: unknown): unknown => (typeof v === 'string' ? v.split(REPO_DIR_TOKEN).join(hostRepoRoot) : v);
  const out = { ...svc };
  if (Array.isArray(out['volumes'])) out['volumes'] = (out['volumes'] as unknown[]).map(fill);
  if ('working_dir' in out) out['working_dir'] = fill(out['working_dir']);
  if (out['environment']) {
    out['environment'] = Array.isArray(out['environment'])
      ? (out['environment'] as unknown[]).map(fill)
      : Object.fromEntries(Object.entries(out['environment'] as Record<string, unknown>).map(([k, v]) => [k, fill(v)]));
  }
  return out;
}

/**
 * Alloy reads its config only when it starts, and `up -d` makes a container again only when its
 * definition changes, so a pulled config left the old one running. The config's hash is a label:
 * a changed config is a changed definition. Here and not in a template, because a rendered
 * compose file never takes a template's later changes.
 */
function labelAlloyConfig(svc: Record<string, unknown>, repoRoot: string): void {
  if (!/(^|\/)grafana\/alloy:/.test(String(svc['image'] ?? '')) || !Array.isArray(svc['volumes'])) return;
  const hash = createHash('sha256');
  for (const vol of svc['volumes'] as VolumeEntry[]) {
    if (typeof vol !== 'string' || !vol.startsWith('./')) continue;
    const file = path.join(repoRoot, vol.split(':')[0]);
    if (fs.existsSync(file) && fs.statSync(file).isFile()) hash.update(fs.readFileSync(file));
  }
  svc['labels'] = { ...toEnvMap(svc['labels']), 'exist.config': hash.digest('hex').slice(0, 12) };
}

function adjustServicePaths(svc: Record<string, unknown>, ctx: VolumeContext): Record<string, unknown> {
  // nvidia is the templates' own default, so it is a pure no-op beyond dropping
  // the overlay key. Anything else cannot satisfy a `driver: nvidia`
  // reservation, so the reservation goes and the vendor's overlay comes in.
  const gpu = ctx.gpuVendor === 'nvidia'
    ? applyOverlay(svc, GPU_OVERLAY_KEY, ctx.gpuVendor)
    : applyOverlay(stripGpuReservations(svc), GPU_OVERLAY_KEY, ctx.gpuVendor);
  const engine = applyOverlay(gpu, ENGINE_OVERLAY_KEY, ctx.rootlessPodman ? 'rootless-podman' : 'docker');
  const out = repoDir(applyOverlay(engine, AI_BOX_OVERLAY_KEY, ctx.env['EXIST_IS_AI_AI_BOX'] === 'true' ? 'on' : 'off'), ctx.hostRepoRoot);
  if (Array.isArray(out['volumes'])) {
    out['volumes'] = (out['volumes'] as VolumeEntry[]).map(v => adjustVolume(v, ctx));
  }
  if ('build' in out) {
    out['build'] = adjustBuild(out['build'] as string | Record<string, unknown>, ctx.servicePrefix);
  }
  if ('env_file' in out) {
    out['env_file'] = adjustEnvFile(out['env_file'] as string | string[], ctx.servicePrefix);
  }
  labelAlloyConfig(out, ctx.repoRoot);
  return out;
}

// ── Merge ──────────────────────────────────────────────────────────────────────

function merge(
  repoRoot: string,
  hostRepoRoot: string,
  enabled: string[],
  env: Record<string, string>,
  gpuVendor = 'nvidia',
  rootlessPodman = false,
): Record<string, unknown> {
  const address = (env['EXIST_NFS_ADDRESS'] ?? '').trim();
  const nfsAddress = address === 'none' ? '' : address;
  const nfsPaths: Record<string, string> = {};
  // First pass: collect every enabled service's x-exist-volumes declarations.
  // Volumes are shared across services by name (decree-backup mounts the same
  // dir as the app it archives), so the spec is merged repo-wide, first wins.
  const volumeSpec: Record<string, VolumeSpec> = {};
  for (const relPath of enabled) {
    const composePath = path.join(repoRoot, relPath, 'docker-compose.yml');
    if (!fs.existsSync(composePath)) continue;
    const config = (yaml.load(fs.readFileSync(composePath, 'utf8')) ?? {}) as Record<string, unknown>;
    for (const [name, spec] of Object.entries((config[VOLUME_SPEC_KEY] ?? {}) as Record<string, VolumeSpec>)) {
      if (!(name in volumeSpec)) volumeSpec[name] = spec ?? {};
    }
  }

  // Second pass: merge services, materialising named volumes as host bind mounts.
  const services: Record<string, unknown> = {};
  const networks: Record<string, unknown> = {};

  for (const relPath of enabled) {
    const composePath = path.join(repoRoot, relPath, 'docker-compose.yml');
    if (!fs.existsSync(composePath)) {
      process.stderr.write(`warning: ${composePath} not found — skipping\n`);
      continue;
    }
    const config = (yaml.load(fs.readFileSync(composePath, 'utf8')) ?? {}) as Record<string, unknown>;

    const ctx: VolumeContext = { servicePrefix: relPath, volumeSpec, hostRepoRoot, nfsAddress, env, nfsPaths, repoRoot, gpuVendor, rootlessPodman };

    for (const [name, svc] of Object.entries((config['services'] ?? {}) as Record<string, Record<string, unknown>>)) {
      // A container with a flag of its own follows it (services/automation's automation-host:
      // EXIST_IS_SERVICES_AUTOMATION_HOST), and so does one named for it (automation-host-alloy);
      // every other follows its folder's.
      const parts = name.split('-');
      const slugParts = path.basename(relPath).split('-').length;
      let flag = env[serviceEnvKey(relPath)];
      for (let i = parts.length; i > slugParts; i--) {
        const k = serviceEnvKey(`${path.dirname(relPath)}/${parts.slice(0, i).join('-')}`);
        if (k in env) { flag = env[k]; break; }
      }
      if ((flag ?? 'false').toLowerCase() !== 'true') continue;
      services[name] = { logging: LOG_CAP, ...adjustServicePaths(svc ?? {}, ctx) };
    }
    for (const [name, net] of Object.entries((config['networks'] ?? {}) as Record<string, unknown>)) {
      if (!(name in networks)) networks[name] = net;
    }
  }

  // Compose creates and owns the exist network; a service template's own
  // declaration of it is ignored, so nobody ever creates it by hand.
  networks['exist'] = { driver: 'bridge' };

  const result: Record<string, unknown> = {};
  if (Object.keys(services).length) result['services'] = services;
  result['networks'] = networks;
  // The only top-level volumes are NAS folders; every other volume is a bind.
  const names = Object.keys(nfsPaths);
  if (names.length) {
    result['volumes'] = Object.fromEntries(names.map(name => [name, {
      driver: 'local',
      driver_opts: { type: 'nfs', o: `addr=${nfsAddress},rw,nfsvers=4`, device: `:${nfsPaths[name]}` },
    }]));
  }
  return result;
}

// docker keeps every container's stdout in /var/lib/docker/containers/<id>/*-json.log,
// and never trims it: so each is capped (json-file, which loki-alloy reads), unless
// a service template says otherwise.
const LOG_CAP = { driver: 'json-file', options: { 'max-size': '10m', 'max-file': '3' } };

// ── Master .env generation ─────────────────────────────────────────────────────

// Every service's slug: each folder that ships a compose template.
function allServiceSlugs(repoRoot: string): Set<string> {
  const slugs = new Set<string>();
  for (const top of fs.readdirSync(repoRoot, { withFileTypes: true })) {
    if (!top.isDirectory() || SKIP_DIRS.has(top.name) || top.name.startsWith('.')) continue;
    for (const sub of fs.readdirSync(path.join(repoRoot, top.name), { withFileTypes: true })) {
      if (sub.isDirectory() && fs.existsSync(path.join(repoRoot, top.name, sub.name, 'docker-compose.exist.yml'))) slugs.add(sub.name);
    }
  }
  return slugs;
}

// A service that is off here is the controller's: an address naming its
// container (http://ollama:11434/v1) becomes https://<slug>.<domain>/v1, where
// <domain> is EXIST_CONTROLLER, the controller's domain, served by its Caddy. ntfy is
// the one exception: with none here, EXIST_NTFY_URL becomes the controller's Loki push
// address, through its gateway, notify.sh pushes there, and the controller's notify-relay
// publishes to its ntfy, so no ntfy password leaves the controller. Anything else,
// your own https://... included, is left as it is.
function resolveOffServices(
  merged: Record<string, string>, here: Set<string>, all: Set<string>, domain: string,
): void {
  // Loki here, else the controller's, behind its gateway (Loki has no login of its own):
  // http://model-gateway:4400, rewritten below to https://model-gateway.<domain>.
  const loki = here.has('loki') ? 'http://loki:3100' : domain ? 'http://model-gateway:4400' : '';
  if (!here.has('ntfy') && loki && /^http:\/\/ntfy[:/]/.test(merged.EXIST_NTFY_URL ?? '')) {
    merged.EXIST_NTFY_URL = `${loki}/loki/api/v1/push`;
  }
  merged.EXIST_FLEET_LOKI = loki;
  // Where every host's offers are, for the fleet lib: the controller's fleet_registry, in its
  // automation-host-api, else through its gateway's address (Caddy sends /fleet/* there).
  merged.EXIST_FLEET_URL = here.has('loki') ? 'http://automation-host-api:8801' : domain ? 'http://model-gateway:4400' : '';
  if (!domain) return;
  for (const [k, v] of Object.entries(merged)) {
    const m = v.match(/^http:\/\/([a-z0-9-]+)(?::\d+)?(\/.*)?$/);
    if (m && all.has(m[1]) && !here.has(m[1])) merged[k] = `https://${m[1]}.${domain}${m[2] ?? ''}`;
  }
}

function mergeEnv(repoRoot: string, enabled: string[]): void {
  const merged: Record<string, string> = {};
  const paths = [
    path.join(repoRoot, '.env.shared'),
    ...enabled.map(r => path.join(repoRoot, r, '.env')),
  ];
  for (const p of paths) Object.assign(merged, loadEnv(p));
  resolveOffServices(merged, new Set(enabled.map(r => path.basename(r))), allServiceSlugs(repoRoot),
    // An address names no domain: nothing is resolved until it is one.
    /^[0-9.]*$/.test(merged.EXIST_CONTROLLER ?? '') ? '' : merged.EXIST_CONTROLLER);

  const header = [
    '# !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!\n',
    '# DO NOT EDIT — this file is auto-generated by existential.sh\n',
    '# Edit .env.shared (global) or service-level .env files instead\n',
    '# !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!\n',
  ].join('');

  const envPath = path.join(repoRoot, '.env');
  // This merged file holds every service's secrets — keep it owner-only (600),
  // never the default 644. mode on writeFileSync only applies on create, so
  // chmod explicitly to cover the overwrite case too.
  fs.writeFileSync(envPath, header + Object.entries(merged).map(([k, v]) => `${k}=${v}\n`).join(''), { mode: 0o600 });
  fs.chmodSync(envPath, 0o600);
  process.stderr.write(`Written: ${envPath}\n`);
}

// ── Volumes ──────────────────────────────────────────────────────────────────
//
// We never use Docker-managed (opaque) volumes. adjustVolume places each named
// volume by its x-exist-volumes declaration:
//   • nfs: true + EXIST_NFS_ADDRESS + a path in EXIST_NFS_PATH_<NAME>:
//       a top-level `local` volume with NFS driver_opts — Compose mounts the export;
//       under rootless podman, which cannot, a bind of the host's mount at /mnt/existential/<name>
//   • everything else: → <hostRepoRoot>/volumes/<name>  (dir created locally)

// ── Archive rotation ───────────────────────────────────────────────────────────

// How many timestamped docker-compose-<stamp>.yml archives to retain. The
// previous compose is archived on every run; without a cap these accumulate
// forever.
const KEEP_ARCHIVES = 3;

// Compose archives live in their own subdirectory, apart from the timestamped
// directories `./existential.sh reset` creates.
const ARCHIVE_SUBDIR = 'docker-compose';

const composeArchiveDir = (repoRoot: string): string =>
  path.join(repoRoot, 'archive', ARCHIVE_SUBDIR);

const isComposeArchive = (f: string): boolean => /^docker-compose-[0-9].*\.yml$/.test(f);

function pruneArchives(repoRoot: string, keep: number): void {
  const dir = composeArchiveDir(repoRoot);
  if (!fs.existsSync(dir)) return;
  const archives = fs.readdirSync(dir)
    .filter(isComposeArchive)
    .sort();                       // lexical sort == chronological (ISO-ish stamp)
  for (const f of archives.slice(0, Math.max(0, archives.length - keep))) {
    try {
      fs.unlinkSync(path.join(dir, f));
      process.stderr.write(`Pruned old archive: ${ARCHIVE_SUBDIR}/${f}\n`);
    } catch { /* best-effort */ }
  }
}

// ── Entry point ────────────────────────────────────────────────────────────────

function main(): void {
  const [,, repoRoot, outputName = 'docker-compose.yml', hostRepoRoot = repoRoot] = process.argv;
  if (!repoRoot) {
    process.stderr.write('Usage: generate-compose.ts <repo_root> [output-filename] [host-repo-root]\n');
    process.exit(1);
  }

  const outputPath = path.join(repoRoot, outputName);
  const env = loadEnv(path.join(repoRoot, '.env.shared'));
  const enabled = findEnabledServices(repoRoot, env);

  if (!enabled.length) {
    process.stderr.write('No services enabled — set EXIST_IS_*=true in .env.shared\n');
    process.exit(0);
  }

  process.stderr.write(`Enabled (${enabled.length}): ${enabled.join(', ')}\n`);

  const gpuVendor = resolveGpuVendor(env);
  if (gpuVendor !== 'nvidia') {
    process.stderr.write(
      `EXIST_GPU_VENDOR=${gpuVendor} — stripping nvidia reservations` +
      `, applying ${GPU_OVERLAY_KEY}.${gpuVendor} overlays\n`,
    );
  }

  const merged = merge(repoRoot, hostRepoRoot, enabled, env, gpuVendor, process.env['ROOTLESS_PODMAN'] === 'true');

  mergeEnv(repoRoot, enabled);

  if (fs.existsSync(outputPath)) {
    const now = new Date();
    const stamp = now.toISOString().slice(0, 19).replace('T', '_').replace(/:/g, '-');
    // Under archive/, the same root `./existential.sh reset` uses, so generated
    // files never accumulate in the repo root — but in their own subdirectory,
    // since these rotate on every run and reset's are one per reset.
    const archiveDir = composeArchiveDir(repoRoot);
    fs.mkdirSync(archiveDir, { recursive: true });
    const backup = path.join(archiveDir, `docker-compose-${stamp}.yml`);
    fs.renameSync(outputPath, backup);
    process.stderr.write(`Archived: ${path.relative(repoRoot, backup)}\n`);
    pruneArchives(repoRoot, KEEP_ARCHIVES);
  }

  const content = '# Generated by existential.sh — do not edit manually\n' +
    yaml.dump(merged, { noRefs: true, sortKeys: false });
  fs.writeFileSync(outputPath, content);
  process.stderr.write(`Written: ${outputPath}\n`);
}

main();
