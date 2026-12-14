#!/usr/bin/env bash
# test-existential.sh — unit tests for existential.sh pure-bash functions and CLI.
#
# Strategy: combination approach.
#   - Pure helpers (_enable_var_for, service_is_enabled,
#     _find_service_dir_for_slug) are tested by sourcing existential.sh with
#     Docker stubbed out so the runtime-detection block is harmless.
#   - CLI behaviour (--help, unknown actions, run dispatch)
#     is tested by invoking existential.sh as a subprocess.
#
# Rules (from .claude/reference/testing.md):
#   - Read-only.  No stacking state.  Cleanup via trap.
#   - Exit non-zero on failure.
#   - Print clear pass/fail per test.
#
# Runs on the host (no Docker, no adhoc container needed).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Inside existential-adhoc the full repo is mounted at /repo; on the host,
# navigate up from src/test/unit/ to the repo root.
if [[ -n "${IN_CONTAINER:-}" ]]; then
    REPO="/repo"
else
    REPO="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
fi
EXISTENTIAL="${REPO}/existential.sh"

# Export docker/podman stubs so CLI subprocess invocations (bash "$EXISTENTIAL"
# --help, etc.) don't hit the real runtime-detection block. The stubs are also
# re-declared inside _source_existential's subshell, which is harmless.
docker()             { :; }
podman()             { :; }
distrobox-host-exec() { return 1; }
export -f docker podman distrobox-host-exec 2>/dev/null || true

# ── Temp fixture dir ──────────────────────────────────────────────────────────

TMPDIR_ROOT="$(mktemp -d)"
cleanup() { rm -rf "$TMPDIR_ROOT"; }
trap cleanup EXIT

# ── Counters ──────────────────────────────────────────────────────────────────

PASS=0
FAIL=0
FAIL_NAMES=()

_ok() {
    local name="$1"
    printf '  PASS  %s\n' "$name"
    (( PASS++ )) || true
}

_fail() {
    local name="$1" reason="${2:-}"
    printf '  FAIL  %s\n' "$name"
    [ -n "$reason" ] && printf '        %s\n' "$reason"
    (( FAIL++ )) || true
    FAIL_NAMES+=("$name")
}

# assert_eq TESTNAME EXPECTED ACTUAL
assert_eq() {
    local name="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        _ok "$name"
    else
        _fail "$name" "expected=$(printf '%q' "$expected")  got=$(printf '%q' "$actual")"
    fi
}

# assert_exit TESTNAME EXPECTED_RC CMD [ARGS...]
assert_exit() {
    local name="$1" expected_rc="$2"
    shift 2
    local actual_rc=0
    "$@" >/dev/null 2>&1 || actual_rc=$?
    if [[ "$actual_rc" == "$expected_rc" ]]; then
        _ok "$name"
    else
        _fail "$name" "expected exit $expected_rc  got exit $actual_rc  (cmd: $*)"
    fi
}

# assert_output_contains TESTNAME NEEDLE CMD [ARGS...]
assert_output_contains() {
    local name="$1" needle="$2"
    shift 2
    local out
    out=$( "$@" 2>&1 ) || true
    if echo "$out" | grep -qF -- "$needle"; then
        _ok "$name"
    else
        _fail "$name" "output did not contain: $needle"
    fi
}

# ── Source helpers ────────────────────────────────────────────────────────────
#
# We source existential.sh with Docker/podman stubbed and SCRIPT_DIR overridden
# so the runtime-detection block (which calls docker --version) never reaches
# real Docker.  We also stub ensure_adhoc_built and run_adhoc so that any test
# accidentally reaching those helpers fails loudly rather than trying to spawn
# a container.

