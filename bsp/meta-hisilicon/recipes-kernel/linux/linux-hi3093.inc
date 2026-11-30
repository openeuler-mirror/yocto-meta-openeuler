# 5.10-tag3093 and 6.6-tag3093 (openEuler-24.03-LTS-SP3 tag) for the BSP kernel.
# PV also drives: S = ${WORKDIR}/kernel-${PV} and OPENEULER_REPO_NAMES below.
PV = "${@bb.utils.contains('DISTRO_FEATURES', 'kernel6', '6.6-tag3093', '5.10-tag3093', d)}"

# kernel-5.10-tag3093 / src-kernel-5.10-tag3093  or  kernel-6.6-tag3093 / src-kernel-6.6-tag3093
OPENEULER_REPO_NAMES = "kernel-${PV} src-kernel-${PV}"

# add recipes-kernel path to find patch and defconfig
FILESEXTRAPATHS:append := "${THISDIR}/files/:"

# 5.10 -> files/config/hi3093/defconfig
# 6.6  -> files/config/kernel6-hi3093/defconfig
OPENEULER_KERNEL_CONFIG = "file://config/${CONFIGVERSION}hi3093/defconfig"

# These three patches are BSP patches against the HiSilicon 5.10 kernel source
# (mmc / pfp / ipc), they do not apply to 6.6.
SRC_URI:prepend:hi3093 = "${@bb.utils.contains('DISTRO_FEATURES', 'kernel6', '', ' \
    file://patch/0001-kernel-22.03-lts-sp3-mmc.patch \
    file://patch/0001-kernel-support-pfp.patch \
    file://patch/0001-kernel-support-ipc.patch \
', d)}"

# The generic 6.6 zImage patch in meta-openeuler is generated against the
# community kernel-6.6 source; the 24.03-LTS-SP3 tag source has a different
# arch/arm64/Kconfig, so use the BSP copy and drop the generic patch for hi3093.
SRC_URI:remove:hi3093 = "${@bb.utils.contains('DISTRO_FEATURES', 'kernel6', 'file://patches/arm64/0001-kernel6.6-arm64-add-zImage-support-for-arm64.patch', '', d)}"
SRC_URI:append:hi3093 = "${@bb.utils.contains('DISTRO_FEATURES', 'kernel6', ' file://patch/0001-kernel6.6-arm64-add-zImage-support-for-arm64.patch', '', d)}"
