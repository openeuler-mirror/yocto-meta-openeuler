#!/bin/bash
# Publish staged daily image archives to the build-logs server.
#
# This script is executed from a trusted master checkout by the
# dedicated publish job; the build jobs only stage archives into the
# shared daily-upload directory and never receive the upload secret.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_ID="${ATOMGIT_RUN_ID:-${GATE_RUN_ID:-unknown}}"
SHARE_DIR="${GATE_SHARE_DIR:-/tmp}"
STAGE_ROOT="${SHARE_DIR}/daily-upload/${RUN_ID}"
STATUS_DIR="${SHARE_DIR}/daily/${RUN_ID}"
UPLOAD_SCRIPT="${SCRIPT_DIR}/upload_image.sh"

case "${ATOMGIT_REF:-}" in
    ""|refs/heads/master) ;;
    *)
        echo "::error::daily publish runs from refs/heads/master only (got ${ATOMGIT_REF})"
        exit 1
        ;;
esac

if [ ! -r "$UPLOAD_SCRIPT" ]; then
    echo "::error::daily publish: missing trusted upload script: $UPLOAD_SCRIPT" >&2
    exit 1
fi

if [ ! -d "$STAGE_ROOT" ]; then
    echo "daily publish: no staged images for run ${RUN_ID}"
    exit 0
fi

mapfile -t archives < <(find "$STAGE_ROOT" -mindepth 3 -maxdepth 3 \
    -type f -name '*.tar.gz' | sort)
if [ "${#archives[@]}" -eq 0 ]; then
    echo "daily publish: no staged images for run ${RUN_ID}"
    exit 0
fi

failures=0
for tar in "${archives[@]}"; do
    rel="${tar#"$STAGE_ROOT"/}"
    arch="${rel%%/*}"
    rest="${rel#*/}"
    image="${rest%%/*}"
    file="${rest##*/}"
    echo "daily publish: ${arch}/${image}/${file}"
    if bash "$UPLOAD_SCRIPT" --publish "$arch" "$image" "$tar"; then
        echo "daily publish: uploaded ${arch}/${image}/${file}"
    else
        echo "::error::daily publish failed for ${arch}/${image}/${file}"
        failures=$((failures + 1))
        python3 - "$STATUS_DIR" "$arch" "$image" <<'PYEOF'
import glob
import json
import os
import sys

status_dir, arch, image = sys.argv[1:4]
for path in sorted(glob.glob(os.path.join(status_dir, "*.json"))):
    try:
        with open(path) as f:
            data = json.load(f)
    except (OSError, ValueError):
        continue
    if data.get("arch") == arch and data.get("sample") == image:
        data["result"] = "fail"
        with open(path, "w") as f:
            json.dump(data, f)
        break
PYEOF
    fi
    rm -f -- "$tar"
    rmdir --ignore-fail-on-non-empty "$(dirname "$tar")" 2>/dev/null || true
done

find "$STAGE_ROOT" -depth -type d -empty -delete 2>/dev/null || true

if [ "$failures" -gt 0 ]; then
    echo "::error::daily publish: ${failures} image(s) failed to upload"
    exit 1
fi
echo "daily publish: uploaded ${#archives[@]} staged image(s)"
