# main bb: meta-wayland/recipes-wlroots/wlroots/wlroots_git.bb
# from https://github.com/MarkusVolk/meta-wayland.git 
FILESEXTRAPATHS:prepend := "${THISDIR}/files/:"

PV = "0.17.4"

# the source tarball now comes from src-openeuler (manifest: wlroots):
# remove the upstream SCM URI from the main recipe explicitly instead
# of relying on src_uri_set stripping it only when the manifest lookup
# hits, so an offline fetch never attempts the gitlab clone
SRC_URI:remove = "git://gitlab.freedesktop.org/wlroots/wlroots.git;branch=master;protocol=https"

# issue: hwdata or hwdata native not found in do_configure
# Using the host's data file as a workaround:
#    * HWdata needs to be installed on the host
SRC_URI += " \
        file://wlroots-${PV}.tar.gz;name=src-tarball \
        file://use-hwdata-host.patch \
"

# named URI: the anonymous SRC_URI[sha256sum] key would bind to the
# git:// URI at the head of SRC_URI instead of this tarball
SRC_URI[src-tarball.sha256sum] = "ecbeef7e11f3182da1044fd2b9f52bb772a261ce510c09023ec6f8024a560c5d"

S = "${WORKDIR}/wlroots-${PV}"

PACKAGECONFIG += " \
        ${@bb.utils.contains('DISTRO_FEATURES', 'x11 wayland', 'xwayland', '', d)} \
"
EXTRA_OEMESON += " -Dbackends=drm,libinput,x11 "

# The default RPATH of tinywl points to $ORIGIN/.., which is ineffective and insecure and needs to be removed
DEPENDS += "patchelf-native"
do_install:append() {
        patchelf --remove-rpath ${D}${bindir}/tinywl
}
