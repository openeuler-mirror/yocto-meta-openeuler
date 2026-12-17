# gstreamer1.0-plugins-bad: openEuler 1.16.2 -> upstream 1.22.5
# Aligned with gstreamer1.0 (1.22.5) and gstreamer1.0-plugins-base (1.22.5)
# used elsewhere in this BSP.
#
# The src-openeuler/gstreamer1-plugins-bad-free repo has no 1.22.5 (LTS lines
# stay at 1.16.2, newer lines go straight to 1.24+), so fetch the tarball from
# upstream gstreamer.freedesktop.org like gstreamer1.0_1.22.5.bb does.
# Leaving OPENEULER_LOCAL_NAME at its default (BPN) keeps the https SRC_URI
# untouched by openeuler.bbclass (BPN is not in the manifest).

PV = "1.22.5"

# upstream 1.22.5 predates several 2023 CVEs (fixed in 1.22.6/1.22.8);
# backport the fixes carried by openEuler
SRC_URI:append = " \
    file://CVE-2023-40474.patch \
    file://CVE-2023-40475.patch \
    file://CVE-2023-40476.patch \
    file://CVE-2023-44446.patch \
    file://CVE-2023-44429.patch \
    "

# poky 1.20.5 patches do not apply to 1.22.5
SRC_URI:remove = " \
    file://0001-fix-maybe-uninitialized-warnings-when-compiling-with.patch \
    file://0002-avoid-including-sys-poll.h-directly.patch \
    file://0003-ensure-valid-sentinals-for-gst_structure_get-etc.patch \
    file://0004-opencv-resolve-missing-opencv-data-dir-in-yocto-buil.patch \
    "

SRC_URI[sha256sum] = "e64e75cdafd7ff2fc7fc34e855b06b1e3ed227cc06fa378d17bbcd76780c338c"

FILESEXTRAPATHS:append := "${THISDIR}/gstreamer1.0-plugins-bad/:"
