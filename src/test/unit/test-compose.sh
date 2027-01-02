#!/usr/bin/env bash
# test-compose.sh — unit tests for src/generate-compose.ts.
#
# Black-box: builds throwaway fixture repos under a temp dir, runs the real
# generate-compose.ts via tsx against them, and asserts the merged
# docker-compose.yml / master .env. Covers service discovery, relative-path
# adjustment, materialisation of every declared volume into a host bind mount,
# placement from the service's `x-exist-volumes` block (`nfs: true` mounted from
# the NAS by Compose when it has a path, everything else staying local), the hard
# error when a mounted volume is undeclared or a NAS path is missing, the network
# mode, the empty case, and archiving.
#
# Needs tsx + js-yaml — only present inside existential-adhoc. Skips cleanly
# elsewhere. Read-only re: the real repo. Invoked by ./existential.sh test.

set -euo pipefail

GC="/src/generate-compose.ts"

if ! command -v tsx >/dev/null 2>&1 || [[ ! -f "$GC" ]]; then
    echo "skipped — tsx/generate-compose not available (run inside existential-adhoc)"
    exit 0
fi

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

PASS=0; FAIL=0; FAIL_NAMES=()
_ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
_fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); }

assert_eq()           { if [[ "$2" == "$3" ]]; then _ok "$1"; else _fail "$1" "expected=$2 got=$3"; fi; }
assert_contains()     { if grep -qF -- "$2" <<<"$3"; then _ok "$1"; else _fail "$1" "missing: $2"; fi; }
assert_not_contains() { if grep -qF -- "$2" <<<"$3"; then _fail "$1" "unexpected: $2"; else _ok "$1"; fi; }
assert_file()         { if [[ -f "$2" ]]; then _ok "$1"; else _fail "$1" "no such file: $2"; fi; }
assert_no_file()      { if [[ -f "$2" ]]; then _fail "$1" "unexpected file: $2"; else _ok "$1"; fi; }

# Fresh fixture repo with one service (services/foo) exercising every volume
# shape: relative bind, named volume, absolute path, and an NFS volume.
new_repo() {
    local d; d="$(mktemp -d "$TMP/repo.XXXXXX")"
    mkdir -p "$d/services/foo"
    cat > "$d/services/foo/docker-compose.yml" <<'YAML'
services:
  foo:
    image: foo:1
    volumes:
      - ./data:/data
      - named_vol:/cache
      - /abs/host:/abs
      - foo_nfs:/srv
x-exist-volumes:
  named_vol: {}
  foo_nfs: { nfs: true }
YAML
    echo "$d"
}

# ── Enabled service: merge + path adjustment + bind materialisation ───────────

repo="$(new_repo)"
printf 'EXIST_IS_SERVICES_FOO=true\n' > "$repo/.env.shared"
err="$(tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" 2>&1 >/dev/null)" || true
assert_contains "reports the enabled service" "Enabled (1): services/foo" "$err"
assert_file "writes docker-compose.yml" "$repo/docker-compose.yml"
assert_file "writes master .env" "$repo/.env"

compose="$(cat "$repo/docker-compose.yml" 2>/dev/null || true)"
assert_contains "merged service present" "foo:" "$compose"
assert_contains "relative bind rewritten under service dir" "./services/foo/data:/data" "$compose"
assert_contains "absolute path left unchanged" "/abs/host:/abs" "$compose"
# Named & NFS volumes both materialise as local host bind mounts (no NAS address set).
assert_contains "named volume materialised as local bind" "/host/realrepo/volumes/named_vol:/cache" "$compose"
assert_contains "nfs volume materialised as local bind (no NAS)" "/host/realrepo/volumes/foo_nfs:/srv" "$compose"
assert_not_contains "no x-exist-volumes block survives" "x-exist-volumes" "$compose"
assert_not_contains "no volume spec keys survive" "nfs: true" "$compose"
# Top-level volumes section is dropped entirely (no Docker-managed volumes).
assert_not_contains "top-level named_vol declaration removed" "named_vol: {}" "$compose"
assert_contains "default network is a bridge" "driver: bridge" "$compose"
assert_eq "every container's log is capped" "json-file 10m 3" \
    "$(yq -r '.services.foo.logging | [.driver, .options["max-size"], .options["max-file"]] | join(" ")' "$repo/docker-compose.yml")"
