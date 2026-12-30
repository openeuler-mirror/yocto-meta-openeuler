#!/bin/bash
# Build a yocto image for the GitCode Actions PR gate.
#
# Usage: build_image.sh <arch> <image_name> [--smoke]
#   arch:       aarch64 / arm32 / x86-64 / riscv64
#   image_name: qemu-aarch64 / qemu-aarch64-kernel6 / qemu-arm32 /
#               x86-64 / x86-64-kernel6 / hieulerpi1 / qemu-riscv64 /
#               phytium / raspberrypi4-64
#   --smoke:    boot the built QEMU image and run a quick serial smoke test
#
# Environment:
#   GATE_BUILD_SDK=1  keep (or append) the do_populate_sdk step after the
#                     image build and require the SDK installer in the
#                     output directory; default 0 drops the SDK task
#                     (PR gate does not need it, daily builds set it)
#
# Mirrors the Jenkins gate's buildTask/dynamicBuild: each run gets an
# ephemeral oebuild workspace under /tmp, the PR checkout is linked in
# as src/yocto-meta-openeuler, and the shared cache is passed as
# cache_src_dir for downloads and layer checkouts. SSTATE_DIR is kept
# apart from it under <share>/oee_master/sstate-cache, next to the
# hash equivalence database, so the weekly regeneration can purge both
# without touching the sources. Both locations must be writable, not
# just readable.

set -euo pipefail

# make the user the runner launched this step with visible in the log
echo "image gate started as $(id -un)"

# oebuild lives in the jenkins user site directory which is not on
# PATH for non-login shells
export PATH="/home/jenkins/.local/bin:$PATH"

# stage the upload secret in a jenkins-readable file before dropping
# privileges so it never appears in runuser argv or the long-lived
# bitbake environment
GATE_IMAGE_UPLOAD_KEY_STAGED=0
if [ "$(id -un)" != "jenkins" ]; then
    old_umask="$(umask)"
    umask 077
    if [ -n "${GATE_IMAGE_UPLOAD_KEY:-}" ] \
            && [ -z "${GATE_IMAGE_UPLOAD_KEY_FILE:-}" ]; then
        staged_key="$(mktemp /tmp/oee-upload-key.XXXXXX)"
        if printf '%s' "$GATE_IMAGE_UPLOAD_KEY" | grep -q 'BEGIN'; then
            printf '%s\n' "$GATE_IMAGE_UPLOAD_KEY" >"$staged_key"
        else
            printf '%s' "$GATE_IMAGE_UPLOAD_KEY" | tr -d '\r\n ' \
                | base64 -d >"$staged_key"
        fi
        chmod 600 "$staged_key"
        chown jenkins:jenkins "$staged_key" 2>/dev/null || true
        GATE_IMAGE_UPLOAD_KEY_FILE="$staged_key"
        unset GATE_IMAGE_UPLOAD_KEY
        GATE_IMAGE_UPLOAD_KEY_STAGED=1
    elif [ -n "${GATE_IMAGE_UPLOAD_KEY_FILE:-}" ]; then
        staged_key="$(mktemp /tmp/oee-upload-key.XXXXXX)"
        if cp -- "${GATE_IMAGE_UPLOAD_KEY_FILE}" "$staged_key" 2>/dev/null; then
            chmod 600 "$staged_key"
            chown jenkins:jenkins "$staged_key" 2>/dev/null || true
            GATE_IMAGE_UPLOAD_KEY_FILE="$staged_key"
            GATE_IMAGE_UPLOAD_KEY_STAGED=1
        else
            rm -f -- "$staged_key"
        fi
    fi
    umask "$old_umask"
fi

