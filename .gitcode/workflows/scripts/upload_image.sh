#!/bin/bash
# Package one built image output directory (image artifacts plus the
# SDK installer when do_populate_sdk ran) and upload it to the
# build-logs server using the same layout as the Jenkins CI upload:
#   <base>/<arch>/<image>/<timestamp>.tar.gz
# where the archive contains <timestamp>/ with the image files and the
# *-toolchain-*.sh SDK installer.
#
# Usage:
#   upload_image.sh <arch> <image_name> <output_dir>
#   upload_image.sh --publish <arch> <image_name> <tar_path>
#
# The first form packages the build output and either stages it under
# GATE_IMAGE_STAGE_ROOT (when set) or uploads it. The --publish form
# uploads a prebuilt tar.gz staged by a previous job.
#
# Environment:
#   GATE_IMAGE_UPLOAD_KEY         private key content (PEM or base64)
#   GATE_IMAGE_UPLOAD_KEY_FILE    path to an existing private key
#   GATE_IMAGE_UPLOAD_HOST        default 39.155.145.68
#   GATE_IMAGE_UPLOAD_PORT        default 22009
#   GATE_IMAGE_UPLOAD_USER        default openeuler
#   GATE_IMAGE_UPLOAD_BASE        default /data/logs/packages/master
#   GATE_IMAGE_UPLOAD_STAGE_ROOT  package-only staging root for publish job
#   GATE_IMAGE_UPLOAD_TIMESTAMP   optional 14-digit publish timestamp
#   GATE_IMAGE_UPLOAD_KEEP_COUNT  keep only the newest N archives in
#                                 the image directory (default 10)
#   GATE_IMAGE_UPLOAD_TIMEOUT     ssh connect timeout in seconds
#   GATE_IMAGE_UPLOAD_KNOWN_HOSTS known_hosts content pinning the server
#   GATE_IMAGE_UPLOAD_KNOWN_HOSTS_FILE  path to a known_hosts file
#
# The build pins DATETIME to 20260101000000 for sstate reuse, so files
# are staged under a fresh publish timestamp and the pinned timestamp
# in their names is replaced with it before archiving. The build output
# directory itself is left untouched.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PUBLISH_MODE=0
if [ "$#" -eq 4 ] && [ "$1" = "--publish" ]; then
    PUBLISH_MODE=1
    shift
fi
if [ "$#" -ne 3 ]; then
    echo "Usage: $0 <arch> <image_name> <output_dir>" >&2
    echo "       $0 --publish <arch> <image_name> <tar_path>" >&2
    exit 2
fi
ARCH="$1"
IMAGE_NAME="$2"
INPUT="$3"

for value in "$ARCH" "$IMAGE_NAME"; do
    case "$value" in
        ''|*[!A-Za-z0-9._-]*)
            echo "::error::upload: invalid arch or image name: $value" >&2
            exit 2
            ;;
    esac
done

REMOTE_HOST="${GATE_IMAGE_UPLOAD_HOST:-39.155.145.68}"
REMOTE_PORT="${GATE_IMAGE_UPLOAD_PORT:-22009}"
REMOTE_USER="${GATE_IMAGE_UPLOAD_USER:-openeuler}"
REMOTE_BASE="${GATE_IMAGE_UPLOAD_BASE:-/data/logs/packages/master}"
REMOTE_BASE="${REMOTE_BASE%/}"
CONNECT_TIMEOUT="${GATE_IMAGE_UPLOAD_TIMEOUT:-15}"

KEEP_COUNT="${GATE_IMAGE_UPLOAD_KEEP_COUNT:-10}"
case "$KEEP_COUNT" in
    ''|*[!0-9]*)
        echo "::error::upload: GATE_IMAGE_UPLOAD_KEEP_COUNT must be a positive integer: $KEEP_COUNT" >&2
        exit 2
        ;;
