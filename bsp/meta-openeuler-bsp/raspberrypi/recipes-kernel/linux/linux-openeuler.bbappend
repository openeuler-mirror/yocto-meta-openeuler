# the RPi kernel tree (kernel-${PV}-tag-rpi) is pinned to its own tag,
# so the RPi kernel patch must come from the matching src-openeuler
# packaging tag (src-kernel-${PV}-tag-rpi) instead of src-kernel-${PV}
# the 5.10 bcm2711_defconfig created by the packaging patch still requests
# the tcindex/rsvp classifiers, which the openEuler 5.10 kernel removed;
# drop them (right after the packaging patch) so do_kernel_configcheck
# does not report missing symbols. the 6.6 defconfig is already clean.
SRC_URI:append:raspberrypi4-64 = " \
    ${@bb.utils.contains('DISTRO_FEATURES', 'kernel6', ' \
        file://src-kernel-${PV}-tag-rpi/0000-raspberrypi-kernel.patch \
    ' ,' \
        file://src-kernel-${PV}-tag-rpi/0000-raspberrypi-kernel.patch \
        file://0001-rpi-defconfig-drop-removed-cls-classifiers.patch \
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