# The local bind directory is created (as the host user) so Docker doesn't make it as root.
assert_dir() { if [[ -d "$2" ]]; then _ok "$1"; else _fail "$1" "no such dir: $2"; fi; }
assert_dir "local bind dir created for named volume" "$repo/volumes/named_vol"
assert_dir "local bind dir created for nfs volume" "$repo/volumes/foo_nfs"

envout="$(cat "$repo/.env" 2>/dev/null || true)"
assert_contains "master .env carries the do-not-edit header" "DO NOT EDIT" "$envout"

# ── A service off here is the controller's ────────────────────────────────────
repo="$(new_repo)"
mkdir -p "$repo/ai/ollama" "$repo/ai/model-gateway" "$repo/services/ntfy" "$repo/hosting/loki" "$repo/.decree"
touch "$repo/ai/ollama/docker-compose.exist.yml" "$repo/ai/model-gateway/docker-compose.exist.yml" "$repo/services/ntfy/docker-compose.exist.yml" \
    "$repo/hosting/loki/docker-compose.exist.yml" "$repo/services/foo/docker-compose.exist.yml"
printf 'EXIST_IS_SERVICES_FOO=true\nEXIST_MODEL_URL=http://ollama:11434/v1\nEXIST_NTFY_URL=http://ntfy:80\nEXIST_MINE=https://mine.example/v1\nEXIST_FOO_URL=http://foo:80\n' > "$repo/.env.shared"
tsx "$GC" "$repo" >/dev/null 2>&1 || true
assert_contains "no controller: addresses stay" "EXIST_MODEL_URL=http://ollama:11434/v1" "$(cat "$repo/.env")"
echo 'EXIST_CONTROLLER=192.168.1.10' >> "$repo/.env.shared"
tsx "$GC" "$repo" >/dev/null 2>&1 || true
assert_contains "a controller named by address, not domain: addresses stay" "EXIST_MODEL_URL=http://ollama:11434/v1" "$(cat "$repo/.env")"
sed -i.bak 's/^EXIST_CONTROLLER=.*/EXIST_CONTROLLER=i.example/' "$repo/.env.shared"
tsx "$GC" "$repo" >/dev/null 2>&1 || true
envout="$(cat "$repo/.env" 2>/dev/null || true)"
assert_contains "a service off here is at the controller's domain, path kept" "EXIST_MODEL_URL=https://ollama.i.example/v1" "$envout"
assert_contains "no ntfy here: notifications go to the controller's Loki" "EXIST_NTFY_URL=https://model-gateway.i.example/loki/api/v1/push" "$envout"
assert_contains "an address you set is yours" "EXIST_MINE=https://mine.example/v1" "$envout"
assert_contains "a service on here stays here" "EXIST_FOO_URL=http://foo:80" "$envout"
assert_contains "the controller's Loki, over HTTPS" "EXIST_FLEET_LOKI=https://model-gateway.i.example" "$envout"
assert_contains "the fleet's offers: the controller's fleet_registry, over HTTPS" "EXIST_FLEET_URL=https://model-gateway.i.example" "$envout"

# ── NFS volumes: Compose mounts the export ────────────────────────────────────
# A path → a top-level local volume with NFS driver_opts, mounted nocopy; `none`
# → a bind like any other; a missing path → a hard error naming the key.

nas_repo() {
    local d; d="$(mktemp -d "$TMP/repo.XXXXXX")"
    mkdir -p "$d/services/foo"
    cat > "$d/services/foo/docker-compose.yml" <<'YAML'
services:
  foo:
    image: foo:1
    volumes:
      - foo_files_data:/files:Z
      - foo_themes_data:/themes
      - foo_photos_share:/photos
      - foo_sql_data:/sql
x-exist-volumes:
  foo_files_data: { nfs: true }
  foo_themes_data: { nfs: true }
  foo_photos_share: { nfs: true }
  foo_sql_data: { db: true }
YAML
    echo "$d"
}

