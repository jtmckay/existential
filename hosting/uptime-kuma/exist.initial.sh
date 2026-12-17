#!/usr/bin/env bash
# exist.initial.sh — the monitors Uptime Kuma starts with.
#
# Every run writes volumes/uptime_kuma_seed_cache/monitors.json: one HTTP monitor
# for each service enabled here that has a Caddy name, at https://<slug>.<domain>
# (the address Dashy links). entrypoint.sh adds them on the boot that creates the
# admin account, and never again: a monitor you delete stays deleted, and one for
# a service turned on later is yours to add. With Caddy off there are no such
# addresses, so the list is empty. Idempotent.
#
# See .claude/reference/services.md for the convention.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_DIR="$(cd "${here}/../.." && pwd)"
# shellcheck source=../../src/utils/service-common.sh
. "${SCRIPT_DIR}/src/utils/service-common.sh"
_load_env_shared
out="${SCRIPT_DIR}/volumes/uptime_kuma_seed_cache"
mkdir -p "$out"

slugs=""
if service_is_enabled "${SCRIPT_DIR}/hosting/caddy"; then
    # Each `<slug>.{$CADDY_DOMAIN} {` block names a service folder <category>/<slug>.
    for slug in $(sed -n 's/^\([a-z0-9-]*\)\.{\$CADDY_DOMAIN} {$/\1/p' "${SCRIPT_DIR}/hosting/caddy/Caddyfile.exist.Caddyfile"); do
        [ "$slug" != uptime-kuma ] || continue
        for dir in $(_find_service_dirs); do
            [ "$(basename "$dir")" = "$slug" ] && service_is_enabled "$dir" && slugs="${slugs} ${slug}"
        done
    done
fi

{
    printf '['
    sep=""
    for slug in $slugs; do
        printf '%s\n  {"name": "%s", "url": "https://%s.%s"}' "$sep" "$slug" "$slug" "${EXIST_DOMAIN}"
        sep=","
    done
    printf '\n]\n'
} >"${out}/monitors.json.tmp"
mv "${out}/monitors.json.tmp" "${out}/monitors.json"
