#!/usr/bin/env tsx
/**
 * validate-conventions.ts — verify slugs are wired consistently across
 * service compose files, piHole, Caddy, and dashy.
 *
 * Conventions checked:
 *   1. Every container_name is lowercase-hyphenated only.
 *   2. Every container_name starts with its folder's slug.
 *   3. Every piHole record has a matching Caddy reverse_proxy block.
 *   4. Every Caddy block has a matching piHole record.
 *   5. Every dashy item points at a slug that has a piHole record.
 *   6. Every key in a service's .env.exist starts with <SLUG>_.
 *   7. Every key in .env.exist.shared starts with EXIST_, no legacy prefixes.
 *   8. The master docker-compose.yml uses only host bind mounts, except NAS folders: a
 *      top-level volume must be NFS, and a bare name must be one of those.
 *  9. No service hardcodes a numeric uid/gid (`user:` or a *UID/*GID env) — all run as
 *      the host user via the `${EXIST_PUID:-1000}` convention.
 * 12. Every Caddy slug must equal the backendContainer name, or start with
 *      `{backendContainer}-`. A slug shorter/different than the container it proxies
 *      (e.g. `crawl.internal` → `firecrawl-mcp`) is a convention violation — it implies
 *      a container that doesn't exist. When a container needs two URLs (two ports), the
 *      primary slug is the container name and any alias starts with `{container}-`.
 * 13. Every service folder has exactly one docs page (`service:` frontmatter), every such
 *      page names a real folder, every README.md link into the docs site resolves, and
 *      every relative link inside site/docs/ names its .md file.
 * 14. README.md and site/docs/intro.md list exactly Core's services under "## What Core installs".
 * 15. Every service in every template is `restart: unless-stopped`.
 */

import * as fs from 'fs';
import * as path from 'path';
import * as yaml from 'js-yaml';

// In the adhoc container /src and /repo are separate mounts, so __dirname-relative
// resolution lands on "/" — every path below would then point at a nonexistent
// file and the check would pass vacuously. Take the repo root explicitly (argv[2]
// or $REPO_DIR, same as the other validators); fall back to __dirname for host runs.
const REPO_ROOT = path.resolve(
  process.argv[2] ?? process.env.REPO_DIR ?? path.join(__dirname, '..', '..', '..'),
);
const PIHOLE   = path.join(REPO_ROOT, 'hosting/pihole/docker-compose.exist.yml');
const CADDY    = path.join(REPO_ROOT, 'hosting/caddy/Caddyfile.exist.Caddyfile');
const DASHY    = path.join(REPO_ROOT, 'services/dashy/dashy-conf.exist.yml');
const ENV_SHARED  = path.join(REPO_ROOT, '.env.exist.shared');
const MASTER_COMPOSE = path.join(REPO_ROOT, 'docker-compose.yml');

const CATEGORY_DIRS = ['ai', 'services', 'hosting', 'nas'];

