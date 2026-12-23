// zim-to-md.ts <zim> <folder> [limit]: each article of a Kiwix ZIM file as one Markdown file
// in <folder>, for qmd-library to index: `<folder>/<shard>/<path>.md`, the shard two hex
// characters of the path's hash, so no folder holds more than a few tens of thousands.
// A file is written only when its text changed, so a newer ZIM touches only the articles
// that changed and qmd re-embeds only those. A whole run (no limit) then deletes the files
// of articles the ZIM no longer has. Redirects, media, anything not HTML and pages with no
// text are skipped.
import { Archive } from "@openzim/libzim";
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync, renameSync, readdirSync, rmSync } from "node:fs";
import { join } from "node:path";

const [zim, out, limitArg] = process.argv.slice(2);
if (!zim || !out) {
  console.error("usage: zim-to-md.ts <zim> <folder> [limit]");
  process.exit(2);
}
const limit = limitArg ? Number(limitArg) : Infinity;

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

const archive = new Archive(zim);
const kept = new Set<string>();
let seen = 0, written = 0, same = 0;
const start = Date.now();
const report = () => {
  const s = (Date.now() - start) / 1000;
  console.log(`${seen} articles (${written} written, ${same} unchanged) in ${s.toFixed(0)}s, ${(seen / s).toFixed(0)}/s`);
};

// Cluster order reads each compressed cluster once, the fast way through a whole file.
for (const entry of archive.iterEfficient()) {
  if (seen >= limit) break;
  if (entry.isRedirect) continue;
  const item = entry.item;
  if (!item.mimetype.startsWith("text/html")) continue;
  const html = item.data.toString();
  // A page with no heading is a link to a section of another article, not an article.
  if (!/<h1\b/i.test(html)) continue;
  const text = markdown(entry.title || entry.path, html);
  seen++;
  const [shard, name] = fileFor(entry.path);
  const rel = `${shard}/${name}`;
  kept.add(rel);
  const file = join(out, rel);
  let old: string | undefined;
  try { old = readFileSync(file, "utf8"); } catch { /* new */ }
  if (old === text) { same++; } else {
    mkdirSync(join(out, shard), { recursive: true });
    writeFileSync(`${file}.tmp`, text);
    renameSync(`${file}.tmp`, file);
    written++;
  }
  if (seen % 10000 === 0) report();
}
report();

if (limit === Infinity) {
  let gone = 0;
  for (const shard of readdirSync(out)) {
    if (!/^[0-9a-f]{2}$/.test(shard)) continue;
    for (const name of readdirSync(join(out, shard))) {
      if (!kept.has(`${shard}/${name}`)) { rmSync(join(out, shard, name)); gone++; }
    }
  }
  console.log(`${gone} files of articles no longer in the ZIM deleted`);
}
