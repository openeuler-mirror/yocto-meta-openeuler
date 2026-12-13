#!/bin/bash
# Shared-cache maintenance for the GitCode runner cache root.
#
# Usage: cache_maintenance.sh <action>
#   inventory     read-only; enumerate the top-level entries of the
#                 shared src root with sizes, types and git origins,
#                 so dead directories are identifiable
#   purge_sstate  destructive; rename sstate-cache and the hashserve
#                 database aside, then delete them. Requires
#                 PURGE_CONFIRM=yes. The rename empties the cache
#                 atomically for concurrent builds; deleting the
#                 moved-aside tree is best effort.
#   purge_legacy  destructive; delete the top-level per-package source
#                 checkouts left by the pre-oebuild fetch layout and by
#                 oebuild manifest download. Master fetches sources
#                 under openeuler/ only, so these are dead weight.
#                 Requires PURGE_CONFIRM=yes; non-git entries are kept.
#   hashserve     start the shared hash equivalence server (database
#                 next to sstate-cache) and verify a report/query
#                 round-trip against it
#   sstate_stats  read-only; report object counts, per-arch sizes and
#                 duplicate variants in the shared sstate-cache
#
# The branch source tree is
# $GATE_SHARE_DIR/<branch>/oebuild_workspace/src (downloads and layer
# checkouts); the sstate cache and the hash equivalence database are
# isolated under $GATE_SHARE_DIR/oee_master so they can be purged
# without touching the sources. The pre-isolation sstate-cache in the
# src tree is still purged alongside until it is gone for good.

set -u

ACTION="${1:-}"
SHARE_DIR="${GATE_SHARE_DIR:-/home/jenkins/ccache/openeuler_embedded}"
BRANCH="${GATE_TARGET_BRANCH:-master}"
SRC="${SHARE_DIR}/${BRANCH}/oebuild_workspace/src"
# isolated sstate + hash database location (kept out of the shared
# branch tree; see build_image.sh)
SSTATE_BASE="${SHARE_DIR}/oee_master"

if [ ! -d "${SRC}" ]; then
    echo "::error::shared src root missing: ${SRC}"
    exit 1
fi

# the shared tree belongs to the jenkins user; the platform launches
# steps as root (same user switch as build_image.sh)
if [ "$(id -un)" != "jenkins" ]; then
    exec runuser -u jenkins -- \
        env GATE_SHARE_DIR="${SHARE_DIR}" \
            GATE_TARGET_BRANCH="${BRANCH}" \
            PURGE_CONFIRM="${PURGE_CONFIRM:-}" \
        bash "$0" "$@"
fi

human() {
    numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "$1 B"
}

