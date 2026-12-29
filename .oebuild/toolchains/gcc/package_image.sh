#!/bin/bash
#
# package_image.sh — 将已构建好的 GCC 交叉编译链打包成工具链镜像
#
# 流程：
#   1) 从 X_TOOLS_DIR 收集五套已构建的 GCC 工具链（aarch64/arm32/riscv64/x86_64 + arm32 软浮点）；
#   2) 在临时构建上下文中按 openeuler.bbclass 约定重命名为
#      openeuler_gcc_{arm64le,arm32le,arm32le-soft,riscv64,x86_64}；
#   3) 基于 openEuler 24.03 生成 Dockerfile 并构建工具链镜像；
#   4) 默认只构建本地镜像，不推送；只有显式指定 --push 才执行 docker push。
#
# 专用工具链镜像统一命名为 toolchains-gcc:master（Harbor 完整地址为
# hub.oepkgs.net/openeuler-embedded/toolchains-gcc:master，供 master 分支使用）。
#
# 用法：
#   ./package_image.sh [选项] [X_TOOLS_DIR]
#
# 示例：
#   ./package_image.sh /path/to/build/toolchains/x-tools
#   ./package_image.sh --push
#
# 环境变量：
#   X_TOOLS_DIR             工具链产物根目录（默认自动探测）
#   GCC_TOOLCHAIN_IMAGE     镜像名（默认 hub.oepkgs.net/openeuler-embedded/toolchains-gcc:master）
#   GCC_TOOLCHAIN_BASE_IMAGE 基础镜像（默认 hub.oepkgs.net/openeuler/openeuler:24.03）
#   DOCKER                  docker 命令（默认 docker）
#   DOCKER_BUILD_ARGS       附加给 docker build 的参数（如 "--network host"）
#

set -euo pipefail

# ---------------------------------------------------------------------------
# 路径自定位
# ---------------------------------------------------------------------------
resolve_script_dir() {
	local script="$1"
	case "$script" in
		/*) echo "${script}" ;;
		*)  echo "${PWD}/${script}" ;;
	esac
}

THIS_SCRIPT="$(resolve_script_dir "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "${THIS_SCRIPT}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
WORKSPACE_ROOT="$(cd "${REPO_ROOT}/../.." && pwd)"

# 专用工具链镜像统一命名
DEFAULT_IMAGE="hub.oepkgs.net/openeuler-embedded/toolchains-gcc:master"
DEFAULT_BASE_IMAGE="hub.oepkgs.net/openeuler/openeuler:24.03"

IMAGE_REF="${GCC_TOOLCHAIN_IMAGE:-${DEFAULT_IMAGE}}"
BASE_IMAGE="${GCC_TOOLCHAIN_BASE_IMAGE:-${DEFAULT_BASE_IMAGE}}"
DOCKER="${DOCKER:-docker}"
DO_PUSH=0
X_TOOLS_ARG=""

info()  { echo "[INFO] $*"; }
warn()  { echo "[WARN] $*" >&2; }
die()   { echo "Error: $*" >&2; exit 1; }

usage() {
	cat <<EOF
将已构建的 GCC 交叉编译链打包成工具链镜像

用法:
  ${THIS_SCRIPT##*/} [选项] [X_TOOLS_DIR]

参数:
  X_TOOLS_DIR              crosstool-NG 输出目录，默认为当前目录的 x-tools/，
                           或 workspace/build/toolchains/x-tools

选项:
  -d, --x-tools DIR        同 X_TOOLS_DIR
      --image REF          镜像名（默认 ${DEFAULT_IMAGE}）
      --base-image REF     基础镜像（默认 ${DEFAULT_BASE_IMAGE}）
      --push               构建完成后执行 docker push（默认不推送）
      --no-push            仅本地构建（默认）
  -h, --help               显示帮助

说明:
  脚本按以下对应关系收集五套工具链：
    aarch64-openeuler-linux-gnu         -> openeuler_gcc_arm64le
    arm-openeuler-linux-gnueabihf       -> openeuler_gcc_arm32le
    arm-openeuler-linux-gnueabi         -> openeuler_gcc_arm32le-soft
    riscv64-openeuler-linux-gnu         -> openeuler_gcc_riscv64
    x86_64-openeuler-linux-gnu          -> openeuler_gcc_x86_64
  如果 X_TOOLS_DIR 中已经是对应的 openeuler_gcc_* 目录名，也会直接使用。

  默认只生成本地镜像，不会访问或推送 Harbor：
    docker push ${IMAGE_REF}