esac
KEEP_COUNT=$((10#$KEEP_COUNT))
if [ "$KEEP_COUNT" -lt 1 ]; then
    echo "::error::upload: GATE_IMAGE_UPLOAD_KEEP_COUNT must be >= 1" >&2
    exit 2
fi

STAGE_ONLY=0
if [ "$PUBLISH_MODE" -eq 0 ]; then
    OUTPUT_DIR="$INPUT"
    if [ ! -d "$OUTPUT_DIR" ]; then
        echo "::error::upload: output directory not found: $OUTPUT_DIR" >&2
        exit 1
    fi
    if [ -n "${GATE_IMAGE_UPLOAD_STAGE_ROOT:-}" ]; then
        STAGE_ONLY=1
    fi
else
    TAR_PATH="$INPUT"
    if [ ! -f "$TAR_PATH" ]; then
        echo "::error::upload: staged archive not found: $TAR_PATH" >&2
        exit 1
    fi
    TAR_NAME="$(basename "$TAR_PATH")"
    case "$TAR_NAME" in
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9].tar.gz) ;;
        *)
            echo "::error::upload: staged archive name must be 14 digits: $TAR_NAME" >&2
            exit 1
            ;;
    esac
    PUBLISH_TS="${TAR_NAME%.tar.gz}"
fi

cleanup_files=()
cleanup() {
    local path
    for path in ${cleanup_files[@]+"${cleanup_files[@]}"}; do
        [ -n "$path" ] && rm -rf "$path"
    done
}
trap cleanup EXIT

KEY_FILE=""
KNOWN_HOSTS_FILE=""
SSH_OPTS=()
SCP_OPTS=()

if [ "$STAGE_ONLY" -eq 0 ]; then
    if [ -n "${GATE_IMAGE_UPLOAD_KEY_FILE:-}" ]; then
        KEY_FILE="$GATE_IMAGE_UPLOAD_KEY_FILE"
    elif [ -n "${GATE_IMAGE_UPLOAD_KEY:-}" ]; then
        old_umask="$(umask)"
        umask 077
        KEY_FILE="$(mktemp /tmp/oee-upload-key.XXXXXX)"
        umask "$old_umask"
        cleanup_files+=("$KEY_FILE")
        if printf '%s' "$GATE_IMAGE_UPLOAD_KEY" | grep -q 'BEGIN'; then
            printf '%s\n' "$GATE_IMAGE_UPLOAD_KEY" >"$KEY_FILE"
        else
            printf '%s' "$GATE_IMAGE_UPLOAD_KEY" | tr -d '\r\n ' \
                | base64 -d >"$KEY_FILE"
        fi
    fi
    if [ -z "$KEY_FILE" ] || [ ! -r "$KEY_FILE" ]; then
        echo "::error::upload: no readable SSH key (set GATE_IMAGE_UPLOAD_KEY or GATE_IMAGE_UPLOAD_KEY_FILE)" >&2
        exit 1
    fi
    chmod 600 "$KEY_FILE" 2>/dev/null || true

    PUB_TMP="$(mktemp /tmp/oee-upload-pub.XXXXXX)"
    cleanup_files+=("$PUB_TMP")
    if ! ssh-keygen -y -f "$KEY_FILE" >"$PUB_TMP" 2>/dev/null; then
        echo "::error::upload: invalid SSH private key" >&2
        exit 1
    fi
    echo "upload key: $(ssh-keygen -lf "$PUB_TMP" 2>&1)"
    rm -f "$PUB_TMP"

    if [ -n "${GATE_IMAGE_UPLOAD_KNOWN_HOSTS:-}" ]; then
        KNOWN_HOSTS_TMP="$(mktemp /tmp/oee-upload-known-hosts.XXXXXX)"
        cleanup_files+=("$KNOWN_HOSTS_TMP")
        printf '%s\n' "$GATE_IMAGE_UPLOAD_KNOWN_HOSTS" >"$KNOWN_HOSTS_TMP"
        KNOWN_HOSTS_FILE="$KNOWN_HOSTS_TMP"
    elif [ -n "${GATE_IMAGE_UPLOAD_KNOWN_HOSTS_FILE:-}" ]; then
        KNOWN_HOSTS_FILE="$GATE_IMAGE_UPLOAD_KNOWN_HOSTS_FILE"
    else
        KNOWN_HOSTS_FILE="${SCRIPT_DIR}/build_logs_known_hosts"
    fi
    if [ ! -r "$KNOWN_HOSTS_FILE" ]; then
        echo "::error::upload: known_hosts file not readable: $KNOWN_HOSTS_FILE" >&2
        exit 1
    fi

    SSH_OPTS=(
        -i "$KEY_FILE"
        -p "$REMOTE_PORT"
        -o BatchMode=yes
        -o ConnectTimeout="$CONNECT_TIMEOUT"
        -o StrictHostKeyChecking=yes
        -o UserKnownHostsFile="$KNOWN_HOSTS_FILE"
        -o GlobalKnownHostsFile=/dev/null
        -o ServerAliveInterval=30
        -o ServerAliveCountMax=10
        -o LogLevel=ERROR
    )
    SCP_OPTS=(
        -q
        -i "$KEY_FILE"
        -P "$REMOTE_PORT"
        -o BatchMode=yes
        -o ConnectTimeout="$CONNECT_TIMEOUT"
        -o StrictHostKeyChecking=yes
        -o UserKnownHostsFile="$KNOWN_HOSTS_FILE"
        -o GlobalKnownHostsFile=/dev/null
        -o ServerAliveInterval=30
        -o ServerAliveCountMax=10
        -o LogLevel=ERROR
    )