repo="$(nas_repo)"
printf 'EXIST_IS_SERVICES_FOO=true\nEXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_PATH_FOO_FILES_DATA=/tank/cloud\nEXIST_NFS_PATH_FOO_THEMES_DATA=none\nEXIST_NFS_SHARE_FOO_PHOTOS=/tank/photos\n' > "$repo/.env.shared"
err="$(tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" 2>&1 >/dev/null)" || true
compose="$(cat "$repo/docker-compose.yml" 2>/dev/null || true)"
nas="$(sed -n '/^volumes:/,$p' <<<"$compose")"
assert_contains "nas volume is a top-level volume" "foo_files_data:" "$nas"
assert_contains "nas volume is type nfs" "type: nfs" "$nas"
assert_contains "nas volume names the address" "addr=10.0.0.5,rw,nfsvers=4" "$nas"
assert_contains "nas volume names its folder" "device: ':/tank/cloud'" "$nas"
assert_contains "nas volume is mounted nocopy, bind options dropped" "foo_files_data:/files:nocopy" "$compose"
assert_contains "a _share reads EXIST_NFS_SHARE_<NAME>" "device: ':/tank/photos'" "$nas"
assert_contains "none stays a bind" "/host/realrepo/volumes/foo_themes_data:/themes" "$compose"
assert_not_contains "none is not a top-level volume" "foo_themes_data:" "$nas"
assert_contains "db volume stays a bind" "/host/realrepo/volumes/foo_sql_data:/sql" "$compose"
assert_no_dir() { if [[ -d "$2" ]]; then _fail "$1" "unexpected dir: $2"; else _ok "$1"; fi; }
assert_no_dir "no local dir for a nas volume" "$repo/volumes/foo_files_data"

# Rootless podman cannot mount NFS: the host's mount at /mnt/existential/<name>, bound rslave.
repo="$(nas_repo)"
printf 'EXIST_IS_SERVICES_FOO=true\nEXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_PATH_FOO_FILES_DATA=/tank/cloud\nEXIST_NFS_PATH_FOO_THEMES_DATA=none\nEXIST_NFS_SHARE_FOO_PHOTOS=/tank/photos\n' > "$repo/.env.shared"
ROOTLESS_PODMAN=true tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" >/dev/null 2>&1 || true
compose="$(cat "$repo/docker-compose.yml" 2>/dev/null || true)"
assert_contains "rootless podman: a nas volume binds the host's mount, rslave, no relabel" "/mnt/existential/foo_files_data:/files:rslave" "$compose"
assert_contains "rootless podman: a _share too" "/mnt/existential/foo_photos_share:/photos:rslave" "$compose"
if grep -q '^volumes:' <<<"$compose"; then _fail "rootless podman: no top-level nfs volume"
else _ok "rootless podman: no top-level nfs volume"; fi

repo="$(nas_repo)"
printf 'EXIST_IS_SERVICES_FOO=true\nEXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_PATH_FOO_FILES_DATA=/tank/cloud\nEXIST_NFS_PATH_FOO_THEMES_DATA=none\nEXIST_NFS_SHARE_FOO_PHOTOS=none\n' > "$repo/.env.shared"
tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" >/dev/null 2>&1 || true
assert_contains "a _share set to none stays a bind" "/host/realrepo/volumes/foo_photos_share:/photos" "$(cat "$repo/docker-compose.yml" 2>/dev/null || true)"

# An old install's host-mount key is ignored, never an error (built so the
# retired name never appears in the repo).
old_key="EXIST_NFS_HOST""_MOUNT"
for addr in none ''; do
    repo="$(nas_repo)"
    printf 'EXIST_IS_SERVICES_FOO=true\nEXIST_NFS_ADDRESS=%s\n%s=/mnt/nas\n' "$addr" "$old_key" > "$repo/.env.shared"
    tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" >/dev/null 2>&1 || true
    compose="$(cat "$repo/docker-compose.yml" 2>/dev/null || true)"
    if grep -q '^volumes:' <<<"$compose"; then _fail "address '${addr}': no top-level volumes block"
    else _ok "address '${addr}': no top-level volumes block"; fi
    assert_contains "address '${addr}': nfs volume binds locally" "/host/realrepo/volumes/foo_files_data:/files" "$compose"
done

repo="$(nas_repo)"
printf 'EXIST_IS_SERVICES_FOO=true\nEXIST_NFS_ADDRESS=10.0.0.5\nEXIST_NFS_PATH_FOO_THEMES_DATA=none\n' > "$repo/.env.shared"
rc=0
err="$(tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" 2>&1 >/dev/null)" || rc=$?
[[ "$rc" -ne 0 ]] && _ok "missing nas path exits non-zero" || _fail "missing nas path exits non-zero" "exit was 0"
assert_contains "missing nas path names the key" "EXIST_NFS_PATH_FOO_FILES_DATA" "$err"
assert_no_file "no compose written for a missing nas path" "$repo/docker-compose.yml"