_source_existential() {
    local fake_repo="$1"    # the fake SCRIPT_DIR to inject
    local expr="${2:-:}"    # bash expression to eval after sourcing
    # Sub-shell: source, then emit the function body we want to call via eval.
    # We can't easily share functions across sub-shells, so instead we run the
    # entire test expression inside a sub-shell that has sourced the file.
    (
        # Stub out the things that would fail outside Docker.
        docker()  { :; }
        podman()  { :; }
        distrobox-host-exec() { return 1; }
        export -f docker podman 2>/dev/null || true

        # Source the definitions only: everything above the "Entry point"
        # marker, so the dispatch at the bottom never runs.
        local src_lines
        src_lines=$(grep -n '^# ── Entry point' "$EXISTENTIAL" | head -1 | cut -d: -f1)
        # shellcheck disable=SC1090
        . <(head -n "$(( src_lines - 1 ))" "$EXISTENTIAL")

        # existential.sh line 15 sets SCRIPT_DIR to the real repo path — override
        # it now so the helpers see the fake tree we built for this test.
        SCRIPT_DIR="$fake_repo"

        # The shared service-enablement helpers live in src/utils/service-common.sh.
        # existential.sh sources them guarded by [[ -f "$SCRIPT_DIR/..." ]], which
        # is false during the process-substitution source above (SCRIPT_DIR was the
        # /dev/fd path then), so load them here from the real repo. They read
        # $SCRIPT_DIR (now the fake tree) at call time.
        # shellcheck source=../../utils/service-common.sh
        . "${REPO}/src/utils/service-common.sh"
        # shellcheck source=../../utils/adhoc.sh
        . "${REPO}/src/utils/adhoc.sh"

        # Now the functions are defined.  Run the expression the caller provided.
        eval "$expr"
    )
}

# ── Build a minimal fake repo tree ────────────────────────────────────────────

make_fake_repo() {
    # Creates a fake repo rooted at $TMPDIR_ROOT/<name> with the category dirs
    # existential.sh expects.  Returns the path via stdout.
    local name="$1"; shift
    local root="${TMPDIR_ROOT}/${name}"
    mkdir -p "${root}/hosting/caddy"
    mkdir -p "${root}/hosting/pihole"
    mkdir -p "${root}/ai/playwright"
    mkdir -p "${root}/ai/ollama"
    mkdir -p "${root}/services/automation"
    mkdir -p "${root}/services/mealie"
    mkdir -p "${root}/nas/nextcloud"
    mkdir -p "${root}/src/lib"
    # create stub src/lib scripts so _list_setup_actions has something to list
    touch "${root}/src/lib/rclone.sh"
    echo "$root"
}

# ── Section: _enable_var_for ──────────────────────────────────────────────────

echo ""
echo "=== _enable_var_for ==="

FAKE_REPO="$(make_fake_repo enable_var)"

_run_enable_var_for() {
    local path="$1"
    _source_existential "$FAKE_REPO" "_enable_var_for '${path}'"
}

assert_eq "_enable_var_for ai/playwright → EXIST_IS_AI_PLAYWRIGHT" \
    "EXIST_IS_AI_PLAYWRIGHT" \
    "$(_run_enable_var_for "${FAKE_REPO}/ai/playwright")"

assert_eq "_enable_var_for services/automation → EXIST_IS_SERVICES_AUTOMATION" \
    "EXIST_IS_SERVICES_AUTOMATION" \
    "$(_run_enable_var_for "${FAKE_REPO}/services/automation")"

assert_eq "_enable_var_for hosting/caddy → EXIST_IS_HOSTING_CADDY" \
    "EXIST_IS_HOSTING_CADDY" \
    "$(_run_enable_var_for "${FAKE_REPO}/hosting/caddy")"

assert_eq "_enable_var_for nas/nextcloud → EXIST_IS_NAS_NEXTCLOUD" \
    "EXIST_IS_NAS_NEXTCLOUD" \
    "$(_run_enable_var_for "${FAKE_REPO}/nas/nextcloud")"

# Hyphenated slug: actual-budget → EXIST_IS_SERVICES_ACTUAL_BUDGET
FAKE_REPO2="$(make_fake_repo enable_var2)"
mkdir -p "${FAKE_REPO2}/services/actual-budget"
assert_eq "_enable_var_for services/actual-budget → EXIST_IS_SERVICES_ACTUAL_BUDGET" \
    "EXIST_IS_SERVICES_ACTUAL_BUDGET" \
    "$(_source_existential "$FAKE_REPO2" "_enable_var_for '${FAKE_REPO2}/services/actual-budget'")"

# ── Section: _find_service_dir_for_slug ───────────────────────────────────────

echo ""
echo "=== _find_service_dir_for_slug ==="

FAKE_FIND="$(make_fake_repo find_svc)"

_run_find_slug() {
    local slug="$1"
    _source_existential "$FAKE_FIND" "_find_service_dir_for_slug '${slug}'"
}

assert_eq "_find_service_dir_for_slug playwright → ai/playwright path" \
    "${FAKE_FIND}/ai/playwright" \
    "$(_run_find_slug "playwright")"

assert_eq "_find_service_dir_for_slug caddy → hosting/caddy path" \
    "${FAKE_FIND}/hosting/caddy" \
    "$(_run_find_slug "caddy")"

