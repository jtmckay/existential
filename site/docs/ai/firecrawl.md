---
service: ai/firecrawl
sidebar_position: 9
---

# Firecrawl

- Source: https://github.com/firecrawl/firecrawl
- License: [AGPL-3](https://www.gnu.org/licenses/agpl-3.0.html)
- Alternatives: Crawl4AI, Playwright, Scrapy, Jina Reader

Turns a URL into markdown a model can read, and searches the web.

## Containers

| Container | Role |
|---|---|
| `firecrawl` | REST API and job harness (port 3002) |
| `firecrawl-mcp` | MCP server — streamable HTTP at `http://firecrawl-mcp:3003/mcp` |
| `firecrawl-playwright` | Headless browser microservice (internal) |
| `firecrawl-redis` | Rate limiting and job-state cache |
| `firecrawl-rabbitmq` | Crawl job queue |
| `firecrawl-postgres` | Crawl results and job history |
| `firecrawl-searxng` | [SearXNG](https://github.com/searxng/searxng), the search engine Firecrawl asks (internal) |

## Access

- Containers: `http://firecrawl:3002` on the `exist` network — **unauthenticated**
- Browser/LAN: `https://firecrawl.EXIST_DOMAIN`, which requires
  `Authorization: Bearer $FIRECRAWL_API_KEY`
- Agents: point an MCP client at `http://firecrawl-mcp:3003/mcp`
- Decree scripts: source `workspace/.decree/lib/firecrawl.sh` for `web_search <query> [n]` (results
  with each page's text) and `web_read <url>`. Every [automation built from a
  note](../flows/tell-it-once.md#write-next-time-and-it-offers-to-do-it) has them.

Search needs no account. Firecrawl asks its own SearXNG, which asks Google, Bing, Yahoo and
DuckDuckGo at once, so one engine blocking this address (DuckDuckGo does, to a host that
searches often) leaves the others answering; when SearXNG finds nothing, Firecrawl tries
DuckDuckGo itself. Its settings, `ai/firecrawl/firecrawl-searxng/settings.yml`, change only
what upstream ships otherwise: JSON output on, which Firecrawl reads, Bing and Yahoo on, and a
stand-in secret key (the real one is `FIRECRAWL_SEARXNG_SECRET`). Wikipedia, Wikidata and
OpenStreetMap stay off: they ask for the operator's contact address, which you can give as
`general.contact_url` there. SearXNG has no telemetry. A search can still come back empty; a
built automation is told to use only the sources it was given and to say when there are none.

Self-hosted Firecrawl has no authentication of its own: `USE_DB_AUTHENTICATION=true` needs
Supabase, and with it false the server accepts any API key, including none. Caddy carries the
bearer check on `firecrawl.EXIST_DOMAIN` instead, so that is the only path that is gated —
anything already on the `exist` bridge can call the API without a key.

## On or off

It is in [Core](../intro.md#what-core-installs), on from the start. `./existential.sh service off
firecrawl` turns it off: pi and the automations then have no web search or reader, and
[Open WebUI](./open-web-ui.md)'s web search answers with an error.

## Notes

Its Postgres volume is `volumes/firecrawl_postgres_data`, declared `db: true` — local only,
never NFS. Scraped content is a cache: if you lose it, re-crawl. SearXNG keeps its own cache
in the container's `/tmp`; `volumes/firecrawl_searxng_cache` only binds the folder its image
declares, and is safe to delete.
