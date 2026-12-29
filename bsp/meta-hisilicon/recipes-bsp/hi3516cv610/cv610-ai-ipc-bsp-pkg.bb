DESCRIPTION = "BSP package for cv610-ai-ipc board (WS73 USB WiFi)"
SECTION = "base"
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COREBASE}/meta/files/common-licenses/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

DEPENDS = "update-rc.d-native"

OPENEULER_LOCAL_NAME = "hipico_hardware_driver"

# reg-tools links vendor-prebuilt soft-float libsecurec.a into hard-float btools;
# the securec API has no floating point arguments, so allow the ABI attribute mismatch.
SRC_URI = " file://hipico_hardware_driver \
        file://0001-reg-tools-allow-linking-prebuilt-soft-float-libsecurec.patch \
        ${@bb.utils.contains('DISTRO_FEATURES', 'systemd', ' file://hipico-bsp.service ', '', d)} \
        file://rcS \
        file://inittab \
        file://console_sh \
        file://home.sh \
        file://S50sshd \
        file://start_wifi.sh \
        file://wpa_supplicant.conf \
"

S = "${WORKDIR}/hipico_hardware_driver"

# Vendor-prebuilt sparklink binaries depend on the soft-float dynamic loader
# (ld-linux.so.3), which is not provided by the hard-float glibc package.
INSANE_SKIP:${PN} += "already-stripped file-rdeps"
SKIP_FILEDEPS = "1"
FILES:${PN} = "${sysconfdir} ${systemd_system_unitdir} /usr/sbin /usr/bin /ko /etc /root"

do_compile () {
    pushd ${S}/reg-tools-1.0.0
    oe_runmake
    popd
}

do_install () {
    install -d ${D}${sysconfdir}/init.d

    install -m 0755 ${S}/drivers/S90AutoRun.sh ${D}${sysconfdir}/init.d/
    install -m 0755 ${WORKDIR}/S50sshd ${D}${sysconfdir}/init.d/S50sshd
    install -m 0755 ${WORKDIR}/rcS ${D}${sysconfdir}/init.d/rcS
    if ${@bb.utils.contains('DISTRO_FEATURES', 'systemd', 'true', 'false', d)}; then
        install -d ${D}${systemd_system_unitdir}
        install -m 0644 ${WORKDIR}/hipico-bsp.service ${D}${systemd_system_unitdir}
        install -d ${D}${sysconfdir}/systemd/system/multi-user.target.wants
        ln -sf ${systemd_system_unitdir}/hipico-bsp.service ${D}${sysconfdir}/systemd/system/multi-user.target.wants/hipico-bsp.service
    else
        update-rc.d -r ${D} S90AutoRun.sh start 90 5 .
    fi

    install -d ${D}/ko/wifi

    cp ${S}/ko/* ${D}/ko -r
    install -d ${D}/usr/sbin
    install -m 0755 ${S}/drivers/ws73/bin/sparklinkctrl ${D}/usr/sbin
    install -m 0755 ${S}/drivers/ws73/bin/sparklinkd ${D}/usr/sbin

    install -d ${D}/usr/sbin
    cp ${S}/reg-tools-1.0.0/bin/* ${D}/usr/sbin

    install -d ${D}/root
    cp ${S}/scripts/* ${D}/root/

    cp -rf ${S}/Wireless ${D}/etc/

    install -m 0755 ${WORKDIR}/start_wifi.sh ${D}/root/start_wifi.sh
    install -m 0644 ${WORKDIR}/wpa_supplicant.conf ${D}${sysconfdir}/Wireless/wpa_supplicant.conf

    install -m 0644 ${WORKDIR}/inittab ${D}${sysconfdir}/inittab
    install -d ${D}/usr/bin
    install -m 0755 ${WORKDIR}/console_sh ${D}/usr/bin/console_sh
    install -d ${D}${sysconfdir}/profile.d
    install -m 0644 ${WORKDIR}/home.sh ${D}${sysconfdir}/profile.d/home.sh

    echo "cv610-ai-ipc" > ${D}${sysconfdir}/hostname
}

RDEPENDS:${PN} += "ws73-usb-driver"

INHIBIT_PACKAGE_STRIP = "1"
INHIBIT_SYSROOT_STRIP = "1"