const CONTAINER_NAME_RE  = /^\s*container_name:\s*([\w-]+)\s*$/;
// Caddy hostnames use Caddy's env form `<slug>.{$CADDY_DOMAIN}` (resolved at runtime
// from the container env, NOT rendered). The validator reads the file, so it matches
// the literal token. (Dashy uses the bare EXIST_DOMAIN form — see DASHY_URL_RE.)
const CADDY_HEADER_RE    = /^([\w-]+)\.\{\$CADDY_DOMAIN\}\s*\{/;
// An upstream may be a Caddy env expansion with a default -- `{$VAR:host:port}` --
// used where the destination is configurable (ollama can live on another box).
// The default is what ships, so it is what the slug/container convention is
// checked against; a deployment that overrides the env var is deliberately
// pointing the hostname somewhere this repo cannot know about.
const CADDY_PROXY_RE     = /^\s*reverse_proxy\s+(?:\{\$[A-Z_][A-Z0-9_]*:)?(?:https?:\/\/)?([\w-]+):(\d+|\{[^}]+\})/;
// piHole no longer enumerates slugs — a single wildcard record points the whole
// EXIST_DOMAIN at the Caddy host. This is the line we assert exists.
const PIHOLE_WILDCARD_RE = /address=\/\$\{EXIST_DOMAIN\}\/\$\{EXIST_LOCAL_HOST_IP\}/;
const DASHY_URL_RE       = /^\s*url:\s*https?:\/\/([\w-]+)\.EXIST_DOMAIN\/?\s*$/;
const ENV_KEY_LINE_RE    = /^([A-Z_][A-Z0-9_]*)=/;

// ── Types ──────────────────────────────────────────────────────────────────────

interface ServiceDecl {
  slug: string;
  file: string;
  line: number;
  folderSlug: string;
}

interface CaddyBlock {
  slug: string;
  backendContainer: string;
  backendPort: string;
  line: number;
}

interface DashyItem {
  slug: string;
  line: number;
}

// ── Parsers ────────────────────────────────────────────────────────────────────

// A service folder ships an exist file of its own (a template or an exist.<action>.sh).
// A folder holding only rendered files is what a retired service left behind: its
// .env and docker-compose.yml are gitignored, so git never removed them.
function isServiceDir(dir: string): boolean {
  return fs.existsSync(dir) && fs.statSync(dir).isDirectory() &&
    fs.readdirSync(dir).some(n => n.startsWith('exist.') || n.includes('.exist.'));
}

function parseServiceComposes(): Map<string, ServiceDecl> {
  const services = new Map<string, ServiceDecl>();

  for (const cat of CATEGORY_DIRS) {
    const catPath = path.join(REPO_ROOT, cat);
    if (!fs.existsSync(catPath)) continue;

    for (const entry of fs.readdirSync(catPath, { withFileTypes: true })) {
      if (!entry.isDirectory()) continue;
      const composePath = path.join(catPath, entry.name, 'docker-compose.exist.yml');
      if (!fs.existsSync(composePath)) continue;

      const lines = fs.readFileSync(composePath, 'utf8').split('\n');
      lines.forEach((raw, lineno) => {
        const nm = CONTAINER_NAME_RE.exec(raw);
        if (nm && !services.has(nm[1])) {
          services.set(nm[1], { slug: nm[1], file: composePath, line: lineno + 1, folderSlug: entry.name });
        }
      });
    }
  }

  return services;
}

function checkPiholeWildcard(): string[] {
  const errors: string[] = [];

  if (fs.existsSync(PIHOLE)) {
    const body = fs.readFileSync(PIHOLE, 'utf8');
    if (!PIHOLE_WILDCARD_RE.test(body)) {
      errors.push(
        `hosting/pihole/docker-compose.exist.yml: ` +
        `missing the wildcard DNS record ` +
        `'address=/\${EXIST_DOMAIN}/\${EXIST_LOCAL_HOST_IP}' ` +
        `(FTLCONF_misc_dnsmasq_lines) — without it no '<slug>.<domain>' resolves`,
      );
    }
  }

  if (fs.existsSync(ENV_SHARED)) {
    const hasDomain = envFileKeys(ENV_SHARED).some(([, k]) => k === 'EXIST_DOMAIN');
    if (!hasDomain) {
      errors.push(
        `.env.exist.shared: EXIST_DOMAIN is not defined — ` +
        `every '<slug>.<domain>' hostname depends on it`,
      );
    }
  }

  return errors;
}

function parseCaddy(): Map<string, CaddyBlock> {
  const blocks = new Map<string, CaddyBlock>();
  if (!fs.existsSync(CADDY)) return blocks;

  let currentSlug: string | null = null;
  let currentLine = 0;
  const lines = fs.readFileSync(CADDY, 'utf8').split('\n');

  for (let lineno = 0; lineno < lines.length; lineno++) {
    const raw = lines[lineno];
    const hm = CADDY_HEADER_RE.exec(raw);
    if (hm) { currentSlug = hm[1]; currentLine = lineno + 1; continue; }
    if (currentSlug) {
      const pm = CADDY_PROXY_RE.exec(raw);
      if (pm) {
        blocks.set(currentSlug, {
          slug: currentSlug,
          backendContainer: pm[1],
          backendPort: pm[2],
          line: currentLine,
        });
        currentSlug = null;
      }
    }
  }

  return blocks;
}

function parseDashy(): DashyItem[] {
  const items: DashyItem[] = [];
  if (!fs.existsSync(DASHY)) return items;

  const lines = fs.readFileSync(DASHY, 'utf8').split('\n');
  for (let lineno = 0; lineno < lines.length; lineno++) {
    const raw = lines[lineno];
    if (raw.trimStart().startsWith('#')) continue;
    const m = DASHY_URL_RE.exec(raw);
    if (m) items.push({ slug: m[1], line: lineno + 1 });
  }

  return items;
}

// ── Env checks ─────────────────────────────────────────────────────────────────

function envFileKeys(filePath: string): Array<[number, string]> {
  if (!fs.existsSync(filePath)) return [];
  const out: Array<[number, string]> = [];
  const lines = fs.readFileSync(filePath, 'utf8').split('\n');
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    if (!raw.trim() || raw.trimStart().startsWith('#')) continue;
    const m = ENV_KEY_LINE_RE.exec(raw);
    if (m) out.push([i + 1, m[1]]);
  }
  return out;
}

function checkServiceEnvPrefixes(): string[] {
  const errors: string[] = [];
  for (const cat of CATEGORY_DIRS) {
    const catPath = path.join(REPO_ROOT, cat);
    if (!fs.existsSync(catPath)) continue;

    for (const entry of fs.readdirSync(catPath, { withFileTypes: true })) {
      if (!entry.isDirectory()) continue;
      const envFile = path.join(catPath, entry.name, '.env.exist');
      if (!fs.existsSync(envFile)) continue;

      const head = fs.readFileSync(envFile, 'utf8').split('\n').slice(0, 5).join('\n');
      if (head.includes('convention-exempt: upstream-env')) continue;

      const slug = entry.name;
      const prefix = slug.replace(/-/g, '_').toUpperCase() + '_';
      const rel = path.relative(REPO_ROOT, envFile);

      for (const [lineno, key] of envFileKeys(envFile)) {
        if (!key.startsWith(prefix)) {
          errors.push(
            `${rel}:${lineno}: key '${key}' must start with '${prefix}' ` +
            `(map image-required names like MYSQL_USER in docker-compose.exist.yml instead)`,
          );
        }
      }
    }
  }
  return errors;
}

function checkTopLevelEnvKeys(): string[] {
  const errors: string[] = [];
  for (const [lineno, key] of envFileKeys(ENV_SHARED)) {
    if (!key.startsWith('EXIST_')) {
      errors.push(`.env.exist.shared:${lineno}: key '${key}' must start with 'EXIST_'`);
      continue;
    }
    if (key.startsWith('EXIST_DEFAULT_')) {
      const newKey = 'EXIST_' + key.slice('EXIST_DEFAULT_'.length);
      errors.push(`.env.exist.shared:${lineno}: key '${key}' uses the legacy DEFAULT prefix — rename to '${newKey}'`);
    } else if (key.startsWith('EXIST_ENABLE_')) {
      const newKey = 'EXIST_IS_' + key.slice('EXIST_ENABLE_'.length);
      errors.push(`.env.exist.shared:${lineno}: key '${key}' uses the legacy ENABLE prefix — rename to '${newKey}'`);
    }
  }
  return errors;
}

