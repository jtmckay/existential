// library.ts — qmd-library's search by meaning, beside qmd's own keyword index:
//   serve            the `library` MCP server (and REST) on :8182: qmd's keyword results and
//                    Qdrant's nearest chunks, merged by reciprocal rank fusion, as qmd paths
//   embed <until>    give each indexed article without vectors its chunks' vectors, through
//                    qmd-library-embed's llama.cpp servers, into Qdrant; stops taking work at
//                    <until> (epoch seconds), or when the servers stop answering (a lease ended)
//   pending          how many articles still have no vectors
// The articles are read from qmd's index (documents, content), so vectors follow the keyword
// index. /cache/vectors.sqlite records which article (path, hash) has its vectors: an article
// is embedded once, again only when its text changes, and a stopped run goes on from there.
// A point's id comes from its article's path, hash and chunk number, so a repeat overwrites.
/// <reference lib="es2024.string" />
import { DatabaseSync } from "node:sqlite";
import { createHash } from "node:crypto";
import { createServer } from "node:http";
import { readFileSync, writeFileSync } from "node:fs";

const QMD_DB = "/cache/qmd/index.sqlite", STATE = "/cache/vectors.sqlite";
const QDRANT = process.env.QMD_LIBRARY_QDRANT_URL ?? "http://qmd-library-vectors:6333";
const EMBED = (process.env.QMD_LIBRARY_EMBED_URLS ?? "http://qmd-library-embed:8100,http://qmd-library-embed:8101,http://qmd-library-embed:8102,http://qmd-library-embed:8103").split(",");
const QMD = "http://qmd-library:8181", QMD_HOST = "qmd-library:8181";
const COL = "library", DIM = 768, CHUNK = 2000;
const list = (s?: string) => (s ?? "").split(/[,\s]+/).filter(Boolean);
const collections = () => { const k = new Set(list(process.env.QMD_LIBRARY_KEYWORDS_ONLY)); return list(process.env.QMD_LIBRARY_COLLECTIONS).filter((c) => !k.has(c)); };
const log = (m: string) => console.error(`[library] ${m}`);

async function json(method: string, url: string, body?: unknown, headers: Record<string, string> = {}) {
  const r = await fetch(url, { method, headers: { "content-type": "application/json", ...headers }, body: body === undefined ? undefined : JSON.stringify(body) });
  const t = await r.text();
  if (!r.ok) throw new Error(`${method} ${url}: ${r.status} ${t.slice(0, 300)}`);
  return t ? JSON.parse(t) : {};
}

// A write to Qdrant, tried again on a dropped connection before it fails the run.
async function retry<T>(f: () => Promise<T>): Promise<T> {
  for (let i = 0; ; i++) {
    try { return await f(); } catch (e) { if (i >= 4) throw e; await new Promise((r) => setTimeout(r, 2000 * (i + 1))); }
  }
}

function state(): DatabaseSync {
  const db = new DatabaseSync(STATE);
  db.exec("pragma busy_timeout = 10000; create table if not exists done (path text primary key, hash text not null, chunks integer not null)");
  return db;
}

// Articles to embed, a page at a time by qmd's id: active, opted in, not keyword-only, and
// without vectors for their current text.
function todo(qmd: DatabaseSync, after: number, n: number) {
  const cols = collections();
  if (!cols.length) return [];
  return qmd.prepare(`select d.id, d.collection, d.path, d.title, d.hash, x.hash old from documents d
      left join v.done x on x.path = d.collection || '/' || d.path
      where d.id > ? and d.active = 1 and d.collection in (${cols.map(() => "?").join()}) and (x.hash is null or x.hash <> d.hash)
      order by d.id limit ?`).all(after, ...cols, n) as { id: number; collection: string; path: string; title: string; hash: string; old: string | null }[];
}

function openQmd(): DatabaseSync {
  state().close();
  const qmd = new DatabaseSync(QMD_DB, { readOnly: true });
  qmd.exec(`attach database '${STATE}' as v`);
  return qmd;
}

function pending(): number {
  const cols = collections();
  if (!cols.length) return 0;
  const qmd = openQmd();
  return (qmd.prepare(`select count(*) n from documents d left join v.done x on x.path = d.collection || '/' || d.path
      where d.active = 1 and d.collection in (${cols.map(() => "?").join()}) and (x.hash is null or x.hash <> d.hash)`).get(...cols) as { n: number }).n;
}

// An article's text in chunks of up to CHUNK characters, cut between paragraphs where it can,
// each with its offset; what the model reads is qmd's document form (title, then text).
function chunks(text: string): { pos: number; text: string }[] {
  const out: { pos: number; text: string }[] = [];
  let start = 0;
  while (start < text.length) {
    let end = Math.min(text.length, start + CHUNK);
    if (end < text.length) { const cut = text.lastIndexOf("\n\n", end); if (cut > start + CHUNK / 3) end = cut; }
    const t = text.slice(start, end).trim();
    if (t) out.push({ pos: start, text: t });
    start = end;
  }
  return out;
}