assert_eq "_find_service_dir_for_slug automation → services/automation path" \
    "${FAKE_FIND}/services/automation" \
    "$(_run_find_slug "automation")"

# Unknown slug: function should exit non-zero (returns 1 in sub-shell)
_slug_missing_rc=0
(
    _source_existential "$FAKE_FIND" "_find_service_dir_for_slug 'does-not-exist'" 2>/dev/null
) || _slug_missing_rc=$?
if [[ "$_slug_missing_rc" -ne 0 ]]; then
    _ok "_find_service_dir_for_slug unknown slug → non-zero exit"
else
    _fail "_find_service_dir_for_slug unknown slug → non-zero exit" "expected non-zero, got 0"
fi

# ── Section: service_is_enabled ───────────────────────────────────────────────

echo ""
echo "=== service_is_enabled ==="

FAKE_SVC="$(make_fake_repo svc_enabled)"

_svc_enabled_with_env() {
    local env_content="$1" path="$2"
    printf '%s\n' "$env_content" > "${FAKE_SVC}/.env.shared"
    local rc=0
    _source_existential "$FAKE_SVC" "service_is_enabled '${path}'" >/dev/null 2>&1 || rc=$?
    rm -f "${FAKE_SVC}/.env.shared"
    return $rc
}

# playwright enabled
if _svc_enabled_with_env "EXIST_IS_AI_PLAYWRIGHT=true" "${FAKE_SVC}/ai/playwright"; then
    _ok "service_is_enabled: playwright=true → exits 0"
else
    _fail "service_is_enabled: playwright=true → exits 0" "returned non-zero"
fi

# playwright disabled
if ! _svc_enabled_with_env "EXIST_IS_AI_PLAYWRIGHT=false" "${FAKE_SVC}/ai/playwright"; then
    _ok "service_is_enabled: playwright=false → exits non-zero"
else
    _fail "service_is_enabled: playwright=false → exits non-zero" "unexpectedly returned 0"
fi

# var missing entirely (should default to false)
if ! _svc_enabled_with_env "SOME_OTHER_VAR=true" "${FAKE_SVC}/ai/playwright"; then
    _ok "service_is_enabled: var absent → exits non-zero (defaults false)"
else
    _fail "service_is_enabled: var absent → exits non-zero (defaults false)" "unexpectedly returned 0"
fi

# No .env.shared → defaults to false
rm -f "${FAKE_SVC}/.env.shared"
if ! _source_existential "$FAKE_SVC" "service_is_enabled '${FAKE_SVC}/ai/playwright'" >/dev/null 2>&1; then
    _ok "service_is_enabled: no .env.shared → exits non-zero"
else
    _fail "service_is_enabled: no .env.shared → exits non-zero" "unexpectedly returned 0"
fi

# ── Section: CLI — --help ─────────────────────────────────────────────────────

echo ""
echo "=== CLI: --help ==="

assert_exit    "existential.sh --help → exit 0"      0 bash "$EXISTENTIAL" --help
assert_output_contains "existential.sh --help → prints Actions" \
    "Actions:" bash "$EXISTENTIAL" --help
assert_output_contains "existential.sh --help → mentions reset" \
    "reset" bash "$EXISTENTIAL" --help

# ── Section: _report_core — the end of every run ─────────────────────────────
#
# Every run says where code-server is; the first also says the login and ntfy's
# phone-app address. Served by Tailscale: its name. Otherwise: EXIST_DOMAIN (nip.io).

FAKE_LOGIN="$(make_fake_repo login)"
_core_env='EXIST_USERNAME=admin\nEXIST_PASSWORD=s3cretPassw0rdValue\nEXIST_IS_SERVICES_NTFY=true\nEXIST_IS_SERVICES_CODE_SERVER=true\nEXIST_TAILNET_NAME=box.tail1.ts.net\nEXIST_DOMAIN=10-0-0-5.nip.io\n'
_core_check() { # <label> <out> <want>...
    local label="$1" out="$2" w; shift 2
    for w in "$@"; do
        if grep -qF -- "$w" <<<"$out"; then _ok "${label} names: ${w}"
        else _fail "${label} names: ${w}" "$out"; fi
    done
}
printf "${_core_env}EXIST_CORE_BIND=127.0.0.1\n" > "${FAKE_LOGIN}/.env.shared"
_core_check "_report_core first, Tailscale" "$(_source_existential "$FAKE_LOGIN" "_report_core first" 2>&1)" \
    "https://box.tail1.ts.net" "admin" "s3cretPassw0rdValue" "EXIST_USERNAME / EXIST_PASSWORD in .env.shared" \
    "https://box.tail1.ts.net:8443"
