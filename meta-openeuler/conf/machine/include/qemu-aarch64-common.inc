# Description: Config for arm64 machine

KERNEL_IMAGETYPE =. "zImage"
KERNEL_IMAGETYPE_FOR_MAKE =. "zImage Image"

#kernel modules to install and autoload
require conf/machine/include/kernel-modules-conf/common.inc
require conf/machine/include/kernel-modules-conf/iso-install.inc
KERNEL_MODULE_AUTOLOAD = "${INSTALLMODULES}"

# Different from arm32, here we use armv8a.inc instead
# of conf/machine/include/tune-cortexa53.inc because
# we are not sure our CPU is cortex a53.
require conf/machine/include/arm/arch-armv8a.inc

require ${@bb.utils.contains('DISTRO_FEATURES', 'xen', 'qemu-xen.inc', '', d)}

# simplest serial console setting, no VT
SERIAL_CONSOLES ?= "115200;ttyAMA0"
USE_VT ?= "0"
# make a APPEND cmdline for grub.cfg while using iso with grub
APPEND += " console=ttyAMA0,115200 "