// The generated master compose uses only host bind mounts, except the NAS folders
// generate-compose.ts makes top-level NFS volumes (EXIST_NFS_PATH_<VOLUME>). This trips
// if any other Docker-managed (named) volume survives into the generated compose.
function checkBindMounts(): string[] {
  const errors: string[] = [];
  if (!fs.existsSync(MASTER_COMPOSE)) return errors;

  let data: Record<string, unknown>;
  try {
    data = (yaml.load(fs.readFileSync(MASTER_COMPOSE, 'utf8')) ?? {}) as Record<string, unknown>;
  } catch (e) {
    return [`docker-compose.yml: failed to parse — ${e}`];
  }

  const topVolumes = (data['volumes'] ?? {}) as Record<string, { driver_opts?: { type?: string } } | null>;
  const nfs = Object.keys(topVolumes).filter(name => topVolumes[name]?.driver_opts?.type === 'nfs');
  const other = Object.keys(topVolumes).filter(name => !nfs.includes(name));
  if (other.length) {
    errors.push(
      `docker-compose.yml: top-level \`volumes:\` holds only NAS (NFS) volumes — every other ` +
      `volume is a host bind mount (found: ${other.join(', ')})`,
    );
  }

  const services = (data['services'] ?? {}) as Record<string, Record<string, unknown>>;
  for (const [svcName, svc] of Object.entries(services)) {
    const list = (svc ?? {})['volumes'];
    if (!Array.isArray(list)) continue;
    for (const entry of list) {
      if (typeof entry !== 'string') continue;
      const src = entry.split(':')[0];
      // A host bind source starts with /, ./ (or ../) or ${…}. A bare name with no
      // separator is a Docker-managed named volume — forbidden.
      const isBareNamed = src.length > 0 && !src.startsWith('/') &&
        !src.startsWith('.') && !src.startsWith('$') && !src.includes('/');
      if (isBareNamed && !nfs.includes(src)) {
        errors.push(
          `docker-compose.yml: service '${svcName}' mounts named volume '${src}' — must be a ` +
          `host bind mount (/…, ./… or \${…})`,
        );
      }
    }
  }
  return errors;
}

