SUMMARY = "The Zephyr OS image"
DESCRIPTION = "This recipe is a bridge to build zephyr image in openEuler Embedded"

# currently compatible machines
#
# kp920 (xen/xenvm) needs the zephyr-xenlib module and myd-ld25x-oee (M33) needs
# hal_stm32; the openKylin mirror carries neither yet.
COMPATIBLE_MACHINE = "qemu-aarch64"

# common part to build zephyr image
include zephyr-image.inc

# the MCS client application
ZEPHYR_APP_DIR ?= "${ZEPHYR_BASE}/samples/subsys/ipc/openamp_rsc_table"

# The application names its build output through CONFIG_KERNEL_BIN_NAME in
# prj.conf; do_install renames it to zephyr.elf and zephyr.bin.
ZEPHYR_MAKE_OUTPUT = "zephyr_openamp_rsc_table.elf"
ZEPHYR_MAKE_BIN_OUTPUT = "zephyr_openamp_rsc_table.bin"

# The board variants and the board configurations of the application come from
# the oee patches in SRC_URI_PATCHES. The rpi4b variants are not ported yet.
python () {
    machine = d.getVar('MACHINE')
    mcs_features = (d.getVar('MCS_FEATURES') or '').split()
    distro_features = d.getVar('DISTRO_FEATURES').split()

    def select_xenvm():
        if 'zephyr-xenlib' not in (d.getVar('OPENEULER_REPO_NAMES') or ''):
            bb.fatal("the xenvm board needs the zephyr-xenlib module, which "
                     "the openKylin mirror does not carry yet")
        d.setVar('ZEPHYR_BOARD', 'xenvm/xenvm/gicv3')

    if machine == 'qemu-aarch64':
        if 'jailhouse' in mcs_features:
            d.setVar('ZEPHYR_BOARD', 'qemu_cortex_a53/qemu_cortex_a53/ivshmem')
        elif 'xen' in distro_features:
            select_xenvm()
        elif 'openamp' in mcs_features:
            d.setVar('ZEPHYR_BOARD', 'qemu_cortex_a53/qemu_cortex_a53/remote')
    elif machine == 'kp920':
        if 'xen' in distro_features:
            select_xenvm()
    elif machine == 'myd-ld25x-oee':
        d.setVar('ZEPHYR_BOARD', 'stm32mp257f_ev1/stm32mp257fxx/m33')
}