# switch to the jenkins user the CI image is built for, whatever user
# the step was launched with; root needs no sudo to switch users
if [ "$(id -un)" != "jenkins" ]; then
    exec runuser -u jenkins -- \
        env GATE_RUN_ID="${GATE_RUN_ID:-}" \
            GATE_SHARE_DIR="${GATE_SHARE_DIR:-}" \
            GATE_TARGET_BRANCH="${GATE_TARGET_BRANCH:-}" \
            GATE_PR_CODE_DIR="${GATE_PR_CODE_DIR:-}" \
            GATE_PR_FETCH_DEPTH="${GATE_PR_FETCH_DEPTH:-}" \
            GATE_BB_THREADS="${GATE_BB_THREADS:-}" \
            GATE_RESOURCE_DIAG="${GATE_RESOURCE_DIAG:-}" \
            GATE_BUILD_SOURCE="${GATE_BUILD_SOURCE:-}" \
            GATE_BUILD_SDK="${GATE_BUILD_SDK:-}" \
            GATE_HASHSERV_DIRECT="${GATE_HASHSERV_DIRECT:-}" \
            GATE_SMOKE_ROOT_PASSWORD="${GATE_SMOKE_ROOT_PASSWORD:-}" \
            GATE_SMOKE_BOOT_TIMEOUT="${GATE_SMOKE_BOOT_TIMEOUT:-}" \
            GATE_SMOKE_COMMAND_TIMEOUT="${GATE_SMOKE_COMMAND_TIMEOUT:-}" \
            GATE_SMOKE_TOTAL_TIMEOUT="${GATE_SMOKE_TOTAL_TIMEOUT:-}" \
            GATE_IMAGE_UPLOAD="${GATE_IMAGE_UPLOAD:-}" \
            GATE_IMAGE_UPLOAD_KEY_FILE="${GATE_IMAGE_UPLOAD_KEY_FILE:-}" \
            GATE_IMAGE_UPLOAD_KEY_STAGED="${GATE_IMAGE_UPLOAD_KEY_STAGED:-}" \
            GATE_IMAGE_UPLOAD_HOST="${GATE_IMAGE_UPLOAD_HOST:-}" \
            GATE_IMAGE_UPLOAD_PORT="${GATE_IMAGE_UPLOAD_PORT:-}" \
            GATE_IMAGE_UPLOAD_USER="${GATE_IMAGE_UPLOAD_USER:-}" \
            GATE_IMAGE_UPLOAD_BASE="${GATE_IMAGE_UPLOAD_BASE:-}" \
            GATE_IMAGE_UPLOAD_TIMESTAMP="${GATE_IMAGE_UPLOAD_TIMESTAMP:-}" \
            GATE_IMAGE_UPLOAD_KEEP_COUNT="${GATE_IMAGE_UPLOAD_KEEP_COUNT:-}" \
            GATE_IMAGE_UPLOAD_TIMEOUT="${GATE_IMAGE_UPLOAD_TIMEOUT:-}" \
            GATE_IMAGE_UPLOAD_STAGE_ROOT="${GATE_IMAGE_UPLOAD_STAGE_ROOT:-}" \
            GATE_IMAGE_UPLOAD_KNOWN_HOSTS="${GATE_IMAGE_UPLOAD_KNOWN_HOSTS:-}" \
            GATE_IMAGE_UPLOAD_KNOWN_HOSTS_FILE="${GATE_IMAGE_UPLOAD_KNOWN_HOSTS_FILE:-}" \
            ATOMGIT_BASE_REF="${ATOMGIT_BASE_REF:-}" \
            ATOMGIT_REF="${ATOMGIT_REF:-}" \
            ATOMGIT_HEAD_REF="${ATOMGIT_HEAD_REF:-}" \
            "PATH=${PATH}" \
        bash "$0" "$@"
fi

if [ "${GATE_IMAGE_UPLOAD_KEY_STAGED:-0}" = "1" ] \
        && [ -n "${GATE_IMAGE_UPLOAD_KEY_FILE:-}" ]; then
    cleanup_staged_upload_key() {
        rm -f -- "${GATE_IMAGE_UPLOAD_KEY_FILE}"
    }
    trap cleanup_staged_upload_key EXIT
fi

if [ "$#" -lt 2 ]; then
    echo "Usage: $0 <arch> <image_name> [--smoke]" >&2
    exit 2
fi
ARCH="$1"
IMAGE_NAME="$2"
SMOKE=0
shift 2
while [ "$#" -gt 0 ]; do
    case "$1" in
        --smoke) SMOKE=1 ;;
        *)
            echo "::error::unknown argument: $1" >&2
            exit 2
            ;;
    esac
    shift
done
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

