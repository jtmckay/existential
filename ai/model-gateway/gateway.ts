// model-gateway — an OpenAI-compatible /v1 in front of the fleet's GPU hosts.
//
// Point any client at it (opencode, pi, a decree script, anything with a base URL and a key)
// with the fleet secret as its key. A call names a model; the gateway finds the host whose
// offer lists it (fleet_offers, the controller's Loki), holds that host's lease for the call
// (fleet_use / fleet_done, the same lib decree scripts use: calls share one lease, given back
// FLEET_IDLE seconds after the last), and streams the host's answer back.
//
//   GET  /v1/models   every model a GPU host offers now
//   POST /v1/...      to the host serving body.model (blank: the first one offered)
//   POST /v1/feedback    one host's feedback, into this host's Loki for the feedback plugin
//   GET  /plugins/fleet_gpu.md   the fleet lib as a decree plugin, for a project of your own
//   GET  /gpu         a page, with no key: each GPU host's card, its holders and line, a person's hold
//   GET  /gpu/status, POST /gpu/hold/<host>/<mode>/<span>, POST /gpu/release/<host>/<lease>   its calls
//   *    /loki/api/v1/{push,query_range,labels,status/buildinfo}   this host's Loki, for the
//                     other hosts, as https://model-gateway.<domain> through Caddy (Loki has no login)
//   GET  /health, /ready   200, for the healthcheck; /ready is Loki's
//
// Everything else takes the fleet secret as its key. It reads nothing of the host's, and
// nothing the workspace can change: the fleet lib is the repo's own plugin file
// (workspace.example/.decree/plugins/fleet.md, read-only), and the offers are this host's Loki.
import http from 'node:http';
import https from 'node:https';
import { readFileSync } from 'node:fs';
import { execFile, spawn } from 'node:child_process';
import { createHash, timingSafeEqual } from 'node:crypto';

const SECRET = process.env.EXIST_FLEET_SECRET ?? '';
const LIB = process.env.FLEET_LIB ?? '/fleet/fleet.md';
const LOKI = (process.env.FLEET_LOKI_UPSTREAM ?? 'http://loki:3100').replace(/\/$/, '');
const PORT = Number(process.env.PORT ?? 4400);
const MAX_BODY = 64 * 1024 * 1024;              // a chat with images in it, never more
const SERVICES = new Set(['llm', 'strata']);   // the offers that serve /v1
const LOKI_PATHS = new Set(['/loki/api/v1/push', '/loki/api/v1/query_range', '/loki/api/v1/labels', '/loki/api/v1/status/buildinfo']);

// The fleet lib's source: fleet.sh as the plugin file holds it (x-exist-lib, indented four),
// or a plain fleet.sh. Read on every call, so a pulled checkout needs no restart.
function libSource(): string {
  const text = readFileSync(LIB, 'utf8');
  if (!LIB.endsWith('.md')) return text;
  const lines = text.split('\n');
  const start = lines.findIndex(l => l === '  fleet.sh: |');
  if (start < 0) throw new Error(`no fleet.sh in ${LIB}`);
  const out: string[] = [];
  for (const l of lines.slice(start + 1)) {
    if (l !== '' && !l.startsWith('    ')) break;
    out.push(l.slice(4));
  }
  return out.join('\n');
}

// The key, compared in constant time.
const digest = (s: string) => createHash('sha256').update(s).digest();
const WANT = digest(`Bearer ${SECRET}`);
const authorized = (req: http.IncomingMessage) => timingSafeEqual(digest(String(req.headers.authorization ?? '')), WANT);

type Offer = { host: string; service: string; url?: string; api?: string; lease?: string; models?: { id: string }[] };

// What every host offers now: only what serves /v1, unless only is false.
function offers(only = true): Promise<Offer[]> {
  return new Promise(resolve => {
    let src: string;
    try { src = libSource(); } catch { return resolve([]); }
    execFile('bash', ['-c', 'eval "$1"; fleet_offers', '_', src], { timeout: 20_000 }, (err, out) => {
      if (err) return resolve([]);
      resolve(out.split('\n').flatMap(l => { try { return [JSON.parse(l) as Offer]; } catch { return []; } })
        .filter(o => !only || SERVICES.has(o.service)));
    });
  });
}

// One call's hold on a lease: a bash process inside fleet_use until its stdin closes, so the
// keeper counts the call in flight while it lives (fleet.sh's own rule).
function lease(service: string): Promise<{ url: string; done: () => void }> {
  return new Promise((resolve, reject) => {
    let src: string;
    try { src = libSource(); } catch (e) { return reject(e); }
    const p = spawn('bash', ['-c', 'eval "$1"; fleet_use "$2" || exit $?; echo "$FLEET_URL"; read -r _; fleet_done "$2"', '_', src, service],
      { stdio: ['pipe', 'pipe', 'inherit'] });
    let out = '', held = false;
    p.stdout.on('data', (d: Buffer) => {
      out += d.toString();
      const i = out.indexOf('\n');
      if (i < 0 || held) return;
      held = true;
      let ended = false;
      resolve({ url: out.slice(0, i).trim(), done: () => { if (!ended) { ended = true; p.stdin.end('\n'); } } });
    });
    p.on('exit', code => { if (!held) reject(new Error(code === 3 ? `no host offers ${service}` : `${service}'s host would not lease it`)); });
  });
}