printf "${_core_env}EXIST_CORE_BIND=0.0.0.0\n" > "${FAKE_LOGIN}/.env.shared"
_out="$(_source_existential "$FAKE_LOGIN" "_report_core first" 2>&1)"
_core_check "_report_core first, no Tailscale" "$_out" "http://10-0-0-5.nip.io:42080" "http://10-0-0-5.nip.io:44680"
_out="$(_source_existential "$FAKE_LOGIN" "_report_core" 2>&1)"
_core_check "_report_core later" "$_out" "http://10-0-0-5.nip.io:42080"
if grep -qF s3cretPassw0rdValue <<<"$_out"; then _fail "_report_core later: no password" "$_out"
else _ok "_report_core later: no password"; fi

# ── Section: _start_on_boot — the stack comes back after a reboot ────────────
#
# systemctl and loginctl are stubbed: each call is logged, and the answers say
# nothing is enabled yet. Rootless Podman gets both turned on; Docker gets the
# one root command printed, never run.

FAKE_BOOT="$(make_fake_repo boot)"
_boot_stubs='CALLS="${TMPDIR_ROOT}/boot-calls"; : > "$CALLS"
systemctl() { echo "systemctl $*" >> "$CALLS"; [[ " $* " == *" enable "* ]]; }
loginctl()  { echo "loginctl $*" >> "$CALLS"; [[ "$1" == enable-linger ]]; }
id() { [[ "$1" == -un ]] && echo alice || command id "$@"; }'
_boot_out="$(_source_existential "$FAKE_BOOT" "${_boot_stubs}
DOCKER_CMD=podman ROOTLESS_PODMAN=true _start_on_boot; cat \"\$CALLS\"" 2>&1)"
for _want in "systemctl --user -q enable podman-restart.service" "loginctl enable-linger alice"; do
    if grep -qF -- "$_want" <<<"$_boot_out"; then _ok "_start_on_boot, rootless Podman → ${_want}"
    else _fail "_start_on_boot, rootless Podman → ${_want}" "$_boot_out"; fi
done
_boot_out="$(_source_existential "$FAKE_BOOT" "${_boot_stubs}
DOCKER_CMD=docker; docker() { echo Ubuntu; }; _start_on_boot; cat \"\$CALLS\"" 2>&1)"
if grep -qF "sudo systemctl enable docker" <<<"$_boot_out"; then _ok "_start_on_boot, Docker not enabled → prints the one command"
else _fail "_start_on_boot, Docker not enabled → prints the one command" "$_boot_out"; fi
if grep -q "^systemctl.* enable " <<<"$_boot_out"; then _fail "_start_on_boot never enables a system unit itself" "$_boot_out"
else _ok "_start_on_boot never enables a system unit itself"; fi
_boot_out="$(_source_existential "$FAKE_BOOT" "systemctl() { return 0; }
DOCKER_CMD=docker; docker() { echo Ubuntu; }; _start_on_boot" 2>&1)"
if [[ -z "$_boot_out" ]]; then _ok "_start_on_boot, Docker enabled → prints nothing"
else _fail "_start_on_boot, Docker enabled → prints nothing" "$_boot_out"; fi

# ── Section: CLI — refuses sudo ───────────────────────────────────────────────

_fakeroot="${TMPDIR_ROOT}/fakeroot-bin"
mkdir -p "$_fakeroot"
printf '#!/bin/sh\necho 0\n' > "${_fakeroot}/id"
chmod +x "${_fakeroot}/id"
assert_exit "existential.sh under sudo → exits 1" 1 \
    env PATH="${_fakeroot}:$PATH" SUDO_USER=someone bash "$EXISTENTIAL" --help
assert_output_contains "existential.sh under sudo → points at the docker group" "usermod -aG docker" \
    env PATH="${_fakeroot}:$PATH" SUDO_USER=someone bash "$EXISTENTIAL" --help

# ── Section: CLI — unknown actions ────────────────────────────────────────────

echo ""
echo "=== CLI: unknown actions ==="