# ── The exist network is always Compose's own ─────────────────────────────────

repo="$(new_repo)"
printf 'EXIST_IS_SERVICES_FOO=true\n' > "$repo/.env.shared"
tsx "$GC" "$repo" docker-compose.yml >/dev/null 2>&1 || true
compose="$(cat "$repo/docker-compose.yml" 2>/dev/null || true)"
assert_not_contains "the exist network is never external" "external: true" "$compose"

# ── Alloy is made again when its config changes ───────────────────────────────
# It reads its config only at start; the hash in its definition is what `up -d` acts on.
repo="$(new_repo)"
printf 'EXIST_IS_SERVICES_FOO=true\n' > "$repo/.env.shared"
cat > "$repo/services/foo/docker-compose.yml" <<'YAML'
services:
  foo:
    image: foo:1
    volumes: [./foo.conf:/etc/foo.conf:ro]
  foo-alloy:
    image: docker.io/grafana/alloy:v1
    volumes: [./foo.alloy:/etc/alloy/config.alloy:ro, ../../:/repo:ro]
YAML
_label() { tsx "$GC" "$repo" docker-compose.yml /host/realrepo >/dev/null 2>&1; grep 'exist.config:' "$repo/docker-compose.yml"; }
echo a > "$repo/services/foo/foo.alloy"; echo a > "$repo/services/foo/foo.conf"
one="$(_label)"; again="$(_label)"
echo b > "$repo/services/foo/foo.alloy"; two="$(_label)"
assert_eq "alloy, and only alloy, carries its config's hash" "1" "$(grep -c . <<<"$one")"
assert_eq "...the same while the config is" "$one" "$again"
assert_eq "...another when it changes" "changed" "$([[ "$one" != "$two" ]] && echo changed || echo same)"

# ── No services enabled ───────────────────────────────────────────────────────

repo="$(new_repo)"
printf 'EXIST_IS_SERVICES_FOO=false\n' > "$repo/.env.shared"
rc=0
err="$(tsx "$GC" "$repo" docker-compose.yml 2>&1 >/dev/null)" || rc=$?
assert_contains "empty selection reports nothing enabled" "No services enabled" "$err"
[[ "$rc" -eq 0 ]] && _ok "empty selection exits 0" || _fail "empty selection exits 0" "got rc=$rc"
assert_no_file "no compose written when nothing enabled" "$repo/docker-compose.yml"

# ── Existing compose is archived, not clobbered ───────────────────────────────

repo="$(new_repo)"
printf 'EXIST_IS_SERVICES_FOO=true\n' > "$repo/.env.shared"
tsx "$GC" "$repo" docker-compose.yml >/dev/null 2>&1 || true   # first write
tsx "$GC" "$repo" docker-compose.yml >/dev/null 2>&1 || true   # second → archive first
# Archives live under archive/docker-compose/, NOT loose in archive/ and not in
# the repo root. Their own subdirectory because they rotate on every run, while
# `./existential.sh reset` writes one archive/<timestamp>/ directory per reset —
# two different things that read as one muddle when they share a folder.
archived="$(find "$repo/archive/docker-compose" -name 'docker-compose-*.yml' -type f 2>/dev/null | head -1)"
if [[ -n "$archived" ]]; then _ok "previous compose archived on regeneration"
else _fail "previous compose archived on regeneration" "no archive/docker-compose/docker-compose-*.yml found"; fi

loose="$(find "$repo/archive" -maxdepth 1 -name 'docker-compose-*.yml' -type f 2>/dev/null | head -1)"
if [[ -z "$loose" ]]; then _ok "compose archives are not loose in archive/"
else _fail "compose archives are not loose in archive/" "found ${loose}"; fi

stray="$(find "$repo" -maxdepth 1 -name 'docker-compose-*.yml' -type f 2>/dev/null | head -1)"
if [[ -z "$stray" ]]; then _ok "archives do not land in the repo root"
else _fail "archives do not land in the repo root" "found ${stray##*/}"; fi

