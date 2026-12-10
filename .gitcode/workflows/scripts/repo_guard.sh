#!/bin/bash
# Scheduled workflows are registered in every repository that carries
# the YAML file: upstream, the test repository and forks all fire at
# 22:00 once the same tree exists in them. Production scheduled work
# belongs to the upstream repository only, so a scheduled run outside
# of it must do nothing (no docs push, no builds, no daily issue).
# Manual dispatch stays available in every repository for debugging.
#
# Exit codes: 0 = this run may proceed; 10 = scheduled run outside the
# upstream repository, the caller exits 0 without doing any work.

UPSTREAM_REPO="${GATE_UPSTREAM_REPO:-openeuler/yocto-meta-openeuler}"
REPO="${ATOMGIT_REPOSITORY:-}"

# local runs have no runner context; keep them usable for debugging
if [ -z "$REPO" ] || [ "$REPO" = "$UPSTREAM_REPO" ]; then
    exit 0
fi
if [ "${ATOMGIT_EVENT_NAME:-}" = "Manual" ]; then
    exit 0
fi

echo "repo guard: ${REPO} is not ${UPSTREAM_REPO} and this is not a" \
     "manual run (event=${ATOMGIT_EVENT_NAME:-unknown}); skipping" \
     "scheduled work"
exit 10