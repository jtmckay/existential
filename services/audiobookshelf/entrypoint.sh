#!/usr/bin/env sh
# audiobookshelf — first-boot admin account, alongside the real server.
#
# A fresh Audiobookshelf serves a "create your root user" page to whoever reaches it
# first, and has no env var for it. Its own way in is the POST /init that page makes,
# which creates the root user and refuses once one exists. So a background job waits
# for the server, asks GET /status, and only while isInit is false sends /init with the
# login from services/audiobookshelf/.env, using the image's node.
#
# Idempotent, no sentinels: a server with a root user answers isInit true and nothing
# is sent, so a restart, or an account made by hand, is left alone.
set -eu

_provision() {
    [ -n "${AUDIOBOOKSHELF_ADMIN_USER:-}" ] && [ -n "${AUDIOBOOKSHELF_ADMIN_PASSWORD:-}" ] || return 0
    node -e '
const base = "http://127.0.0.1:" + (process.env.PORT || "80");
const user = process.env.AUDIOBOOKSHELF_ADMIN_USER;
const pass = process.env.AUDIOBOOKSHELF_ADMIN_PASSWORD;
// Bounded: first boot runs the migrations before it listens; if it never
// does, the server is failing for its own reasons.
const until = Date.now() + 300000;
(async () => {
    for (;;) {
        try {
            const status = await (await fetch(base + "/status")).json();
            if (status.isInit) return;
            const r = await fetch(base + "/init", {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ newRoot: { username: user, password: pass } }),
            });
            console.log("[audiobookshelf] admin account " + user + (r.ok ? " created." : " not created: HTTP " + r.status));
            return;
        } catch (e) {
            if (Date.now() > until) {
                console.error("[audiobookshelf] server never answered: admin account not created.");
                process.exit(1);
            }
            await new Promise((ok) => setTimeout(ok, 2000));
        }
    }
})();
'
}

_provision &

exec tini -- node dist-server/index.js