# ── Relative bind sources are created too ─────────────────────────────────────
#
# The one that actually bites. A missing bind source is created by the DAEMON,
# as root:root — which shadows whatever the image had at that mount point and
# leaves a directory the host user cannot delete on the next render.
# Creating it here, in adhoc under the host uid:gid, gets in first.
assert_dir "relative bind source created under the service dir" "$repo/services/foo/data"

# ── Undeclared volume is a hard error ────────────────────────────────────────
# A bare name with no x-exist-volumes entry used to fall through to a
# Docker-managed volume — opaque, re-inits from the image, wrong UID on NFS.
# It must abort generation with a message naming the fix.
repo="$(mktemp -d "$TMP/repo.XXXXXX")"
mkdir -p "$repo/services/undeclared"
cat > "$repo/services/undeclared/docker-compose.yml" <<'YAML'
services:
  undeclared:
    image: undeclared:1
    volumes:
      - mystery_data:/data
YAML
printf 'EXIST_IS_SERVICES_UNDECLARED=true\n' > "$repo/.env.shared"
set +e
err="$(tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" 2>&1 >/dev/null)"
code=$?
set -e
if [[ $code -ne 0 ]]; then _ok "undeclared volume exits non-zero"; else _fail "undeclared volume exits non-zero" "exit was 0"; fi
assert_contains "undeclared volume names the volume" "mystery_data" "$err"
assert_contains "undeclared volume names the fix" "x-exist-volumes" "$err"
assert_no_file "no compose written for an undeclared volume" "$repo/docker-compose.yml"

repo="$(mktemp -d "$TMP/repo.XXXXXX")"
mkdir -p "$repo/services/bar"
cat > "$repo/services/bar/docker-compose.yml" <<'YAML'
services:
  bar:
    image: bar:1
    volumes:
      - ./dotdir/.venv:/opt/.venv
      - ./bar-config.yml:/etc/bar.yml
      - ./secrets/.env:/work/.env
      - ../../workspace:/workspace
      - ../../../escapes:/escapes
      - $HOME/envrooted:/env
YAML
printf 'EXIST_IS_SERVICES_BAR=true\n' > "$repo/.env.shared"
tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" >/dev/null 2>&1 || true

# A dot-leading name is a directory, not an extension — .venv must be created.
assert_dir "dot-leading bind source is treated as a directory" "$repo/services/bar/dotdir/.venv"

# A source with a real file extension is a FILE mount. Creating a directory
# there would hand the container an empty dir instead of the config.
assert_no_dir "file-extension bind source is not created as a directory" "$repo/services/bar/bar-config.yml"

# .env is dot-leading like .venv but always a file: a directory fails `up`.
if [[ -f "$repo/services/bar/secrets/.env" ]]; then _ok "a .env bind source is created as a file"
else _fail "a .env bind source is created as a file" "not a file: $repo/services/bar/secrets/.env"; fi

# ../../ back to the repo root is legitimate (automation and code-server share
# workspace/ that way) and resolves inside the repo, so it is created.
assert_dir "repo-root bind source created for a ../.. path" "$repo/workspace"

# A path that escapes the repo is a template bug. Materialising it somewhere
# else on the host would hide that, so it is left alone.
assert_no_dir "escaping bind source is not created outside the repo" "$(dirname "$repo")/escapes"

# Env-rooted sources are Docker's to resolve; we cannot know the value.
assert_no_dir "env-rooted bind source is not created" "$repo/services/bar/\$HOME/envrooted"

# ── GPU vendor: reservation stripping + x-exist-gpu overlays ─────────────────
#
# The stakes: docker refuses to create a container whose device driver it cannot
# satisfy, so leaving a `driver: nvidia` reservation on a non-nvidia host takes
# `docker compose up` down for the whole stack — not just the GPU service.

new_gpu_repo() {
    local d; d="$(mktemp -d "$TMP/gpurepo.XXXXXX")"
    mkdir -p "$d/ai/gpu"
    cat > "$d/ai/gpu/docker-compose.yml" <<'YAML'
services:
  gpu:
    image: gpu:1
    environment:
      - KEEP_ME=yes
      - DEVICE=cuda
    x-exist-gpu:
      amd:
        image: gpu:1-rocm
        privileged: true
        environment:
          DEVICE: vulkan
      none:
        environment:
          DEVICE: cpu
    deploy:
      resources:
        limits:
          memory: 4G
        reservations:
          devices:
            - driver: nvidia
              count: all
              capabilities: [gpu]
YAML
    echo "$d"
}

