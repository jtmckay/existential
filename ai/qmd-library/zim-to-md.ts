// zim-to-md.ts <zim> <folder> [limit]: each article of a Kiwix ZIM file as one Markdown file
// in <folder>, for qmd-library to index: `<folder>/<shard>/<path>.md`, the shard two hex
// characters of the path's hash, so no folder holds more than a few tens of thousands.
// A file is written only when its text changed, so a newer ZIM touches only the articles
// that changed and qmd re-embeds only those. A whole run (no limit) then deletes the files
// of articles the ZIM no longer has: those it did not touch. Redirects, media, anything not
// HTML and pages with no text are skipped.
//
// The work is done in slices of the file, each by a child process: @openzim/libzim 4.7 keeps
// about 0.5 KB of native memory for every entry it hands out, GC or not, which for
// Wikipedia's 30 million entries is more than a container has. A child stops at RSS_MB
// (some 4 million entries), and its memory goes with it. Each first spends about 50 s
// loading the cluster order, so a slice is as long as memory allows.
import { Archive } from "@openzim/libzim";
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync, renameSync, readdirSync, rmSync, statSync, statfsSync, utimesSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { join } from "node:path";

const RSS_MB = 2500; // where a child stops; qmd-library's limit is 4 GB
const [zim, out, limitArg, fromArg] = process.argv.slice(2);
if (!zim || !out) {
  console.error("usage: zim-to-md.ts <zim> <folder> [limit]");
  process.exit(2);
}
const limit = limitArg && limitArg !== "all" ? Number(limitArg) : Infinity;

// What a reader of the text has no use for: scripts, pictures, footnote markers, edit links,
// and the navigation boxes and reference lists at the foot of an article.
const DROP = [
  /<head\b[\s\S]*?<\/head>/gi,
  /<!--[\s\S]*?-->/g,
  /<(script|style|figure|noscript|math|svg)\b[\s\S]*?<\/\1>/gi,
  /<sup\b[^>]*class="[^"]*reference[^"]*"[\s\S]*?<\/sup>/gi,
  /<span\b[^>]*class="[^"]*mw-editsection[^"]*"[\s\S]*?<\/span>/gi,
  /<(div|table|ol)\b[^>]*class="[^"]*(navbox|references|reflist|metadata)[^"]*"[\s\S]*?<\/\1>/gi,
];
const ENTITY: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", ndash: "–", mdash: "—" };