const uuid = (s: string) => { const h = createHash("sha1").update(s).digest("hex"); return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20, 32)}`; };

async function ensureCollection() {
  const r = await fetch(`${QDRANT}/collections/${COL}`);
  if (r.ok) return;
  // float16 originals on disk; int8 copies in RAM, which a search reads, rescoring from disk.
  await json("PUT", `${QDRANT}/collections/${COL}`, {
    vectors: { size: DIM, distance: "Cosine", datatype: "float16", on_disk: true },
    hnsw_config: { m: 16, ef_construct: 100 },
    quantization_config: { scalar: { type: "int8", quantile: 0.99, always_ram: true } },
  });
  for (const field of ["path", "collection"]) await json("PUT", `${QDRANT}/collections/${COL}/index`, { field_name: field, field_schema: "keyword" });
}

// A chunk the model cannot take whole (over its 2,048 tokens: a dense table) is cut, alone.
// A cut can fall inside a character (a surrogate pair), which the server refuses: made well-formed.
async function embedTexts(server: string, texts: string[]): Promise<number[][]> {
  try {
    const r = await json("POST", `${server}/v1/embeddings`, { input: texts.map((t) => t.toWellFormed()) });
    return r.data.map((d: { embedding: number[] }) => d.embedding);
  } catch (e) {
    if (!/larger than the max context/.test((e as Error).message)) throw e;
    if (texts.length === 1) return embedTexts(server, [texts[0].slice(0, Math.floor(texts[0].length * 0.6))]);
    return (await Promise.all(texts.map((t) => embedTexts(server, [t])))).flat();
  }
}

async function embed(until: number) {
  await ensureCollection();
  // A lease's first start downloads and loads the model: wait for every server, in the time.
  for (const s of EMBED) {
    while (!(await fetch(`${s}/health`).then((r) => r.ok, () => false))) {
      if (Date.now() / 1000 >= until) { log(`${s} never answered before the lease's end`); process.exit(1); }
      await new Promise((r) => setTimeout(r, 5000));
    }
  }
  const qmd = openQmd(), st = state();
  const mark = st.prepare("insert into done (path, hash, chunks) values (?, ?, ?) on conflict (path) do update set hash = excluded.hash, chunks = excluded.chunks");
  const text = qmd.prepare("select doc from content where hash = ?");
  // Articles gone from the index lose their vectors.
  const live = qmd.prepare("select 1 from documents where path = ? and collection = ? and active = 1");
  // One row at a time: all of Wikipedia's paths at once is more than node's heap.
  const gone: string[] = [];
  for (const r of st.prepare("select path from done").iterate() as Iterable<{ path: string }>) {
    const i = r.path.indexOf("/");
    if (!live.get(r.path.slice(i + 1), r.path.slice(0, i))) gone.push(r.path);
  }
  for (let i = 0; i < gone.length; i += 500) {
    const part = gone.slice(i, i + 500);
    await json("POST", `${QDRANT}/collections/${COL}/points/delete?wait=true`, { filter: { must: [{ key: "path", match: { any: part } }] } });
    for (const p of part) st.prepare("delete from done where path = ?").run(p);
  }
  if (gone.length) log(`${gone.length} articles gone: their vectors deleted`);

  let after = 0, docs = 0, n = 0, stop = "";
  const t0 = Date.now();
  let page = todo(qmd, after, 2000);
  // Workers each take a few articles, embed them on one server, and write them: the four
  // servers each tokenize on a thread of their own, which is what keeps the card busy.
  const take = () => {
    if (stop) return [];
    if (Date.now() / 1000 >= until) { stop = "time"; return []; }
    if (!page.length) { page = todo(qmd, after, 2000); if (!page.length) { stop = "done"; return []; } }
    const part = page.splice(0, 12); after = part[part.length - 1].id; return part;
  };
  const worker = async (k: number) => {
    for (let part = take(); part.length; part = take()) {
      const items = part.flatMap((d) => {
        const body = (text.get(d.hash) as { doc: string } | undefined)?.doc ?? "";
        return chunks(body).map((c, seq) => ({ d, seq, pos: c.pos, len: c.text.length, input: `title: ${d.title || "none"} | text: ${c.text}` }));
      });
      let vecs: number[][] = [];
      for (let tries = 0; ; tries++) {
        try { vecs = items.length ? await embedTexts(EMBED[k % EMBED.length], items.map((i) => i.input)) : []; break; }
        catch (e) { if (tries >= 5) { stop = stop || `the embedding servers stopped answering (${(e as Error).message.slice(0, 120)})`; return; } await new Promise((r) => setTimeout(r, 3000)); }
      }
      if (items.length) await retry(() => json("PUT", `${QDRANT}/collections/${COL}/points?wait=true`, {
        points: items.map((it, i) => ({ id: uuid(`${it.d.collection}/${it.d.path}\0${it.d.hash}\0${it.seq}`), vector: vecs[i],
          payload: { path: `${it.d.collection}/${it.d.path}`, collection: it.d.collection, hash: it.d.hash, title: it.d.title, seq: it.seq, pos: it.pos, len: it.len } })),
      }));
      // A changed article: its old text's points go once the new ones are in.
      for (const d of part) if (d.old) await retry(() => json("POST", `${QDRANT}/collections/${COL}/points/delete?wait=true`, {
        filter: { must: [{ key: "path", match: { value: `${d.collection}/${d.path}` } }], must_not: [{ key: "hash", match: { value: d.hash } }] } }));
      // One transaction, so one wait for the disk; no await inside: the workers share it.
      st.exec("begin");
      for (const d of part) mark.run(`${d.collection}/${d.path}`, d.hash, items.filter((i) => i.d === d).length);
      st.exec("commit");
      docs += part.length; n += items.length;
      if (docs % 4000 < part.length) {
        const s = (Date.now() - t0) / 1000;
        const line = `${docs} articles, ${n} chunks in ${s.toFixed(0)}s: ${(n / s).toFixed(0)} chunks/s`;
        log(line); writeFileSync("/cache/vectors.status", `${new Date().toISOString()} ${line}\n`);
      }
    }
  };
  await Promise.all(Array.from({ length: 32 }, (_, k) => worker(k)));
  const s = (Date.now() - t0) / 1000;
  const line = `${docs} articles, ${n} chunks in ${s.toFixed(0)}s (${s ? (n / s).toFixed(0) : 0} chunks/s); stopped: ${stop || "done"}`;
  log(line); writeFileSync("/cache/vectors.status", `${new Date().toISOString()} ${line}\n`);
  if (stop && stop !== "time" && stop !== "done") process.exit(1);
}

