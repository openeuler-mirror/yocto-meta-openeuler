# For the Raspberry Pi, we don't need to apply the aarch64 patches
SRC_URI:remove:raspberrypi4-64 = " \
    file://src-kernel-${PV}/0001-modify-openeuler_defconfig-for-rt62.patch \
    file://src-kernel-${PV}/patch-6.6.0-6.0.0-rt20.patch \
    file://src-kernel-${PV}/patch-6.6.0-6.0.0-rt20.patch-openeuler_defconfig.patch \
    file://src-kernel-${PV}/0001-apply-preempt-RT-patch.patch \
"

# 0002-modify-bcm2711_defconfig-for-rt-rpi-kernel.patch not need 
# for we have kernel meta data feature to enable it
# in kernel 6.6, this patch will patch failed, it is for 5.10
# kernel6: the RPi kernel tree (kernel-${PV}-tag-rpi) is pinned to its
# own tag, so take the RPi kernel patch and the RPi-specific RT patch
# from the matching packaging tag (src-kernel-${PV}-tag-rpi)
SRC_URI:append:raspberrypi4-64 = "\
    ${@bb.utils.contains('DISTRO_FEATURES', 'kernel6', ' \
        file://src-kernel-${PV}-tag-rpi/0000-raspberrypi-kernel.patch \
        file://src-kernel-${PV}-tag-rpi/0001-raspberrypi-kernel-RT.patch \
    ' ,' \
        file://src-kernel-${PV}-tag-rpi/0000-raspberrypi-kernel.patch \
        file://src-kernel-${PV}-tag-rpi/0002-modify-bcm2711_defconfig-for-rt-rpi-kernel.patch \
        file://src-kernel-${PV}-tag-rpi/0003-rpi4-extern.patch \
        file://src-kernel-${PV}-tag-rpi/0001-apply-preempt-RT-patch.patch \
    ', d)} \
"

# the zImage patch selection lives in linux-openeuler.bbappend, which
# only matches the non-RT recipe (linux-openeuler.bb): the mainline
# kernel6 zImage patch is refreshed per the kernel-6.6 baseline
# (arch/arm64/Kconfig gained more trailing sources) and its context
# does not exist in the tag-rpi tree, so the RT build on the RPi
# machine must drop it and take the tag-matching variant itself,
# mirroring what linux-openeuler.bbappend does for the non-RT build
SRC_URI:remove:raspberrypi4-64 = " \
    file://patches/${ARCH}/0001-kernel6.6-arm64-add-zImage-support-for-arm64.patch \
    file://patches/${ARCH}/0001-arm64-add-zImage-support-for-arm64.patch \
"
SRC_URI:append:raspberrypi4-64 = " \
    ${@bb.utils.contains('DISTRO_FEATURES', 'kernel6', ' \
        file://patches/${ARCH}/0001-kernel6.6-arm64-add-zImage-support-for-arm64-tag-rpi.patch \
    ', '', d)} \
"

require linux-openeuler-rpi.inc
