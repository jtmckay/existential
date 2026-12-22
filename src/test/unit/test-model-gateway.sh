#!/usr/bin/env bash
# test-model-gateway.sh — ai/model-gateway/gateway.ts, against a stub fleet lib, a stub GPU
# host and a stub Loki: it keeps out a call without the fleet secret, fronts Loki behind it, takes
# feedback into it, lists what the fleet offers, serves the GPUs page (each card, a person's hold),
# sends a call to the host whose offer lists its model under that host's lease (fleet_use,
# then fleet_done once the answer is back), and says so when no host offers the model.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
[[ -f "${REPO_DIR}/ai/model-gateway/gateway.ts" ]] || REPO_DIR="/repo"
TSX="$(command -v tsx || echo /opt/decree/node_modules/.bin/tsx)"

PASS=0; FAIL=0; FAIL_NAMES=()
_ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
_fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); }
assert_eq()  { if [[ "$2" == "$3" ]]; then _ok "$1"; else _fail "$1" "expected=$2 got=$3"; fi; }

TMP="$(mktemp -d)"
PIDS=()
_cleanup() { local p; for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$TMP"; }
trap _cleanup EXIT

UP=47811 GW=47812 LK=47813 CARD=47814

# The GPU host: answers /v1/chat/completions with the model and key it was sent.
cat > "${TMP}/up.js" <<EOF
require('http').createServer((req, res) => {
  let b = ''; req.on('data', d => b += d).on('end', () => {
    res.writeHead(200, {'content-type': 'application/json'});
    res.end(JSON.stringify({path: req.url, auth: req.headers.authorization, model: JSON.parse(b || '{}').model, messages: JSON.parse(b || '{}').messages}));
  });
}).listen(${UP});
EOF
node "${TMP}/up.js" & PIDS+=($!)

# This host's Loki: answers with the path and the key it was sent.
cat > "${TMP}/loki.js" <<EOF
require('http').createServer((req, res) => {
  let b = ''; req.on('data', d => b += d).on('end', () => {
    if (b) require('fs').writeFileSync('${TMP}/loki-body', b);
    res.writeHead(200, {'content-type': 'application/json'});
    res.end(JSON.stringify({path: req.url, auth: req.headers.authorization || ''}));
  });
}).listen(${LK});
EOF
node "${TMP}/loki.js" & PIDS+=($!)

# A GPU host's card (lease_gpu behind its decree-go): one lease held by a person, one waiting;
# a hold and a release are logged to $TMP/card.
cat > "${TMP}/card.js" <<EOF
const who = {L1: 'manual', L2: 'laptop', L9: 'gateway'};
require('http').createServer((req, res) => {
  const send = (s, b) => { res.writeHead(s, {'content-type': 'application/json'}); res.end(JSON.stringify(b)); };
  // ComfyUI's own queue, which needs no key: busy with work that took no lease.
  if (req.url === '/queue') return send(200, {queue_running: [[1]], queue_pending: [[2], [3]]});
  if (req.headers.authorization !== 'Bearer s3cret') return send(401, {});
  if (req.method === 'POST') require('fs').appendFileSync('${TMP}/card', req.url + '\\n');
  if (req.url === '/gpu') return send(200, {mode: 'llm', holders: [{lease: 'L1', mode: 'llm'}], queue: [{lease: 'L2', mode: 'comfy'}]});
  const l = /^\\/gpu\\/lease\\/(\\w+)$/.exec(req.url);
  if (l) return send(200, {run: l[1], holder: who[l[1]]});
  if (/^\\/gpu\\/(hold\\/\\w+\\/\\w+|lease\\/\\w+\\/release)$/.test(req.url)) return send(200, {id: 'L3'});
  send(404, {error: 'not found'});
}).listen(${CARD});
EOF
node "${TMP}/card.js" & PIDS+=($!)

# The fleet lib: one host offering llm with two models; fleet_use and fleet_done leave a trace.
cat > "${TMP}/fleet.sh" <<EOF
fleet_offers() { echo '{"host":"gpubox","service":"llm","models":[{"id":"qwen"},{"id":"gemma"}]}'; echo '{"host":"gpubox","service":"comfy","url":"http://127.0.0.1:${CARD}","api":"http://127.0.0.1:${CARD}","lease":"http://127.0.0.1:${CARD}/gpu/comfy"}'; }
fleet_use() { echo "use \$1" >> "${TMP}/trace"; [ -f "${TMP}/slow" ] && sleep 3; echo "granted \$1" >> "${TMP}/trace"; FLEET_URL="http://127.0.0.1:${UP}/v1"; }
fleet_done() { echo "done \$1" >> "${TMP}/trace"; }
EOF

EXIST_FLEET_SECRET=s3cret GATEWAY_WAIT_NOTE_MS=500 FLEET_LIB="${TMP}/fleet.sh" FLEET_LOKI_UPSTREAM="http://127.0.0.1:${LK}" PORT=$GW "$TSX" "${REPO_DIR}/ai/model-gateway/gateway.ts" >"${TMP}/gw.log" 2>&1 & PIDS+=($!)
for _ in $(seq 50); do curl -fsS "http://127.0.0.1:${GW}/health" >/dev/null 2>&1 && break; sleep 0.2; done

auth=(-H "Authorization: Bearer s3cret")
assert_eq "it answers /health" '{"ok":true}' "$(curl -fsS "http://127.0.0.1:${GW}/health")"
assert_eq "a call without the fleet secret is refused" "401" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${GW}/v1/models")"
assert_eq "it lists the models the fleet offers, not comfy" '["qwen","gemma"]' \
    "$(curl -fsS "${auth[@]}" "http://127.0.0.1:${GW}/v1/models" | jq -c '[.data[].id]')"

out="$(curl -fsS "${auth[@]}" -H 'content-type: application/json' -d '{"model":"gemma","messages":[]}' \
    "http://127.0.0.1:${GW}/v1/chat/completions")"
assert_eq "a call reaches the host serving its model, at the same path" "/v1/chat/completions" "$(jq -r .path <<<"$out")"
assert_eq "...with the model it named" "gemma" "$(jq -r .model <<<"$out")"
assert_eq "...and the fleet secret as the host's key" "Bearer s3cret" "$(jq -r .auth <<<"$out")"
sleep 0.5
assert_eq "...under that host's lease, given back once answered" "use llm granted llm done llm" "$(xargs < "${TMP}/trace" 2>/dev/null)"

assert_eq "a model no host offers is a 404" "404" \
    "$(curl -s -o /dev/null -w '%{http_code}' "${auth[@]}" -d '{"model":"nope"}' "http://127.0.0.1:${GW}/v1/chat/completions")"
out="$(curl -fsS "${auth[@]}" -d '{"messages":[]}' "http://127.0.0.1:${GW}/v1/chat/completions")"
assert_eq "no model named: the first one offered answers" "/v1/chat/completions" "$(jq -r .path <<<"$out")"

# A person in a chat window (a streamed chat): told in words, and while it waits for the GPU.
out="$(curl -s -w ' %{http_code}' "${auth[@]}" -d '{"model":"nope","stream":true,"messages":[]}' "http://127.0.0.1:${GW}/v1/chat/completions")"
assert_eq "a streamed chat to a model no host offers is told so, as a reply" "200 not available" \
    "${out##* } $(grep -o 'not available' <<<"$out" | head -1)"
assert_eq "...that ends the stream" "1" "$(grep -c 'data: \[DONE\]' <<<"$out")"
: > "${TMP}/trace"; touch "${TMP}/slow"
out="$(curl -fsS "${auth[@]}" -d '{"model":"qwen","stream":true,"messages":[]}' "http://127.0.0.1:${GW}/v1/chat/completions")"
assert_eq "a streamed chat waiting for the GPU is told so first" "Waiting for the GPU on gpubox" \
    "$(grep -o 'Waiting for the GPU on gpubox' <<<"$out")"
assert_eq "...then gets its answer in the same stream" "/v1/chat/completions" \
    "$(grep -o '{"path":[^}]*}' <<<"$out" | jq -r .path)"
: > "${TMP}/trace"
out="$(curl -fsS "${auth[@]}" -d '{"model":"qwen","messages":[]}' "http://127.0.0.1:${GW}/v1/chat/completions")"
assert_eq "a call that is not a streamed chat waits with no note" "/v1/chat/completions" "$(jq -r .path <<<"$out")"
: > "${TMP}/trace"
curl -s -o /dev/null --max-time 1 "${auth[@]}" -d '{"model":"qwen","stream":true,"messages":[]}' "http://127.0.0.1:${GW}/v1/chat/completions" || true
sleep 3.5
assert_eq "a client that leaves while it waits leaves the line, never holding the GPU" "use llm" "$(xargs < "${TMP}/trace")"
rm -f "${TMP}/slow"

# What the gateway wrote into a chat (its waiting note, its errors) never reaches the model on a
# later turn; what a person or the model wrote does, untouched.
note='⏳ *Waiting for the GPU on gpubox (busy, or loading the model). Your message is queued and is answered when it is free.*\n\n'
sorry='⚠️ *No answer from the model: gpubox would not lease its GPU (x). Try again in a few minutes.*'
hist="$(jq -n --arg n "$(printf "$note")" --arg s "$sorry" '{model: "qwen", messages: [
  {role: "user", content: "one"}, {role: "assistant", content: ($n + "the answer")},
  {role: "user", content: "two"}, {role: "assistant", content: $s},
  {role: "user", content: "three"}, {role: "assistant", content: ($n + $s)},
  {role: "user", content: ("quoting it: " + $n)},
  {role: "assistant", content: "⚠️ *a warning the model wrote itself*"},
  {role: "assistant", content: [{type: "text", text: ($n + "parts")}]},
  {role: "user", content: "four"}]}')"