// ── search ───────────────────────────────────────────────────────────────────

type Hit = { file: string; title: string; snippet: string; score: number; by: string[] };
let embedQuery: ((q: string) => Promise<number[]>) | undefined;
async function queryVector(q: string): Promise<number[]> {
  if (!embedQuery) {
    // qmd's own model and query form, on the CPU: the same vectors as the articles'.
    const llm = await import("/usr/local/lib/node_modules/@tobilu/qmd/dist/llm.js" as string);
    const model = llm.getDefaultLlamaCpp();
    embedQuery = async (s: string) => (await model.embed(llm.formatQueryForEmbedding(s))).embedding;
  }
  return embedQuery(q);
}

function snippetOf(path: string, pos: number, len: number): string {
  try { return readFileSync(`/library/${path}`, "utf8").slice(pos, pos + Math.min(len, 400)).trim(); } catch { return ""; }
}

async function search(query: string, limit = 10, collection?: string): Promise<Hit[]> {
  const k = 60, hits = new Map<string, Hit>();
  const add = (file: string, rank: number, by: string, title: string, snippet: () => string) => {
    const h = hits.get(file) ?? { file, title, snippet: "", score: 0, by: [] };
    h.score += 1 / (k + rank); h.by.push(by); if (!h.snippet) h.snippet = snippet();
    hits.set(file, h);
  };
  const [lex, vec] = await Promise.allSettled([
    json("POST", `${QMD}/query`, { searches: [{ type: "lex", query }], limit: limit * 3, rerank: false, ...(collection ? { collections: [collection] } : {}) }, { Host: QMD_HOST }),
    (async () => json("POST", `${QDRANT}/collections/${COL}/points/query`, {
      query: await queryVector(query), limit: limit * 6, with_payload: true,
      params: { hnsw_ef: 128, quantization: { rescore: true, oversampling: 2 } },
      ...(collection ? { filter: { must: [{ key: "collection", match: { value: collection } }] } } : {}),
    }))(),
  ]);
  if (lex.status === "fulfilled") (lex.value.results ?? []).forEach((r: { file: string; title: string; snippet?: string }, i: number) =>
    add(r.file, i, "keyword", r.title, () => (r.snippet ?? "").split("\n").slice(1).map((l) => l.replace(/^\d+: /, "")).join("\n").slice(0, 400)));
  else log(`keyword search failed: ${lex.reason}`);
  if (vec.status === "fulfilled") {
    const seen = new Set<string>(); let rank = 0;
    for (const p of vec.value.result?.points ?? []) {
      const path = p.payload.path as string; if (seen.has(path)) continue; seen.add(path);
      add(`qmd://${path}`, rank++, "meaning", p.payload.title, () => snippetOf(path, p.payload.pos, p.payload.len));
    }
  } else log(`vector search failed: ${vec.reason}`);
  return [...hits.values()].sort((a, b) => b.score - a.score).slice(0, limit);
}

