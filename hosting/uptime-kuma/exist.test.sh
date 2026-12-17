#!/usr/bin/env bash
# exist.test.sh — validate that uptime-kuma is operational.
#
# See .claude/reference/testing.md for the convention.

set -euo pipefail
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/test" && pwd)/exist-test.sh"
exist_self_elevate
exist_test_init "uptime-kuma" EXIST_IS_HOSTING_UPTIME_KUMA
skip_if_disabled

# uptime-kuma serves the UI on :3001.
probe_service_any "uptime-kuma UI" uptime-kuma 3001 / "^(200|301|302|307)$"

# The admin account exists (entrypoint.sh makes it): a new socket.io client is
# told `loginRequired`, never `setup`, the page that hands the account to
# whoever arrives first. One anonymous connection over plain HTTP polling.
_SIO="http://uptime-kuma:3001/socket.io/?EIO=4&transport=polling"
_sid=$(curl -sS --max-time 5 "$_SIO" 2>/dev/null | sed -n 's/.*"sid":"\([^"]*\)".*/\1/p')
_events=""
if [ -n "$_sid" ] && curl -sS --max-time 5 -d 40 "$_SIO&sid=$_sid" >/dev/null 2>&1; then
    _events=$(curl -sS --max-time 5 "$_SIO&sid=$_sid" 2>/dev/null | tr '\036' '\n')
fi
case "$_events" in
    *'42["setup"]'*) fail "uptime-kuma admin account exists" \
                          "the server offers its create-the-admin setup page" \
                          "docker logs uptime-kuma | grep '\[uptime-kuma\]'; is UPTIME_KUMA_ADMIN_PASSWORD set in hosting/uptime-kuma/.env?" ;;
    *'42["loginRequired"]'*) ok "uptime-kuma admin account exists" ;;
    *) fail "uptime-kuma admin account exists" "neither loginRequired nor setup from uptime-kuma:3001 (auth turned off?)" \
            "docker logs uptime-kuma" ;;
esac

finish
