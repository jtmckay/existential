---
sidebar_position: 3
---

# Everything in One Place

Notes in an Obsidian vault, a notes app, voice memos, texts to yourself, forty tabs. These put
what you capture where everything else can find it: plain files in `workspace/`, which search
indexes within a minute and every agent can read.

## Everything you typed to an AI

Every question you ask an agent lands in one place, searchable a year from now.
`workspace/.capture/` keeps what you typed, never the answers, with API keys and passwords
replaced by a marker before anything is written. The morning digest uses it for
*where you left off*.

```bash
./existential.sh plugin on capture
```

- Claude Code and opencode in code-server are captured as soon as it is on (`CODE_SERVER_CAPTURE=false`
  in `services/code-server/.env` leaves them out).
- Claude Code on another computer, with the workspace synced there:
  `bash <workspace>/.decree/lib/capture/capture.sh install <workspace dir>` (`uninstall` removes
  only that hook).
- Anything that can send a web request, like a phone shortcut, can add a line through
  the [automation API](../decree/api.md):

  ```bash
  curl -X POST https://automation.<domain>/capture \
    -H "Authorization: Bearer $AUTOMATION_API_SECRET" \
    --data-binary '{"source":"phone","text":"buy filters"}'
  ```

## News from only the feeds you picked

Every hour, each new item from the blogs, channels and forums you listed that fits a paragraph
you wrote arrives on your phone on its own, on ntfy's `news` topic, with one line on why it
matters to you. Tap it to open the article. An item is never sent twice, and most hours nothing
is.

```bash
./existential.sh plugin on news
```

Then list your feeds, one RSS or Atom URL per line, in
`workspace/.decree/store/news/feeds.txt`. To hear less of something, put a topic and a
most before its URL (`ai 3/week https://...`), or make it a Sunday roundup of what the
week changed, if anything (`politics weekly https://...`). Say what you care about and what to skip in
`taste.md` beside it. Both are read fresh every hour. Each day's picks are also kept in
`workspace/news/<date>.md`.

To add a feed from a chat instead, turn on its tool too:

```bash
./existential.sh plugin on news_feed
```

Then tell [Open WebUI](../ai/open-web-ui.md), with its decree tools on, what to follow ("follow
jvns.ca/atom.xml, at most 2 a week, as dev"). The feed is checked first and only added if it
has items; a chat can add a feed, never start the hourly check.

## Your notes vault

- **Simplest:** keep the vault inside `workspace/`, and open it in [Obsidian](../services/obsidian.md)
  through a sync.
- **Kept somewhere else:** `./existential.sh plugin on notes_pull` pulls it in every 15 minutes
  over SSH. It runs in [automation-host](../hosting/host-daemon.md): set `NOTES_PULL_SOURCE`
  (`user@nas:/path/to/vault/`) in `.decree/machines/notes_pull/cron/notes-pull.md`
  and put an SSH key at `services/automation/secrets-host/notes-pull/id_ed25519`. Until then each run fails and
  says so.

## The workspace on your other devices

`workspace/` kept the same as one other copy, every minute, both ways. A file changed on both
sides keeps the newer edit, and a sync that would delete more than half of one side stops and
asks you first.

```bash
./existential.sh service on automation-host
./existential.sh plugin on workspace_sync
```

The other copy is a NAS folder (`EXIST_NFS_SHARE_WORKSPACE` in `.env.shared`) or a Nextcloud
folder (`EXIST_NEXTCLOUD_DOMAIN`, `_USER` and `_APP_PASSWORD` in `.env`). With
[Nextcloud](../storage/nextcloud.md) in this stack you don't need it: its `workspace` folder is
the same tree, and its desktop and phone apps sync it.

## Files from your phone

Upload a file into the workspace through Nextcloud's phone app (its auto-upload, pointed at a
folder in `workspace`), and every routine whose pattern matches it runs: the text of a photo,
the transcript of a recording ([Voice and Photos](./voice-and-photos.md)), or your own.

```bash
./existential.sh service on nextcloud
```

Log in to the Nextcloud app at `https://nextcloud.<domain>` with the admin login in
`nas/nextcloud/.env`. Any other way a file reaches `workspace/` works the same: the stack sees
every change there ([File Handlers](../plugins/file-handlers.md)).

## Email

- **Gmail:** new mail every 15 minutes, for routines to act on. Grant read-only access once in a
  browser, `./existential.sh run automation gmail-sync`, then `./existential.sh plugin on gmail_sync`.
  More: [Gmail](../integrations/gmail.md).


## Wikipedia, offline

Every article of English Wikipedia, with its pictures, on your own server: read it at
`https://kiwix.<domain>` and search it with no network. It needs about 240 GB on a NAS, since
an update downloads beside the copy you have; [Kiwix](../ai/kiwix.md) says how to give it that.

```bash
./existential.sh service on kiwix automation-host
./existential.sh plugin on kiwix_update
```

The first copy takes hours to download; after that a new one comes in on its own, about twice a
year, without the old one going away first.

## Your heart rate, sleep and screen time

What your watch and phone record about you, on your own server instead of an app's: heart rate,
steps, sleep, exercise and screen time, kept as your phone sent them, charted in Grafana and
summed up for each day in `workspace/.health/daily/`, where your agents can read it. A
companion app on the phone sends it to a webhook here.

```bash
./existential.sh service on health
./existential.sh plugin on health_ingest
docker compose up -d
```

It needs [Caddy](../hosting/caddy.md) for the phone to reach it, and
[Grafana](../hosting/grafana.md) for the charts.

What only you can do, once: install the stack's CA and
[Life Dashboard](https://github.com/owen282000/life-dashboard-companion-app) on your phone,
and give it the address and secret [Health](../services/health.md) names.