// fleet_gpu.md: the fleet lib this gateway leases through, as a decree plugin file. Data to
// serve, never run here: no #! line, so decree check takes the script as data.
function fleetGpu(): string {
  const lib = libSource().split('\n').filter(l => !l.startsWith('#!')).map(l => (l ? `    ${l}` : l)).join('\n');
  return `---
name: fleet_gpu
scripts:
  requirements: |
    # kind    name
    command   curl
    command   jq
  fleet.sh: |
${lib.replace(/\s+$/, '')}
---
# fleet_gpu

The GPUs of an existential fleet, for a decree project of your own: llama.cpp (\`llm\`), Strata
(\`strata\`), ComfyUI (\`comfy\`) and TTS (\`tts\`), each on whichever host offers it now, found by
asking the fleet's controller, and used under that host's lease.

In \`.decree/.env\`:

    EXIST_CONTROLLER=<the controller's domain>
    EXIST_FLEET_SECRET=<the fleet's secret>

Installed, and updated, from the project's root:

    set -a; . .decree/.env; set +a; curl -fsSL -H "Authorization: Bearer $EXIST_FLEET_SECRET" "https://model-gateway.$EXIST_CONTROLLER/plugins/fleet_gpu.md" | decree install -

In a script:

    source .decree/machines/fleet_gpu/scripts/fleet.sh
    fleet_use comfy || exit 1        # FLEET_URL is ComfyUI's address, under its lease
    curl -fsS "\${FLEET_URL}/prompt" -d @workflow.json
    fleet_done comfy

The lease is taken by the first \`fleet_use\`, shared by every call after it, renewed while they
come, and given back 5 seconds after the last \`fleet_done\` (ComfyUI: once its queue is empty).
\`fleet_use\` returns 3 when no host offers the service, 1 when none would lease it.
\`fleet_offers\` lists what every host offers. Needs curl and jq.
`;
}

function send(res: http.ServerResponse, status: number, body: unknown): void {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
}
const fail = (res: http.ServerResponse, status: number, message: string) => send(res, status, { error: { message } });

function body(req: http.IncomingMessage): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const parts: Buffer[] = [];
    let size = 0;
    req.on('data', (d: Buffer) => {
      size += d.length;
      if (size > MAX_BODY) { req.removeAllListeners('data'); req.resume(); return reject(new Error('too large')); }
      parts.push(d);
    }).on('end', () => resolve(Buffer.concat(parts))).on('error', reject);
  });
}

// This host's Loki, for the hosts on your own network: the request as it came, minus its key.
function toLoki(req: http.IncomingMessage, res: http.ServerResponse, url: string): void {
  const headers = { ...req.headers };
  delete headers.authorization; delete headers.host;
  const up = http.request(`${LOKI}${url}`, { method: req.method, headers }, upRes => {
    res.writeHead(upRes.statusCode ?? 502, upRes.headers);
    upRes.pipe(res);
  });
  up.on('error', e => { if (!res.headersSent) fail(res, 502, `loki: ${e.message}`); else res.end(); });
  let size = 0;
  req.on('data', (d: Buffer) => { size += d.length; if (size > MAX_BODY) { up.destroy(); req.destroy(); } });
  req.pipe(up);
}

// POST /v1/feedback: one item from a host, into this host's Loki ({job="exist", kind="feedback"}),
// where the feedback plugin collects it for a person. Text only, and only these fields: it is
// data a person reads, never anything this host runs.
const FEEDBACK_FIELDS: Record<string, number> = { host: 63, component: 200, happened: 4000, expected: 4000, evidence: 16000 };
async function feedback(req: http.IncomingMessage, res: http.ServerResponse): Promise<void> {
  let item: Record<string, unknown>;
  try {
    const raw = await body(req);
    if (raw.length > 64 * 1024) return fail(res, 413, 'feedback is at most 64 KB');
    item = JSON.parse(raw.toString() || '{}');
  } catch { return fail(res, 400, 'the body is not JSON'); }
  for (const [k, max] of Object.entries(FEEDBACK_FIELDS)) {
    const v = item[k] ?? '';
    if (typeof v !== 'string' || v.length > max) return fail(res, 400, `${k} is text of at most ${max} characters`);
  }
  for (const k of ['host', 'component', 'happened']) if (!String(item[k] ?? '').trim()) return fail(res, 400, `${k} is required`);
  if (!/^[a-z0-9][a-z0-9.-]*$/i.test(String(item.host))) return fail(res, 400, 'host is a hostname');
  const line = Object.fromEntries(Object.keys(FEEDBACK_FIELDS).filter(k => k !== 'host').map(k => [k, String(item[k] ?? '')]));
  const ts = `${Date.now()}000000`;
  const push = JSON.stringify({ streams: [{ stream: { job: 'exist', kind: 'feedback', host: String(item.host) }, values: [[ts, JSON.stringify(line)]] }] });
  const up = http.request(`${LOKI}/loki/api/v1/push`, { method: 'POST', headers: { 'content-type': 'application/json' } }, upRes => {
    upRes.resume();
    if ((upRes.statusCode ?? 500) >= 300) return fail(res, 502, `loki: ${upRes.statusCode}`);
    send(res, 202, { id: `${item.host}-${ts}` });
  });
  up.on('error', e => fail(res, 502, `loki: ${e.message}`));
  up.end(push);
}

