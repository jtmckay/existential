#!/bin/sh
# kiwix-update.sh — fetch the newest copy of each ZIM in KIWIX_ZIMS into /data, then
# serve it. Runs inside the kiwix container (busybox sh, wget, sha256sum, kiwix-manage),
# started by the kiwix_update host plugin:
#
#   docker exec kiwix sh /scripts/kiwix-update.sh
#
# KIWIX_ZIMS is space-separated <folder>/<name> pairs from the mirror's tree, such as
# wikipedia/wikipedia_en_all_maxi: the newest <name>_<YYYY-MM>.zim there is the one kept.
# A new copy downloads beside the old one (resumed, if a run was cut off), must match the
# sha256 Kiwix publishes for it, and is served before the old one is deleted, so the
# library never goes dark. A copy that does not fit in /data is refused before a byte
# is written.
set -eu
MIRROR="${KIWIX_MIRROR:-https://download.kiwix.org/zim}"
ZIMS="${KIWIX_ZIMS:-wikipedia/wikipedia_en_all_maxi}"
cd /data

fail() { echo "kiwix-update: $*" >&2; exit 1; }

keep=""
for z in $ZIMS; do
    dir="${z%/*}" name="${z##*/}"
    latest="$(wget -qO- "${MIRROR}/${dir}/" | grep -oE "${name}_[0-9]{4}-[0-9]{2}\.zim" | sort -u | tail -n 1)" ||
        fail "no answer from ${MIRROR}/${dir}/"
    [ -n "$latest" ] || fail "${MIRROR}/${dir}/ lists no ${name}_<YYYY-MM>.zim"
    keep="${keep} ${latest}"
    if [ -f "$latest" ]; then
        echo "kiwix-update: ${latest} is the newest"
        continue
    fi

    url="${MIRROR}/${dir}/${latest}"
    want="$(wget -qO- "${url}.sha256" | awk '{print $1}')"
    [ "${#want}" -eq 64 ] || fail "no sha256 published at ${url}.sha256"
    size="$(wget -S --spider "$url" 2>&1 | awk 'tolower($1) == "content-length:" {n = $2} END {print n + 0}')"
    [ "$size" -gt 0 ] || fail "${url} gives no size"
    have=0
    [ ! -f "${latest}.part" ] || have="$(wc -c <"${latest}.part")"
    free=$(($(df -Pk . | awk 'NR == 2 {print $4}') * 1024))
    [ $((size - have)) -lt "$free" ] ||
        fail "${latest} is $((size / 1073741824)) GiB and /data has $((free / 1073741824)) GiB free: it goes on the NAS (EXIST_NFS_PATH_KIWIX_DATA)"

    echo "kiwix-update: downloading ${latest}, $((size / 1073741824)) GiB$([ "$have" -eq 0 ] || echo ", resuming at $((have / 1073741824)) GiB")"
    wget -q -c -O "${latest}.part" "$url" || fail "the download of ${latest} stopped; the next run resumes it"
    [ "$(wc -c <"${latest}.part")" -eq "$size" ] || fail "${latest} came down short; the next run resumes it"
    echo "kiwix-update: checking ${latest} against its sha256"
    got="$(sha256sum "${latest}.part" | awk '{print $1}')"
    if [ "$got" != "$want" ]; then
        rm -f "${latest}.part"
        fail "${latest} does not match its published sha256: deleted, and the next run downloads it again"
    fi
    mv "${latest}.part" "$latest"
    echo "kiwix-update: ${latest} verified"
done

# The library is the newest copy of each, written beside the old one and moved into place:
# kiwix-serve (--monitorLibrary) reloads it, and nothing is served from a file being deleted.
rm -f library.new.xml
for f in $keep; do kiwix-manage library.new.xml add "$f" >/dev/null || fail "kiwix-manage could not add ${f}"; done
if [ -f library.xml ] && cmp -s library.new.xml library.xml; then
    rm -f library.new.xml
else
    mv library.new.xml library.xml
    echo "kiwix-update: serving${keep}"
    sleep 30
fi

# Then every older copy of the same name goes.
for z in $ZIMS; do
    name="${z##*/}"
    for f in "${name}"_*.zim; do
        [ -f "$f" ] || continue
        case " ${keep} " in *" ${f} "*) continue ;; esac
        printf '%s\n' "$f" | grep -qE "^${name}_[0-9]{4}-[0-9]{2}\.zim$" || continue
        rm -f "$f"
        echo "kiwix-update: removed ${f}"
    done
done