gpu_render() {   # gpu_render <vendor-env-lines...> — echo the merged compose
    local repo; repo="$(new_gpu_repo)"
    { printf 'EXIST_IS_AI_GPU=true\n'; printf '%s\n' "$@"; } > "$repo/.env.shared"
    tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" >/dev/null 2>&1 || true
    cat "$repo/docker-compose.yml"
}

# nvidia — the templates are already correct, so this must be a no-op beyond
# dropping the overlay key itself.
out="$(gpu_render 'EXIST_GPU_VENDOR=nvidia')"
assert_contains     "nvidia keeps the device reservation"   "driver: nvidia" "$out"
assert_contains     "nvidia keeps the memory limit"         "memory: 4G"     "$out"
assert_not_contains "nvidia drops the x-exist-gpu key"      "x-exist-gpu"    "$out"
assert_not_contains "nvidia does not apply the amd image"   "gpu:1-rocm"     "$out"
assert_not_contains "nvidia does not apply amd privileges"  "privileged"     "$out"

# amd — reservation gone, overlay applied.
out="$(gpu_render 'EXIST_GPU_VENDOR=amd')"
assert_not_contains "amd strips the device reservation"     "driver: nvidia" "$out"
assert_not_contains "amd drops the x-exist-gpu key"         "x-exist-gpu"    "$out"
assert_contains     "amd applies the overlay image"         "gpu:1-rocm"     "$out"
assert_contains     "amd applies the overlay privileges"    "privileged: true" "$out"
assert_contains     "amd applies the overlay env"           "DEVICE: vulkan" "$out"
# The overlay merges into environment rather than replacing it — a vendor block
# that sets one variable must not silently drop the service's other env.
assert_contains     "amd keeps unrelated env from the template" "KEEP_ME" "$out"
# Stripping the devices list must not take the rest of deploy with it.
assert_contains     "amd keeps the memory limit"            "memory: 4G"     "$out"

# none — same strip, its own overlay.
out="$(gpu_render 'EXIST_GPU_VENDOR=none')"
assert_not_contains "none strips the device reservation"    "driver: nvidia" "$out"
assert_contains     "none applies its own overlay env"      "DEVICE: cpu"    "$out"
assert_not_contains "none does not apply the amd image"     "gpu:1-rocm"     "$out"

# No vendor answered is the shipped default, so it is what a fresh clone, CI,
# and the e2e harness all render; VRAM alone never decides it. Assuming nvidia there
# put a reservation docker cannot satisfy on every non-nvidia host, and compose
# fails the whole `up`, not just the GPU service. Guess `none` instead: the cost
# is an unanswered nvidia host running on CPU, against a stack that will not
# start for everyone else.
out="$(gpu_render)"
assert_not_contains "no GPU keys at all strips the reservation" "driver: nvidia" "$out"
assert_contains     "no GPU keys at all applies the none overlay" "DEVICE: cpu"  "$out"
out="$(gpu_render 'EXIST_VRAM_GB=8')"
assert_not_contains "VRAM with no vendor is still none, never nvidia" "driver: nvidia" "$out"

# A typo must not fail open. Defaulting to nvidia here would hand an AMD host a
# reservation its daemon cannot satisfy, and the resulting docker error points
# at capabilities, not at the misspelling.
repo="$(new_gpu_repo)"
printf 'EXIST_IS_AI_GPU=true\nEXIST_GPU_VENDOR=nvida\n' > "$repo/.env.shared"
err="$(tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" 2>&1 >/dev/null)" && rc=0 || rc=$?
assert_contains "a misspelled vendor is reported" "not one of" "$err"
[[ "${rc:-0}" -ne 0 ]] \
    && _ok "a misspelled vendor exits non-zero" \
    || _fail "a misspelled vendor exits non-zero" "render continued with an unknown vendor"
assert_no_file "a misspelled vendor writes no compose file" "$repo/docker-compose.yml"

# ── Rootless podman: x-exist-engine.rootless-podman ─────────────────────────
# userns_mode: keep-id is what rootless podman needs and what docker refuses, so it
# lands only when existential.sh says the engine is rootless podman.
repo="$(mktemp -d "$TMP/engrepo.XXXXXX")"; mkdir -p "$repo/hosting/eng"
cat > "$repo/hosting/eng/docker-compose.yml" <<'YAML'
services:
  eng:
    image: eng:1
    x-exist-engine:
      rootless-podman:
        userns_mode: keep-id
