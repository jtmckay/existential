---
name: news_feed
x-exist-project: automation
needs:
  - news
  - rss
machine:
  description: Add a feed for news to follow (the message body), once it is checked to be a feed with items.
  initial: add
  states:
    add:
      invoke: add
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
x-exist-endpoints:
  # The body is one line of news's feeds.txt: a feed's URL, or "<topic> <most> <URL>"
  # (<most> N/day, N/week or weekly). It only adds the feed: news's next hourly run reads it.
  - path: /news/feed
    mcp: true
    message:
      machine: news_feed
scripts:
  add.sh: |
    #!/usr/bin/env bash
    # news_feed's add: the message body, one line of news's feeds.txt (a feed's URL, or
    # "<topic> <most> <URL>", <most> N/day, N/week or weekly), checked as news's gather
    # checks a line, and fetched to be sure it is a feed with items, is added to
    # .decree/store/news/feeds.txt under a "# Added <date>" comment. A line news cannot read
    # would stop every feed, so nothing else is ever written there. Starts no news run.
    #
    #   docker exec -i automation decree emit --machine news_feed <<<'ai 3/week https://example.com/feed.xml'
    set -euo pipefail
    feeds=.decree/store/news/feeds.txt
    line=$(awk 'NR==1 && /^---$/{skip=1; next} skip && /^---$/{skip=0; next} !skip' "$DECREE_MESSAGE" |
        tr '\t\n' '  ' | sed 's/  */ /g; s/^ //; s/ $//')
    read -r -a f <<<"$line"
    if [ "${#f[@]}" = 1 ]; then url=${f[0]}
    elif [ "${#f[@]}" = 3 ] && [[ "${f[1]}" =~ ^([0-9]+/(day|week)|weekly)$ ]] && [[ "${f[0]}" =~ ^[a-z0-9-]+$ ]]; then url=${f[2]}
    else echo "Error: \"${line}\" is neither a feed's URL nor \"<topic> <N/day, N/week or weekly> <URL>\""; exit 1; fi
    [[ "$url" =~ ^https?://[^[:space:]]+$ ]] || { echo "Error: ${url} is no http(s) URL"; exit 1; }
    [ -f "$feeds" ] || { echo "Error: ${feeds} is missing: is news on?"; exit 1; }
    if awk '!/^#/ {print $NF}' "$feeds" | grep -qxF -- "$url"; then
        echo "news_feed: ${url} is already followed"; exit 0
    fi
    n=$(FEED_URL="$url" timeout 60 tsx .decree/lib/rss.ts 2>/dev/null | grep -c . || true)
    [ "$n" -gt 0 ] || { echo "Error: ${url} gave no RSS or Atom items, so it was not added"; exit 1; }
    printf '\n# Added %s.\n%s\n' "$(date +%F)" "$line" >> "$feeds"
    echo "news_feed: following ${line} (${n} items now); news's next hourly run reads it"
---
# news_feed

Adds a feed for [news](news.md) to follow, from a chat (Open WebUI's decree tools) or the
automation API, without starting a news run. The body is one line of news's `feeds.txt`:

    curl -X POST https://automation.<domain>/news/feed -H "Authorization: Bearer <secret>" \
      --data-binary 'ai 3/week https://example.com/feed.xml'

The line is checked the way news reads it and the feed fetched once; only then is it appended
to `workspace/.decree/store/news/feeds.txt`, which stays yours to edit.
