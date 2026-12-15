#!/usr/bin/env bash
# exist.initial.sh — the userscripts Dashy serves, at https://dashy.<domain>/userscripts/.
#
# site/static/*.user.js are the repo's, the same for everyone. Dashy serves this
# host's copies, written fresh every run into volumes/dashy_userscripts_cache: each
# updates from Dashy, connects only to this domain (no "allow?" page in Tampermonkey),
# and the Mealie one also runs at every address in DASHY_MEALIE_URLS
# (services/dashy/.env). A host's own addresses never touch a
# tracked file. Idempotent.
#
# See .claude/reference/services.md for the convention.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/../.." && pwd)"
out="${repo}/volumes/dashy_userscripts_cache"
urls="$(sed -n 's/^DASHY_MEALIE_URLS=//p' "${here}/.env" 2>/dev/null | tr -d "\"'" || true)"
domain="${EXIST_DOMAIN:-$(sed -n 's/^EXIST_DOMAIN=//p' "${repo}/.env.shared" 2>/dev/null | tr -d "\"'")}"
home="https://dashy.${domain}/userscripts/"

mkdir -p "$out"
rm -f "$out"/*.user.js
for f in "${repo}"/site/static/*.user.js; do
    name="$(basename "$f")"
    extra=""
    [ "$name" != mealie-grocery-list.user.js ] || extra="$urls"
    awk -v home="$home" -v domain="$domain" -v urls="$extra" '
        /^\/\/ @connect +\*$/ { sub(/\*$/, domain) }
        /^\/\/ @(downloadURL|updateURL)/ { sub(/https:\/\/existential\.company\//, home) }
        { print }
        /^\/\/ @include/ && !added {
            added = 1
            n = split(urls, u, /[ ,]+/)
            for (i = 1; i <= n; i++) if (u[i] != "") { sub(/\/+$/, "", u[i]); print "// @include      " u[i] "/*" }
        }' "$f" > "${out}/${name}"
done