// The GPU page: each host's card (lease_gpu's GET /gpu), who holds it and who waits, and a
// person's hold, 30 minutes to 4 hours in one mode (or free) unless given back. The page is
// static and asks for the fleet secret once (kept in the browser); its calls take it like any other.
const HOLD_MODES = ['llm', 'comfy', 'tts', 'strata', 'free'];
const HOLD_SPANS = ['30m', '1h', '2h', '4h'];
const box = (api: string, path: string, method = 'GET') =>
  fetch(api.replace(/\/$/, '') + path, { method, headers: { authorization: `Bearer ${SECRET}` }, signal: AbortSignal.timeout(10_000) })
    .then(async r => { if (!r.ok) throw new Error(`${r.status} ${(await r.text()).slice(0, 200)}`); return r.json(); });

// Every host whose offers carry a lease, with the API that answers for its card.
type GpuHost = { api: string; services: string[]; comfy?: string };
async function gpuHosts(): Promise<Map<string, GpuHost>> {
  const hosts = new Map<string, GpuHost>();
  for (const o of await offers(false)) {
    if (!o.lease || !o.api) continue;
    const h = hosts.get(o.host) ?? { api: o.api, services: [] };
    h.services.push(o.service); hosts.set(o.host, h);
    if (o.service === 'comfy' && o.url) h.comfy = o.url;
  }
  return hosts;
}

type Entry = { lease: string; mode?: string; holder?: string; duration?: string };

// ComfyUI's own queue (it needs no key), and whether a comfy lease holds the card: busy with
// none is work outside the lease, prompts sent straight to it (its own web page, most often).
async function comfyQueue(comfy: string | undefined, holders: Entry[]): Promise<{ running: number; pending: number; leased: boolean } | null> {
  if (!comfy) return null;
  const q = await fetch(comfy.replace(/\/$/, '') + '/queue', { signal: AbortSignal.timeout(3000) }).then(r => r.json(), () => null);
  if (!q) return null;
  return { running: q.queue_running?.length ?? 0, pending: q.queue_pending?.length ?? 0, leased: holders.some(e => e.mode === 'comfy') };
}
async function gpuStatus(res: http.ServerResponse): Promise<void> {
  const hosts = await gpuHosts();
  send(res, 200, await Promise.all([...hosts].map(async ([host, { api, services, comfy }]) => {
    try {
      const card = await box(api, '/gpu') as { holders: Entry[]; queue: Entry[] };
      // Each lease's holder, from its own status: the card names only lease ids.
      await Promise.all([...card.holders, ...card.queue].map(async e => {
        const s = await box(api, `/gpu/lease/${encodeURIComponent(e.lease)}`).catch(() => ({}));
        e.holder = s.holder ?? ''; e.duration = s.duration;
      }));
      return { host, modes: HOLD_MODES.filter(m => m === 'free' || services.includes(m)), card, comfy: await comfyQueue(comfy, card.holders) };
    } catch (e) { return { host, error: (e as Error).message }; }
  })));
}

// POST /gpu/hold/<host>/<mode>/<span>, or /gpu/release/<host>/<lease>: only a lease held by `manual`.
async function gpuAct(res: http.ServerResponse, act: string, host: string, arg: string, span = '1h'): Promise<void> {
  const api = (await gpuHosts()).get(host)?.api;
  if (!api) return fail(res, 404, `${host} offers no GPU lease now`);
  try {
    if (act === 'hold') {
      if (!HOLD_MODES.includes(arg)) return fail(res, 400, `the modes are ${HOLD_MODES.join(', ')}`);
      if (!HOLD_SPANS.includes(span)) return fail(res, 400, `a hold is ${HOLD_SPANS.join(', ')}`);
      // A box from before holds took a length: say what to do instead.
      return send(res, 202, await box(api, `/gpu/hold/${arg}/${span}`, 'POST').catch(e => {
        throw /^(404|400 .*parameter)/.test(e.message) ? new Error(`its hold takes no length yet: update it (git pull && ./existential.sh there)`) : e;
      }));
    }
    const lease = await box(api, `/gpu/lease/${encodeURIComponent(arg)}`);
    if (lease.holder !== 'manual') return fail(res, 403, 'only a hold taken here is given back here');
    send(res, 202, await box(api, `/gpu/lease/${encodeURIComponent(arg)}/release`, 'POST'));
  } catch (e) { fail(res, 502, `${host}: ${(e as Error).message}`); }
}

