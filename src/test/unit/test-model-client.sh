#!/usr/bin/env bash
# test-model-client.sh — every prompt-sending path works against a server that
# speaks only OpenAI's /v1.
#
# The model URL can name ollama or a llama.cpp server, and llama.cpp has no
# /api/* routes at all. So the stub below answers /v1/chat/completions and 404s
# everything else, and each path that sends a prompt is pointed at it:
# lib/model.sh (every decree script), the news's write step (and its deliver,
# one notification per pick)
# and ocr.ts. The last assertion is that nothing ever asked for /api/*, and that
# ollama_pull leaves the server alone when ollama is not enabled.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
[[ -f "${REPO_DIR}/.env.exist.shared" ]] || REPO_DIR="/repo"
TSX="$(command -v tsx || echo /opt/decree/node_modules/.bin/tsx)"

for _t in node jq curl "$TSX"; do
    if ! command -v "$_t" >/dev/null 2>&1; then
        echo "skipped — ${_t} not available (run inside existential-adhoc)"
        exit 0
    fi
done

PASS=0; FAIL=0; FAIL_NAMES=()
_ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
_fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); }
assert_eq() { if [[ "$2" == "$3" ]]; then _ok "$1"; else _fail "$1" "expected=$2 got=$3"; fi; }
assert_contains() { if [[ "$3" == *"$2"* ]]; then _ok "$1"; else _fail "$1" "missing: $2"; fi; }

TMP="$(mktemp -d)"
# The plugin under test, unpacked as the stack installs it (src/utils/plugin.sh).
for _p in news ollama_pull ocr; do ( source "${REPO_DIR}/src/utils/plugin.sh"; plugin_unpack "$_p" "${TMP}/unpacked" ) >/dev/null; done
LIB="${TMP}/unpacked/.decree/lib"
STUB_PID=""
trap '[ -n "$STUB_PID" ] && kill "$STUB_PID" 2>/dev/null; rm -rf "$TMP"' EXIT

# ── The stub: /v1/chat/completions and nothing else ───────────────────────────
# Replies with the contents of $TMP/reply; logs "<METHOD> <path>" and the body.
cat > "${TMP}/stub.js" <<'EOF'
const http = require("node:http");
const fs = require("node:fs");
const dir = process.argv[2];
http.createServer((req, res) => {
  let body = "";
  req.on("data", (c) => (body += c));
  req.on("end", () => {
    fs.appendFileSync(`${dir}/requests.log`, `${req.method} ${req.url}\n`);
    fs.writeFileSync(`${dir}/last-body.json`, body);
    if (req.method === "POST" && req.url === "/v1/chat/completions") {
      const content = fs.readFileSync(`${dir}/reply`, "utf8");
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end(JSON.stringify({ choices: [{ message: { role: "assistant", content } }] }));
    } else {
      res.writeHead(404);
      res.end("not found");
    }
  });
}).listen(0, "127.0.0.1", function () {
  fs.writeFileSync(`${dir}/port`, String(this.address().port));
});
EOF
printf 'stub reply' > "${TMP}/reply"
node "${TMP}/stub.js" "$TMP" &
STUB_PID=$!
for _ in $(seq 1 50); do [ -s "${TMP}/port" ] && break; sleep 0.1; done
if [ ! -s "${TMP}/port" ]; then
    _fail "stub server started"
    echo ""; echo "=== Results: ${PASS} passed, ${FAIL} failed ==="; exit 1
fi
STUB="http://127.0.0.1:$(cat "${TMP}/port")/v1"
_body() { cat "${TMP}/last-body.json"; }
_reply() { printf '%s' "$1" > "${TMP}/reply"; }

export EXIST_MODEL_URL="$STUB"
export EXIST_MODEL_CHAT="chat-model" EXIST_MODEL_VISION="vision-model"

# ── lib/model.sh ──────────────────────────────────────────────────────────────

# shellcheck source=/dev/null
. "${LIB}/model.sh"

assert_eq "model_chat gets a completion from a /v1-only server" \
    "stub reply" "$(model_chat "sys" "hello")"
assert_eq "model_chat sends the role's tag as the model" \
    "chat-model" "$(_body | jq -r .model)"

assert_eq "MODEL_ROLE=vision sends the vision tag" \
    "vision-model" "$(MODEL_ROLE=vision model_chat s u >/dev/null; _body | jq -r .model)"

assert_eq "MODEL_NAME set but empty sends no model" \
    "absent" "$(MODEL_NAME="" model_chat s u >/dev/null; _body | jq -r '.model // "absent"')"