// A container must run as the host user via the ${EXIST_PUID:-1000} convention, never a
// hardcoded numeric uid/gid — that only works on a 1000:1000 host. Flag literal `user:`
// values and literal uid/gid *env* values (PUID/PGID/UID/GID and prefixed forms like
// FOO_PUID). The resolved ${EXIST_…} form starts with `$`, so it never
// matches the numeric patterns below.
const USER_LITERAL_RE   = /^\s*user:\s*["']?\d+:\d+["']?\s*(?:#.*)?$/;
const UID_ENV_KEY_RE     = /^\s*([A-Za-z_][A-Za-z0-9_]*):\s*["']?(\d+)["']?\s*(?:#.*)?$/;
const UID_ENV_NAME_RE    = /(?:PUID|PGID|UID|GID)$/;

/**
 * Volume declarations. Every volume a service mounts by bare name must have an
 * `x-exist-volumes` entry in that service's own template, and the entry's
 * properties must agree with the name's suffix.
 *
 * The suffix is the part a human reads before deciding whether something is safe
 * to delete, so it is enforced rather than merely conventional:
 *
 *   _data    precious — user data or a live database; never auto-deleted
 *   _share   precious — your own files and folders, as you keep them (a NAS share)
 *   _backup  decree-backup archives of a _data volume
 *   _cache   regenerable; refetched or rebuilt on next start (reset deletes these)
 *
 * Also rejects the NFS/embedded-DB footgun: an mmap/flock database (SQLite WAL,
 * bbolt, a TSDB, a postgres data dir) is corrupted by NFS, so `db: true` and
 * `nfs: true` can never appear together.
 */
function checkVolumeSpecs(): string[] {
  const errors: string[] = [];
  const SUFFIXES = ['_data', '_share', '_backup', '_cache'];

  for (const cat of CATEGORY_DIRS) {
    const catDir = path.join(REPO_ROOT, cat);
    if (!fs.existsSync(catDir)) continue;
    for (const slug of fs.readdirSync(catDir)) {
      const file = path.join(catDir, slug, 'docker-compose.exist.yml');
      if (!fs.existsSync(file)) continue;
      const rel = `${cat}/${slug}/docker-compose.exist.yml`;

      let data: Record<string, unknown>;
      try {
        data = (yaml.load(fs.readFileSync(file, 'utf8')) ?? {}) as Record<string, unknown>;
      } catch {
        continue; // parse errors are reported by other checks
      }

      const spec = (data['x-exist-volumes'] ?? {}) as Record<string, Record<string, unknown> | null>;
      const declared = new Set(Object.keys(spec));
      const mounted = new Set<string>();

      for (const svc of Object.values((data['services'] ?? {}) as Record<string, Record<string, unknown>>)) {
        for (const entry of ((svc ?? {})['volumes'] ?? []) as unknown[]) {
          if (typeof entry !== 'string') continue;
          const src = entry.replace(/^['"]|['"]$/g, '').split(':')[0];
          // A bare name may carry a subpath into the volume (`name/.venv`) — the
          // volume being declared is the first segment.
          const isBareNamed = src.length > 0 && !src.startsWith('/') &&
            !src.startsWith('.') && !src.startsWith('$');
          if (isBareNamed) mounted.add(src.split('/')[0]);
        }
      }

      for (const name of mounted) {
        if (!declared.has(name)) {
          errors.push(
            `${rel}: mounts '${name}' but does not declare it — add it to the ` +
            `x-exist-volumes block (see .claude/reference/volumes.md)`,
          );
        }
      }
      for (const name of declared) {
        if (!mounted.has(name)) {
          errors.push(`${rel}: declares volume '${name}' but no service mounts it`);
        }
        // workspace: the one volume at the repo root (generate-compose's ROOT_VOLUMES), the person's.
        if (name !== 'workspace' && !SUFFIXES.some(sfx => name.endsWith(sfx))) {
          errors.push(
            `${rel}: volume '${name}' must end in ${SUFFIXES.join(', ')} — the suffix is ` +
            `what says whether it is safe to delete`,
          );
        }
        const props = (spec[name] ?? {}) as Record<string, unknown>;
        if (props['db'] === true && props['nfs'] === true) {
          errors.push(
            `${rel}: volume '${name}' is both db and nfs — an embedded database on NFS ` +
            `corrupts (mmap/flock). Drop 'nfs: true'.`,
          );
        }
      }
    }
  }
  return errors;
}

// Every service comes back on its own once the engine starts, which is how the
// stack starts with the machine (see site/docs/getting-started.md).
function checkRestartPolicy(): string[] {
  const errors: string[] = [];
  for (const cat of CATEGORY_DIRS) {
    const catDir = path.join(REPO_ROOT, cat);
    if (!fs.existsSync(catDir)) continue;
    for (const slug of fs.readdirSync(catDir)) {
      const file = path.join(catDir, slug, 'docker-compose.exist.yml');
      if (!fs.existsSync(file)) continue;
      let data: Record<string, unknown>;
      try {
        data = (yaml.load(fs.readFileSync(file, 'utf8')) ?? {}) as Record<string, unknown>;
      } catch {
        continue; // parse errors are reported by other checks
      }
      for (const [name, svc] of Object.entries((data['services'] ?? {}) as Record<string, Record<string, unknown>>)) {
        if ((svc ?? {})['restart'] !== 'unless-stopped') {
          errors.push(`${cat}/${slug}/docker-compose.exist.yml: service '${name}' needs \`restart: unless-stopped\``);
        }
      }
    }
  }
  return errors;
}

// Podman refuses a bare image name (`short-name resolution enforced`), and a fresh install must start
// without anyone configuring a registry: every image a template or Dockerfile names carries its registry.
function checkImageNames(): string[] {
  const errors: string[] = [];
  const refRe = /^\s*(?:image:\s*|FROM\s+)["']?([^\s"'$]+)/;
  const files: string[] = [];
  const walk = (dir: string) => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      if (e.name === "node_modules" || e.name.startsWith(".") || e.name === "volumes" || e.name === "workspace" || e.name === "archive") continue;
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name === "docker-compose.exist.yml" || e.name.startsWith("Dockerfile")) files.push(p);
    }
  };
  for (const cat of [...CATEGORY_DIRS, "site"]) {
    const d = path.join(REPO_ROOT, cat);
    if (fs.existsSync(d)) walk(d);
  }
  const adhoc = path.join(REPO_ROOT, "existential-compose.yml");
  if (fs.existsSync(adhoc)) files.push(adhoc);
  for (const file of files) {
    fs.readFileSync(file, "utf8").split("\n").forEach((line, i) => {
      const m = refRe.exec(line);
      if (!m) return;
      const ref = m[1];
      if (ref === "scratch" || /^[A-Z]/.test(ref)) return; // a build stage
      // localhost/: built here (existential/decree:local is localhost/existential/decree:local).
      if (!/^(localhost|[a-z0-9-]+(\.[a-z0-9-]+)+(:\d+)?)\//.test(ref)) {
        errors.push(`${path.relative(REPO_ROOT, file)}:${i + 1}: image '${ref}' needs its registry (docker.io/library/<name>, docker.io/<org>/<name>)`);
      }
    });
  }
  return errors;
}

// One decree version: the decree image's DECREE_TAG, which CI installs and the host
// daemon's page says to install. decree-go (the two automation APIs) bundles decree too, and is released
// on its own: its version only has to share the minor (0.6.x), as patches stay compatible.
function checkDecreeVersions(): string[] {
  const read = (f: string) => fs.existsSync(path.join(REPO_ROOT, f)) ? fs.readFileSync(path.join(REPO_ROOT, f), 'utf8') : '';
  const tag = /^ARG DECREE_TAG=v(\S+)$/m.exec(read('services/automation/Dockerfile'))?.[1];
  if (!tag) return [];
  const minor = (v: string) => v.split('.').slice(0, 2).join('.');
  const pins: Array<[string, RegExp, boolean]> = [
    ['services/automation/docker-compose.exist.yml', /image: ghcr\.io\/jtmckay\/decree-go:(\S+)/g, true],
    ['.github/workflows/ci.yml', /install\.sh \| sh -s -- v(\S+)/g, false],
    ['site/docs/hosting/host-daemon.md', /install\.sh \| sh -s -- v(\S+)/g, false],
    ['site/docs/hosting/controller-and-workers.md', /install\.sh \| sh -s -- v(\S+)/g, false],
  ];
  return pins.flatMap(([f, re, sameMinor]) => [...read(f).matchAll(re)]
    .filter(m => sameMinor ? minor(m[1]) !== minor(tag) : m[1] !== tag)
    .map(m => `${f}: decree ${m[1]} must be ${sameMinor ? `0.${minor(tag).split('.')[1]}.x, as` : ''} the decree image's DECREE_TAG (v${tag})`));
}

function checkHardcodedUids(): string[] {
  const errors: string[] = [];
  for (const cat of CATEGORY_DIRS) {
    const catPath = path.join(REPO_ROOT, cat);
    if (!fs.existsSync(catPath)) continue;

    for (const entry of fs.readdirSync(catPath, { withFileTypes: true })) {
      if (!entry.isDirectory()) continue;
      const composePath = path.join(catPath, entry.name, 'docker-compose.exist.yml');
      if (!fs.existsSync(composePath)) continue;

      const rel = path.relative(REPO_ROOT, composePath);
      const lines = fs.readFileSync(composePath, 'utf8').split('\n');
      for (let i = 0; i < lines.length; i++) {
        const raw = lines[i];
        if (raw.trimStart().startsWith('#')) continue;
        if (USER_LITERAL_RE.test(raw)) {
          errors.push(
            `${rel}:${i + 1}: hardcoded \`user:\` uid/gid — use ` +
            `\`user: "\${EXIST_PUID:-1000}:\${EXIST_PGID:-1000}"\` so it runs as the host user`,
          );
          continue;
        }
        const km = UID_ENV_KEY_RE.exec(raw);
        if (km && UID_ENV_NAME_RE.test(km[1])) {
          const isGid = /GID$/.test(km[1]);
          const repl = isGid ? '${EXIST_PGID:-1000}' : '${EXIST_PUID:-1000}';
          errors.push(
            `${rel}:${i + 1}: env '${km[1]}' is a hardcoded uid/gid — use "${repl}"`,
          );
        }
      }
    }
  }
  return errors;
}

// ── Main ──────────────────────────────────────────────────────────────────────

function main(): number {
  const services  = parseServiceComposes();
  const caddy     = parseCaddy();
  const dashyItems = parseDashy();

  const errors: string[] = [];
  const warnings: string[] = [];

  // (1) container_name format — lowercase-hyphenated only
  const badNameRe = /[A-Z_]/;
  for (const [slug, decl] of services) {
    if (badNameRe.test(slug)) {
      errors.push(
        `${path.relative(REPO_ROOT, decl.file)}:${decl.line}: ` +
        `container_name '${slug}' is not lowercase-hyphenated`,
      );
    }
  }

  // (2) container_name prefixed with folder slug
  for (const [slug, decl] of services) {
    if (!decl.folderSlug) continue;
    if (slug === decl.folderSlug) continue;
    if (!slug.startsWith(`${decl.folderSlug}-`)) {
      errors.push(
        `${path.relative(REPO_ROOT, decl.file)}:${decl.line}: ` +
        `container_name '${slug}' must start with '${decl.folderSlug}-' ` +
        `(or equal '${decl.folderSlug}') so it's obvious which service it belongs to`,
      );
    }
  }

  // (3) piHole carries the single wildcard record + EXIST_DOMAIN is defined.
  // Caddy is the source of truth for which slugs exist (checks 5/6/11); piHole
  // resolves the whole domain in one line, so there is nothing per-slug to mirror.
  errors.push(...checkPiholeWildcard());

  const caddySlugSet = new Set(caddy.keys());

  // (5) Caddy backend matches an actual container. Caddy reaches it over the
  // exist network, so the ports compose publishes on the host say nothing here.
  for (const [slug, block] of caddy) {
    if (!services.has(block.backendContainer)) {
      errors.push(
        `hosting/caddy/Caddyfile.exist.Caddyfile:${block.line}: ` +
        `'${slug}.<domain>' proxies to '${block.backendContainer}' — ` +
        `no service compose declares that container_name`,
      );
    }
  }

  // (11) When a container already has an exact-match slug (slug === containerName),
  // any OTHER Caddy slug routing to that same container must start with
  // `{containerName}-`. This prevents a short alias like `firecrawl.internal`
  // → `firecrawl-mcp` from implying a container that doesn't exist,
  // while still allowing `immich.internal` → `immich-server` (no exact-match
  // `immich-server.internal` exists, so the rule doesn't apply).
  const exactMatchContainers = new Set<string>();
  for (const [slug, block] of caddy) {
    if (slug === block.backendContainer) exactMatchContainers.add(slug);
  }
  for (const [slug, block] of caddy) {
    const c = block.backendContainer;
    if (slug === c) continue;
    if (exactMatchContainers.has(c) && !slug.startsWith(c + '-')) {
      errors.push(
        `hosting/caddy/Caddyfile.exist.Caddyfile:${block.line}: ` +
        `'${slug}.<domain>' proxies to '${c}', but '${c}.<domain>' already exists — ` +
        `aliases for the same container must start with '${c}-' ` +
        `(e.g. '${c}-dashboard.<domain>')`,
      );
    }
  }

  // (6) Dashy items point at slugs Caddy actually fronts (Caddy = source of truth)
  for (const item of dashyItems) {
    if (!caddySlugSet.has(item.slug)) {
      errors.push(
        `services/dashy/dashy-conf.exist.yml:${item.line}: ` +
        `item references '${item.slug}.<domain>' but no Caddy reverse_proxy block exists`,
      );
    }
  }

  // (7) Service env var keys start with <SLUG>_
  errors.push(...checkServiceEnvPrefixes());

  // (8) .env.exist.shared keys start with EXIST_, no legacy prefixes
  errors.push(...checkTopLevelEnvKeys());

  // (9) Master compose uses only host bind mounts — no Docker-managed volumes
  errors.push(...checkBindMounts());

  errors.push(...checkVolumeSpecs());

  // No hardcoded uid/gid — containers run as the host user via ${EXIST_PUID:-1000}
  errors.push(...checkHardcodedUids());
  errors.push(...checkRestartPolicy());
  errors.push(...checkImageNames());
  errors.push(...checkDecreeVersions());


  // (13) Every service folder has a docs page, and every docs link lands on one.
  // A page owns a folder by naming it in its frontmatter (`service: ai/ollama`);
  // the filename can't be the key because storage/ is nas/, open-web-ui is
  // open-webui, and the automation folder's page is decree/decree.md. README.md
  // links the site by absolute URL, which the site build never checks, so its
  // links are resolved here; links inside site/docs/ are the build's job.
  const docsDir = path.join(REPO_ROOT, 'site/docs');
  const pageService = new Map<string, string>();   // docs path (no .md) -> service folder
  if (fs.existsSync(docsDir)) {
    const walk = (dir: string): string[] => fs.readdirSync(dir, {withFileTypes: true}).flatMap(e =>
      e.isDirectory() ? walk(path.join(dir, e.name)) : e.name.endsWith('.md') ? [path.join(dir, e.name)] : []);
    for (const f of walk(docsDir)) {
      const rel = path.relative(docsDir, f).replace(/\.md$/, '');
      if (rel.startsWith('graveyard/')) continue;
      const fm = fs.readFileSync(f, 'utf8').match(/^---\n([\s\S]*?)\n---/);
      const svc = fm?.[1].match(/^service:\s*(\S+)\s*$/m)?.[1];
      if (!svc) continue;
      if (!CATEGORY_DIRS.includes(svc.split("/")[0]) || !isServiceDir(path.join(REPO_ROOT, svc))) {
        errors.push(`site/docs/${rel}.md: documents service ${svc}, which has no folder — delete the page and give it a row in graveyard/index.md, or fix the path`);
      } else if ([...pageService.values()].includes(svc)) {
        errors.push(`site/docs/${rel}.md: documents ${svc}, which another page already claims — one page per service`);
      }
      pageService.set(rel, svc);
    }
    const documented = new Set(pageService.values());
    for (const cat of CATEGORY_DIRS) {
      const catDir = path.join(REPO_ROOT, cat);
      if (!fs.existsSync(catDir)) continue;
      for (const e of fs.readdirSync(catDir, {withFileTypes: true})) {
        if (isServiceDir(path.join(catDir, e.name)) && !documented.has(`${cat}/${e.name}`)) {
          errors.push(`${cat}/${e.name}: no docs page — add one under site/docs/ with \`service: ${cat}/${e.name}\` in its frontmatter`);
        }
      }
    }
  }
  const docExists = (p: string): boolean => {
    p = p.replace(/[#?].*$/, '').replace(/\/$/, '');
    return [`${p}.md`, `${p}/index.md`, `${p}/${path.basename(p)}.md`]
      .some(c => fs.existsSync(path.join(docsDir, c)));
  };
  const readmePath = path.join(REPO_ROOT, 'README.md');
  const readme = fs.existsSync(readmePath) ? fs.readFileSync(readmePath, 'utf8') : '';
  for (const m of readme.matchAll(/https:\/\/existential\.company\/docs\/([^)\s]*)/g)) {
    if (!docExists(m[1])) errors.push(`README.md: links docs/${m[1]}, which is no page in site/docs/`);
  }
  // A relative link inside site/docs/ names the file (`./ai/pi.md`), which the build
  // resolves and checks. One without `.md` is resolved by the browser against the page's
  // URL, and the host serves every page with a trailing slash: `./writing-a-routine` on
  // /docs/build-on-it/ went to /docs/build-on-it/writing-a-routine, a 404.
  if (fs.existsSync(docsDir)) {
    const walkAll = (dir: string): string[] => fs.readdirSync(dir, {withFileTypes: true}).flatMap(e =>
      e.isDirectory() ? walkAll(path.join(dir, e.name)) : /\.mdx?$/.test(e.name) ? [path.join(dir, e.name)] : []);
    for (const f of walkAll(docsDir)) {
      const text = fs.readFileSync(f, 'utf8').replace(/^```[\s\S]*?^```/gm, '');
      for (const m of text.matchAll(/\]\((\.\.?\/[^)\s#]*)(#[^)\s]*)?\)/g)) {
        if (!/\.(mdx?|png|jpe?g|gif|svg|webp|pdf)$/i.test(m[1])) {
          errors.push(`site/docs/${path.relative(docsDir, f)}: links ${m[1]} — name the file (${m[1].replace(/\/$/, '')}.md), or it breaks behind a trailing slash`);
        }
      }
    }
  }

  // (15) Plugins: workspace.example/.decree/plugins/<name>.md is a decree plugin, with a machine or
  // lib others need, and existential's own keys are x-exist-*. It is the catalog: a
  // plugin is on where `plugin on` copied it (src/utils/plugin.sh). What a plugin needs
  // that is not a plugin (a service, a model, a step for a person) is on the Flows
  // page, whose `plugin on` lines must name every plugin a person turns on.
  const pluginsDir = path.join(REPO_ROOT, 'workspace.example/.decree/plugins');
  const fmList = (body: string, key: string): string[] => {
    const lines = body.split('\n');
    const start = lines.findIndex(l => new RegExp(`^${key}:\\s*$`).test(l));
    if (start === -1) return [];
    const out: string[] = [];
    for (const line of lines.slice(start + 1)) {
      const m = line.match(/^\s+-\s+(\S+)/);
      if (!m) break;
      out.push(m[1]);
    }
    return out;
  };
  const varFor = (svc: string) => 'EXIST_IS_' + svc.replace('/', '_').toUpperCase().replace(/-/g, '_');
  const serviceSlugs = new Set<string>();
  for (const cat of CATEGORY_DIRS) {
    const catDir = path.join(REPO_ROOT, cat);
    if (!fs.existsSync(catDir)) continue;
    for (const e of fs.readdirSync(catDir, {withFileTypes: true})) if (isServiceDir(path.join(catDir, e.name))) serviceSlugs.add(e.name);
  }
  // services/automation's containers with a flag of their own (src/services.sh).
  serviceSlugs.add('automation-host').add('automation-host-api');
  // What every project has (plugin_kernel) and what a new workspace starts with
  // (PLUGIN_DEFAULTS), both in src/utils/plugin.sh.
  const libFile = path.join(REPO_ROOT, 'src/utils/plugin.sh');
  const libText = fs.existsSync(libFile) ? fs.readFileSync(libFile, 'utf8') : '';
  const shList = (name: string): string[] => (libText.match(new RegExp(`^${name}="([^"]*)"`, 'm'))?.[1] ?? '').trim().split(/\s+/).filter(Boolean);
  const kernel = [...new Set([...(libText.match(/^plugin_kernel\(\) \{[\s\S]*?^\}/m)?.[0] ?? '').matchAll(/echo "([^"]*)"/g)].flatMap(m => m[1].split(/\s+/)))];
  const defaults = shList('PLUGIN_DEFAULTS');
  // decree's official plugins are decree_*, which decree adds (src/utils/plugin.sh):
  // a plugin here may need or extend one, and never takes the prefix.
  const official = (n: string) => n.startsWith('decree_');
  // Every plugin a plugin relies on: what it extends, and each need ({need: plugin}: both).
  const needsOf = (fm: Record<string, unknown>): string[] => [
    ...(fm.extends ? [String(fm.extends)] : []),
    ...((fm.needs as unknown[] | undefined) ?? []).flatMap(x => typeof x === 'string' ? [x] : Object.entries(x as object).flat().map(String)),
  ];
  // The decree projects a plugin's `x-exist-project` may name: workspace/.decree, and
  // the repo's own .decree, run by automation-host (host).
  const PROJECTS = ['automation', 'host'];
  const projectsOf = (pl: {fm: Record<string, unknown>}) => ([] as string[]).concat((pl.fm['x-exist-project'] as string | string[] | undefined) ?? []);
  type Plugin = {where: string; raw: string; fm: Record<string, unknown>};
  const plugins = new Map<string, Plugin>();
  if (fs.existsSync(path.join(pluginsDir, 'flows'))) errors.push('workspace.example/.decree/plugins/flows/: a flow is a docs page now (site/docs/flows/), and lib is a plugin');
  for (const f of (fs.existsSync(pluginsDir) ? fs.readdirSync(pluginsDir) : []).filter(x => x.endsWith('.md'))) {
    const n = f.replace(/\.md$/, '');
    const where = `workspace.example/.decree/plugins/${f}`;
    const m = fs.readFileSync(path.join(pluginsDir, f), 'utf8').match(/^---\n([\s\S]*?)\n---/);
    if (!m) { errors.push(`${where}: no frontmatter fence`); continue; }
    const fm = (yaml.load(m[1]) as Record<string, unknown> | null) ?? {};
    plugins.set(n, {where, raw: m[1], fm});
    if (fm.name !== n) errors.push(`${where}: name: is ${String(fm.name)}, not its file name ${n}`);
    if ('extends' in fm && !official(String(fm.extends))) errors.push(`${where}: extends ${String(fm.extends)} — a plugin here extends only one of decree's (decree_*)`);
    if (official(n)) errors.push(`${where}: decree_ is decree's prefix — name it something of its own`);
    for (const k of Object.keys(fm)) {
      if (!['name', 'extends', 'machine', 'scripts', 'cron', 'order', 'state', 'needs'].includes(k) && !k.startsWith('x-exist-')) {
        errors.push(`${where}: ${k}: is no key of decree's plugin file — existential's own are x-exist-<key>`);
      }
    }
  }
  const closure = (n: string): Set<string> => {
    const reach = new Set(kernel);
    const queue = [n];
    while (queue.length) {
      const pl = queue.shift()!;
      if (reach.has(pl)) continue;
      reach.add(pl);
      queue.push(...needsOf(plugins.get(pl)?.fm ?? {}));
    }
    return reach;
  };
  const needed = new Set([...plugins.values()].flatMap(pl => needsOf(pl.fm)));
  for (const [n, pl] of plugins) {
    const needs = needsOf(pl.fm);
    for (const x of needs) if (!plugins.has(x) && !official(x)) errors.push(`${pl.where}: needs ${x}, which is no plugin here nor one of decree's (decree_*)`);
    // Every plugin says which project runs it, and a project installs only what
    // is tagged for it: so what a plugin needs must be tagged for each of its own.
    // That tag is the wall between the automation daemon and the other two.
    const projects = projectsOf(pl);
    if (!projects.length) errors.push(`${pl.where}: no 'x-exist-project:' — say which decree project runs it (${PROJECTS.join(', ')})`);
    for (const p of projects) {
      if (!PROJECTS.includes(p)) { errors.push(`${pl.where}: project ${p} is none of ${PROJECTS.join(', ')}`); continue; }
      for (const x of needs) {
        const dep = plugins.get(x);
        if (dep && !projectsOf(dep).includes(p)) errors.push(`${pl.where}: runs in ${p} and needs ${x}, which is not tagged for ${p}`);
      }
    }
    if (Array.isArray(pl.fm['x-exist-project']) && fmList(pl.raw, 'x-exist-project').join(' ') !== projects.join(' ')) {
      errors.push(`${pl.where}: x-exist-project: must be one name or a block list (  - x)`);
    }
    // The host's project is the repo's .decree, whose machines' order/ is tracked:
    // a host plugin's order file would dirty every checkout.
    if (projects.includes('host') && Object.keys((pl.fm.order as object | undefined) ?? {}).length) {
      errors.push(`${pl.where}: a host plugin carries no order files — the repo's own are tracked`);
    }
    // A plugin turns on its own automations: every machine its cron and order
    // files name is itself, something it needs, or the plugin system's.
    const reach = closure(n);
    for (const kind of ['cron', 'order']) {
      for (const [k, text] of Object.entries((pl.fm[kind] as Record<string, string> | undefined) ?? {})) {
        const m = String(text).match(/^---\n[\s\S]*?^machine:\s*([a-z_][a-z0-9_]*)/m);
        if (m && !reach.has(m[1])) errors.push(`${pl.where}: ${kind} ${k} runs ${m[1]}, which it does not need`);
      }
    }
  }
  if (libText && !kernel.length) errors.push('src/utils/plugin.sh: no plugin_kernel() names a plugin');
  for (const [list, names] of [['plugin_kernel', kernel], ['PLUGIN_DEFAULTS', defaults]] as const) {
    for (const n of names) if (!plugins.has(n) && !official(n)) errors.push(`src/utils/plugin.sh: ${list} names ${n}, which is no plugin`);
  }
  // Every `plugin on|off` and `service on|off` the docs and README tell a person to
  // run names what there is (a made-up one is written `<name>`); and every plugin a
  // person turns on (a machine nothing else needs, not the plugin system's) has its
  // `plugin on` line on some docs page, in prose or a code block.
  const walkDocs = (dir: string): string[] => fs.readdirSync(dir, {withFileTypes: true}).flatMap(e =>
    e.isDirectory() ? (['graveyard', 'backlog'].includes(e.name) ? [] : walkDocs(path.join(dir, e.name))) : e.name.endsWith('.md') ? [path.join(dir, e.name)] : []);
  const onLines = (text: string, kind: string): string[] =>
    [...text.matchAll(new RegExp(`existential\\.sh ${kind} (?:on|off)((?: [a-z0-9_-]+)+)`, 'g'))].flatMap(m => m[1].trim().split(/\s+/));
  const turnedOn = new Set<string>();
  for (const f of [...(fs.existsSync(docsDir) ? walkDocs(docsDir) : []), path.join(REPO_ROOT, 'README.md')].filter(x => fs.existsSync(x))) {
    const text = fs.readFileSync(f, 'utf8');
    const rel = path.relative(REPO_ROOT, f);
    for (const n of onLines(text, 'plugin')) {
      if (!plugins.has(n)) errors.push(`${rel}: \`plugin on ${n}\` — no plugin ${n} in workspace.example/.decree/plugins/`);
      if (f.startsWith(docsDir)) turnedOn.add(n);
    }
    for (const s of onLines(text, 'service')) if (!serviceSlugs.has(s)) errors.push(`${rel}: \`service on ${s}\` — no service folder ${s}`);
  }
  for (const [n, pl] of plugins) {
    if (!('machine' in pl.fm) || needed.has(n) || kernel.includes(n) || turnedOn.has(n)) continue;
    errors.push(`${pl.where}: nothing needs it, and no page in site/docs/ has \`./existential.sh plugin on ${n}\` — add it where a person would look (site/docs/flows/ for what it does)`);
  }

  // (14) README.md and the intro page each list what Core installs, under a
  // `## What Core installs` heading, as links to service pages. The services
  // those pages document must be exactly what .env.exist.shared ships on.
  const sharedTmpl = path.join(REPO_ROOT, '.env.exist.shared');
  if (fs.existsSync(sharedTmpl)) {
    const coreSet = new Set([...fs.readFileSync(sharedTmpl, 'utf8').matchAll(/^(EXIST_IS_[A-Z_]+)=true\b/gm)].map(m => m[1]));
    for (const [file, linkRe] of [
      ['README.md', /\]\(https:\/\/existential\.company\/docs\/([^)#\s]+)/g],
      ['site/docs/intro.md', /\]\(\.\/([^)#\s]+)/g],
    ] as const) {
      const full = path.join(REPO_ROOT, file);
      if (!fs.existsSync(full)) continue;
      const section = fs.readFileSync(full, 'utf8').match(/^## What Core installs\n([\s\S]*?)(?=^## |(?![\s\S]))/m);
      if (!section) {
        errors.push(`${file}: no "## What Core installs" section to check against .env.exist.shared`);
        continue;
      }
      const listed = new Set<string>();
      for (const m of section[1].matchAll(linkRe)) {
        const p = m[1].replace(/\.md$/, '').replace(/\/$/, '');
        const svc = pageService.get(p) ?? pageService.get(`${p}/index`) ?? pageService.get(`${p}/${path.basename(p)}`);
        if (svc) listed.add(varFor(svc));
      }
      for (const v of coreSet) if (!listed.has(v)) errors.push(`${file}: "What Core installs" leaves out ${v}, which Core enables`);
      for (const v of listed) if (!coreSet.has(v)) errors.push(`${file}: "What Core installs" lists ${v}, which Core does not enable`);
    }
  }

  // ── Report ──────────────────────────────────────────────────────────────────
  console.log(`Services declared:    ${services.size}`);
  console.log(`Caddy blocks:         ${caddy.size}`);
  console.log(`Dashy items:          ${dashyItems.length}`);
  console.log();

  if (warnings.length) {
    console.log(`Warnings (${warnings.length}):`);
    for (const w of warnings) console.log(`  - ${w}`);
    console.log();
  }

  if (errors.length) {
    console.log(`Errors (${errors.length}):`);
    for (const e of errors) console.log(`  ✗ ${e}`);
    console.log();
    console.log('Validation FAILED. Fix the above to keep conventions in sync.');
    return 1;
  }

  console.log('Validation passed.');
  return 0;
}

process.exit(main());