assert_exit "existential.sh foobar → exit 1"         1 bash "$EXISTENTIAL" foobar
assert_exit "existential.sh 123abc → exit 1"         1 bash "$EXISTENTIAL" 123abc
(
    out=$(bash "$EXISTENTIAL" foobar 2>&1) || true
    if echo "$out" | grep -qF "Unknown action"; then
        _ok "existential.sh foobar → stderr mentions 'Unknown action'"
    else
        _fail "existential.sh foobar → stderr mentions 'Unknown action'" \
              "output: $(echo "$out" | head -3)"
    fi
)

# ── Section: CLI — `run` with no args prints usage ────────────────────────────

echo ""
echo "=== CLI: run (no args) ==="

# `run` with no args calls _list_setup_actions, which does NOT touch Docker.
# It only scans SCRIPT_DIR/src/lib and the service dirs — safe to call.
(
    out=$(bash "$EXISTENTIAL" run 2>&1) || true
    if echo "$out" | grep -qF "Usage:"; then
        _ok "existential.sh run (no args) → prints Usage"
    else
        _fail "existential.sh run (no args) → prints Usage" \
              "output: $(echo "$out" | head -5)"
    fi
    # reset has one entry point (./existential.sh reset); backup-config is gone, and
    # nothing publishes a service to the internet.
    for gone in reset backup-config "caddy public-domain"; do
        if echo "$out" | grep -qE "run ${gone}\$"; then
            _fail "existential.sh run (no args) → does not list ${gone}"
        else
            _ok "existential.sh run (no args) → does not list ${gone}"
        fi
    done
    if grep -q '^EXIST_PUBLIC_DOMAIN=' "${REPO}/.env.exist.shared"; then
        _fail ".env.exist.shared has no EXIST_PUBLIC_DOMAIN"
    else
        _ok ".env.exist.shared has no EXIST_PUBLIC_DOMAIN"
    fi
)

# ── Section: CLI — `test <name>` finds a suite by file name ──────────────────

echo ""
echo "=== CLI: test <name> dispatch ==="

# DOCKER_CMD=echo makes run_adhoc print the command it would run in adhoc.
assert_output_contains "test existential → runs src/test/unit/test-existential.sh" \
    "/src/test/unit/test-existential.sh" env DOCKER_CMD=echo bash "$EXISTENTIAL" test existential

# ── Section: CLI — `run` with two args dispatches to service action ───────────

echo ""
echo "=== CLI: run <slug> <action> dispatch ==="

# Create a fake service script in the real repo tree — but we don't want to
# modify the real repo.  Instead we invoke existential.sh with a nonexistent
# slug+action combination and verify it exits 1 with a useful error.

assert_exit "run nonexistent-slug action → exit 1"   1 bash "$EXISTENTIAL" run nonexistent-slug someaction

(
    out=$(bash "$EXISTENTIAL" run nonexistent-slug someaction 2>&1) || true
    if echo "$out" | grep -q "Unknown run target\|No script at"; then
        _ok "run nonexistent-slug → helpful error message"
    else
        _fail "run nonexistent-slug → helpful error message" \
              "output: $(echo "$out" | head -5)"
    fi
)

# ── Section: CLI — `run` with one utility arg (src/lib) ──────────────────────

echo ""
echo "=== CLI: run <utility> dispatch ==="

# A utility that does NOT exist in src/lib should fall through to service
# lookup and fail with "Unknown run target".
assert_exit "run nonexistent-utility → exit 1"       1 bash "$EXISTENTIAL" run totally-fake-utility

# A slug that matches a real service dir should NOT reach Docker — it should
# fail because there's no exist.initial.sh.  We test with a slug that has no
# exist.initial.sh so _run_service_action errors cleanly.
# Verify "No script at" is emitted rather than a Docker error.
(
    # 'playwright' has no exist.initial.sh in the repo.
    # Check dynamically so the test stays accurate even if that changes.
    if [[ ! -f "${REPO}/ai/playwright/exist.initial.sh" ]]; then
        out=$(bash "$EXISTENTIAL" run playwright 2>&1) || true
        if echo "$out" | grep -qF "No script at"; then
            _ok "run playwright (no initial.sh) → 'No script at' error"
        else
            _fail "run playwright (no initial.sh) → 'No script at' error" \
                  "output: $(echo "$out" | head -5)"
        fi
    else
        printf '  SKIP  run playwright (no initial.sh) → ai/playwright/exist.initial.sh now exists, skipping\n'
    fi
)

# ── Section: CLI — validate subcommand unknown name ──────────────────────────

echo ""
echo "=== CLI: validate unknown name ==="