inventory() {
    echo "== shared src root: ${SRC}"
    df -h "${SRC}" | head -2
    echo "== total: $(du -sh "${SRC}" 2>/dev/null | cut -f1)"
    echo

    local entries=() p bytes name tag size branch url head child
    while IFS= read -r -d '' p; do
        entries+=("${p}")
    done < <(find "${SRC}" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)

    echo "== entries by size"
    local pairs=()
    for p in "${entries[@]}"; do
        bytes=$(du -sb "${p}" 2>/dev/null | cut -f1)
        pairs+=("${bytes:-0}"$'\t'"$(basename "${p}")")
    done
    printf '%s\n' "${pairs[@]}" | sort -nr | while IFS=$'\t' read -r bytes name; do
        printf '%12s  %s\n' "$(human "${bytes}")" "${name}"
    done

    echo
    echo "== details (known-cache: consumed shared cache; expected: layer/tool dirs; UNKNOWN: review)"
    for p in "${entries[@]}"; do
        name=$(basename "${p}")
        case "${name}" in
            downloads|openeuler|sstate-cache|hashserve.db|hashserve.db-shm|hashserve.db-wal|hashserve.sock)
                tag='known-cache' ;;
            yocto-*|oebuild|toolchains|cross-tools)
                tag='expected' ;;
            *)
                tag='UNKNOWN' ;;
        esac

        if [ ! -d "${p}" ]; then
            printf '[%s][file] %-36s %12s  mtime=%s\n' "${tag}" "${name}" \
                "$(human "$(stat -c %s "${p}" 2>/dev/null || echo 0)")" \
                "$(stat -c %y "${p}" 2>/dev/null | cut -d. -f1)"
            continue
        fi

        size=$(du -sh "${p}" 2>/dev/null | cut -f1)
        branch=$(git -C "${p}" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
        if [ -n "${branch}" ]; then
            url=$(git -C "${p}" config --get remote.origin.url 2>/dev/null || echo '?')
            head=$(git -C "${p}" log -1 --format='%h %cs' 2>/dev/null || echo '?')
            printf '[%s][repo] %-36s %8s  %s  %s  %s\n' \
                "${tag}" "${name}" "${size}" "${branch}" "${head}" "${url}"
        else
            printf '[%s][dir ] %-36s %8s\n' "${tag}" "${name}" "${size}"
            for child in "${p}"/* "${p}"/.[!.]*; do
                [ -e "${child}" ] || continue
                du -sh "${child}" 2>/dev/null
            done | sort -hr | head -8 | sed 's/^/               /'
        fi
    done

    echo
    echo "== isolated sstate base: ${SSTATE_BASE}"
    if [ -d "${SSTATE_BASE}" ]; then
        du -sh "${SSTATE_BASE}" 2>/dev/null
        for child in "${SSTATE_BASE}"/*; do
            [ -e "${child}" ] || continue
            du -sh "${child}" 2>/dev/null
        done | sort -hr | head -8 | sed 's/^/  /'
    else
        echo "  absent"
    fi
}

purge_sstate() {
    if [ "${PURGE_CONFIRM:-}" != "yes" ]; then
        echo "::error::purge_sstate refused: dispatch with confirm=yes"
        exit 1
    fi

    local ts base label name p old moved=()
    ts=$(date -u +%Y%m%d%H%M%S)

    # remnants of an earlier purge interrupted before its rm -rf (job
    # timeout, runner restart) belong to a previous generation
    for old in "${SSTATE_BASE}"/sstate-cache.purged-* \
            "${SSTATE_BASE}"/hashserve.db*.purged-* \
            "${SRC}"/sstate-cache.purged-* \
            "${SRC}"/hashserve.db*.purged-*; do
        [ -e "${old}" ] || continue
        echo "removing stale remnant ${old}"
        rm -rf "${old}"
    done

    # the oee_master base is the current location; the branch src tree
    # still carries the pre-isolation cache until this runs once
    for spec in "${SSTATE_BASE}:current" "${SRC}:legacy"; do
        base="${spec%:*}"; label="${spec##*:}"
        for name in sstate-cache hashserve.db hashserve.db-shm hashserve.db-wal; do
            p="${base}/${name}"
            [ -e "${p}" ] || continue
            if [ -d "${p}" ]; then
                echo "before (${label}): ${p}: $(du -sh "${p}" 2>/dev/null | cut -f1), $(find "${p}" -type f 2>/dev/null | wc -l) files"
            else
                echo "before (${label}): ${p}: $(human "$(stat -c %s "${p}")")"
            fi
            mv "${p}" "${p}.purged-${ts}"
            moved+=("${p}.purged-${ts}")
        done
    done

    if [ ${#moved[@]} -eq 0 ]; then
        echo "nothing to purge under ${SSTATE_BASE} or ${SRC}"
        return 0
    fi

    # the rename above already emptied the cache for concurrent builds;
    # the deletion is best effort and may take a while on many files
    local m
    for m in "${moved[@]}"; do
        echo "deleting ${m} ..."
        rm -rf "${m}"
    done
    echo "== after:"
    echo "  ${SSTATE_BASE}: $(du -sh "${SSTATE_BASE}" 2>/dev/null | cut -f1 || echo absent)"
    echo "  ${SRC}: $(du -sh "${SRC}" 2>/dev/null | cut -f1 || echo absent)"
    df -h "${SHARE_DIR}" | head -2
}

purge_legacy() {
    if [ "${PURGE_CONFIRM:-}" != "yes" ]; then
        echo "::error::purge_legacy refused: dispatch with confirm=yes"
        exit 1
    fi

    local ts staging p name moved=0 skipped=0 before after
    ts=$(date -u +%Y%m%d%H%M%S)
    staging="${SRC}.legacy-purged-${ts}"
    before=$(du -sb "${SRC}" 2>/dev/null | cut -f1)

    mkdir -p "${staging}"
    for p in "${SRC}"/*; do
        [ -e "${p}" ] || continue
        name=$(basename "${p}")
        case "${name}" in
            downloads|openeuler|sstate-cache|hashserve.db|hashserve.db-shm|hashserve.db-wal|hashserve.sock|*.lock)
                continue ;;
            yocto-*)
                continue ;;
        esac
        # every current fetch path goes through openeuler/ or downloads;
        # only move legacy git checkouts, report anything else and keep it
        if [ -d "${p}" ] && [ -e "${p}/.git" ]; then
            mv "${p}" "${staging}/"
            moved=$((moved + 1))
        else
            echo "skip (not a git checkout): ${name}"
            skipped=$((skipped + 1))
        fi
    done

    echo "moved ${moved} legacy checkouts, skipped ${skipped} entries"
    if [ "${moved}" -eq 0 ]; then
        rmdir "${staging}" 2>/dev/null || true
        echo "nothing to purge under ${SRC}"
        return 0
    fi
    echo "deleting ${staging} ..."
    rm -rf "${staging}"
    after=$(du -sb "${SRC}" 2>/dev/null | cut -f1)
    echo "== src root: $(human "${before}") -> $(human "${after}")"
    df -h "${SRC}" | head -2
}

hashserve() {
    local sock tag
    tag="selfcheck-$(date -u +%Y%m%d%H%M%S)-$$"
    if ! sock=$(bash "$(dirname "$0")/ensure_hashserve.sh" \
            "${SRC}" "${tag}" "${SSTATE_BASE}"); then
        echo "::error::shared hash equivalence server is not reachable"
        return 1
    fi

    echo "server socket: ${sock}"
    echo "database: ${SSTATE_BASE}/hashserve.db"
    ls -l "${SSTATE_BASE}/hashserve.db" 2>/dev/null || echo "(database not created yet)"
    tail -5 "${SSTATE_BASE}/hashserv.log" 2>/dev/null | sed 's/^/  log: /' || true

    python3 - "${sock}" "${SSTATE_BASE}/hashserve.db" "${tag}" \
        "${SRC}/yocto-poky/bitbake/lib" <<'PY'
import hashlib
import sqlite3
import sys
import time

sock, dbfile, tag, bitbake_lib = sys.argv[1:5]
sys.path.insert(0, bitbake_lib)
import hashserv

method = 'ci.selfcheck'
seed = '%s-%d' % (tag, time.time())
taskhash = hashlib.sha256(('task-' + seed).encode()).hexdigest()
outhash = hashlib.sha256(('outhash-' + seed).encode()).hexdigest()
unihash = hashlib.sha256(('unihash-' + seed).encode()).hexdigest()

with hashserv.create_client('unix://' + sock) as client:
    reported = client.report_unihash(taskhash, method, outhash, unihash)
    resolved = client.get_unihash(method, taskhash)

# report_unihash returns the server's report dict on this bitbake
if isinstance(reported, dict):
    reported = reported.get('unihash', '')

print('round-trip: reported=%s resolved=%s' % (reported, resolved))
if not resolved or resolved != reported:
    raise SystemExit('::error::hash equivalence round-trip failed')

# also prove the round-trip reached the on-disk database that ships
# together with sstate-cache
db = sqlite3.connect(dbfile, timeout=10)
try:
    n_uni = db.execute('select count(*) from unihashes_v2').fetchone()[0]
    n_out = db.execute('select count(*) from outhashes_v2').fetchone()[0]
finally:
    db.close()
print('database rows: unihashes=%d outhashes=%d' % (n_uni, n_out))
PY
}

sstate_stats() {
    local cache="${SSTATE_BASE}/sstate-cache"
    if [ ! -d "${cache}" ]; then
        cache="${SRC}/sstate-cache"
        if [ ! -d "${cache}" ]; then
            echo "::error::sstate-cache missing under ${SSTATE_BASE} and ${SRC}"
            return 1
        fi
        echo "warning: isolated cache missing, reporting the legacy tree"
    fi
    echo "sstate cache: ${cache}"
    du -sh "${cache}" 2>/dev/null

    python3 - "${cache}" <<'PY'
import os
import sys
from collections import defaultdict

root = sys.argv[1]
obj_count = obj_bytes = aux_count = aux_bytes = 0
buckets = defaultdict(lambda: [0, 0])
groups = defaultdict(set)
group_bytes = defaultdict(int)
unparsed = 0

for dirpath, _dirs, files in os.walk(root):
    for fn in files:
        path = os.path.join(dirpath, fn)
        try:
            size = os.stat(path).st_size
        except OSError:
            size = 0
        if not fn.endswith('.tar.zst'):
            aux_count += 1
            aux_bytes += size
            continue
        obj_count += 1
        obj_bytes += size
        # openEuler sstate naming:
        # sstate:<PN>:<sys>:<PV>:<PR>:<PKGARCH>:<ver>:<unihash>_<task>
        parts = fn[:-len('.tar.zst')].split(':')
        if len(parts) < 8 or parts[0] != 'sstate' or '_' not in parts[-1]:
            unparsed += 1
            buckets['<unparsed>'][0] += 1
            buckets['<unparsed>'][1] += size
            continue
        pn, pv, pr, pkgarch = parts[1], parts[3], parts[4], parts[5]
        unihash, task = parts[-1].split('_', 1)
        low = pn.lower()
        if pkgarch == 'allarch':
            bucket = 'common:allarch'
        elif not pkgarch or low.endswith('-native') or low.endswith('-cross'):
            bucket = 'common:native/cross'
        else:
            bucket = pkgarch
        buckets[bucket][0] += 1
        buckets[bucket][1] += size
        key = (pn, pv, pr, pkgarch, task)
        groups[key].add(unihash)
        group_bytes[key] += size


def human(n):
    for unit in ('B', 'K', 'M', 'G', 'T'):
        if n < 1024 or unit == 'T':
            return '%.1f%s' % (n, unit)
        n /= 1024.0


print('objects: %d (%s), aux files: %d (%s), unparsed objects: %d'
      % (obj_count, human(obj_bytes), aux_count, human(aux_bytes), unparsed))
print('buckets (objects / bytes):')
for name, (count, size) in sorted(buckets.items(), key=lambda kv: -kv[1][1]):
    print('  %-24s %6d  %9s' % (name, count, human(size)))
dups = [(k, hashes) for k, hashes in groups.items() if len(hashes) > 1]
extra = sum(len(hashes) - 1 for _, hashes in dups)
dup_bytes = sum(group_bytes[k] for k, _ in dups)
print('variants: %d duplicate groups, %d extra objects, group bytes %s'
      % (len(dups), extra, human(dup_bytes)))
for (pn, pv, pr, arch, task), hashes in \
        sorted(dups, key=lambda kv: -group_bytes[kv[0]])[:10]:
    print('  %s-%s:%s:%s:%s variants=%d %s'
          % (pn, pv, pr, arch or '-', task, len(hashes),
             human(group_bytes[(pn, pv, pr, arch, task)])))
PY
}

case "${ACTION}" in
    inventory) inventory ;;
    purge_sstate) purge_sstate ;;
    purge_legacy) purge_legacy ;;
    hashserve) hashserve ;;
    sstate_stats) sstate_stats ;;
    *)
        echo "usage: $0 inventory|purge_sstate|purge_legacy|hashserve|sstate_stats"
        exit 2
        ;;
esac