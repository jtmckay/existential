#!/usr/bin/env bash
# test-repo-lease.sh — the repo_lease plugin's lib, against a scratch checkout with an upstream:
#
#   refused   another branch, an uncommitted change, a local commit: nothing held, nothing touched
#   release   what the holder changed or committed goes; a pull it made stays; main, clean;
#             an untracked file is never a refusal, and never deleted
#   held      a second taker waits, and gives up after REPO_LEASE_WAIT
#   stale     a lease whose holder is gone is taken over
#
# Everything is written under a temp dir, removed in the trap.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
[[ -f "${REPO_DIR}/.env.exist.shared" ]] || REPO_DIR="/repo"

PASS=0; FAIL=0; FAIL_NAMES=()
_ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
_fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); }
assert_eq()  { if [[ "$2" == "$3" ]]; then _ok "$1"; else _fail "$1" "expected=$2 got=$3"; fi; }
assert_has() { if [[ "$2" == *"$3"* ]]; then _ok "$1"; else _fail "$1" "missing: $3"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
LIB="${TMP}/repo_lease.sh"
awk '/^  repo_lease\.sh: \|$/ { f = 1; next } f && /^[^ ]/ { exit } f { sub(/^    /, ""); print }' \
    "${REPO_DIR}/workspace.example/.decree/plugins/repo_lease.md" > "$LIB"

g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }
g init -q --bare "${TMP}/up.git"
g clone -q "${TMP}/up.git" "${TMP}/co" 2>/dev/null
C="${TMP}/co"
( cd "$C" && printf '.decree/cache/\n' > .gitignore && echo 1 > f && g add -A && g commit -qm one && g push -q origin HEAD:main 2>/dev/null )
# Upstream one ahead, as a pull would find it.
g clone -q "${TMP}/up.git" "${TMP}/other" 2>/dev/null
( cd "${TMP}/other" && echo 2 > f && g commit -qam two && g push -q origin HEAD:main 2>/dev/null )
( cd "$C" && g fetch -q )

# shellcheck source=/dev/null
lease() { ( cd "$C" && . "$LIB" && "$@" ); }

echo "=== refused ==="
( cd "$C" && g checkout -qb work )
out="$(lease repo_lease_take 2>&1)"; rc=$?
assert_eq "another branch: refused" "1" "$rc"
assert_has "...and it says why" "$out" "not on main"
assert_eq "...nothing held" "no" "$([[ -d "${C}/.decree/cache/repo.lease" ]] && echo yes || echo no)"
( cd "$C" && g checkout -q main && echo mine > f )
out="$(lease repo_lease_take 2>&1)"; rc=$?
assert_eq "an uncommitted change: refused" "1" "$rc"
assert_has "...and it says why" "$out" "uncommitted"
assert_eq "...and the change is left alone" "mine" "$(cat "${C}/f")"
( cd "$C" && g checkout -q f && echo 3 > g && g add g && g commit -qm local )
out="$(lease repo_lease_take 2>&1)"; rc=$?
assert_eq "a local commit: refused" "1" "$rc"
assert_has "...and it says why" "$out" "commits upstream does not"
( cd "$C" && g reset -q --hard HEAD~1 )
mkdir -p "${C}/old_data" && echo keep > "${C}/old_data/db"
out="$(lease bash -c '. "$1"; repo_lease_take && repo_lease_release' _ "$LIB" 2>&1)"; rc=$?
assert_eq "an untracked folder (old data): not a reason to refuse" "0" "$rc"
assert_eq "...and still there after" "keep" "$(cat "${C}/old_data/db" 2>/dev/null)"
rm -rf "${C}/old_data"

echo ""; echo "=== release ==="
lease bash -c '. "$1"; repo_lease_take; echo junk > f; echo new > untracked; g() { git -c user.name=t -c user.email=t@t "$@"; }; g checkout -qb side; g commit -qam side; repo_lease_release' _ "$LIB"
assert_eq "what the holder changed and committed goes: main" "main" "$(cd "$C" && git symbolic-ref --short HEAD)"
assert_eq "...no tracked file changed" "" "$(cd "$C" && git status --porcelain -uno)"
assert_eq "...and an untracked file is never deleted" "new" "$(cat "${C}/untracked")"
rm -f "${C}/untracked"
assert_eq "...at the commit it found" "1" "$(cat "${C}/f")"
assert_eq "...and given back" "no" "$([[ -d "${C}/.decree/cache/repo.lease" ]] && echo yes || echo no)"
lease bash -c '. "$1"; repo_lease_take; git merge -q --ff-only "@{u}"; repo_lease_release' _ "$LIB"
assert_eq "a pull the holder made stays" "2" "$(cat "${C}/f")"
assert_eq "...ready to pull again" "" "$(cd "$C" && git status --porcelain; git rev-list "HEAD..@{u}")"
assert_eq "release when not held does nothing" "0" "$(lease repo_lease_release; echo $?)"

echo ""; echo "=== held ==="
mkdir -p "${C}/.decree/cache/repo.lease"; echo $$ > "${C}/.decree/cache/repo.lease/pid"; date +%s > "${C}/.decree/cache/repo.lease/since"
echo "pull_existential R1" > "${C}/.decree/cache/repo.lease/who"
out="$(REPO_LEASE_WAIT=0 lease repo_lease_take 2>&1)"; rc=$?
assert_eq "held by a live holder: the second waits, then gives up" "1" "$rc"
assert_has "...naming who holds it" "$out" "pull_existential R1"

echo ""; echo "=== stale ==="
( sleep 0 & echo $! > "${C}/.decree/cache/repo.lease/pid"; wait )
out="$(lease repo_lease_take 2>&1)"; rc=$?
assert_eq "a holder that is gone is taken over" "0" "$rc"
assert_has "...and it says so" "$out" "taking over"
rm -rf "${C}/.decree/cache/repo.lease"

[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
if [ "$FAIL" -gt 0 ]; then echo "Failed:"; for n in "${FAIL_NAMES[@]}"; do echo "  - $n"; done; exit 1; fi