out="$(curl -fsS "${auth[@]}" -d "$hist" "http://127.0.0.1:${GW}/v1/chat/completions" | jq -c '[.messages[] | .content | if type == "array" then .[0].text else . end]')"
touch "${TMP}/slow"
said="$(curl -fsS "${auth[@]}" -d '{"model":"qwen","stream":true,"messages":[]}' "http://127.0.0.1:${GW}/v1/chat/completions" |
    sed -n 's/^data: //p' | grep -v '^\[DONE\]' | jq -rj '.choices[0].delta.content // empty' 2>/dev/null | head -c 200)"
rm -f "${TMP}/slow"
said="${said%%\{*}"   # the gateway's own note, before the stub host's JSON answer
sorry_said="$(curl -fsS "${auth[@]}" -d '{"model":"nope","stream":true,"messages":[]}' "http://127.0.0.1:${GW}/v1/chat/completions" |
    sed -n 's/^data: //p' | grep -v '^\[DONE\]' | jq -rj '.choices[0].delta.content // empty')"
rt="$(jq -n --arg a "${said}kept" --arg b "$sorry_said" '{model: "qwen", messages: [{role: "assistant", content: $a}, {role: "assistant", content: $b}, {role: "user", content: "next"}]}')"
assert_eq "what the gateway really says, sent back as history, is taken out" '["kept","next"]' \
    "$(curl -fsS "${auth[@]}" -d "$rt" "http://127.0.0.1:${GW}/v1/chat/completions" | jq -c '[.messages[].content]')"