_reply "YES: it is about boats"
_reason="$(model_gate "boats" "a note about boats")"; _rc=$?
assert_eq "model_gate YES returns 0" "0" "$_rc"
assert_eq "model_gate YES gives the reason" "it is about boats" "$_reason"
_reply "NO"
model_gate "boats" "a grocery list" >/dev/null; assert_eq "model_gate NO returns 1" "1" "$?"
EXIST_MODEL_URL="http://127.0.0.1:9/v1" model_gate "boats" "x" >/dev/null 2>&1
assert_eq "model_gate with no server returns 2 (no verdict)" "2" "$?"
_reply "stub reply"

# ── The news's write and deliver steps ──────────────────────────────────

mkdir -p "${TMP}/run" "${TMP}/state" "${TMP}/bin"
printf '{"title":"t","link":"https://example.test/a","topic":"x","most":"1/day"}\n{"title":"u","link":"https://example.test/b","topic":"x","most":"1/day"}\n{"title":"v","link":"https://example.test/2026/12/c"}\n{"title":"w","link":"https://example.test/d"}\n' > "${TMP}/run/items.jsonl"
cp "${TMP}/unpacked/.decree/machines/news/state/taste.md" "${TMP}/state/"
_reply "Here you go:
- positive [t](https://example.test/a): worth it
- positive [made up](https://example.test/z): not in the feeds
- positive [u](https://example.test/b): also good
- neutral [w](https://example.test/d): a neutral one
- positive [v](https://example.test/2026-12-c): its link changed"
# As decree runs it: in the project root, where .decree/lib/ is.
if (cd "${TMP}/unpacked" && DECREE_RUN_DIR="${TMP}/run" DECREE_STATE_DIR="${TMP}/state" bash .decree/machines/news/scripts/write.sh) >/dev/null 2>"${TMP}/write.err"; then
    assert_eq "news write keeps the model's pick lines, and nothing else" "5" "$(grep -c '^- [a-z]* \[' "${TMP}/run/picks.md")"
else
    _fail "news write gets a completion" "$(cat "${TMP}/write.err")"
fi
# decree, stubbed: each emit's params and body, one file each.
printf '#!/usr/bin/env bash\n{ printf "%%s\\n" "$@"; cat; } > "%s/emit.$(date +%%s%%N)"\n' "${TMP}" > "${TMP}/bin/decree"
chmod +x "${TMP}/bin/decree"
deliver() { (cd "${TMP}/unpacked" && PATH="${TMP}/bin:${PATH}" DECREE_RUN_DIR="${TMP}/run" DECREE_STATE_DIR="${TMP}/state" \
    DECREE_DATA_NEWS_DIR="${TMP}/news" bash .decree/machines/news/scripts/deliver.sh) >/dev/null 2>"${TMP}/deliver.err"; }
deliver || _fail "news deliver runs" "$(cat "${TMP}/deliver.err")"
_emits="$(cat "${TMP}"/emit.* 2>/dev/null)"
assert_eq "news deliver sends one notification per pick it gathered, as many as its topic allows" "3" "$(ls "${TMP}"/emit.* 2>/dev/null | wc -l | tr -d ' ')"
assert_contains "...on the news topic" "ntfy_topic=news" "${_emits}"
assert_contains "...titled with the item" "ntfy_title=t" "${_emits}"
assert_contains "...opening the article when tapped" "ntfy_click=https://example.test/a" "${_emits}"
assert_contains "...saying why" "worth it" "${_emits}"
assert_contains "...and a pick whose link the model changed opens the feed's link" "ntfy_click=https://example.test/2026/12/c" "${_emits}"
assert_contains "...a neutral one too" "ntfy_click=https://example.test/d" "${_emits}"
assert_eq "...every gathered link is marked seen, sent or not" "https://example.test/a|https://example.test/2026/12/c|https://example.test/d|https://example.test/b" "$(cut -f1 "${TMP}/state/seen.tsv" | paste -sd'|')"
assert_contains "...a sent one with its topic and label, which its most and the share count" "$(printf 'https://example.test/a\t%s\tx\tpositive' "$(date +%F)")" "$(cat "${TMP}/state/seen.tsv")"
assert_contains "...and the pick is kept in the day's file" "- [t](https://example.test/a): worth it" "$(cat "${TMP}"/news/*.md 2>/dev/null)"
deliver
assert_eq "...and run again, it sends nothing twice" "3" "$(ls "${TMP}"/emit.* 2>/dev/null | wc -l | tr -d ' ')"
# Picks with no positive one are still each judged.
printf '{"title":"f","link":"https://example.test/f"}\n' >> "${TMP}/run/items.jsonl"
printf -- '- neutral [f](https://example.test/f): no positive beside it\n' > "${TMP}/run/picks.md"
(cd "${TMP}/unpacked" && PATH="${TMP}/bin:${PATH}" DECREE_RUN_DIR="${TMP}/run" DECREE_STATE_DIR="${TMP}/state" \
    DECREE_DATA_NEWS_DIR="${TMP}/news" bash .decree/machines/news/scripts/deliver.sh) >"${TMP}/deliver.out" 2>&1
assert_contains "...and picks with no positive one are still sent" "ntfy_click=https://example.test/f" "$(cat "${TMP}"/emit.* 2>/dev/null)"
# A roundup run: the week of a weekly topic, one notification, and the topic's week is done.
mkdir -p "${TMP}/rrun"
printf '{"title":"p1","link":"https://example.test/p1","topic":"p","most":"weekly"}\n{"title":"p2","link":"https://example.test/p2","topic":"p","most":"weekly"}\n' > "${TMP}/rrun/items.jsonl"
cp "${TMP}/rrun/items.jsonl" "${TMP}/state/week.jsonl"
printf '{"title":"q1","link":"https://example.test/q1","topic":"q","most":"weekly"}\n' >> "${TMP}/state/week.jsonl"
_reply "- [p2](https://example.test/p2): the biggest; each side.
- [p1](https://example.test/p1): the next."
if (cd "${TMP}/unpacked" && DECREE_RUN_DIR="${TMP}/rrun" DECREE_STATE_DIR="${TMP}/state" DECREE_DATA_NEWS_ROUNDUP=true bash .decree/machines/news/scripts/write.sh) >/dev/null 2>"${TMP}/write.err"; then
    assert_eq "a roundup run writes each weekly topic's stories" "2" "$(grep -c '^- \[' "${TMP}/rrun/roundup/p.md" 2>/dev/null)"
else
    _fail "a roundup run writes each weekly topic's stories" "$(cat "${TMP}/write.err")"
fi
rm -f "${TMP}"/emit.*
(cd "${TMP}/unpacked" && PATH="${TMP}/bin:${PATH}" DECREE_RUN_DIR="${TMP}/rrun" DECREE_STATE_DIR="${TMP}/state" DECREE_DATA_NEWS_ROUNDUP=true \
    DECREE_DATA_NEWS_DIR="${TMP}/news" bash .decree/machines/news/scripts/deliver.sh) >/dev/null 2>"${TMP}/deliver.err" \
    || _fail "a roundup run delivers" "$(cat "${TMP}/deliver.err")"
_emits="$(cat "${TMP}"/emit.* 2>/dev/null)"
assert_eq "...as one notification" "1" "$(ls "${TMP}"/emit.* 2>/dev/null | wc -l | tr -d ' ')"
assert_contains "...titled with the topic" "ntfy_title=The week in p" "${_emits}"
assert_contains "...holding every story" "• p1: the next." "${_emits}"
assert_contains "...opening the biggest" "ntfy_click=https://example.test/p2" "${_emits}"
assert_eq "...and the topic leaves the week, the others waiting for theirs" "q1" "$(jq -r .title "${TMP}/state/week.jsonl" | paste -sd'|')"
assert_contains "...its links seen" "https://example.test/p1" "$(cut -f1 "${TMP}/state/seen.tsv")"
# A week with no story concrete enough: no roundup, and the week is still done.
rm -rf "${TMP}/rrun2" "${TMP}"/emit.*; mkdir -p "${TMP}/rrun2"
printf '{"title":"q1","link":"https://example.test/q1","topic":"q","most":"weekly"}\n' > "${TMP}/rrun2/items.jsonl"
_reply "NONE"
(cd "${TMP}/unpacked" && DECREE_RUN_DIR="${TMP}/rrun2" DECREE_STATE_DIR="${TMP}/state" DECREE_DATA_NEWS_ROUNDUP=true bash .decree/machines/news/scripts/write.sh) >/dev/null 2>"${TMP}/write.err" \
    || _fail "a roundup run with nothing concrete writes no stories" "$(cat "${TMP}/write.err")"
(cd "${TMP}/unpacked" && PATH="${TMP}/bin:${PATH}" DECREE_RUN_DIR="${TMP}/rrun2" DECREE_STATE_DIR="${TMP}/state" DECREE_DATA_NEWS_ROUNDUP=true \
    DECREE_DATA_NEWS_DIR="${TMP}/news" bash .decree/machines/news/scripts/deliver.sh) >/dev/null 2>"${TMP}/deliver.err" \
    || _fail "a roundup run with nothing concrete delivers" "$(cat "${TMP}/deliver.err")"
assert_eq "a week with nothing concrete sends no roundup" "0" "$(ls "${TMP}"/emit.* 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "...and its week is done" "" "$(jq -r .title "${TMP}/state/week.jsonl")"

# ── OCR ───────────────────────────────────────────────────────────────────────

# A 1x1 PNG.
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==' \
    | base64 -d > "${TMP}/pixel.png"
_reply "RECEIPT TOTAL 4.20"
_ocr="$(FILE_PATH="${TMP}/pixel.png" MODEL_URL="$(model_url vision)" \
        "$TSX" "${LIB}/ocr.ts" 2>"${TMP}/ocr.err")"
assert_eq "ocr.ts gets a completion from a /v1-only server" "RECEIPT TOTAL 4.20" "$_ocr"
assert_eq "ocr.ts sends the image as a data URI" \
    "data:image/png;base64," "$(_body | jq -r '.messages[0].content[] | select(.type=="image_url") | .image_url.url' | cut -c1-22)"
assert_eq "ocr.ts sends the vision tag" "vision-model" "$(_body | jq -r .model)"

# ── ollama-only steps stay away when ollama is off ────────────────────────────

_before="$(wc -l < "${TMP}/requests.log")"
_out="$(cd "${TMP}/unpacked" && EXIST_IS_AI_OLLAMA=false timeout 20 bash .decree/machines/ollama_pull/scripts/ollama_pull.sh 2>&1)"; _rc=$?
assert_eq "ollama_pull is a clean no-op without ollama" "0" "$_rc"
assert_eq "ollama_pull sent nothing to the server" "$_before" "$(wc -l < "${TMP}/requests.log")"

if grep -q ' /api/' "${TMP}/requests.log"; then
    _fail "no path asked for ollama's /api/*" "$(grep ' /api/' "${TMP}/requests.log" | sort -u | tr '\n' ' ')"
else
    _ok "no path asked for ollama's /api/*"
fi

# ── The three model keys ──────────────────────────────────────────────────────
# A blank EXIST_MODEL_CHAT is the first model the URL lists; EXIST_MODEL_KEY is the
# key sent (blank: the fleet secret); no URL at all is "no model yet", not a hang.
cat > "${TMP}/listing.js" <<'EOF2'
const http = require("node:http");
const fs = require("node:fs");
const dir = process.argv[2];
http.createServer((req, res) => {
  let body = ""; req.on("data", (c) => (body += c)).on("end", () => {
    res.writeHead(200, { "Content-Type": "application/json" });
    if (req.url === "/v1/models") return res.end(JSON.stringify({ data: [{ id: "first-model" }, { id: "second" }] }));
    fs.writeFileSync(`${dir}/listing-req.json`, JSON.stringify({ auth: req.headers.authorization, model: JSON.parse(body).model }));
    res.end(JSON.stringify({ choices: [{ message: { content: "ok" } }] }));
  });
}).listen(0, "127.0.0.1", function () { fs.writeFileSync(`${dir}/listing-port`, String(this.address().port)); });
EOF2
node "${TMP}/listing.js" "$TMP" & LISTING_PID=$!
for _ in $(seq 50); do [ -s "${TMP}/listing-port" ] && break; sleep 0.1; done
LURL="http://127.0.0.1:$(cat "${TMP}/listing-port")/v1"
_mc() { ( unset EXIST_MODEL_CHAT MODEL_API_KEY; cd "${TMP}/unpacked" && env "$@" bash -c 'source .decree/lib/model.sh; model_chat s u' ); }
_mc EXIST_MODEL_URL="$LURL" EXIST_MODEL_KEY=sk-hosted EXIST_FLEET_SECRET=fleet >/dev/null 2>&1
assert_eq "a blank EXIST_MODEL_CHAT asks for the first model the URL lists" "first-model" "$(jq -r .model "${TMP}/listing-req.json")"
assert_eq "...and EXIST_MODEL_KEY is the key sent" "Bearer sk-hosted" "$(jq -r .auth "${TMP}/listing-req.json")"
_mc EXIST_MODEL_URL="$LURL" EXIST_MODEL_CHAT=second EXIST_FLEET_SECRET=fleet >/dev/null 2>&1
assert_eq "a named EXIST_MODEL_CHAT is sent as named" "second" "$(jq -r .model "${TMP}/listing-req.json")"
assert_eq "...and a blank key sends the fleet secret" "Bearer fleet" "$(jq -r .auth "${TMP}/listing-req.json")"
out="$(_mc EXIST_MODEL_URL= 2>&1)"; rc=$?
assert_eq "no model URL: model_chat fails" "1" "$rc"
assert_contains "...saying what to set" "set EXIST_MODEL_URL" "$out"
assert_eq "...and model_ready says no" "1" "$( (cd "${TMP}/unpacked" && EXIST_MODEL_URL='' bash -c 'source .decree/lib/model.sh; model_ready'); echo $?)"
kill "$LISTING_PID" 2>/dev/null

# Self-check canary: TEST_SELFCHECK=1 forces one failure so this suite's own
# FAIL→non-zero-exit path is itself testable (src/test/run-all.sh selfcheck).
[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
if [ "$FAIL" -gt 0 ]; then
    printf 'Failed: %s\n' "${FAIL_NAMES[*]}"
    exit 1
fi