YAML
printf 'EXIST_IS_HOSTING_ENG=true\n' > "$repo/.env.shared"
ROOTLESS_PODMAN=true tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" >/dev/null 2>&1 || true
out="$(cat "$repo/docker-compose.yml")"
assert_contains     "rootless podman applies x-exist-engine.rootless-podman" "userns_mode: keep-id" "$out"
assert_not_contains "rootless podman drops the x-exist-engine key"           "x-exist-engine"       "$out"
ROOTLESS_PODMAN=false tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" >/dev/null 2>&1 || true
out="$(cat "$repo/docker-compose.yml")"
assert_not_contains "docker does not get keep-id"            "userns_mode" "$out"
assert_not_contains "docker drops the x-exist-engine key"    "x-exist-engine" "$out"

# ── AI box: x-exist-ai-box.on ───────────────────────────────────────────────
# On an AI box, a service lease_gpu starts for a lease is behind the lease profile, so
# `up -d` never starts it behind the lease; anywhere else it is an ordinary service.
repo="$(mktemp -d "$TMP/boxrepo.XXXXXX")"; mkdir -p "$repo/ai/tts"
cat > "$repo/ai/tts/docker-compose.yml" <<'YAML'
services:
  tts:
    image: tts:1
    x-exist-ai-box:
      on:
        profiles: [lease]
YAML
printf 'EXIST_IS_AI_TTS=true\nEXIST_IS_AI_AI_BOX=true\n' > "$repo/.env.shared"
tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" >/dev/null 2>&1 || true
out="$(cat "$repo/docker-compose.yml")"
assert_contains     "an AI box puts a leased service behind its profile" "- lease"        "$out"
assert_not_contains "an AI box drops the x-exist-ai-box key"             "x-exist-ai-box" "$out"
printf 'EXIST_IS_AI_TTS=true\nEXIST_IS_AI_AI_BOX=false\n' > "$repo/.env.shared"
tsx "$GC" "$repo" docker-compose.yml "/host/realrepo" >/dev/null 2>&1 || true
out="$(cat "$repo/docker-compose.yml")"
assert_not_contains "elsewhere it has no profile"              "profiles"       "$out"
assert_not_contains "elsewhere the x-exist-ai-box key is gone" "x-exist-ai-box" "$out"

# Self-check canary: TEST_SELFCHECK=1 forces one failure so this suite's own
# FAIL→non-zero-exit path is itself testable (src/test/run-all.sh selfcheck).
# automation-host holds the engine's socket (root, with docker); automation hands what it reads
# to a model. Nothing the second can write may be a mount of the first.
_mounts() { awk -v s="  $1:" '$0 == s { on = 1; next } on && /^  [a-z]/ { on = 0 } on && /^    [a-z_]+:/ { v = ($0 ~ /^    volumes:/) }
    on && v && /^      - / { sub(/^      - /, ""); print }' \
    "${REPO_DIR:-/repo}/services/automation/docker-compose.exist.yml" | sed -n 's/^\([^:]*\):\(\/[^:]*\).*/\1 \2/p'; }
_ah="$(_mounts automation-host)"
while read -r src _; do
    [[ -n "$src" && "$src" != workspace && "$src" != workspace/notes ]] || continue
    assert_not_contains "automation-host does not mount automation's ${src}" "${src} " "$_ah"$'\n'
done < <(_mounts automation)
assert_contains "...its own secrets, read-only" "./secrets-host /secrets" "$_ah"
assert_not_contains "...and no Claude config" "CLAUDE_CONFIG_DIR" "$(awk '/^  automation-host:$/ { on = 1; next } on && /^  [a-z]/ { on = 0 } on' "${REPO_DIR:-/repo}/services/automation/docker-compose.exist.yml")"

[[ "${TEST_SELFCHECK:-}" == 1 ]] && _fail "selfcheck canary (deliberate failure)"

# ── Summary ───────────────────────────────────────────────────────────────────

echo ""
echo "=== Results: ${PASS} passed, ${FAIL} failed ==="
if [[ "${#FAIL_NAMES[@]}" -gt 0 ]]; then
    echo "Failed:"
    printf '  - %s\n' "${FAIL_NAMES[@]}"
fi

[[ "$FAIL" -eq 0 ]]
