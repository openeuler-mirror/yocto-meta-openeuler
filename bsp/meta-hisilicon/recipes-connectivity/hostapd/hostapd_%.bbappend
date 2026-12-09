# main bb: yocto-meta-openembedded/meta-oe/recipes-connectivity/hostapd/hostapd_2.10.bb
# baseline: yocto-meta-openeuler/meta-openeuler/recipes-connectivity/hostapd/hostapd_%.bbappend

FILESEXTRAPATHS:prepend := "${THISDIR}/files/:"

SRC_URI:append = " \
	file://patch-hostapd-for-wifi.patch \
"

# patch for wifi
do_configure:append() {
	pushd ${S}/hostapd
	sed -i "s/#CONFIG_IEEE80211AX=y/CONFIG_IEEE80211AX=y/g" .config
	sed -i "s/#CONFIG_WEP=y/CONFIG_WEP=y/g" .config
	sed -i "s/#CONFIG_WPS=y/CONFIG_WPS=y/g" .config
	sed -i "s/#CONFIG_ACS=y/CONFIG_ACS=y/g" .config
	sed -i "s/#CONFIG_OWE=y/CONFIG_OWE=y/g" .config
	echo "CONFIG_SAE=y" >> .config
	popd
	# do_configure may rerun in an existing workdir: keep exactly one
	# addition or the linker sees duplicate driver_nl80211_android symbols
	sed -i "/driver_nl80211_android.o/d" ${S}/src/drivers/drivers.mak
	echo "DRV_OBJS += ../src/drivers/driver_nl80211_android.o" >> ${S}/src/drivers/drivers.mak
}