const GPU_PAGE = `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="light dark">
<title>GPUs</title>
<style>
  :root { --bg: #f5f6f8; --card: #fff; --fg: #15171a; --mute: #6b7280; --line: #e4e7ec; --chip: #f0f2f5;
    --acc: #2563eb; --acc-fg: #fff; --ok: #15803d; --ok-bg: #dcfce7; --warn: #b45309; --warn-bg: #fef3c7; --bad: #b91c1c; --bad-bg: #fee2e2;
    --r: 14px; font: 16px/1.45 system-ui, -apple-system, "Segoe UI", sans-serif; }
  @media (prefers-color-scheme: dark) { :root { --bg: #0c0e11; --card: #16191e; --fg: #e8eaed; --mute: #9aa1ab; --line: #272c34; --chip: #1f242b;
    --acc: #3b82f6; --ok: #4ade80; --ok-bg: #14532d55; --warn: #fbbf24; --warn-bg: #78350f55; --bad: #f87171; --bad-bg: #7f1d1d55; } }
  * { box-sizing: border-box; }
  body { margin: 0; background: var(--bg); color: var(--fg); -webkit-tap-highlight-color: transparent; }
  main { max-width: 40rem; margin: 0 auto; padding: max(1rem, env(safe-area-inset-top)) 1rem max(1rem, env(safe-area-inset-bottom)); }
  header { display: flex; align-items: baseline; justify-content: space-between; margin: .5rem 0 .5rem; }
  nav { display: flex; gap: .4rem; flex-wrap: wrap; margin: 0 0 1rem; }
  nav a { font-size: .85rem; color: var(--fg); text-decoration: none; padding: .35rem .75rem; border-radius: 999px; background: var(--card); border: 1px solid var(--line); }
  nav a:active { background: var(--chip); }
  h1 { font-size: 1.6rem; margin: 0; letter-spacing: -.02em; }
  .live { font-size: .85rem; color: var(--mute); display: flex; align-items: center; gap: .4rem; }
  .dot { width: .5rem; height: .5rem; border-radius: 50%; background: var(--ok); }
  .dot.stale { background: var(--bad); }
  .card { background: var(--card); border: 1px solid var(--line); border-radius: var(--r); padding: 1rem; margin-bottom: 1rem; }
  .top { display: flex; align-items: center; justify-content: space-between; gap: .5rem; }
  h2 { font-size: 1.15rem; margin: 0; }
  .pill { font-size: .8rem; font-weight: 600; padding: .2rem .6rem; border-radius: 999px; white-space: nowrap; }
  .ok { color: var(--ok); background: var(--ok-bg); } .warn { color: var(--warn); background: var(--warn-bg); } .bad { color: var(--bad); background: var(--bad-bg); }
  .mode { margin: .25rem 0 0; color: var(--mute); font-size: .95rem; }
  .mode b { color: var(--fg); font-weight: 600; }
  h3 { font-size: .75rem; text-transform: uppercase; letter-spacing: .06em; color: var(--mute); margin: 1.1rem 0 .4rem; font-weight: 600; }
  .row { display: flex; align-items: center; gap: .75rem; padding: .6rem .75rem; background: var(--chip); border-radius: 10px; margin-bottom: .4rem; }
  .row .who { flex: 1; min-width: 0; }
  .row .name { font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .row .meta { font-size: .85rem; color: var(--mute); }
  .bar { height: 4px; background: var(--line); border-radius: 2px; margin-top: .35rem; overflow: hidden; }
  .bar i { display: block; height: 100%; background: var(--acc); transition: width 1s linear; }
  .none { color: var(--mute); font-size: .9rem; margin: 0; }
  .note { margin: .9rem 0 0; padding: .8rem .9rem; border-radius: 10px; background: var(--bad-bg); border-left: 4px solid var(--bad); font-size: .92rem; }
  .note b { color: var(--bad); } .note p { margin: .35rem 0 0; } .note .primary { width: 100%; margin-top: .7rem; }
  .spans { display: flex; gap: .25rem; padding: .2rem; background: var(--chip); border-radius: 10px; margin-bottom: .5rem; }
  .s { flex: 1; padding: .45rem 0; border-radius: 8px; background: none; font-weight: 600; font-size: .9rem; color: var(--mute); }
  .s.cur { background: var(--card); color: var(--fg); box-shadow: 0 1px 2px #0002; }
  .modes { display: grid; grid-template-columns: repeat(auto-fill, minmax(8.5rem, 1fr)); gap: .5rem; }
  button { font: inherit; color: inherit; border: 0; cursor: pointer; }
  button:focus-visible, input:focus-visible { outline: 2px solid var(--acc); outline-offset: 2px; }
  .m { text-align: left; min-height: 3.6rem; padding: .55rem .75rem; border-radius: 12px; background: var(--chip); border: 1.5px solid transparent;
    display: flex; flex-direction: column; justify-content: center; transition: background .15s, border-color .15s, transform .05s; }
  .m:active { transform: scale(.98); }
  .m span { font-weight: 600; } .m small { color: var(--mute); font-size: .8rem; }
  .m.cur { border-color: var(--line); } .m.cur small::after { content: " · current"; }
  .m.armed { background: var(--acc); color: var(--acc-fg); } .m.armed small { color: inherit; opacity: .85; } .m.armed small::after { content: ""; }
  .m:disabled, .rel:disabled { opacity: .55; cursor: default; }
  .rel { padding: .45rem .9rem; border-radius: 999px; background: var(--card); border: 1px solid var(--line); font-weight: 600; font-size: .9rem; min-height: 2.5rem; }
  .spin { display: inline-block; width: .9em; height: .9em; border: 2px solid currentColor; border-right-color: transparent; border-radius: 50%; animation: s .7s linear infinite; vertical-align: -.1em; }
  @keyframes s { to { transform: rotate(360deg); } }
  form { display: grid; gap: .6rem; }
  input { font: inherit; padding: .75rem .9rem; border-radius: 10px; border: 1px solid var(--line); background: var(--bg); color: var(--fg); width: 100%; }
  .primary { background: var(--acc); color: var(--acc-fg); padding: .75rem; border-radius: 10px; font-weight: 600; }
  .hint { color: var(--mute); font-size: .85rem; margin: .25rem 0 0; }
  .link { background: none; color: var(--mute); text-decoration: underline; font-size: .85rem; padding: .5rem 0; }
  .skel { height: 12rem; background: linear-gradient(90deg, var(--card), var(--chip), var(--card)); background-size: 200% 100%; animation: sh 1.2s infinite; }
  @keyframes sh { to { background-position: -200% 0; } }
  #toast { position: fixed; left: 50%; bottom: calc(1rem + env(safe-area-inset-bottom)); transform: translate(-50%, 1rem); max-width: calc(100% - 2rem);
    opacity: 0; visibility: hidden; pointer-events: none;
    background: var(--fg); color: var(--bg); padding: .75rem 1rem; border-radius: 12px; font-size: .95rem; box-shadow: 0 8px 24px #0004; transition: transform .25s, opacity .25s, visibility .25s; }
  #toast.on { transform: translate(-50%, 0); opacity: 1; visibility: visible; } #toast.err { background: var(--bad); color: #fff; }
  @media (prefers-reduced-motion: reduce) { *, *::before { transition: none !important; animation: none !important; } }
</style></head><body>
<main>
  <header><h1>GPUs</h1><div class="live" id="live" aria-live="polite"></div></header>
  <nav aria-label="Grafana dashboards"><a data-to="/d/hosts/hosts">Hosts</a><a data-to="/d/decree-overview/decree-overview">Decree Overview</a><a data-to="/d/notifications/notifications">Notifications</a><a data-to="/run?orgId=0">Run</a></nav>
  <div id="app"><div class="card skel"></div></div>
</main>
<div id="toast" role="status" aria-live="polite"></div>
<script>
// Grafana's dashboards: this page is also served at grafana.<domain>/gpu, where they are next door.
const grafana = location.hostname.startsWith('model-gateway.') ? 'https://grafana.' + location.hostname.slice(14) : '';
document.querySelectorAll('nav a').forEach(a => { a.href = grafana + a.dataset.to; });
const MODES = { llm: ['Language models', 'llama.cpp'], comfy: ['Images', 'ComfyUI'], tts: ['Speech', 'Text to speech'],
  strata: ['Strata', 'Large models'], free: ['Free', 'Nothing on the card'] };
const HOUR = 3600e3, SPANS = { '30m': HOUR / 2, '1h': HOUR, '2h': 2 * HOUR, '4h': 4 * HOUR };
let span = SPANS[localStorage.getItem('gpuSpan')] ? localStorage.getItem('gpuSpan') : '1h';
// The bar's 100%: the hold's own length when its status says, never less than what is left.
const full = e => Math.max(SPANS[e.duration] || HOUR, new Date(e.expires) - Date.now());
const spanLabel = s => ({ '30m': '30 minutes', '1h': 'an hour', '2h': '2 hours', '4h': '4 hours' })[s];
let shown = '', hosts = null, armed = '', armTimer = 0, busy = '', updated = 0, failed = false;
const app = document.getElementById('app');
const key = () => localStorage.getItem('gpuKey') || '';
const esc = s => String(s == null ? '' : s).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
const label = m => (MODES[m] || [m])[0];
function dur(ms) {
  const s = Math.max(0, Math.round(Math.abs(ms) / 1000));
  if (s < 60) return s + 's';
  if (s < 3600) return Math.round(s / 60) + ' min';
  return Math.floor(s / 3600) + 'h ' + Math.round(s % 3600 / 60) + 'm';
}
const clock = t => new Date(t).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });

let toastTimer = 0;
function toast(msg, err) {
  const t = document.getElementById('toast');
  t.textContent = msg; t.className = 'on' + (err ? ' err' : '');
  clearTimeout(toastTimer); toastTimer = setTimeout(() => { t.className = err ? 'err' : ''; }, 4000);
}

async function call(path, method) {
  const r = await fetch(path, { method: method || 'GET', cache: 'no-store', headers: { authorization: 'Bearer ' + key() }, signal: AbortSignal.timeout(20000) });
  if (r.status === 401) { localStorage.removeItem('gpuKey'); hosts = null; render(); throw new Error('That secret was not accepted.'); }
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error((j.error && j.error.message) || 'Error ' + r.status);
  return j;
}

// Loads overlap (a poll, the one after a tap, a slow host): only an answer newer than the one
// shown is shown, or an old one landing last would undo what the page already says.
let asked = 0, applied = 0;
async function load() {
  if (!key() || document.hidden) return;
  const my = ++asked, was = failed;
  try { const r = await call('/gpu/status'); if (my < applied) return; applied = my; hosts = r; updated = Date.now(); failed = false; }
  catch (e) { if (my < applied) return; failed = true; if (key()) toast(e.message, true); }
  // Redraw only when something changed: the times count down on their own, below.
  const now = JSON.stringify(hosts);
  if (now !== shown || was !== failed) { shown = now; render(); }
}

function holderRow(h, e) {
  const mine = e.holder === 'manual', left = e.expires ? new Date(e.expires) - Date.now() : 0;
  const state = e.state === 'swapping' ? 'Switching the card…' : e.state === 'granted' ? 'Starting…' : e.expires ? 'Ends in <span data-left="' + esc(e.expires) + '">' + dur(left) + '</span> · ' + clock(e.expires) : '';
  const id = 'r|' + h.host + '|' + e.lease;
  return '<div class="row"><div class="who"><div class="name">' + (mine ? 'Your hold' : esc(e.holder || 'Unknown')) + '</div>'
    + '<div class="meta">' + esc(label(e.mode)) + (state ? ' · ' + state : '') + '</div>'
    + (mine && e.expires ? '<div class="bar"><i data-bar="' + esc(e.expires) + '" data-full="' + full(e) + '" style="width:' + Math.min(100, left / full(e) * 100) + '%"></i></div>' : '')
    + '</div>' + (mine ? '<button class="rel" data-id="' + esc(id) + '"' + (busy ? ' disabled' : '') + '>' + (busy === id ? '<span class="spin"></span>' : 'Release') + '</button>' : '') + '</div>';
}

function hostCard(h) {
  if (h.error) return '<section class="card"><div class="top"><h2>' + esc(h.host) + '</h2><span class="pill bad">Unreachable</span></div>'
    + '<p class="hint">' + esc(h.error) + '</p></section>';
  const c = h.card, swapping = c.holders.some(e => e.state !== 'held');
  const q = h.comfy, o = q && !q.leased && q.running + q.pending ? q : null, mine = c.holders.some(e => e.holder === 'manual');
  const pill = swapping ? ['warn', 'Switching'] : c.holders.length ? ['warn', 'In use'] : o ? ['bad', 'In use, no lease'] : ['ok', 'Idle'];
  // ComfyUI busy with work that took no lease: say so, and offer the hold that makes it fair.
  const oid = 'h|' + h.host + '|comfy';
  const note = !o ? '' : '<div class="note"><b>ComfyUI is busy outside the lease</b><p>' + o.running + ' running, ' + o.pending + ' queued, sent to it directly'
    + ' (its own page, most likely). Nothing else can get the card until they finish, and a switch to another mode gives up after 30 minutes.</p>'
    + (h.modes.includes('comfy') && !mine ? '<p>Using ComfyUI by hand? Take an Images hold so other work waits its turn.</p>'
      + '<button class="primary" data-id="' + esc(oid) + '"' + (busy ? ' disabled' : '') + '>'
      + (busy === oid ? '<span class="spin"></span>' : armed === oid ? 'Tap again to confirm' : 'Take an Images hold for ' + spanLabel(span)) + '</button>' : '') + '</div>';
  return '<section class="card" aria-label="' + esc(h.host) + '"><div class="top"><h2>' + esc(h.host) + '</h2><span class="pill ' + pill[0] + '">' + pill[1] + '</span></div>'
    + '<p class="mode">Set up for <b>' + (c.mode ? esc(label(c.mode)) : 'nothing yet') + '</b></p>'
    // ComfyUI's queue whenever it is leased or busy, by hand or not; the note below says when it took no lease.
    + (q && (q.leased || q.running + q.pending) ? '<p class="mode">ComfyUI: <b>' + q.running + ' running, ' + q.pending + ' queued</b></p>' : '') + note
    + '<h3>Holding</h3>' + (c.holders.length ? c.holders.map(e => holderRow(h, e)).join('') : '<p class="none">' + (o ? 'No lease, though ComfyUI is busy (above).' : 'Nobody — the card is free.') + '</p>')
    + '<h3>Waiting' + (c.queue.length ? ' · ' + c.queue.length : '') + '</h3>'
    + (c.queue.length ? c.queue.map(e => '<div class="row"><div class="who"><div class="name">' + (e.holder === 'manual' ? 'Your hold' : esc(e.holder || 'Unknown'))
        + '</div><div class="meta">' + esc(label(e.mode)) + ' · waiting <span data-since="' + esc(e.asked) + '">' + dur(Date.now() - new Date(e.asked)) + '</span></div></div></div>').join('')
      : '<p class="none">Nothing in line.</p>')
    + '<h3>' + (mine ? 'Switch to' : 'Take it') + ' for</h3><div class="spans" role="group" aria-label="How long">'
    + Object.keys(SPANS).map(s => '<button class="s' + (s === span ? ' cur' : '') + '" data-span="' + s + '" aria-pressed="' + (s === span) + '">' + s + '</button>').join('')
    + '</div><div class="modes">'
    + h.modes.map(m => {
        const id = 'h|' + h.host + '|' + m, on = armed === id;
        return '<button class="m' + (m === c.mode ? ' cur' : '') + (on ? ' armed' : '') + '" data-id="' + esc(id) + '"' + (busy || (mine && m === c.mode) ? ' disabled' : '')
          + ' aria-label="Hold ' + esc(h.host) + ' in ' + esc(label(m)) + ' for ' + spanLabel(span) + '">'
          + '<span>' + (busy === id ? '<span class="spin"></span>' : esc(label(m))) + '</span><small>' + (on ? 'Tap again to confirm' : esc((MODES[m] || ['', m])[1])) + '</small></button>';
      }).join('')
    + '</div><p class="hint">' + (mine ? 'Switching gives your hold back first. ' : '') + 'Takes its turn after anything ahead in line, and stops the other services on the card. Afterwards the card stays as you left it.</p></section>';
}

function render() {
  const live = document.getElementById('live');
  if (!key()) {
    live.textContent = '';
    app.innerHTML = '<section class="card"><form id="login"><h2>Sign in</h2>'
      + '<input id="secret" type="password" autocomplete="current-password" placeholder="Fleet secret" aria-label="Fleet secret" required>'
      + '<button class="primary">Continue</button><p class="hint">EXIST_FLEET_SECRET from .env.shared. It stays in this browser.</p></form></section>';
    return;
  }
  live.innerHTML = '<span class="dot' + (failed ? ' stale' : '') + '"></span><span id="ago">' + (updated ? 'Updated ' + dur(Date.now() - updated) + ' ago' : 'Loading…') + '</span>';
  if (!hosts) { app.innerHTML = '<div class="card skel"></div>'; return; }
  app.innerHTML = (hosts.length ? hosts.map(hostCard).join('') : '<section class="card"><h2>No GPUs</h2><p class="hint">No host offers a GPU lease right now.</p></section>')
    + '<button class="link" id="forget">Forget the secret on this device</button>';
}

// Times count down between refreshes without redrawing (so nothing loses focus).
setInterval(() => {
  const now = Date.now(), ago = document.getElementById('ago');
  if (ago && updated) ago.textContent = 'Updated ' + dur(now - updated) + ' ago';
  document.querySelectorAll('[data-left]').forEach(n => { n.textContent = dur(new Date(n.dataset.left) - now); });
  document.querySelectorAll('[data-since]').forEach(n => { n.textContent = dur(now - new Date(n.dataset.since)); });
  document.querySelectorAll('[data-bar]').forEach(n => { n.style.width = Math.max(0, Math.min(100, (new Date(n.dataset.bar) - now) / Number(n.dataset.full) * 100)) + '%'; });
}, 1000);

app.addEventListener('submit', ev => {
  ev.preventDefault();
  localStorage.setItem('gpuKey', document.getElementById('secret').value.trim());
  render(); load();
});

app.addEventListener('click', async ev => {
  const b = ev.target.closest('button'); if (!b || busy) return;
  if (b.id === 'forget') { localStorage.removeItem('gpuKey'); hosts = null; render(); return; }
  if (b.dataset.span) { span = b.dataset.span; localStorage.setItem('gpuSpan', span); armed = ''; render(); return; }
  const id = b.dataset.id; if (!id) return;
  const parts = id.split('|'), act = parts[0], host = parts[1], arg = parts[2];
  if (act === 'h' && armed !== id) {   // first tap arms, the second holds
    armed = id; clearTimeout(armTimer); armTimer = setTimeout(() => { armed = ''; render(); }, 4000); render(); return;
  }
  armed = ''; busy = id; render();
  try {
    // Switching from a hold of yours gives it back first, or the new one would wait behind it.
    const h = act === 'h' && (hosts || []).find(x => x.host === host);
    for (const e of (h && h.card ? h.card.holders : []).filter(e => e.holder === 'manual'))
      await call('/gpu/release/' + encodeURIComponent(host) + '/' + encodeURIComponent(e.lease), 'POST');
    await call('/gpu/' + (act === 'h' ? 'hold' : 'release') + '/' + encodeURIComponent(host) + '/' + encodeURIComponent(arg) + (act === 'h' ? '/' + span : ''), 'POST');
    toast(act === 'h' ? 'Asked ' + host + ' for ' + label(arg) + ', ' + spanLabel(span) + ' — it switches when its turn comes.' : 'Released. ' + host + ' is shared again.');
  } catch (e) { toast(e.message, true); }
  busy = ''; shown = ''; await load();
});

document.addEventListener('visibilitychange', () => { if (!document.hidden) load(); });
// Back from Grafana: a page restored from the browser's back/forward cache loads at once.
addEventListener('pageshow', e => { if (e.persisted) load(); });
render(); load(); setInterval(load, 5000);
</script></body></html>`;

