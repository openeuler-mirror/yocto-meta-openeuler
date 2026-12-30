#!/bin/bash
# Build one target for the weekly sstate regeneration, upstream
# repository only.
#
# The schedule is registered in every repository that carries the
# workflow YAML, so every build job re-checks the repository guard
# instead of relying on the purge job's skip propagating through
# needs: outside the upstream repository a scheduled run skips each
# build on its own instead of burning runner time. Manual dispatch
# stays available everywhere for debugging.
#
# Usage: regen_build.sh <arch> <image_name>
#
# GATE_BUILD_SDK=1 in the job environment is passed through to
# build_image.sh; the daily targets set it so their SDK tasks are
# included in the regenerated cache.

set -u

rc=0
bash "$(dirname "$0")/repo_guard.sh" || rc=$?
case "${rc}" in
    0) ;;
    10)
        echo "scheduled regeneration skipped: not the upstream repository"
        exit 0
        ;;
    *)
        echo "::error::repository guard failed (rc=${rc})"
        exit "${rc}"
        ;;
esac

exec bash "$(dirname "$0")/build_image.sh" "$@"