assert_exit "validate unknown-name → exit 1"         1 bash "$EXISTENTIAL" validate unknown-name
(
    out=$(bash "$EXISTENTIAL" validate unknown-name 2>&1) || true
    if echo "$out" | grep -q "Unknown validation"; then
        _ok "validate unknown-name → mentions 'Unknown validation'"
    else
        _fail "validate unknown-name → mentions 'Unknown validation'" \
              "output: $(echo "$out" | head -3)"
    fi
)

# ── Section: Core's membership ───────────────────────────────────────────────
# Core is "open the work dir, talk to an AI, have decree automate it": what
# .env.exist.shared ships on. This pins WHAT is in it, so a service creeping
# into Core is a deliberate edit here too, and a default plugin never needs more.

echo ""
echo "=== Core: membership ==="

assert_eq "Core ships exactly its six services on" \
    "EXIST_IS_AI_FIRECRAWL EXIST_IS_AI_OLLAMA EXIST_IS_AI_QMD EXIST_IS_SERVICES_AUTOMATION EXIST_IS_SERVICES_CODE_SERVER EXIST_IS_SERVICES_NTFY" \
    "$(grep -oE '^EXIST_IS_[A-Z_]+=true' "${REPO}/.env.exist.shared" | cut -d= -f1 | sort | xargs)"
_beyond_core="$(for n in $(sed -n 's/^PLUGIN_DEFAULTS="\(.*\)"$/\1/p' "${REPO}/src/utils/plugin.sh"); do
    grep -qx 'x-exist-project: automation' "${REPO}/workspace.example/.decree/plugins/${n}.md" 2>/dev/null || echo "$n"; done | xargs)"
assert_eq "a plugin every install starts with (PLUGIN_DEFAULTS) runs in automation, which Core ships" "" "$_beyond_core"

# ── Image updates reach a rendered compose file ───────────────────────────────
#
# A rendered compose file is written once, so _offer_image_updates is how a
# template's newer image reaches it. Pins: per-service comparison (a nested
# x-exist-gpu image is not the service's), comment kept on rewrite, and a run
# with no terminal (the opt-in pull_existential plugin) applies them without asking.

FAKE_IMG="${TMPDIR_ROOT}/fake-img"
mkdir -p "${FAKE_IMG}/services/foo"
printf 'EXIST_IS_SERVICES_FOO=true\n' > "${FAKE_IMG}/.env.shared"
cat > "${FAKE_IMG}/services/foo/docker-compose.exist.yml" <<'YAML'
services:
  foo:
    image: foo/app:2.0  # pinned
    x-exist-gpu:
      amd:
        image: foo/app:2.0-rocm
  foo-db:
    image: postgres:17
x-exist-volumes:
  foo_data: {}
YAML
cat > "${FAKE_IMG}/services/foo/docker-compose.yml" <<'YAML'
services:
  foo:
    image: foo/app:1.0  # pinned
    x-exist-gpu:
      amd:
        image: foo/app:1.0-rocm
  foo-db:
    image: postgres:17
x-exist-volumes:
  foo_data: {}
YAML

assert_eq "_image_lines lists each service's own image" \
    "foo foo/app:2.0 foo-db postgres:17" \
    "$(_source_existential "$FAKE_IMG" "_image_lines '${FAKE_IMG}/services/foo/docker-compose.exist.yml'" | xargs)"

_out="$(_source_existential "$FAKE_IMG" "_offer_image_updates" </dev/null 2>&1)"
assert_eq "a changed image is listed" "1" "$(grep -cF 'foo: foo/app:1.0 → foo/app:2.0' <<< "$_out")"
assert_eq "...an unchanged one is not" "" "$(grep -F 'foo-db' <<< "$_out" || true)"
assert_eq "...and without a terminal (pull-existential) it is rewritten, comment kept" "1" \
    "$(grep -c '^    image: foo/app:2.0  # pinned$' "${FAKE_IMG}/services/foo/docker-compose.yml")"
assert_eq "...and leaves the nested gpu image alone" "1" \
    "$(grep -c 'image: foo/app:1.0-rocm' "${FAKE_IMG}/services/foo/docker-compose.yml")"
assert_eq "...and the other services" "1" \
    "$(grep -c '^    image: postgres:17$' "${FAKE_IMG}/services/foo/docker-compose.yml")"
assert_eq "...after which nothing is offered" "" \
    "$(_source_existential "$FAKE_IMG" "_offer_image_updates" </dev/null 2>&1)"

assert_eq "the decree image's context hash is stable" \
    "$(_source_existential "$REPO" "adhoc_context_hash")" "$(_source_existential "$REPO" "adhoc_context_hash")"