GATE_IMAGE_UPLOAD_MODE=""
case "${GATE_IMAGE_UPLOAD:-0}" in
    1|true|yes) GATE_IMAGE_UPLOAD_MODE=publish ;;
    stage) GATE_IMAGE_UPLOAD_MODE=stage ;;
esac
if [ -n "${GATE_IMAGE_UPLOAD_MODE}" ]; then
    case "${ATOMGIT_REF:-}" in
        ""|refs/heads/master) ;;
        *)
            echo "::error::image publish is only allowed on refs/heads/master (got ${ATOMGIT_REF})"
            exit 1
            ;;
    esac
    if [ "${GATE_TARGET_BRANCH:-master}" != "master" ]; then
        echo "::error::image publish requires GATE_TARGET_BRANCH=master (got ${GATE_TARGET_BRANCH})"
        exit 1
    fi
    if [ "${GATE_IMAGE_UPLOAD_MODE}" = "stage" ]; then
        if [ -z "${GATE_IMAGE_UPLOAD_STAGE_ROOT:-}" ]; then
            echo "::error::GATE_IMAGE_UPLOAD=stage requires GATE_IMAGE_UPLOAD_STAGE_ROOT"
            exit 1
        fi
    else
        if [ -z "${GATE_IMAGE_UPLOAD_KEY:-}" ] \
                && [ -z "${GATE_IMAGE_UPLOAD_KEY_FILE:-}" ]; then
            echo "::error::GATE_IMAGE_UPLOAD is enabled but no SSH key was provided (secrets.OEE_UPLOAD_TOKEN missing?)"
            exit 1
        fi
        if [ -n "${GATE_IMAGE_UPLOAD_KEY_FILE:-}" ] \
                && [ ! -r "${GATE_IMAGE_UPLOAD_KEY_FILE}" ]; then
            echo "::error::upload key file is not readable: ${GATE_IMAGE_UPLOAD_KEY_FILE}"
            exit 1
        fi
        if [ -r "${GATE_IMAGE_UPLOAD_KEY_FILE:-/nonexistent}" ] \
                && ! ssh-keygen -y -f "${GATE_IMAGE_UPLOAD_KEY_FILE}" \
                    >/dev/null 2>&1; then
            echo "::error::upload key file is not a valid SSH private key"
            exit 1
        fi
    fi
    if [ -z "${GATE_IMAGE_UPLOAD_TIMESTAMP:-}" ]; then
        # Jenkins uses one IMAGE_DATE per pipeline run; each daily job
        # is its own pod, so use the target's start time in Asia/Shanghai.
        GATE_IMAGE_UPLOAD_TIMESTAMP="$(TZ=Asia/Shanghai date +%Y%m%d%H%M%S)"
    fi
fi

# Cap parallelism: the CPU count visible inside the build container can
# be larger than the runner's actual CPU quota, which makes bitbake
# oversubscribe memory. Override with GATE_BB_THREADS.
GATE_BB_THREADS="${GATE_BB_THREADS:-8}"
case "${GATE_BB_THREADS}" in
    ''|0|0*|*[!0-9]*) GATE_BB_THREADS=8 ;;
esac

# Daily builds also build the SDK via do_populate_sdk; the PR gate
# drops that task to keep gate runs fast.
GATE_BUILD_SDK="${GATE_BUILD_SDK:-0}"
case "${GATE_BUILD_SDK}" in
    1|true|yes) GATE_BUILD_SDK=1 ;;
    *) GATE_BUILD_SDK=0 ;;
esac

# the checkout is owned by the root user that ran the runner step,
# while the build now runs as jenkins; without this git rejects the
# repository as dubious ownership
git config --global --add safe.directory '*' 2>/dev/null || true
# cache key branch: the PR target branch the runner reports
# (verified set on PR and comment events); GATE_TARGET_BRANCH can
# override it, and master is the last resort for manual runs
TARGET_BRANCH="${GATE_TARGET_BRANCH:-${ATOMGIT_BASE_REF:-master}}"
# the code under test: the PR worktree prepared by checkout_pr.sh
# (created when the run carries PR context); fall back to this
# checkout for manual runs without PR context. GATE_BUILD_SOURCE=
# checkout selects this checkout unconditionally (daily builds, which
# never have a PR worktree).
REPO_DIR="${GATE_PR_CODE_DIR:-/tmp/gate-pr-code}"
if [ "${GATE_BUILD_SOURCE:-}" = "checkout" ]; then
    REPO_DIR="$(git rev-parse --show-toplevel)"