http.createServer(async (req, res) => {
  const path = (req.url ?? '/').split('?')[0];
  if (path === '/health') return send(res, 200, { ok: true });
  if (path === '/gpu' && req.method === 'GET') { res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' }); return res.end(GPU_PAGE); }
  if (path === '/ready' && req.method === 'GET') return toLoki(req, res, '/ready');
  if (!SECRET) return fail(res, 503, 'no EXIST_FLEET_SECRET: this host is not in a fleet');
  if (!authorized(req)) return fail(res, 401, 'the key is the fleet secret (EXIST_FLEET_SECRET)');
  if (LOKI_PATHS.has(path)) return toLoki(req, res, req.url ?? path);
  if (req.method === 'GET' && path === '/plugins/fleet_gpu.md') {
    let md: string;
    try { md = fleetGpu(); } catch { return fail(res, 503, `no fleet lib at ${LIB}`); }
    res.writeHead(200, { 'content-type': 'text/markdown' }); return res.end(md);
  }
  if (req.method === 'GET' && path === '/gpu/status') return gpuStatus(res);
  const act = /^\/gpu\/(hold|release)\/([^/]+)\/([^/]+)(?:\/([^/]+))?$/.exec(path);
  if (req.method === 'POST' && act) return gpuAct(res, act[1], decodeURIComponent(act[2]), decodeURIComponent(act[3]), act[4]);
  if (!path.startsWith('/v1/')) return fail(res, 404, 'not found: the API is under /v1');
  if (req.method === 'POST' && path === '/v1/feedback') return feedback(req, res);

  const all = await offers();
  if (req.method === 'GET' && path === '/v1/models') {
    const ids = [...new Set(all.flatMap(o => (o.models ?? []).map(m => m.id)))];
    return send(res, 200, { object: 'list', data: ids.map(id => ({ id, object: 'model', owned_by: 'fleet' })) });
  }

  let raw: Buffer;
  try { raw = await body(req); } catch { res.setHeader('connection', 'close'); return fail(res, 413, `the body is over ${MAX_BODY / 1024 / 1024} MB`); }
  let model = '';
  try { model = String(JSON.parse(raw.toString() || '{}').model ?? ''); } catch { return fail(res, 400, 'the body is not JSON'); }
  const offer = model ? all.find(o => (o.models ?? []).some(m => m.id === model)) : all.find(o => (o.models ?? []).length);
  if (!offer) return fail(res, 404, model ? `no host offers ${model} now (GET /v1/models lists what they do)` : 'no host offers a model now');

  let held: { url: string; done: () => void };
  try { held = await lease(offer.service); } catch (e) { return fail(res, 503, (e as Error).message); }
  const target = new URL(held.url.replace(/\/$/, '') + path.slice('/v1'.length));
  const up = (target.protocol === 'https:' ? https : http).request(target, {
    method: req.method,
    headers: { 'content-type': req.headers['content-type'] ?? 'application/json', authorization: `Bearer ${SECRET}`, 'content-length': raw.length },
  }, upRes => {
    res.writeHead(upRes.statusCode ?? 502, upRes.headers);
    upRes.pipe(res);
  });
  res.on('close', held.done);
  up.on('error', e => { held.done(); if (!res.headersSent) fail(res, 502, `${offer.host}: ${e.message}`); else res.end(); });
  up.end(raw);
}).listen(PORT, () => console.log(`model-gateway: /v1 and Loki on :${PORT}, leasing through ${LIB}`));