EOF
}

# ---------------------------------------------------------------------------
# 参数解析
# ---------------------------------------------------------------------------
while [ $# -gt 0 ]; do
	case "$1" in
		-d|--x-tools)
			[ $# -ge 2 ] || die "$1 requires an argument"
			X_TOOLS_ARG="$2"
			shift 2
			;;
		--image)
			[ $# -ge 2 ] || die "$1 requires an argument"
			IMAGE_REF="$2"
			shift 2
			;;
		--base-image)
			[ $# -ge 2 ] || die "$1 requires an argument"
			BASE_IMAGE="$2"
			shift 2
			;;
		--push)
			DO_PUSH=1
			shift
			;;
		--no-push)
			DO_PUSH=0
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		--)
			shift
			while [ $# -gt 0 ]; do
				[ -z "${X_TOOLS_ARG}" ] || die "unexpected argument: $1"
				X_TOOLS_ARG="$1"
				shift
			done
			;;
		-*)
			die "unknown option: $1"
			;;
		*)
			[ -z "${X_TOOLS_ARG}" ] || die "unexpected argument: $1"
			X_TOOLS_ARG="$1"
			shift
			;;
	esac
done

command -v "${DOCKER}" >/dev/null 2>&1 || die "docker command '${DOCKER}' not found"

# ---------------------------------------------------------------------------
# 定位工具链产物目录
# ---------------------------------------------------------------------------
X_TOOLS_DIR="${X_TOOLS_ARG:-${X_TOOLS_DIR:-}}"
if [ -z "${X_TOOLS_DIR}" ]; then
	if [ -d "${PWD}/x-tools" ]; then
		X_TOOLS_DIR="${PWD}/x-tools"
	elif [ -d "${WORKSPACE_ROOT}/build/toolchains/x-tools" ]; then
		X_TOOLS_DIR="${WORKSPACE_ROOT}/build/toolchains/x-tools"
	else
		die "cannot locate x-tools directory; pass X_TOOLS_DIR or --x-tools DIR"
	fi
fi
[ -d "${X_TOOLS_DIR}" ] || die "x-tools directory not found: ${X_TOOLS_DIR}"
X_TOOLS_DIR="$(cd "${X_TOOLS_DIR}" && pwd)"
info "toolchain source: ${X_TOOLS_DIR}"

# 目标目录名 -> 候选源目录名
TC_SPECS=(
	"openeuler_gcc_arm64le:aarch64-openeuler-linux-gnu"
	"openeuler_gcc_arm32le:arm-openeuler-linux-gnueabihf"
	"openeuler_gcc_arm32le-soft:arm-openeuler-linux-gnueabi"
	"openeuler_gcc_riscv64:riscv64-openeuler-linux-gnu"
	"openeuler_gcc_x86_64:x86_64-openeuler-linux-gnu"
)

resolve_toolchain() {
	local dest="$1"
	shift
	local candidate

	if [ -d "${X_TOOLS_DIR}/${dest}" ]; then
		echo "${X_TOOLS_DIR}/${dest}"
		return 0
	fi
	for candidate in "$@"; do
		if [ -d "${X_TOOLS_DIR}/${candidate}" ]; then
			echo "${X_TOOLS_DIR}/${candidate}"
			return 0
		fi
	done
	return 1
}