elif [ ! -e "${REPO_DIR}/.git" ]; then
    # a PR run must never silently fall back to the base checkout:
    # checkout_pr.sh creates the head worktree for every PR shape
    # (including head == base), so its absence here means something
    # upstream of the build broke
    if [ -n "${ATOMGIT_HEAD_REF:-}" ]; then
        echo "::error::PR context (head ${ATOMGIT_HEAD_REF}) but no PR worktree at ${REPO_DIR} -"
        echo "::error::refusing to build the base branch"
        exit 1
    fi
    REPO_DIR="$(git rev-parse --show-toplevel)"
fi
SAMPLE_YAML="${REPO_DIR}/.oebuild/samples/${ARCH}/${IMAGE_NAME}.yaml"
RUN_ID="${GATE_RUN_ID:-$$}"
BUILD_YAML="/tmp/oebuild-gate-${IMAGE_NAME}-${RUN_ID}.yaml"
BUILD_LOG="/tmp/oebuild-gate-${IMAGE_NAME}-${RUN_ID}.log"
SMOKE_LOG="/tmp/oebuild-gate-${IMAGE_NAME}-${RUN_ID}.smoke.log"
BUILD_NAME="oebuild-gate-${IMAGE_NAME}-${RUN_ID}"

# shared per-branch source cache, exactly the Jenkins gate's
# cacheSrcDir; the compile yaml carries it so oebuild rsyncs the layer
# repos from the cache instead of cloning them. Warn loudly when the
# cache is not present (runner without the provisioning): the build
# still works, oebuild falls back to network clones, just slower.
CACHE_SRC_DIR="${GATE_SHARE_DIR:+${GATE_SHARE_DIR}/${TARGET_BRANCH}/oebuild_workspace/src}"
if [ -n "${CACHE_SRC_DIR}" ] && [ ! -d "${CACHE_SRC_DIR}" ]; then
    echo "::warning::shared cache ${CACHE_SRC_DIR} not present;" \
         "building without the cache (network clones, slower)"
fi

# sstate cache and hash equivalence database: one shared writable
# location for the whole branch, isolated from the source cache so the
# weekly purge (cache_regen.yml) clears it without re-downloading or
# re-checking-out anything
OEE_MASTER="${GATE_SHARE_DIR:+${GATE_SHARE_DIR}/oee_master}"
GATE_SSTATE_DIR=""
if [ -n "${OEE_MASTER}" ]; then
    if mkdir -p "${OEE_MASTER}/sstate-cache" 2>/dev/null; then
        GATE_SSTATE_DIR="${OEE_MASTER}/sstate-cache"
    else
        echo "::warning::cannot create ${OEE_MASTER}/sstate-cache;" \
             "sstate stays in the branch source cache"
    fi
fi

# trusted builds run their own hash equivalence server so the
# mappings land in the database next to sstate-cache under oee_master;
# the PR gate keeps the distro default (auto, per-build private
# database) so untrusted code cannot write shared state (workflow
# inputs arrive as true/false strings)
case "${GATE_HASHSERV_DIRECT:-0}" in
    1|true) GATE_HASHSERV_DIRECT=1 ;;
    *) GATE_HASHSERV_DIRECT=0 ;;
esac
GATE_HASHSERV_CONF=""
if [ "${GATE_HASHSERV_DIRECT}" = "1" ] \
        && [ -n "${CACHE_SRC_DIR}" ] && [ -d "${CACHE_SRC_DIR}" ]; then
    if HASHSERV_SOCK=$(bash "$(dirname "$0")/ensure_hashserve.sh" \
            "${CACHE_SRC_DIR}" "${ATOMGIT_RUN_ID:-run}-$$" \
            "${OEE_MASTER}" 2>&1); then
        echo "hash equivalence server: ${HASHSERV_SOCK}"
        echo "hash equivalence database: ${OEE_MASTER}/hashserve.db"
        GATE_HASHSERV_CONF="BB_HASHSERVE = \"unix://${HASHSERV_SOCK}\""
    else
        echo "${HASHSERV_SOCK}"
    fi
