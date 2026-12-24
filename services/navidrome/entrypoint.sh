#!/bin/sh
# navidrome — first-boot admin account, alongside the real server.
#
# A fresh Navidrome serves a "create your admin" page to whoever reaches it first. Its
# own way in is the POST /auth/createAdmin that page makes, which creates the first
# admin and answers 403 once any user exists. So a background job waits for /ping and
# sends it once, with the login from services/navidrome/.env, using the image's curl.
#
# Idempotent, no sentinels: a server with a user answers 403, which is ignored quietly,
# so a restart, or an account made by hand, is left alone.
set -eu

_provision() {
    [ -n "${NAVIDROME_ADMIN_USER:-}" ] && [ -n "${NAVIDROME_ADMIN_PASSWORD:-}" ] || return 0
    base="http://127.0.0.1:${ND_PORT:-4533}"
    # Bounded: the first scan does not hold it back, but a server that never answers is
    # failing for its own reasons.
    i=0
    until curl -fsS -o /dev/null "${base}/ping"; do
        i=$((i + 1))
        [ "$i" -lt 150 ] || { echo "[navidrome] server never answered: admin account not created." >&2; return 1; }
        sleep 2
    done
    # JSON-escaped: a password may hold a quote or a backslash.
    _j() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
    body=$(printf '{"username":"%s","password":"%s"}' "$(_j "$NAVIDROME_ADMIN_USER")" "$(_j "$NAVIDROME_ADMIN_PASSWORD")")
    code=$(curl -sS -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d "$body" "${base}/auth/createAdmin")
    case "$code" in
        200) echo "[navidrome] admin account ${NAVIDROME_ADMIN_USER} created." ;;
        403) ;;
        *)   echo "[navidrome] admin account not created: HTTP ${code}" >&2 ;;
    esac
}

_provision &

exec /app/navidrome
