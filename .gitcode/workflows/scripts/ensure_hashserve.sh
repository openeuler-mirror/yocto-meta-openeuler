#!/bin/bash
# Start or reuse the hash equivalence server for one CI build job.
#
# CI builds run inside containers, so the server is started directly
# here instead of going through oebuild's launcher, which targets local
# docker builds. Every job gets its own short socket in /tmp: the pod
# dies with the job, and sharing one socket across jobs would break
# every other build when the job that started the server exits. The
# database lives on the shared cache next to sstate-cache
# (hashserve.db), so equivalence mappings and sstate objects are
# snapshotted and published together.
#
# Usage: ensure_hashserve.sh <src_dir> <sock_tag> [db_dir]
#
# The database lives in db_dir (default: src_dir); CI passes the
# isolated sstate base (oee_master) so the database travels with
# sstate-cache. Prints the socket path on success; exit 1 (warning)
# on failure, and callers fall back to the distro default
# BB_HASHSERVE=auto.

set -u

SRC="${1:?usage: ensure_hashserve.sh <src_dir> <sock_tag> [db_dir]}"
TAG=$(printf '%s' "${2:-$$}" | tr -c 'A-Za-z0-9._-' '_')
DB_BASE="${3:-${SRC}}"
SOCK="${TMPDIR:-/tmp}/hs-${TAG}.sock"
DB="${DB_BASE}/hashserve.db"
LOG="${DB_BASE}/hashserv.log"
HASHSERV="${SRC}/yocto-poky/bitbake/bin/bitbake-hashserv"

mkdir -p "${DB_BASE}" 2>/dev/null || true

alive() {
    [ -S "${SOCK}" ] || return 1
    python3 - "${SOCK}" <<'PY' 2>/dev/null
import socket
import sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(1)
if s.connect_ex(sys.argv[1]) != 0:
    sys.exit(1)
# send the protocol handshake before closing, otherwise the server
# logs a traceback for every connect-only probe
try:
    s.sendall(b'OEHASHEQUIV 1.1\n\n')
except OSError:
    pass
sys.exit(0)
PY
}

if [ ! -f "${HASHSERV}" ]; then
    echo "::warning::bitbake-hashserv not found under ${SRC}" >&2
    exit 1
fi

alive && { echo "${SOCK}"; exit 0; }

rm -f "${SOCK}"
(
    umask 077
    setsid nohup python3 "${HASHSERV}" \
        --bind "unix://${SOCK}" \
        --database "${DB}" \
        >>"${LOG}" 2>&1 </dev/null &
)

for _ in $(seq 1 50); do
    alive && { echo "${SOCK}"; exit 0; }
    sleep 0.1
done

echo "::warning::hash equivalence server did not come up, see ${LOG}" >&2
exit 1