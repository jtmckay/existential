---
name: news
x-exist-project: automation
needs:
  - model
  - rss
machine:
  description: Check my feeds every hour, and send each new item that fits my taste to my phone on its own, opening the article when tapped.
  data:
    # The most new items gather hands to the model, newest first.
    NEWS_MAX_ITEMS: {type: int, default: 60}
    NEWS_DIR: {type: string, default: /workspace/news}
    # A roundup run: the week of each weekly topic in one notification, not the hour's picks.
    NEWS_ROUNDUP: {type: bool, default: false}
    # The most of one weekly topic's items a roundup hands the model, newest first.
    NEWS_ROUNDUP_ITEMS: {type: int, default: 120}
  state_files:
    seen.tsv: Links already judged, sent or not (a sent one with its topic and the label of how it feels), so no item is judged or sent twice and a topic keeps to its most. gather and deliver read it; deliver appends.
    week.jsonl: The new items of weekly topics, kept for their roundup. gather appends; a roundup run's deliver takes a topic's out.
    feeds.txt: Yours. One RSS or Atom URL per line; gather reads it every run.
    taste.md: Yours. What is worth a notification; write reads it every run.
  initial: gather
  states:
    gather: # new items from store/news/feeds.txt, by link not in seen.tsv -> items.jsonl
      invoke: gather
      transitions: {done: write}
    write: # the chat model reads store/news/taste.md and items.jsonl, writes picks.md
      # A failed call (no lease, no answer) is taken again after 5, 15 and 30 minutes.
      invoke: {script: {name: write, attempts: ["0", "5m", "15m", "30m"]}}
      transitions: {done: deliver}
    deliver: # one notification per pick on the news topic, a line in NEWS_DIR/<date>.md, every link to seen.tsv
      invoke: deliver
      transitions: {done: done}
      emits: [notify]
    done: {final: true}
    failed: {final: true}