fi

if [ "$PUBLISH_MODE" -eq 0 ]; then
    BUILD_TS="$(basename "$OUTPUT_DIR")"
    PUBLISH_TS="${GATE_IMAGE_UPLOAD_TIMESTAMP:-$(TZ=Asia/Shanghai date +%Y%m%d%H%M%S)}"
    case "$PUBLISH_TS" in
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
        *)
            echo "::error::upload: timestamp must be 14 digits: $PUBLISH_TS" >&2
            exit 1
            ;;
    esac

    STAGE_ROOT="$(mktemp -d "/tmp/oee-upload-${IMAGE_NAME}.XXXXXX")"
    cleanup_files+=("$STAGE_ROOT")
    STAGE_DIR="${STAGE_ROOT}/${PUBLISH_TS}"
    mkdir -p "$STAGE_DIR"

    shopt -s nullglob dotglob
    entries=("$OUTPUT_DIR"/*)
    if [ "${#entries[@]}" -eq 0 ]; then
        echo "::error::upload: no files in $OUTPUT_DIR" >&2
        exit 1
    fi
    for src in "${entries[@]}"; do
        base="$(basename "$src")"
        if [ -n "$BUILD_TS" ]; then
            base="${base//${BUILD_TS}/${PUBLISH_TS}}"
        fi
        if ! cp -al "$src" "${STAGE_DIR}/${base}" 2>/dev/null; then
            cp -a "$src" "${STAGE_DIR}/${base}"
        fi
    done

    file_count="$(find "$STAGE_DIR" -mindepth 1 -maxdepth 1 | wc -l)"
    echo "staging ${file_count} file(s) as ${PUBLISH_TS}/ ($(du -sh "$STAGE_DIR" | cut -f1))"
    find "$STAGE_DIR" -mindepth 1 -maxdepth 1 -printf '  %f\n' | sort

    TAR_NAME="${PUBLISH_TS}.tar.gz"
    TAR_PATH="${STAGE_ROOT}/${TAR_NAME}"
    echo "packaging ${TAR_NAME} ..."
    tar -C "$STAGE_ROOT" -czf "$TAR_PATH" "$PUBLISH_TS"
    echo "archive size: $(du -h "$TAR_PATH" | cut -f1)"

    if [ "$STAGE_ONLY" -eq 1 ]; then
        DEST_DIR="${GATE_IMAGE_UPLOAD_STAGE_ROOT%/}/${ARCH}/${IMAGE_NAME}"
        mkdir -p "$DEST_DIR"
        echo "staging archive to ${DEST_DIR}/${TAR_NAME} ..."
        mv -f "$TAR_PATH" "${DEST_DIR}/${TAR_NAME}"
        echo "staged: ${DEST_DIR}/${TAR_NAME}"
        exit 0
    fi
fi

LOCAL_SIZE="$(stat -c '%s' "$TAR_PATH")"
TARGET="${REMOTE_USER}@${REMOTE_HOST}"
REMOTE_DIR="${REMOTE_BASE}/${ARCH}/${IMAGE_NAME}"
REMOTE_FILE="${REMOTE_DIR}/${TAR_NAME}"
echo "uploading to ${TARGET}:${REMOTE_FILE} ..."
ssh "${SSH_OPTS[@]}" "$TARGET" "mkdir -p '${REMOTE_DIR}'"
if ! scp "${SCP_OPTS[@]}" "$TAR_PATH" "${TARGET}:${REMOTE_FILE}.tmp"; then
    ssh "${SSH_OPTS[@]}" "$TARGET" "rm -f '${REMOTE_FILE}.tmp'" \
        >/dev/null 2>&1 || true
    echo "::error::upload: scp failed for ${REMOTE_FILE}" >&2
    exit 1
fi
REMOTE_SIZE="$(ssh "${SSH_OPTS[@]}" "$TARGET" \
    "mv -f '${REMOTE_FILE}.tmp' '${REMOTE_FILE}' && test -s '${REMOTE_FILE}' && stat -c '%s' '${REMOTE_FILE}'")"
case "$REMOTE_SIZE" in
    ''|*[!0-9]*)
        echo "::error::upload: unexpected remote size reply: ${REMOTE_SIZE}" >&2
        exit 1
        ;;
esac
echo "remote size: ${REMOTE_SIZE} (local ${LOCAL_SIZE})"
if [ "$REMOTE_SIZE" != "$LOCAL_SIZE" ]; then
    ssh "${SSH_OPTS[@]}" "$TARGET" "rm -f '${REMOTE_FILE}'" \
        >/dev/null 2>&1 || true
    echo "::error::upload: remote size ${REMOTE_SIZE} does not match local size ${LOCAL_SIZE}" >&2
    exit 1
fi

case "$REMOTE_BASE" in
    /data/logs/*)
        echo "uploaded: https://build-logs.openeuler.openatom.cn:38080${REMOTE_BASE#/data/logs}/${ARCH}/${IMAGE_NAME}/${TAR_NAME}"
        ;;
    *)
        echo "uploaded: ${TARGET}:${REMOTE_FILE}"
        ;;
esac

echo "retention: keeping the newest ${KEEP_COUNT} archive(s) in ${REMOTE_DIR} ..."
if ! ssh "${SSH_OPTS[@]}" "$TARGET" \
    "bash -s -- '${REMOTE_DIR}' '${KEEP_COUNT}'" <<'REMOTE'
set -euo pipefail
dir="$1"
keep="$2"
[ -d "$dir" ] || { echo "retention: missing directory $dir" >&2; exit 1; }
archives=()
while IFS= read -r name; do
    [[ "$name" =~ ^[0-9]{14}\.tar\.gz$ ]] || continue
    archives+=("$name")
done < <(find "$dir" -maxdepth 1 -type f -name '*.tar.gz' -printf '%f\n' | sort -r)
total="${#archives[@]}"
if [ "$total" -le "$keep" ]; then
    echo "retention: total=${total} keep=${keep} deleted=0"
    exit 0
fi
deleted=0
for ((i=keep; i<total; i++)); do
    name="${archives[$i]}"
    if rm -f -- "$dir/$name"; then
        echo "retention: deleted $name"
        deleted=$((deleted + 1))
    else
        echo "retention: failed to delete $name" >&2
        exit 1
    fi
done
echo "retention: total_before=${total} keep=${keep} deleted=${deleted}"
REMOTE
then
    echo "::error::upload: retention pruning failed" >&2
    exit 1
fi