fi
export GATE_HASHSERV_CONF

# the workspace itself is ephemeral for this run
WORK_DIR="/tmp/${BUILD_NAME}"

if [ ! -f "${SAMPLE_YAML}" ]; then
    echo "::error::Sample YAML not found: ${SAMPLE_YAML}"
    exit 1
fi

echo "Building ${IMAGE_NAME} (arch=${ARCH}) as $(id -un)"
echo "Sample: ${SAMPLE_YAML}"
echo "Repo: ${REPO_DIR}"
echo "Workspace: ${WORK_DIR}"

# Resource diagnostics (cpus, memory, disk, cgroup limits) are off by
# default: in a public repository they would expose runner capacity.
# Set GATE_RESOURCE_DIAG=1 locally when triaging memory or disk issues.
GATE_RESOURCE_DIAG="${GATE_RESOURCE_DIAG:-0}"

resource_report() {
    [ "${GATE_RESOURCE_DIAG}" = "1" ] || return 0
    echo "== build environment =="
    echo "cpus: $(nproc 2>/dev/null || echo unknown)"
    free -m 2>/dev/null || true
    df -h /tmp / 2>/dev/null || true
    ulimit -a 2>/dev/null || true
    echo "== cgroup limits =="
    for f in /sys/fs/cgroup/memory.max \
             /sys/fs/cgroup/memory.current \
             /sys/fs/cgroup/memory.events \
             /sys/fs/cgroup/cpu.max \
             /sys/fs/cgroup/memory/memory.limit_in_bytes \
             /sys/fs/cgroup/memory/memory.usage_in_bytes \
             /sys/fs/cgroup/cpu/cpu.cfs_quota_us \
             /sys/fs/cgroup/cpu/cpu.cfs_period_us; do
        if [ -r "$f" ]; then
            echo "$f: $(tr '\n' ' ' <"$f" 2>/dev/null)"
        fi
    done
}

echo "bitbake threads: ${GATE_BB_THREADS}"
echo "build sdk: ${GATE_BUILD_SDK}"
resource_report

# Step 1: generate compile.yaml from the sample, mirroring the Jenkins
# gate's translateCompileToHost: build in host mode, pass the shared
# cache as cache_src_dir, pin DATETIME and inherit rm_work. The PR gate
# drops do_populate_sdk; GATE_BUILD_SDK=1 keeps it (or appends it after
# the image command) for daily builds.
python3 -c 'import yaml' >/dev/null 2>&1 || \
    pip3 install -q pyyaml -i https://pypi.tuna.tsinghua.edu.cn/simple
python3 - "${SAMPLE_YAML}" "${BUILD_YAML}" "${CACHE_SRC_DIR}" \
    "${GATE_BB_THREADS}" "${GATE_SSTATE_DIR}" "${GATE_BUILD_SDK}" << 'PYEOF'
import os
import sys
import yaml

src, dst, cache, bb_threads, sstate, build_sdk = (
    sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5],
    sys.argv[6] == '1')

with open(src, 'r') as f:
    data = yaml.safe_load(f)

data['build_in'] = 'host'
if cache:
    data['cache_src_dir'] = cache
extra = [
    'DATETIME = "20260101000000"',
    'INHERIT += "rm_work"',
    f'BB_NUMBER_THREADS = "{bb_threads}"',
    f'PARALLEL_MAKE = "-j{bb_threads}"',
    # xz -9 uses about 0.5 GiB per thread; containers see the host CPU
    # count (64) while the cgroup memory limit is 16 GiB, so archive_sdk's
    # xz -T64 gets OOM-killed. Match the bitbake thread cap (8 by default,
    # about 4 GiB RSS) instead of going fully serial.
    f'XZ_THREADS = "{bb_threads}"',
]
# oebuild's QuickBuild rewrites compile.yaml from a serializer that
# drops sstate_dir, so pin SSTATE_DIR in local_conf instead (the
# template default is a ?= and this assignment overrides it)
if sstate:
    extra.append(f'SSTATE_DIR = "{sstate}"')
data['local_conf'] = (data.get('local_conf') or '') + \
    '\n' + '\n'.join(extra) + '\n'

