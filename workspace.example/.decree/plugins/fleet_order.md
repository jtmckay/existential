---
name: fleet_order
x-exist-topic: host
x-exist-project: host
needs:
  - repo_lease
machine:
  description: Runs on this host each fleet order the controller holds (a bash script in the controller's .decree/machines/fleet_order/state/orders/) that has not run here as it is now, and records how it went.
  state_files:
    orders: "On the controller, the orders, orders/<name>.sh, run in name order. Yours to write there; nothing in the workspace can. A hosts line names the hosts one is for (all, without one). GET /fleet/orders lists them, GET /fleet/orders/<name>.sh serves one."
    ran.txt: "One line per order run here, <name> <sha256> <done|failed>: each runs once, and again when it is edited. run writes it."
  initial: run
  states:
    run:
      invoke: run
      transitions: {done: done}
    done: {final: true}
    failed: {final: true}
scripts:
  run.sh: |
    #!/usr/bin/env bash
    # run — fetch the controller's orders and run, in name order, each one this host has not
    # run as it is now: bash, from the checkout, with what automation-host can reach. A failed
    # order is recorded too, so it is not retried until it is edited, and fails this run once,
    # which is the alert. Its output is this run's log, shipped to the controller like any.
    # On the host, so bash 3.2 and BSD tools on a Mac: no jq.
    set -euo pipefail
    repo="$(pwd)"
    store="${DECREE_STATE_DIR:?}"; mkdir -p "${store}/orders"; touch "${store}/ran.txt"
    env_get() { sed -n "s/^$1=//p" "${repo}/.env.shared" 2>/dev/null | head -1; }
    ctl="$(env_get EXIST_CONTROLLER)"
    if [[ -n "$ctl" ]]; then api="https://model-gateway.${ctl}"
    elif grep -q '^EXIST_IS_SERVICES_AUTOMATION_HOST_API=true' "${repo}/.env.shared" 2>/dev/null; then
        api="http://${EXIST_HOST_ADDRESS:-127.0.0.1}:8801"   # the controller itself
    else echo "fleet_order: no controller named (EXIST_CONTROLLER), so no orders"; exit 0; fi
    # The report secret: only automation-host has it. In a file, never on a command line.
    hdr="${store}/header"
    ( umask 077; printf 'Authorization: Bearer %s\n' "$(env_get EXIST_FLEET_REPORT_SECRET)" > "$hdr" )
    get() { curl --proto =http,https -fsS --max-time 20 -H @"$hdr" "${api}/fleet/orders$1"; }

    # As report_host names it (automation-host has the host's name).
    host="$(hostname -s 2>/dev/null || hostname)"; host="$(printf '%s' "$host" | tr 'A-Z' 'a-z')"
    sum() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

    list="$(get "")" || { echo "fleet_order: ${api}/fleet/orders did not answer" >&2; exit 1; }
    # No orders is not a failure: the grep finds nothing.
    names="$(printf '%s' "$list" | grep -oE '"name": *"[A-Za-z0-9._-]+\.sh"' | sed 's/.*"\([^"]*\)"$/\1/' | sort || true)"
    failed=0 ran=0 todo=""
    for n in $names; do
        get "/${n}" > "${tmp}/${n}" || { echo "fleet_order: ${n}: could not fetch it" >&2; failed=1; continue; }
        s="$(sum "${tmp}/${n}")"
        grep -q "^${n} ${s} " "${store}/ran.txt" && continue
        for_hosts="$(sed -n 's/^# *hosts: *//p' "${tmp}/${n}" | head -1 | tr 'A-Z,' 'a-z ')"
        if [[ -n "$for_hosts" && " ${for_hosts} " != *" ${host} "* ]]; then continue; fi
        todo="${todo} ${n}"
    done
    # The checkout is this run's while orders run (lib/repo_lease.sh), and left on main,
    # clean. Refused (someone is working in it), the orders wait for the next run;
    # pull_existential, refused the same way, tells you after a day of it.
    if [[ -n "$todo" ]]; then
        # shellcheck source=/dev/null
        . .decree/lib/repo_lease.sh
        trap 'repo_lease_release; rm -rf "$tmp"' EXIT
        repo_lease_take || { echo "fleet_order: orders wait:${todo}"; exit "$failed"; }
    fi
    for n in $todo; do
        s="$(sum "${tmp}/${n}")"
        echo "== ${n} (${s:0:12}) on ${host}"
        if bash "${tmp}/${n}"; then r="done"; else r="failed"; failed=1; fi
        echo "== ${n}: ${r}"
        { grep -v "^${n} " "${store}/ran.txt" || true; echo "${n} ${s} ${r}"; } > "${store}/ran.txt.tmp"
        mv "${store}/ran.txt.tmp" "${store}/ran.txt"
        ran=$((ran + 1))
    done
    echo "fleet_order: ${ran} run on ${host}"
    exit "$failed"
state:
  orders/README.md: |
    # Fleet orders

    **An order is a file here, `<name>.sh`: a bash script every host runs once**, and again
    when you edit it, from its checkout in automation-host. They run in name order, so
    number them when that matters (`010-update-report-host.sh`). Each host fetches them
    every five minutes. A line `# hosts: taylor5 taylor6` keeps one to those hosts.

        # hosts: taylor5
        ./existential.sh plugin update report_host </dev/null

    How it went is each host's fleet_order run in Grafana and Loki, and its
    `.decree/machines/fleet_order/state/ran.txt`. A failed order waits for an edit; to run one again
    as it is, delete its line from that host's ran.txt. This file is not an order.

    Orders run holding the checkout (repo_lease), so never during a pull, and the checkout is
    put back on main with nothing uncommitted after: an order changes it only by git pull. On a
    checkout someone is working in, orders wait.

    ## Before you place one

    1. Look at every host's last runs (Grafana's Decree Overview, or Loki): one already failing
       will fail your order too, for its own reason, and one whose `notify` fails has never told
       you. A host with no container engine runs the order on the host itself, with no docker.
    2. Send it to two hosts first, one with an engine and one without (`# hosts:`), and to the
       rest only once both are done.
    3. Hide no output: no `>/dev/null` on a step that can fail. Its output is all you will see.
    4. When it fails, read that output (Loki `{job="decree_script", host="<host>"}`) before you
       edit it: every edit runs it again on every host.
    5. An installed plugin changes only on `plugin update`: a fix to one reaches no host until an
       order updates it there.
    6. An order runs in automation-host, so it never recreates automation-host (that kills the
       order); `pull_existential` does that safely at the next update.
cron:
  fleet_order.md: |
    ---
    cron: "*/5 * * * *"
    machine: fleet_order
    ---

    Run the controller's fleet orders this host has not run as they are now.
x-exist-endpoints:
  # The orders, for every host's fleet_order: read from the controller's store with no run,
  # with the report secret, which only automation-host has, so nothing a prompt can steer
  # reads them. There is no endpoint that writes one.
  - path: /fleet/orders
    secret_env: EXIST_FLEET_REPORT_SECRET
    action: read
    read: {machine: fleet_order, path: "orders"}
  - path: /fleet/orders/{name}
    secret_env: EXIST_FLEET_REPORT_SECRET
    patterns: {name: "[A-Za-z0-9._-]{1,80}\\.sh"}
    action: read
    read: {machine: fleet_order, path: "orders/{{name}}"}
---
# fleet_order

Orders for the whole fleet: a bash script you write on the controller, in
`.decree/machines/fleet_order/state/orders/<name>.sh`, runs once on every host with `fleet_order` on,
and again on each host when you edit it. Every five minutes each host fetches the list from
the controller's `GET /fleet/orders` (through `https://model-gateway.<domain>`, with
`EXIST_FLEET_REPORT_SECRET`), and runs, in name order, each order whose current form it has not
run, from its checkout in automation-host. A `# hosts: taylor5 taylor6` line limits an order to
those hosts.

What happened is each host's `fleet_order` run, in Loki like every run: its log holds each
order's output, and a failed order fails the run once (Grafana's alert), then waits for an
edit. `ran.txt` in each host's store records each order's hash and how it went.

Orders run holding the checkout (`repo_lease`), so never during a `pull_existential` run, and
the checkout is put back on `main` with nothing uncommitted when they are done: an order changes
it only by pulling. A checkout someone is working in (another branch, uncommitted changes, a
commit of its own) runs no orders until it is clean.

Orders are written only on the controller: nothing in the workspace, and no container but
automation-host, can write or read them. Turn it on everywhere, the controller too:
`./existential.sh plugin on fleet_order`.
