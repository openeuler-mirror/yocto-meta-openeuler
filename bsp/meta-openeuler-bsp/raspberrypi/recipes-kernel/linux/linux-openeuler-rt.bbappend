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

# the kernel6 RPi tree shares the 189.5.1 baseline with the mainline
# kernel6 tree, so it keeps the mainline kernel6 zImage patch; the 5.10
# RPi tree ships no zImage support patch at all
SRC_URI:remove:raspberrypi4-64 = " \
    ${@bb.utils.contains('DISTRO_FEATURES', 'kernel6', '', \
        'file://patches/${ARCH}/0001-arm64-add-zImage-support-for-arm64.patch', d)} \
"

require linux-openeuler-rpi.inc