assert_eq "the model gets the history without the gateway's notes and errors, and the rest as written" \
    "$(jq -c --arg n "$(printf "$note")" -n '["one","the answer","two","three",("quoting it: " + $n),"⚠️ *a warning the model wrote itself*","parts","four"]')" "$out"

# fleet_gpu.md: the fleet lib it leases through, as a plugin a decree project of its own installs.
g="$(curl -fsS "${auth[@]}" "http://127.0.0.1:${GW}/plugins/fleet_gpu.md")"
assert_eq "fleet_gpu.md is the fleet lib as a plugin" "name: fleet_gpu" "$(sed -n 2p <<<"$g")"
assert_eq "...with no #! to run" "0" "$(grep -c '#!' <<<"$g")"
assert_eq "...behind the fleet secret" "401" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${GW}/plugins/fleet_gpu.md")"

# Loki, for the hosts on your own network: behind the secret, which it never passes on.
assert_eq "Loki's push is behind the fleet secret" "401" \
    "$(curl -s -o /dev/null -w '%{http_code}' -d '{}' "http://127.0.0.1:${GW}/loki/api/v1/push")"
assert_eq "...a wrong secret too" "401" \
    "$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer nope' -d '{}' "http://127.0.0.1:${GW}/loki/api/v1/push")"