hashserv_conf = os.environ.get('GATE_HASHSERV_CONF', '')
if hashserv_conf:
    data['local_conf'] += hashserv_conf + '\n'

cmds = data.get('bitbake_cmds') or []
image_cmds = [cmd for cmd in cmds if 'do_populate_sdk' not in cmd]
sdk_cmds = [cmd for cmd in cmds if 'do_populate_sdk' in cmd]
if build_sdk:
    if not image_cmds:
        image_cmds = ['bitbake openeuler-image']
    if not sdk_cmds:
        target = 'openeuler-image'
        for cmd in image_cmds:
            tokens = cmd.split()
            if len(tokens) >= 2 and tokens[0] == 'bitbake' \
                    and not tokens[1].startswith('-'):
                target = tokens[1]
                break
        sdk_cmds = [f'bitbake {target} -c do_populate_sdk']
    data['bitbake_cmds'] = image_cmds + sdk_cmds
elif data.get('bitbake_cmds'):
    data['bitbake_cmds'] = image_cmds

with open(dst, 'w') as f:
    yaml.safe_dump(data, f, default_flow_style=False)

print(f"Generated compile YAML: {dst}")
print(f"  build_in: {data['build_in']}")
print(f"  cache_src_dir: {data.get('cache_src_dir', '(none)')}")
print(f"  sstate_dir: {sstate or '(branch cache default)'}")
print(f"  bitbake_cmds: {data.get('bitbake_cmds', 'default')}")
print(f"  bb_threads: {bb_threads}")
print(f"  build_sdk: {'enabled' if build_sdk else 'disabled'}")
print(f"  hashserve: {hashserv_conf or '(distro default)'}")
PYEOF

# Step 2: initialize the ephemeral workspace
echo "Preparing oebuild workspace: ${WORK_DIR}"
rm -rf "${WORK_DIR}"
oebuild init "${WORK_DIR}"

# oebuild reports some errors without a non-zero exit code (its root
# check just logs and returns), so verify the workspace was really
# created before continuing
if [ ! -d "${WORK_DIR}/src" ]; then
    echo "::error::oebuild init failed: ${WORK_DIR}/src was not created"
    exit 1
fi

# Step 3: re-set src - point the workspace at this PR's checkout and
# make sure the build directory exists; assert the link afterwards:
# oebuild init leaves src/ empty today, but if it (or any future
# step) ever created a real directory at the target, ln would nest
# the link inside it and the build would silently test upstream code
ln -sfn "${REPO_DIR}" "${WORK_DIR}/src/yocto-meta-openeuler"
if [ "$(readlink "${WORK_DIR}/src/yocto-meta-openeuler" 2>/dev/null || true)" != "${REPO_DIR}" ]; then
    echo "::error::src/yocto-meta-openeuler does not point at ${REPO_DIR}; refusing to build"
    exit 1
fi
mkdir -p "${WORK_DIR}/build"
cd "${WORK_DIR}"

# Step 4: run the build, streaming output live
echo "Starting build of ${IMAGE_NAME} ..."
set +e
oebuild "${BUILD_YAML}" 2>&1 | tee "${BUILD_LOG}"
BUILD_RC=${PIPESTATUS[0]}
set -e

# oebuild returns 0 even on some early errors (its root check just
# logs and returns), so the exit code alone cannot be trusted: require
# all three of exit code, clean log and deployed artifacts
fail=0
if [ "${BUILD_RC}" -ne 0 ]; then
    echo "::error::oebuild exited with code ${BUILD_RC}"
    fail=1
fi
if grep -q "ERROR" "${BUILD_LOG}" 2>/dev/null; then
    echo "::error::build log contains ERROR lines"
    fail=1
fi
# search any build directory below the workspace instead of assuming
# the directory is named after this run; -print -quit avoids the
# find|grep -q SIGPIPE race under pipefail
deployed=$(find "${WORK_DIR}/build" -path '*/tmp/deploy/images/*' \
    -type f -print -quit 2>/dev/null || true)
if [ -z "${deployed}" ]; then
    echo "::error::no deployed images under ${WORK_DIR}/build/*/tmp/deploy/images"
    fail=1
fi