scripts:
  deliver.sh: |
    #!/usr/bin/env bash
    # news's deliver: each pick in the run's picks.md whose link gather found is one
    # notification on ntfy's news topic, titled with the item, saying why it is worth reading,
    # and opening the article when tapped; and one line in NEWS_DIR/<YYYY-MM-DD>.md.
    # A feed's topic is sent at most its most (N/day, or N/week: the last 7 days), counted
    # from seen.tsv, where a sent link has its topic and the model's label (positive, neutral
    # or negative); positive picks go first, so a topic's most goes to them. Then every gathered link goes in
    # $DECREE_STATE_DIR/seen.tsv, so nothing is judged or sent twice, a skipped pick included. Safe to re-run: a pick is marked seen as it is sent, and is not sent again.
    #
    # Written straight to disk, so Nextcloud shows it but no file event fires.
    set -euo pipefail
    dir="$DECREE_DATA_NEWS_DIR"
    picks="${DECREE_RUN_DIR}/picks.md"
    items="${DECREE_RUN_DIR}/items.jsonl"
    seen="${DECREE_STATE_DIR}/seen.tsv"
    today="$(date +%F)"
    day="${dir}/${today}.md"
    mkdir -p "${dir}"
    touch "${seen}" "${picks}" "${items}"
    is_seen() { cut -f1 "${seen}" | grep -qxF -- "$1"; }
    # How many of topic $1 were sent since $2 (a date).
    sent_since() { awk -F'\t' -v t="$1" -v s="$2" '$3 == t && $2 >= s' "${seen}" | wc -l; }
    # A pick line: - [title](link): why
    pick='^[[:space:]]*- \[(.+)\]\((https?://[^)[:space:]]+)\):?[[:space:]]*(.*)$'
    # A labelled pick line: - positive [title](link): why
    labelled='^([[:space:]]*-) (positive|neutral|negative) (.*)$'
    # The feed's link of the item a pick names: by its link, or by its title when the model
    # changed the link. Empty when gather found no such item.
    found() { jq -r --arg l "$1" --arg t "$2" 'select(.link == $l or .title == $t) | .link' "${items}" | head -n 1; }

    # A roundup run: each topic's roundup is one notification, its stories in the body, opening
    # the biggest; then that topic's week is done: its links are seen, and it leaves week.jsonl.
    if [ "${DECREE_DATA_NEWS_ROUNDUP:-false}" = true ]; then
      week="${DECREE_STATE_DIR}/week.jsonl"
      touch "${week}"
      for out in "${DECREE_RUN_DIR}"/roundup/*.md; do
        [ -e "${out}" ] || continue
        topic="$(basename "${out}" .md)"
        if [ ! -e "${out}.sent" ]; then
          body="" lines="" click=""
          while IFS= read -r line; do
            [[ "${line}" =~ ${pick} ]] || continue
            title="${BASH_REMATCH[1]}" why="${BASH_REMATCH[3]}"
            link="$(found "${BASH_REMATCH[2]}" "${title}")"
            [ -n "${click}" ] || click="${link}"
            body+="• ${title}: ${why}"$'\n\n'
            lines+="- [${title}](${link:-${BASH_REMATCH[2]}}): ${why}"$'\n'
          done < "${out}"
          if [ -n "${body}" ]; then
            printf '%s' "${body}" | decree emit --machine notify --param ntfy_topic=news \
              --param ntfy_title="The week in ${topic}" --param ntfy_click="${click}" --param ntfy_tags=newspaper >/dev/null
            [ -e "${day}" ] || printf '# News, %s\n' "${today}" > "${day}"
            printf '\n## The week in %s\n\n%s' "${topic}" "${lines}" >> "${day}"
            echo "deliver: the ${topic} roundup sent to news"
          else
            echo "deliver: no ${topic} roundup: nothing this week was a concrete change"
          fi
          touch "${out}.sent"
        fi
        jq -r --arg t "${topic}" 'select(.topic == $t) | .link' "${week}" | while IFS= read -r link; do
          is_seen "${link}" || printf '%s\t%s\n' "${link}" "${today}" >> "${seen}"
        done
        jq -c --arg t "${topic}" 'select(.topic != $t)' "${week}" > "${week}.tmp"
        mv "${week}.tmp" "${week}"
      done
      exit 0
    fi

    sent=0
    week_ago="$(date -d "${today} -6 days" +%F)"
    # Positive picks first, so a topic's most goes to them.
    while IFS= read -r line; do
      mood=neutral
      if [[ "${line}" =~ ${labelled} ]]; then
        mood="${BASH_REMATCH[2]}" line="${BASH_REMATCH[1]} ${BASH_REMATCH[3]}"
      fi
      [[ "${line}" =~ ${pick} ]] || continue
      title="${BASH_REMATCH[1]}" link="${BASH_REMATCH[2]}" why="${BASH_REMATCH[3]}"
      named="${link}" link="$(found "${link}" "${title}")"
      if [ -z "${link}" ]; then
        echo "deliver: skipping ${named}: the model named an item gather did not find"
        continue
      fi
      is_seen "${link}" && continue
      topic="$(jq -r --arg l "${link}" 'select(.link == $l) | .topic // ""' "${items}" | head -n 1)"
      most="$(jq -r --arg l "${link}" 'select(.link == $l) | .most // ""' "${items}" | head -n 1)"
      if [ -n "${most}" ]; then
        since="${today}"
        [ "${most#*/}" = day ] || since="${week_ago}"
        if [ "$(sent_since "${topic}" "${since}")" -ge "${most%/*}" ]; then
          echo "deliver: skipping ${link}: ${topic} has had its ${most}"
          continue
        fi
      fi
      printf '%s\n' "${why:-${title}}" | decree emit --machine notify --param ntfy_topic=news \
        --param ntfy_title="${title}" --param ntfy_click="${link}" --param ntfy_tags=newspaper >/dev/null
      [ -e "${day}" ] || printf '# News, %s\n\n' "${today}" > "${day}"
      printf -- '- [%s](%s): %s\n' "${title}" "${link}" "${why}" >> "${day}"
      printf '%s\t%s\t%s\t%s\n' "${link}" "${today}" "${topic}" "${mood}" >> "${seen}"
      sent=$((sent + 1))
    done < <(grep -E '^[[:space:]]*- positive ' "${picks}" || true; grep -vE '^[[:space:]]*- positive ' "${picks}" || true)

    added=0
    while IFS= read -r link; do
      is_seen "${link}" && continue
      printf '%s\t%s\n' "${link}" "${today}" >> "${seen}"
      added=$((added + 1))
    done < <(jq -r '.link' "${items}")
    echo "deliver: ${sent} sent to news, ${added} more links marked seen"
  gather.ts: |
    #!/usr/bin/env tsx
    // news's gather: the new items of every feed in $DECREE_STATE_DIR/feeds.txt.
    //
    // A line of feeds.txt is a URL, or "<topic> <most> <URL>": every item of that feed has the
    // topic, and at most <most> (N/day or N/week) of the topic are sent, which deliver keeps to.
    // A <most> of "weekly" makes the topic a roundup: its new items are kept in
    // $DECREE_STATE_DIR/week.jsonl, never judged one by one, until a run with
    // NEWS_ROUNDUP true hands the week's to the model.
    //
    // Writes $DECREE_RUN_DIR/items.jsonl, one JSON object per line (title, link, source, topic,
    // most, published, summary), newest first: at most NEWS_MAX_ITEMS of the other feeds,
    // or, in a roundup run, the week's items, at most NEWS_ROUNDUP_ITEMS of each topic. An
    // item is new when its link is in neither $DECREE_STATE_DIR/seen.tsv nor week.jsonl. It
    // does not mark items seen: deliver does, so a failed run gathers them again next time. A
    // feed that fails is logged and skipped; every feed failing is an error.
    import * as fs from "node:fs";
    import * as path from "node:path";
    import { fetchFeed } from "../../../lib/rss";

    type Item = { title: string; link: string; source: string; topic: string; most: string; published: string; summary: string };
    const newestFirst = (a: Item, b: Item) => b.published.localeCompare(a.published);   // ISO 8601; undated last

    function writeLines(file: string, items: Item[]): void {
      fs.writeFileSync(`${file}.tmp`, items.map((i) => JSON.stringify(i) + "\n").join(""));
      fs.renameSync(`${file}.tmp`, file);
    }

    async function main(): Promise<number> {
      const runDir = process.env.DECREE_RUN_DIR!;
      const stateDir = process.env.DECREE_STATE_DIR!;
      const maxItems = Number(process.env.DECREE_DATA_NEWS_MAX_ITEMS ?? "60");
      const roundupItems = Number(process.env.DECREE_DATA_NEWS_ROUNDUP_ITEMS ?? "120");
      const roundup = process.env.DECREE_DATA_NEWS_ROUNDUP === "true";

      const feeds = fs.readFileSync(path.join(stateDir, "feeds.txt"), "utf8")
        .split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#"))
        .map((l) => l.split(/\s+/));
      const bad = feeds.find((f) => !(f.length === 1 || (f.length === 3 && /^(\d+\/(day|week)|weekly)$/.test(f[1]))));
      if (bad) {
        console.error(`gather: feeds.txt: "${bad.join(" ")}" is neither a URL nor "<topic> <N/day, N/week or weekly> <URL>"`);
        return 1;
      }
      if (feeds.length === 0) {
        console.error("gather: feeds.txt lists no feeds");
        return 1;
      }

      const seenFile = path.join(stateDir, "seen.tsv");
      const seen = new Set(fs.existsSync(seenFile)
        ? fs.readFileSync(seenFile, "utf8").split("\n").map((l) => l.split("\t")[0].trim()).filter(Boolean)
        : []);
      const weekFile = path.join(stateDir, "week.jsonl");
      const week: Item[] = fs.existsSync(weekFile)
        ? fs.readFileSync(weekFile, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l))
        : [];
      const kept = new Set(week.map((i) => i.link));

      const items = new Map<string, Item>();
      let failed = 0;
      for (const feed of feeds) {
        const [topic, most, url] = feed.length === 3 ? feed : ["", "", feed[0]];
        try {
          const found = await fetchFeed(url);
          const fresh = found.filter((i) => i.link && !seen.has(i.link) && !kept.has(i.link) && !items.has(i.link));
          for (const i of fresh) {
            const when = Date.parse(i.pubDate);
            const item = {
              title: i.title, link: i.link, source: url, topic, most, summary: i.summary,
              published: Number.isNaN(when) ? "" : new Date(when).toISOString(),
            };
            if (most === "weekly") { week.push(item); kept.add(i.link); } else items.set(i.link, item);
          }
          console.log(`gather: ${url}: ${found.length} items, ${fresh.length} new${most === "weekly" ? ", kept for the week" : ""}`);
        } catch (err) {
          console.error(`gather: skipping ${url}: ${(err as Error).message}`);
          failed++;
        }
      }
      if (failed === feeds.length) {
        console.error(`gather: all ${failed} feeds failed`);
        return 1;
      }
      writeLines(weekFile, week);

      const out = path.join(runDir, "items.jsonl");
      if (roundup) {
        // The week's, newest first, at most roundupItems of each topic; the others wait for the hour.
        const count = new Map<string, number>();
        const picked = [...week].sort(newestFirst).filter((i) => {
          count.set(i.topic, (count.get(i.topic) ?? 0) + 1);
          return count.get(i.topic)! <= roundupItems;
        });
        writeLines(out, picked);
        console.log(`gather: a roundup of ${picked.length} of the week's ${week.length} items in items.jsonl`);
        return 0;
      }
      const newest = [...items.values()].sort(newestFirst).slice(0, maxItems);
      writeLines(out, newest);
      console.log(`gather: ${newest.length} new items in items.jsonl; ${week.length} kept for the week`);
      return 0;
    }

    main().then((code) => process.exit(code));
  write.sh: |
    #!/usr/bin/env bash
    # news's write: the chat model reads $DECREE_STATE_DIR/taste.md and the run's
    # items.jsonl, and picks the items worth a notification. Writes $DECREE_RUN_DIR/picks.md,
    # one '- <positive, neutral or negative> [title](link): why' line per pick, empty when
    # nothing is worth one. With no new items it writes it empty without calling the model.
    set -euo pipefail
    # shellcheck source=../../lib/model.sh
    source ".decree/lib/model.sh"
    model_backoff   # a retried attempt waits first
    items="${DECREE_RUN_DIR}/items.jsonl"
    taste="${DECREE_STATE_DIR}/taste.md"
    picks="${DECREE_RUN_DIR}/picks.md"
    model_ready || { echo "write: no model yet (EXIST_MODEL_URL in .env.shared)" >&2; exit 1; }
    export MODEL_TIMEOUT=600

    if [ ! -s "${items}" ]; then
      : > "${picks}"
      echo "write: no new items; no picks, without calling the model"
      exit 0
    fi

    # A roundup run: the week of each weekly topic, in $DECREE_RUN_DIR/roundup/<topic>.md, the
    # same lines, one per story, the biggest first.
    if [ "${DECREE_DATA_NEWS_ROUNDUP:-false}" = true ]; then
      mkdir -p "${DECREE_RUN_DIR}/roundup"
      : > "${picks}"
      instructions="You write one reader's weekly roundup of one topic, from the week's items below, judged by the reader's taste below. Pick only stories of a concrete change: a law passed, a vote taken, a ruling, a decision with a date or a number. At most 5, the biggest first, each said in one plain sentence of what changed: no opinion, no speculation, no side taken, no proposals, debate or reaction. Reply with one line per story, '- [title](link): the sentence', using only titles and links from the items given, and nothing else. If no story is that concrete, reply NONE: a week with no roundup is fine.

    $(cat "${taste}")"
      for topic in $(jq -r '.topic' "${items}" | sort -u); do
        out="${DECREE_RUN_DIR}/roundup/${topic}.md"
        [ -e "${out}" ] && continue   # written by an earlier attempt
        echo "write: asking $(model_tag chat) for the ${topic} roundup"
        reply="$(model_chat "${instructions}" "The topic: ${topic}. Its items this week, one JSON object per line:

    $(jq -c --arg t "${topic}" 'select(.topic == $t)' "${items}")")"
        grep -E '^[[:space:]]*- \[' <<<"${reply}" > "${out}.tmp" || true
        if [ ! -s "${out}.tmp" ]; then
          grep -qx '[[:space:]]*NONE[[:space:]]*' <<<"${reply}" || { echo "write: the model's ${topic} roundup has no stories" >&2; exit 1; }
          echo "write: no ${topic} story this week is a concrete change"
        fi
        mv "${out}.tmp" "${out}"
      done
      exit 0
    fi

    instructions="You pick news for one reader, who describes their taste below. Each item you pick is sent to their phone on its own, so pick only what fits it. An item with a topic and a most (N/day or N/week) is one of a topic the reader wants at most that many of: pick only the best of it. Label each pick positive, neutral or negative by how the news itself will feel to the reader. Reply with one line per pick, '- <label> [title](link): one sentence, as plain fact, on what it is and why it matters to them', using only links from the items given, and nothing else. Most hours nothing fits: then reply NONE.

    $(cat "${taste}")"

    echo "write: asking $(model_tag chat) at $(model_url) about $(wc -l < "${items}") items"
    reply="$(model_chat "${instructions}" "The new items, one JSON object per line:

    $(cat "${items}")")"
    if [ -z "${reply//[[:space:]]/}" ]; then
      echo "write: the model's reply has no content" >&2
      exit 1
    fi

    # Only the pick lines: NONE, or anything else around them, is no pick.
    grep -E '^[[:space:]]*- ([a-z]+ )?\[' <<<"${reply}" > "${picks}.tmp" || true
    mv "${picks}.tmp" "${picks}"
    echo "write: $(wc -l < "${picks}") picks"
