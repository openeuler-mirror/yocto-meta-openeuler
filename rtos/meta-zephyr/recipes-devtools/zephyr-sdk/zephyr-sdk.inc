SUMMARY = "Zephyr SDK Bundle"
DESCRIPTION = "Pre-built Zephyr SDK distributed by the openKylin community, \
mirrored from the Zephyr Project sdk-ng releases"
HOMEPAGE = "https://gitcode.com/openkylin/sdk-ng"
COMPATIBLE_HOST = "(x86_64|aarch64).*-linux"

LICENSE = "Apache-2.0"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/Apache-2.0;md5=89aea4e17d99a7cacdbeed46a0096b10"

INHIBIT_DEFAULT_DEPS = "1"
# CMake is required by the setup script
DEPENDS += "cmake"

SDK_ARCHIVE = "zephyr-sdk-${PV}_linux-${BUILD_ARCH}.tar.xz"
SDK_NAME = "${BUILD_ARCH}"
SRC_URI = "https://gitcode.com/openkylin/sdk-ng/releases/download/v${PV}/${SDK_ARCHIVE};name=${SDK_NAME}"

SRC_URI[x86_64.sha256sum] = "37a8c5b5569c2b482d39099c65fe3ddac4e43524996c731907e1e9f5818cbba7"
SRC_URI[aarch64.sha256sum] = "6e38018f70af5e90c18cc04c2f8ac5a91c99f5559b25692d1b0de328c3edb88a"

do_configure[noexec] = "1"
do_compile[noexec] = "1"

ZEPHYR_SDK_DIR = "${prefix}/zephyr-sdk"

# The bundle ships every GNU toolchain (~9GB unpacked); keep only the ones the
# layer builds for. Add e.g. riscv64-zephyr-elf when another target is needed.
ZEPHYR_SDK_TOOLCHAINS ?= "aarch64-zephyr-elf"

# The SDK host tools (setup.sh -h) are deliberately not installed: the
# installer bakes the absolute sysroot path into the ELF interpreter, which
# breaks once the recipe sysroot is staged. Host tools (dtc, gperf, ninja)
# come from the build container instead.
do_install() {
    install -d ${D}${prefix}

    for toolchain in $(ls ${WORKDIR}/zephyr-sdk-${PV}/gnu); do
        case " ${ZEPHYR_SDK_TOOLCHAINS} " in
            *" ${toolchain} "*) ;;
            *) rm -rf "${WORKDIR}/zephyr-sdk-${PV}/gnu/${toolchain}" ;;
        esac
    done

    cp -r ${WORKDIR}/zephyr-sdk-${PV} ${D}${ZEPHYR_SDK_DIR}
}

SYSROOT_DIRS += "${ZEPHYR_SDK_DIR}"
INHIBIT_SYSROOT_STRIP = "1"
BBCLASSEXTEND = "native"