if [ "${fail}" -ne 0 ]; then
    echo "::error::${IMAGE_NAME} build FAILED"
    resource_report
    echo "===== first ERROR in the build log (+-20 lines) ====="
    err_line=$(grep -n -m1 'ERROR' "${BUILD_LOG}" 2>/dev/null | cut -d: -f1 || true)
    if [ -n "${err_line}" ]; then
        start=$((err_line > 20 ? err_line - 20 : 1))
        sed -n "${start},$((err_line + 20))p" "${BUILD_LOG}" 2>/dev/null || true
    fi
    echo "===== last 80 lines of the build log ====="
    tail -80 "${BUILD_LOG}" 2>/dev/null || true
    echo "========================================="
    echo "full build log kept at ${BUILD_LOG}"
    rm -rf "${WORK_DIR}" "${BUILD_YAML}"
    exit 1
fi

echo "${IMAGE_NAME} build PASSED"

# Locate the output directory that upload_image.sh packages (reset per
# workspace, so do_image_complete/do_populate_sdk postprocesses always
# recreate it). Daily builds also build the SDK via do_populate_sdk,
# which copies the SDK installer into this directory (copy_opeueuler_sdk).
OUTPUT_DIR=""
if [ "${GATE_BUILD_SDK}" = "1" ] || [ -n "${GATE_IMAGE_UPLOAD_MODE}" ]; then
    OUTPUT_DIR="$(find "${WORK_DIR}/build" -mindepth 3 -maxdepth 3 \
        -type d -path '*/output/*' -print -quit 2>/dev/null || true)"
fi
if [ "${GATE_BUILD_SDK}" = "1" ]; then
    if [ -z "${OUTPUT_DIR}" ]; then
        echo "::error::${IMAGE_NAME} SDK build requested but no output directory under ${WORK_DIR}/build"
        echo "full build log kept at ${BUILD_LOG}"
        rm -rf "${WORK_DIR}" "${BUILD_YAML}" "${SMOKE_LOG}"
        exit 1
    fi
    SDK_SH=$(find "${OUTPUT_DIR}" -maxdepth 1 -type f \
        -name '*-toolchain-*.sh' -print -quit 2>/dev/null || true)
    if [ -z "${SDK_SH}" ]; then
        SDK_SH=$(find "${OUTPUT_DIR}" -maxdepth 1 -type l \
            -name '*-toolchain-*.sh' -print -quit 2>/dev/null || true)
    fi
    if [ -z "${SDK_SH}" ]; then
        echo "::error::${IMAGE_NAME} SDK build requested but no SDK installer in ${OUTPUT_DIR}"
        find "${OUTPUT_DIR}" -mindepth 1 -maxdepth 1 -printf '  %f\n' 2>/dev/null | sort || true
        echo "full build log kept at ${BUILD_LOG}"
        rm -rf "${WORK_DIR}" "${BUILD_YAML}" "${SMOKE_LOG}"
        exit 1
    fi
    echo "${IMAGE_NAME} SDK installer: ${SDK_SH}"
fi