state:
  feeds.txt: |
    # One feed per line: its RSS or Atom URL, or "<topic> <most> <URL>", and then at most
    # <most> (N/day, or N/week) items of that topic are sent; or, for a most of "weekly", one
    # roundup of the topic's week, Sunday morning. Lines starting with # are comments.
    # The news machine reads this every run — edit it, no restart needed.
    # How people work with AI, at most 3 a week; and the day's best of Hacker News.
    ai 3/week https://simonwillison.net/tags/coding-agents.atom
    ai 3/week https://latent.space/feed
    ai 3/week https://harper.blog/index.xml
    ai 3/week https://hamel.dev/index.xml
    tech 1/day https://news.ycombinator.com/rss
  taste.md: |
    # What is worth a notification

    Edit this. It is the whole judgment: every hour the model reads it and picks
    from your feeds' new items (feeds.txt) by it. Each pick is a notification of
    its own, so most hours nothing should be, and a week with nothing is fine.

    I want what changes how I work: people showing how they actually use AI (an
    agent setup, a workflow, a tool chain I could automate), and tools I could use
    this week. Fact over opinion: what was done or released, said plainly.

    I skip opinion pieces, predictions, benchmarks, funding news, feel-good filler,
    job posts, paywalled articles, and anything that is mostly a link to somewhere
    else. If two items are about the same thing, keep the better one.