out="$(curl -fsS "${auth[@]}" "http://127.0.0.1:${GW}/loki/api/v1/query_range?query=x")"
assert_eq "with it, the query reaches Loki as it came" "/loki/api/v1/query_range?query=x" "$(jq -r .path <<<"$out")"
assert_eq "...without the secret" "" "$(jq -r .auth <<<"$out")"
assert_eq "no other Loki path is reachable" "404" \
    "$(curl -s -o /dev/null -w '%{http_code}' "${auth[@]}" "http://127.0.0.1:${GW}/loki/api/v1/delete")"
assert_eq "/ready is Loki's, with no key" "/ready" "$(curl -fsS "http://127.0.0.1:${GW}/ready" | jq -r .path)"

# The GPUs page's pipe (the page is gpu.html, which Caddy serves): to the API of a host whose
# offers carry a lease, with the fleet secret, and to its ComfyUI's queue.
assert_eq "the pipe is behind the fleet secret" "401" \
    "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${GW}/gpu/box/gpubox/gpu")"
assert_eq "...and reaches the host's card, with the secret passed on" "llm" \
    "$(curl -fsS "${auth[@]}" "http://127.0.0.1:${GW}/gpu/box/gpubox/gpu" | jq -r .mode)"
assert_eq "...and each lease's status" "manual" \
    "$(curl -fsS "${auth[@]}" "http://127.0.0.1:${GW}/gpu/box/gpubox/gpu/lease/L1" | jq -r .holder)"
assert_eq "...and a hold, as the page asks for it" "200 /gpu/hold/free/4h" \
    "$(curl -s -o /dev/null -w '%{http_code}' "${auth[@]}" -X POST "http://127.0.0.1:${GW}/gpu/box/gpubox/gpu/hold/free/4h") $(tail -1 "${TMP}/card")"
assert_eq "...and ComfyUI's queue" "1 2" \
    "$(curl -fsS "${auth[@]}" "http://127.0.0.1:${GW}/gpu/comfy/gpubox" | jq -r '"\(.queue_running | length) \(.queue_pending | length)"')"
assert_eq "a host the registry does not list is a 404" "404" \
    "$(curl -s -o /dev/null -w '%{http_code}' "${auth[@]}" "http://127.0.0.1:${GW}/gpu/box/nobox/gpu")"
assert_eq "the page is no longer the gateway's" "404" \
    "$(curl -s -o /dev/null -w '%{http_code}' "${auth[@]}" "http://127.0.0.1:${GW}/gpu")"

[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

# Feedback: one item into Loki as kind="feedback", labelled with the host that sent it.
fb='{"host":"box","component":"fleet lib","happened":"offers unreachable","expected":"a clear error"}'
assert_eq "feedback is behind the fleet secret" "401" \
    "$(curl -s -o /dev/null -w '%{http_code}' -X POST -d "$fb" "http://127.0.0.1:${GW}/v1/feedback")"
out="$(curl -s -w ' %{http_code}' "${auth[@]}" -X POST -d "$fb" "http://127.0.0.1:${GW}/v1/feedback")"
assert_eq "feedback is taken, with an id" "202 box-" "${out##* } $(jq -r .id <<<"${out% *}" | cut -c1-4)"
assert_eq "...into Loki as kind=feedback from its host" "feedback box" "$(jq -r '.streams[0].stream | "\(.kind) \(.host)"' "${TMP}/loki-body")"
assert_eq "...its line the item, without the host" "offers unreachable null" "$(jq -r '.streams[0].values[0][1] | fromjson | "\(.happened) \(.host)"' "${TMP}/loki-body")"
assert_eq "feedback without what happened is refused" "400" \
    "$(curl -s -o /dev/null -w '%{http_code}' "${auth[@]}" -X POST -d '{"host":"box","component":"x"}' "http://127.0.0.1:${GW}/v1/feedback")"
assert_eq "...and a host that is no hostname" "400" \
    "$(curl -s -o /dev/null -w '%{http_code}' "${auth[@]}" -X POST -d '{"host":"a b","component":"x","happened":"y"}' "http://127.0.0.1:${GW}/v1/feedback")"

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
if [ "$FAIL" -gt 0 ]; then
    printf 'Failed: %s\n' "${FAIL_NAMES[*]}"
    cat "${TMP}/gw.log"
    exit 1
fi
