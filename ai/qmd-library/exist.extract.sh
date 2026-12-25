#!/usr/bin/env bash
# qmd-library — write a collection from a Kiwix ZIM file: each article one Markdown file.
#
#   ./existential.sh run qmd-library extract <zim file> [collection] [limit]
#
# <zim file> is a name in kiwix_share (the NAS's Kiwix folder), the collection a folder of
# qmd_library_data (default: the file's name up to its first `_`, so wikipedia_en_all_maxi_…
# → wikipedia), and the limit a number of articles for a trial. Run it again on a newer file:
# only the articles that changed are written, and a whole run deletes the ones gone, so the
# next index pass and embed lease redo only those. A whole run stopped part-way (or by the disk
# filling to QMD_LIBRARY_MIN_FREE_GB) goes on from where it was when run again on the same file. It runs as a one-off qmd-library
# container, the library mounted writable at /out (the server's own mount is read-only).
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "${REPO}/src/utils/adhoc.sh"
adhoc_detect_runtime

zim="${1:?usage: extract <zim file> [collection] [limit]}"
col="${2:-${zim%%_*}}"
col="${col%.zim}"
limit="${3:-}"
[[ "$col" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "A collection's name is letters, digits, - and _: ${col}" >&2; exit 1; }
out="${REPO}/volumes/qmd_library_data"
mkdir -p "${out}/${col}"

cd "$REPO"
# At the lowest CPU and disk priority: a whole Wikipedia is hours of both.
"$DOCKER_CMD" compose run --rm --no-deps -T --entrypoint ionice \
    -v "${out}:/out:z" qmd-library \
    -c 3 nice -n 19 node /opt/zim/zim-to-md.ts "/zim/${zim}" "/out/${col}" ${limit}
echo "Collection ${col}: ${out}/${col}. It is searched once listed in QMD_LIBRARY_COLLECTIONS (ai/qmd-library/.env) and qmd-library restarts:"
echo "  ${DOCKER_CMD} restart qmd-library"