function article(file: string): string {
  const path = file.replace(/^qmd:\/\//, "");
  if (!/^[A-Za-z0-9_-]+\/[^\0]+\.md$/.test(path) || path.includes("..")) throw new Error(`not a library path: ${file}`);
  const t = readFileSync(`/library/${path}`, "utf8");
  return t.length > 60000 ? `${t.slice(0, 60000)}\n\n[cut at 60,000 of ${t.length} characters]` : t;
}

const TOOLS = [
  { name: "search", description: "Search the reference library (Wikipedia and more) by meaning and by keyword at once. Returns qmd:// paths with a snippet; read one with get.",
    inputSchema: { type: "object", properties: { query: { type: "string", description: "What to find, in plain words" }, limit: { type: "number", description: "Results, 10 by default" }, collection: { type: "string", description: "One collection only, e.g. wikipedia" } }, required: ["query"] } },
  { name: "get", description: "Read one article of the library by the qmd:// path search gave.",
    inputSchema: { type: "object", properties: { file: { type: "string" } }, required: ["file"] } },
];

async function mcp(msg: { id?: number | string; method: string; params?: { name?: string; arguments?: Record<string, unknown> } }) {
  if (msg.method === "initialize") return { protocolVersion: "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "library", version: "1" },
    instructions: "Reference text, mostly English Wikipedia: general knowledge, not the person's own notes. search, then get." };
  if (msg.method === "tools/list") return { tools: TOOLS };
  if (msg.method === "ping") return {};
  if (msg.method === "tools/call") {
    const a = msg.params?.arguments ?? {};
    try {
      if (msg.params?.name === "search") {
        const hits = await search(String(a.query ?? ""), Number(a.limit ?? 10), a.collection ? String(a.collection) : undefined);
        const text = hits.map((h) => `${h.file} — ${h.title} (${h.by.join(" + ")})\n${h.snippet}`).join("\n\n") || "No results.";
        return { content: [{ type: "text", text }], structuredContent: { results: hits } };
      }
      if (msg.params?.name === "get") return { content: [{ type: "text", text: article(String(a.file ?? "")) }] };
      return { content: [{ type: "text", text: `unknown tool ${msg.params?.name}` }], isError: true };
    } catch (e) { return { content: [{ type: "text", text: (e as Error).message }], isError: true }; }
  }
  throw Object.assign(new Error(`method not found: ${msg.method}`), { code: -32601 });
}

function serve() {
  createServer(async (req, res) => {
    const send = (code: number, body: unknown) => { res.writeHead(code, { "content-type": "application/json" }); res.end(JSON.stringify(body)); };
    if (req.method === "GET" && req.url === "/health") return send(200, { ok: true });
    const chunks: Buffer[] = []; for await (const c of req) chunks.push(c as Buffer);
    let body: { id?: number | string; method: string; params?: Record<string, unknown>; query?: string; limit?: number; collection?: string };
    try { body = JSON.parse(Buffer.concat(chunks).toString() || "{}"); } catch { return send(400, { error: "not JSON" }); }
    if (req.method === "POST" && req.url === "/search") {
      try { return send(200, { results: await search(String(body.query ?? ""), Number(body.limit ?? 10), body.collection) }); }
      catch (e) { return send(500, { error: (e as Error).message }); }
    }
    if (req.method !== "POST" || !req.url?.startsWith("/mcp")) return send(404, { error: "POST /mcp, POST /search or GET /health" });
    // Streamable HTTP, stateless: each request answered with plain JSON; a notification, 202.
    if (body.id === undefined) { res.writeHead(202); return res.end(); }
    try { send(200, { jsonrpc: "2.0", id: body.id, result: await mcp(body as Parameters<typeof mcp>[0]) }); }
    catch (e) { send(200, { jsonrpc: "2.0", id: body.id, error: { code: (e as { code?: number }).code ?? -32603, message: (e as Error).message } }); }
  }).listen(8182, "0.0.0.0", () => log("serving on :8182 (POST /mcp, POST /search)"));
}

const [cmd, arg] = process.argv.slice(2);
if (cmd === "serve") serve();
else if (cmd === "embed") embed(Number(arg || Infinity)).catch((e) => { log((e as Error).message); process.exit(1); });
else if (cmd === "pending") console.log(pending());
else { console.error("usage: library.ts serve | embed [until epoch s] | pending"); process.exit(2); }