cron:
  news.md: |
    ---
    cron: "0 * * * *"
    machine: news
    ---

    Every hour: new items from `workspace/.decree/store/news/feeds.txt`, judged by
    the chat model against `workspace/.decree/store/news/taste.md`. Each pick is a
    notification of its own on ntfy's `news` topic, which opens the article when tapped,
    and a line in `workspace/news/<date>.md`. An hour with nothing new asks the model nothing.

    Edit taste.md — it is the whole judgment. An item is never judged or sent twice: the
    machine's store (workspace/.decree/store/news/seen.tsv) remembers every link.

    `./existential.sh plugin on news` turns it on. To check the feeds now:

      docker exec automation decree emit --machine news </dev/null
  news-roundup.md: |
    ---
    cron: "30 7 * * SUN"
    machine: news
    params:
      NEWS_ROUNDUP: true
    ---

    Sunday morning: the roundup of each weekly topic in `workspace/.decree/store/news/feeds.txt`
    (a feed line `<topic> weekly <URL>`). Up to 5 stories of each that changed something (a law,
    a vote, a ruling, a decision), one plain sentence each, are one notification on ntfy's `news` topic that opens the biggest, and a
    section in `workspace/news/<date>.md`. A topic whose week has no such story sends nothing.
---
# news

Check my feeds every hour, and send each new item that fits my taste to my phone on its own, opening the article when tapped.

It needs, on the stack that installs it:

- .decree/lib/model.sh