if [ "${SMOKE}" -eq 1 ]; then
    echo "Locating deployed QEMU qemuboot.conf..."
    QB_CONF=$(find "${WORK_DIR}/build" -path '*/tmp/deploy/images/*' \
        -name '*.qemuboot.conf' -type f -print -quit 2>/dev/null || true)
    if [ -z "${QB_CONF}" ]; then
        QB_CONF=$(find "${WORK_DIR}/build" -path '*/tmp/deploy/images/*' \
            -name '*.qemuboot.conf' -type l -print -quit 2>/dev/null || true)
    fi
    if [ -z "${QB_CONF}" ]; then
        echo "::error::${IMAGE_NAME} smoke test requested but no *.qemuboot.conf was deployed"
        echo "full build log kept at ${BUILD_LOG}"
        rm -rf "${WORK_DIR}" "${BUILD_YAML}"
        exit 1
    fi

    echo "QEMU smoke test: ${QB_CONF}"
    if ! python3 -c 'import pexpect' >/dev/null 2>&1; then
        echo "pexpect not found; installing pexpect==4.9.0 for the QEMU smoke test..."
        PEXPECT_SPEC="pexpect==4.9.0"
        PEXPECT_OK=0
        if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
            if sudo -n pip3 install --quiet "${PEXPECT_SPEC}" \
                    -i https://pypi.tuna.tsinghua.edu.cn/simple; then
                PEXPECT_OK=1
            fi
        fi
        if [ "${PEXPECT_OK}" -ne 1 ]; then
            if pip3 install --quiet --user "${PEXPECT_SPEC}" \
                    -i https://pypi.tuna.tsinghua.edu.cn/simple; then
                PEXPECT_OK=1
            fi
        fi
        if [ "${PEXPECT_OK}" -ne 1 ]; then
            echo "::error::${IMAGE_NAME} smoke test requires pexpect (pip install failed)"
            echo "full build log kept at ${BUILD_LOG}"
            rm -rf "${WORK_DIR}" "${BUILD_YAML}"
            exit 1
        fi
    fi

    TIMEOUT_TOTAL="${GATE_SMOKE_TOTAL_TIMEOUT:-600}"
    case "${TIMEOUT_TOTAL}" in
        ''|0|0*|*[!0-9]*) TIMEOUT_TOTAL=600 ;;
    esac
    set +e
    if command -v timeout >/dev/null 2>&1; then
        timeout --kill-after=30 "$((TIMEOUT_TOTAL + 60))" \
            python3 "${SCRIPT_DIR}/qemu_smoke.py" \
            --qemuboot "${QB_CONF}" \
            --src-dir "${WORK_DIR}/src" \
            --log "${SMOKE_LOG}"
        SMOKE_RC=$?
    else
        python3 "${SCRIPT_DIR}/qemu_smoke.py" \
            --qemuboot "${QB_CONF}" \
            --src-dir "${WORK_DIR}/src" \
            --log "${SMOKE_LOG}"
        SMOKE_RC=$?
    fi
    set -e
    if [ "${SMOKE_RC}" -ne 0 ]; then
        echo "::error::${IMAGE_NAME} QEMU smoke FAILED (rc=${SMOKE_RC})"
        echo "smoke log kept at ${SMOKE_LOG}"
        echo "full build log kept at ${BUILD_LOG}"
        rm -rf "${WORK_DIR}" "${BUILD_YAML}"
        exit 1
    fi
    echo "${IMAGE_NAME} smoke PASSED"
fi

if [ -n "${GATE_IMAGE_UPLOAD_MODE}" ]; then
    if [ -z "${OUTPUT_DIR}" ]; then
        echo "::error::${IMAGE_NAME} ${GATE_IMAGE_UPLOAD_MODE} requested but no output directory under ${WORK_DIR}/build"
        rm -rf "${WORK_DIR}" "${BUILD_YAML}" "${BUILD_LOG}" "${SMOKE_LOG}"
        exit 1
    fi
    echo "Preparing ${IMAGE_NAME} from ${OUTPUT_DIR} (mode=${GATE_IMAGE_UPLOAD_MODE})"
    publish_env=(GATE_IMAGE_UPLOAD_TIMESTAMP="${GATE_IMAGE_UPLOAD_TIMESTAMP}")
    if [ "${GATE_IMAGE_UPLOAD_MODE}" = "stage" ]; then
        publish_env+=(
            GATE_IMAGE_UPLOAD_STAGE_ROOT="${GATE_IMAGE_UPLOAD_STAGE_ROOT}"
        )
    fi
    if ! env "${publish_env[@]}" bash "${SCRIPT_DIR}/upload_image.sh" \
            "${ARCH}" "${IMAGE_NAME}" "${OUTPUT_DIR}"; then
        echo "::error::${IMAGE_NAME} image ${GATE_IMAGE_UPLOAD_MODE} FAILED"
        rm -rf "${WORK_DIR}" "${BUILD_YAML}" "${BUILD_LOG}" "${SMOKE_LOG}"
        exit 1
    fi
    echo "${IMAGE_NAME} ${GATE_IMAGE_UPLOAD_MODE} PASSED"
fi

# cleanup: drop the ephemeral workspace; the shared cache is untouched
rm -rf "${WORK_DIR}" "${BUILD_YAML}" "${BUILD_LOG}" "${SMOKE_LOG}"
echo "${IMAGE_NAME} gate check complete"
