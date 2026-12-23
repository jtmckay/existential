#!/usr/bin/env bash
# exist.test.sh — validate that kiwix is serving its library.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "kiwix" EXIST_IS_AI_KIWIX
skip_if_disabled

# Before the first copy is in (kiwix_update's first run takes hours) there is nothing to
# serve, and the container waits: said plainly, not failed.
if ! docker exec kiwix test -s /data/library.xml 2>/dev/null; then
    skip "kiwix library" "no ZIM file yet: echo | decree emit --machine kiwix_update (host project)"
    finish
fi

probe_service "kiwix home" kiwix 8080 / 200

# The library lists a book, and the first one opens: a server up with an empty or
# unreadable library still answers 200 on its home page.
CATALOG=$(curl -sS --max-time 10 "http://kiwix:8080/catalog/v2/entries" 2>/dev/null || true)
BOOK=$(printf '%s' "$CATALOG" | grep -o '<name>[^<]*</name>' | head -n 1 | sed 's/<[^>]*>//g')
if [ -n "$BOOK" ]; then
    ok "kiwix library lists ${BOOK}"
else
    fail "kiwix library lists a book" "no entry in http://kiwix:8080/catalog/v2/entries" \
         "docker exec kiwix ls -la /data; docker logs kiwix"
fi

finish
