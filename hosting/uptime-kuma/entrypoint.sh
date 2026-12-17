#!/usr/bin/env sh
# uptime-kuma — first-boot admin account, alongside the real server.
#
# A fresh Uptime Kuma serves a "create your admin account" page to whoever
# reaches it first, and has no env var for it. Its own way in is the `setup`
# socket.io call that page makes, which creates the first user and refuses once
# any user exists. So a background job waits for the server, asks it
# `needSetup`, and only when that is true sends `setup` with the login from
# hosting/uptime-kuma/.env, using the node and socket.io-client the image ships
# (what its own extra/reset-password.js uses). The server keeps its own
# needSetup flag in memory, which is why this goes through it rather than
# writing kuma.db: a row added behind its back would leave the setup page up.
#
# On that first boot it also adds the monitors exist.initial.sh listed
# (/seed/monitors.json), and only then: later boots add none.
# Their alerts go to the stack's ntfy, topic host, as EXIST_NTFY_USER.
#
# Idempotent, no sentinels: an instance with a user answers needSetup false and
# nothing is sent, so a restart, or an account made by hand, is left alone.
set -eu

_provision() {
    [ -n "${UPTIME_KUMA_ADMIN_USER:-}" ] && [ -n "${UPTIME_KUMA_ADMIN_PASSWORD:-}" ] || return 0
    node -e '
const fs = require("fs");
const { io } = require("socket.io-client");
const { localWebSocketURL } = require("/app/server/config");
const user = process.env.UPTIME_KUMA_ADMIN_USER;
const pass = process.env.UPTIME_KUMA_ADMIN_PASSWORD;
// Bounded: first boot runs the migrations before it listens; if it never
// does, the server is failing for its own reasons.
const giveUp = setTimeout(() => {
    console.error("[uptime-kuma] server never answered: admin account not created.");
    process.exit(1);
}, 300000);
const socket = io(localWebSocketURL, { reconnectionDelay: 2000 });
socket.on("connect", () => {
    socket.emit("needSetup", (need) => {
        if (!need) return done();
        socket.emit("setup", user, pass, (res) => {
            if (!res.ok) {
                console.log("[uptime-kuma] admin account not created: " + res.msg);
                return done();
            }
            console.log("[uptime-kuma] admin account " + user + " created.");
            seed();
        });
    });
});
// The monitors exist.initial.sh listed: added once, with the account.
function seed() {
    let list = [];
    try { list = JSON.parse(fs.readFileSync("/seed/monitors.json", "utf8")); } catch (e) { return done(); }
    socket.emit("login", { username: user, password: pass, token: "" }, async (res) => {
        if (!res.ok) { console.log("[uptime-kuma] monitors not added: " + res.msg); return done(); }
        const notify = await ntfy();
        for (const m of list) {
            const r = await new Promise((ok) => socket.emit("add", {
                type: "http", name: m.name, url: m.url, method: "GET",
                interval: 60, retryInterval: 60, maxretries: 1, timeout: 48, resendInterval: 0,
                maxredirects: 10, ignoreTls: true, // the stack signs its own certificates
                accepted_statuscodes: ["200-399", "401", "403"], // a login page is a service that is up
                notificationIDList: notify ? { [notify]: true } : {}, conditions: [], kafkaProducerBrokers: [], kafkaProducerSaslOptions: {}, rabbitmqNodes: [],
            }, ok));
            console.log("[uptime-kuma] monitor " + m.name + (r.ok ? " added." : " not added: " + r.msg));
        }
        done();
    });
}
// The stack ntfy, topic host (news about the server itself), as the bot every service
// publishes as; the default for monitors made later in the UI too.
function ntfy() {
    const url = process.env.NTFY_URL, u = process.env.NTFY_USER, p = process.env.NTFY_PASSWORD;
    if (!url || !u || !p) return Promise.resolve(null);
    return new Promise((ok) => socket.emit("addNotification", {
        name: "ntfy", type: "ntfy", isDefault: true, applyExisting: false,
        ntfyserverurl: url, ntfytopic: "host", ntfyPriority: 4, ntfyPriorityDown: 4,
        ntfyAuthenticationMethod: "usernamePassword", ntfyusername: u, ntfypassword: p,
    }, null, (r) => {
        console.log("[uptime-kuma] ntfy notification " + (r.ok ? "added (topic host)." : "not added: " + r.msg));
        ok(r.ok ? r.id : null);
    }));
}
function done() { clearTimeout(giveUp); socket.close(); }
'
}

_provision &

exec /usr/bin/dumb-init -- node server/server.js