assert_eq "...and a number" "1" "$(_source_existential "$REPO" "adhoc_context_hash" | grep -cE '^[0-9]+$')"

# ── NAS folders are checked before docker-compose.yml is written ──────────────
#
# _check_nas mounts each NAS folder as EXIST_PUID and stops the build on one it
# cannot use. The stub plays the NAS: the folder's path picks what the probe sees
# ("<owner> <mode> <wrote> <chmodded> <read>"), or a failed mount.

FAKE_NAS="${TMPDIR_ROOT}/fake-nas"
mkdir -p "$FAKE_NAS"
_nas_stub='docker() {
    local a
    case "$1 $2" in
        "volume create") for a in "$@"; do [[ "$a" == device=:* ]] && echo "${a#device=:}" > "'"$FAKE_NAS"'/dev"; done; return 0 ;;
        "run --rm") case "$(cat "'"$FAKE_NAS"'/dev")" in
            /good)    echo "1000:1000 770 1 1 1" ;;
            /share)   echo "3000:3000 777 1 0 1" ;;
            /photos)  echo "3000:3000 555 0 0 1" ;;
            /locked)  echo "3000:3000 700 0 0 0" ;;
            /bad)     echo "3000:3000 755 0 0 1" ;;
            /rootish) echo "0:0 777 1 0 1" ;;
            /missing) echo "mounting :/missing: no such file or directory" >&2; return 125 ;;
        esac ;;
    esac
}
DOCKER_CMD=docker'

printf 'EXIST_NFS_ADDRESS=none\nEXIST_NFS_PATH_FOO_DATA=/bad\n' > "${FAKE_NAS}/.env.shared"
assert_eq "no NAS: nothing is checked" "" "$(_source_existential "$FAKE_NAS" "${_nas_stub}; _check_nas" 2>&1)"

printf 'EXIST_NFS_ADDRESS=10.0.0.5\nEXIST_PUID=1000\nEXIST_PGID=1000\nEXIST_NFS_PATH_FOO_DATA=/good\nEXIST_NFS_SHARE_FOO=/share\nEXIST_NFS_PATH_BAR_DATA=none\n' \
    > "${FAKE_NAS}/.env.shared"
_rc=0; _out="$(_source_existential "$FAKE_NAS" "${_nas_stub}; _check_nas" 2>&1)" || _rc=$?
assert_eq "an owned _data and a writable _share pass" "0" "$_rc"
assert_eq "...each named" "2" "$(grep -c '✓' <<< "$_out")"

printf 'EXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_PATH_FOO_DATA=/bad\nEXIST_NFS_PATH_BAZ_DATA=/rootish\nEXIST_NFS_PATH_QUX_DATA=/missing\n' \
    > "${FAKE_NAS}/.env.shared"
_rc=0; _out="$(_source_existential "$FAKE_NAS" "${_nas_stub}; _check_nas" 2>&1)" || _rc=$?
assert_eq "a folder it cannot use stops the build" "1" "$_rc"
assert_eq "...saying the compose file was not written" "1" "$(grep -c 'docker-compose.yml was not written' <<< "$_out")"
assert_eq "...with the chown for the wrong owner" "1" "$(grep -c 'chown 1000:1000 /bad && chmod 770 /bad' <<< "$_out")"
assert_eq "...and the Mapall to that owner" "1" "$(grep -c 'Mapall user:group 3000:3000' <<< "$_out")"
assert_eq "...a writable _data that will not chmod is still a failure" "1" "$(grep -c 'cannot change its mode' <<< "$_out")"
assert_eq "...never a Mapall to root" "1" "$(grep -c 'Mapall' <<< "$_out")"
assert_eq "...and a mount that fails says why" "1" "$(grep -c 'could not mount it: mounting :/missing' <<< "$_out")"