// An article's HTML as Markdown search can use: its headings as headings (qmd cuts chunks at
// them), each paragraph, list item and table row on a line of its own, every other tag gone.
// A plain pass, not an HTML parser: a parser took 0.4 s an article, which is days for Wikipedia.
function markdown(title: string, html: string): string {
  let h = html;
  for (const re of DROP) h = h.replace(re, "");
  const body = h
    .replace(/<h([1-6])\b[^>]*>/gi, (_, n) => `\n\n${"#".repeat(Number(n))} `)
    .replace(/<\/h[1-6]>/gi, "\n\n")
    .replace(/<li\b[^>]*>/gi, "\n- ")
    .replace(/<t[dh]\b[^>]*>/gi, " | ")
    .replace(/<\/?(p|div|br|tr|table|ul|ol|dl|dt|dd|section|blockquote|details|summary|caption)\b[^>]*>/gi, "\n")
    .replace(/<[^>]+>/g, "")
    .replace(/&(#x[0-9a-f]+|#[0-9]+|[a-z]+);/gi, (m, e: string) =>
      e[0] !== "#" ? (ENTITY[e.toLowerCase()] ?? m)
        : String.fromCodePoint(e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : Number(e.slice(1))))
    .split("\n").map((l) => l.replace(/[ \t\u00a0]+/g, " ").trim()).filter((l) => l && l !== "|" && l !== "-")
    .join("\n")
    .replace(/\n(#+ )/g, "\n\n$1").replace(/(\n#+ [^\n]*)\n/g, "$1\n\n");
  return body.startsWith("# ") ? `${body}\n` : `# ${title}\n\n${body}\n`;
}

// The file for a ZIM path: its shard, then the path made safe as one file name (255 bytes
// at most, a long one cut and given its hash so two never collide).
function fileFor(path: string): [string, string] {
  const hash = createHash("sha1").update(path).digest("hex");
  let name = path.replace(/[\/\\\0]/g, "_");
  if (name.startsWith(".")) name = `_${name}`; // qmd never indexes hidden files
  if (Buffer.byteLength(name) > 200) name = `${Buffer.from(name).subarray(0, 180).toString().replace(/\uFFFD+$/, "")}~${hash.slice(0, 12)}`;
  return [hash.slice(0, 2), `${name}.md`];
}

const start = Date.now();
const report = (seen: number, written: number, same: number) => {
  const s = (Date.now() - start) / 1000;
  console.log(`${seen} articles (${written} written, ${same} unchanged) in ${s.toFixed(0)}s, ${(seen / s).toFixed(0)}/s`);
};

if (fromArg === undefined) {
  // The parent: hand out slices in cluster order (each compressed cluster read once, the fast
  // way through a whole file) until the file or the limit runs out.
  // A whole run keeps its place in <folder>/.extract.json after each slice: stopped, the next
  // run of the same file goes on from there, its sweep still dated from the first start.
  const entries = new Archive(zim).entryCount;
  const progress = join(out, ".extract.json");
  const stamp = `${zim} ${statSync(zim).size} ${statSync(zim).mtimeMs}`;
  let from = 0, seen = 0, written = 0, same = 0, since = start;
  if (limit === Infinity) {
    try {
      const p = JSON.parse(readFileSync(progress, "utf8"));
      if (p.stamp === stamp) {
        ({ from, seen, written, same, since } = p);
        console.log(`going on from entry ${from} (${seen} articles done)`);
      }
    } catch { /* a first run */ }
  }
  const minFree = Number(process.env.QMD_LIBRARY_MIN_FREE_GB ?? 50);
  while (from < entries && seen < limit) {
    const free = statfsSync(out).bavail * statfsSync(out).bsize / 2 ** 30;
    if (free < minFree) {
      console.error(`stopped at entry ${from}: ${free.toFixed(0)} GB free, under QMD_LIBRARY_MIN_FREE_GB (${minFree}). Free some, then run it again: it goes on from here.`);
      process.exit(3);
    }
    const left = limit === Infinity ? "all" : String(limit - seen);
    const child = spawnSync(process.execPath, [process.argv[1], zim, out, left, String(from)],
      { stdio: ["ignore", "pipe", "inherit"], maxBuffer: 1 << 20 });
    const last = child.stdout.toString().trim().split("\n").pop() ?? "";
    if (child.status !== 0 || !last.startsWith("{")) {
      console.error(`slice from entry ${from} failed (exit ${child.status ?? child.signal})`);
      process.exit(1);
    }
    const r = JSON.parse(last);
    if (r.next <= from) { console.error(`slice from entry ${from} made no progress`); process.exit(1); }
    seen += r.seen; written += r.written; same += r.same; from = r.next;
    if (limit === Infinity) writeFileSync(progress, JSON.stringify({ stamp, from, seen, written, same, since }));
    report(seen, written, same);
  }
  if (limit === Infinity) {
    let gone = 0;
    for (const shard of readdirSync(out)) {
      if (!/^[0-9a-f]{2}$/.test(shard)) continue;
      for (const name of readdirSync(join(out, shard))) {
        const file = join(out, shard, name);
        if (statSync(file).mtimeMs < since) { rmSync(file); gone++; }
      }
    }
    console.log(`${gone} files of articles no longer in the ZIM deleted`);
    rmSync(progress, { force: true });
  }
} else {
  // A child: one slice, then its counts and where the next slice starts, as JSON.
  const archive = new Archive(zim);
  const end = archive.entryCount;
  let i = Number(fromArg), seen = 0, written = 0, same = 0;
  for (; i < end && seen < limit; i++) {
    if (i % 10000 === 0 && process.memoryUsage.rss() > RSS_MB * 1048576) break;
    const entry = archive.getEntryByClusterOrder(i);
    if (entry.isRedirect) continue;
    const item = entry.item;
    if (!item.mimetype.startsWith("text/html")) continue;
    const html = item.data.toString();
    // A page with no heading is a link to a section of another article, not an article.
    if (!/<h1\b/i.test(html)) continue;
    const text = markdown(entry.title || entry.path, html);
    seen++;
    const [shard, name] = fileFor(entry.path);
    const file = join(out, shard, name);
    let old: string | undefined;
    try { old = readFileSync(file, "utf8"); } catch { /* new */ }
    if (old === text) {
      // Touched, so a whole run's sweep knows the article is still in the ZIM.
      const now = new Date(); utimesSync(file, now, now); same++;
    } else {
      mkdirSync(join(out, shard), { recursive: true });
      writeFileSync(`${file}.tmp`, text);
      renameSync(`${file}.tmp`, file);
      written++;
    }
  }
  console.log(JSON.stringify({ seen, written, same, next: i }));
}