check_toolchain_dir() {
	local dir="$1"
	[ -d "${dir}/bin" ] || die "invalid toolchain '${dir}': bin/ not found"
	local compilers=("${dir}"/bin/*-gcc)
	[ -e "${compilers[0]}" ] || die "invalid toolchain '${dir}': no *-gcc found in bin/"
}

# ---------------------------------------------------------------------------
# 准备临时 docker build 上下文
# ---------------------------------------------------------------------------
CTX_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gcc-toolchain-image.XXXXXX")"
cleanup() {
	rm -rf "${CTX_DIR}"
}
trap cleanup EXIT

mkdir -p "${CTX_DIR}/toolchains"

declare -A TC_SOURCES=()
for spec in "${TC_SPECS[@]}"; do
	dest="${spec%%:*}"
	candidates="${spec#*:}"
	# shellcheck disable=SC2086
	src="$(resolve_toolchain "${dest}" ${candidates})" || die "missing toolchain for ${dest} (candidates: ${candidates})"
	check_toolchain_dir "${src}"
	info "staging ${dest} <- ${src}"
	cp -a "${src}" "${CTX_DIR}/toolchains/${dest}"
	# ct-ng 产物目录可能为只读，复制后恢复用户写权限，避免后续构建/扩展受限
	chmod -R u+rwX "${CTX_DIR}/toolchains/${dest}"
	# 构建日志体积较大且镜像中无用途，不打包
	find "${CTX_DIR}/toolchains/${dest}" -type f -name 'build.log.bz2' -delete
	TC_SOURCES["${dest}"]="${src}"
done

# ---------------------------------------------------------------------------
# 生成 Dockerfile
# ---------------------------------------------------------------------------
cat > "${CTX_DIR}/Dockerfile" <<EOF
FROM ${BASE_IMAGE}

ARG TOOLCHAIN_VERSION=master
LABEL org.opencontainers.image.title="openEuler Embedded GCC toolchains"
LABEL org.opencontainers.image.description="GCC cross toolchains for aarch64/arm32 (hard/soft)/riscv64/x86-64"
LABEL org.opencontainers.image.version="\${TOOLCHAIN_VERSION}"
LABEL org.opencontainers.image.source="https://atomgit.com/openeuler/yocto-meta-openeuler"

# Keep the same paths openeuler.bbclass expects.
COPY --chown=1000:1000 toolchains/openeuler_gcc_arm64le /usr1/openeuler/gcc/openeuler_gcc_arm64le
COPY --chown=1000:1000 toolchains/openeuler_gcc_arm32le /usr1/openeuler/gcc/openeuler_gcc_arm32le
COPY --chown=1000:1000 toolchains/openeuler_gcc_arm32le-soft /usr1/openeuler/gcc/openeuler_gcc_arm32le-soft
COPY --chown=1000:1000 toolchains/openeuler_gcc_riscv64 /usr1/openeuler/gcc/openeuler_gcc_riscv64
COPY --chown=1000:1000 toolchains/openeuler_gcc_x86_64 /usr1/openeuler/gcc/openeuler_gcc_x86_64

# Do not chmod/chown recursively here: it would copy up the whole toolchain
# tree into an extra layer.
EOF

# ---------------------------------------------------------------------------
# 构建镜像
# ---------------------------------------------------------------------------
build_args=()
if [ -n "${DOCKER_BUILD_ARGS:-}" ]; then
	# shellcheck disable=SC2206
	build_args=(${DOCKER_BUILD_ARGS})
fi

tag_version="${IMAGE_REF##*:}"
[ -n "${tag_version}" ] && [ "${tag_version}" != "${IMAGE_REF}" ] || tag_version="master"

info "building image: ${IMAGE_REF}"
"${DOCKER}" build \
	"${build_args[@]}" \
	--build-arg "TOOLCHAIN_VERSION=${tag_version}" \
	-t "${IMAGE_REF}" \
	"${CTX_DIR}"

if [ "${DO_PUSH}" -eq 1 ]; then
	info "pushing image: ${IMAGE_REF}"
	"${DOCKER}" push "${IMAGE_REF}"
	info "pushed: ${IMAGE_REF}"
else
	info "built local image: ${IMAGE_REF}"
	echo "Push not performed. To publish:"
	echo "    docker login hub.oepkgs.net"
	echo "    docker push ${IMAGE_REF}"
fi

cat <<EOF

Toolchain image ready:
  ${IMAGE_REF}

Toolchains packaged:
  openeuler_gcc_arm64le <- ${TC_SOURCES[openeuler_gcc_arm64le]}
  openeuler_gcc_arm32le <- ${TC_SOURCES[openeuler_gcc_arm32le]}
  openeuler_gcc_arm32le-soft <- ${TC_SOURCES[openeuler_gcc_arm32le-soft]}
  openeuler_gcc_riscv64 <- ${TC_SOURCES[openeuler_gcc_riscv64]}
  openeuler_gcc_x86_64  <- ${TC_SOURCES[openeuler_gcc_x86_64]}
EOF