# A volume every template mounts `:ro` needs only a read.
mkdir -p "${FAKE_NAS}/services/foo"
printf 'services:\n  foo:\n    volumes:\n      - foo_photos_share:/photos:ro\n' > "${FAKE_NAS}/services/foo/docker-compose.exist.yml"
printf 'EXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_SHARE_FOO_PHOTOS=/photos\n' > "${FAKE_NAS}/.env.shared"
_rc=0; _out="$(_source_existential "$FAKE_NAS" "${_nas_stub}; _check_nas" 2>&1)" || _rc=$?
assert_eq "a read-only share it can read passes without a write" "0" "$_rc"
printf 'EXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_SHARE_FOO_PHOTOS=/locked\n' > "${FAKE_NAS}/.env.shared"
_rc=0; _out="$(_source_existential "$FAKE_NAS" "${_nas_stub}; _check_nas" 2>&1)" || _rc=$?
assert_eq "...one it cannot read stops the build" "1" "$_rc"
assert_eq "...with a read grant, not a chown" "1" "$(grep -c 'chmod -R a+rX /locked' <<< "$_out")"
printf '      - foo_photos_share:/rw\n' >> "${FAKE_NAS}/services/foo/docker-compose.exist.yml"
printf 'EXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_SHARE_FOO_PHOTOS=/photos\n' > "${FAKE_NAS}/.env.shared"
_rc=0; _out="$(_source_existential "$FAKE_NAS" "${_nas_stub}; _check_nas" 2>&1)" || _rc=$?
assert_eq "...but one writable mount anywhere still needs a write" "1" "$_rc"

# Rootless podman: the host's mount at /mnt/existential/<name>, checked through a bind. The stub's
# findmnt plays the host: /good is mounted, /photos is not.
_host_stub='podman() { [[ "$1 $2" == "run --rm" ]] && echo "1000:1000 770 1 1 1"; return 0; }
findmnt() { local m="${@: -1}"; [[ "$m" == */existential/foo_data ]] && echo "10.0.0.5:/good"; return 0; }
DOCKER_CMD=podman; ROOTLESS_PODMAN=true'
printf 'EXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_PATH_FOO_DATA=/good\n' > "${FAKE_NAS}/.env.shared"
_rc=0; _out="$(_source_existential "$FAKE_NAS" "${_host_stub}; _check_nas" 2>&1 </dev/null)" || _rc=$?
assert_eq "rootless podman: a folder the host has mounted passes" "0" "$_rc"
printf 'services:\n  foo:\n    volumes:\n      - foo_photos_share:/photos:ro\n' > "${FAKE_NAS}/services/foo/docker-compose.exist.yml"
printf 'EXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_SHARE_FOO_PHOTOS=/photos\n' > "${FAKE_NAS}/.env.shared"
_rc=0; _out="$(_source_existential "$FAKE_NAS" "${_host_stub}; _check_nas" 2>&1 </dev/null)" || _rc=$?
assert_eq "...one it has not stops the build" "1" "$_rc"
assert_eq "...showing the fstab line, read-only for a :ro volume" "1" \
    "$(grep -c "10.0.0.5:/photos /mnt/existential/foo_photos_share nfs ro,_netdev,nofail 0 0" <<< "$_out")"
_rc=0; _out="$(_source_existential "$FAKE_NAS" "${_host_stub}; EXIST_HOST_ADDRESS=10.0.0.9; _check_nas" 2>&1 </dev/null)" || _rc=$?
assert_eq "...but in automation-host, where the host's mounts are out of sight, nothing is checked" "0:" "${_rc}:${_out}"

# ── Section: run_initials ─────────────────────────────────────────────────────
# An exist.initial.sh that reads stdin (a docker compose run does) must not eat the
# list of services still to initialize.

echo ""
echo "=== run_initials ==="

FAKE_INIT="$(make_fake_repo initials)"
printf 'EXIST_IS_SERVICES_AUTOMATION=true\nEXIST_IS_SERVICES_MEALIE=true\n' > "${FAKE_INIT}/.env.shared"
echo 'cat >/dev/null' > "${FAKE_INIT}/services/automation/exist.initial.sh"
echo 'touch "$(dirname "$0")/ran"' > "${FAKE_INIT}/services/mealie/exist.initial.sh"
_source_existential "$FAKE_INIT" "run_initials" >/dev/null 2>&1
if [[ -f "${FAKE_INIT}/services/mealie/ran" ]]; then
    _ok "run_initials: a script that reads stdin does not stop the ones after it"
else
    _fail "run_initials: a script that reads stdin does not stop the ones after it" "services/mealie's exist.initial.sh never ran"
fi

# Self-check canary: TEST_SELFCHECK=1 forces one failure so this suite's own
# FAIL→non-zero-exit path is itself testable (src/test/run-all.sh selfcheck).
[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

# ── Summary ───────────────────────────────────────────────────────────────────

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
if [[ "${#FAIL_NAMES[@]}" -gt 0 ]]; then
    echo "Failed:"
    printf '  - %s\n' "${FAIL_NAMES[@]}"
fi

[[ "$FAIL" -eq 0 ]]
