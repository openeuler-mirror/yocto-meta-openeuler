# Common settings for all Zephyr recipes

ZEPHYR_INHERIT_CLASSES += "zephyr cmake"
inherit ${ZEPHYR_INHERIT_CLASSES}

ZEPHYR_TOOLCHAIN_VARIANT ?= "zephyr"
require zephyr-toolchain-${ZEPHYR_TOOLCHAIN_VARIANT}.inc

ZEPHYR_MAKE_OUTPUT = "zephyr.elf"
ZEPHYR_MAKE_BIN_OUTPUT = "zephyr.bin"
ZEPHYR_MAKE_EFI_OUTPUT = "zephyr.efi"

EXTRA_OECMAKE = "\
    -DZEPHYR_BASE=${ZEPHYR_BASE} \
    -DBOARD=${ZEPHYR_BOARD} \
    -DZEPHYR_TOOLCHAIN_VARIANT=${ZEPHYR_TOOLCHAIN_VARIANT} \
    -DZEPHYR_MODULES=${ZEPHYR_MODULES} \
    -DPython3_EXECUTABLE=${ZEPHYR_PYTHON} \
    -DBUILD_VERSION=${ZEPHYR_VERSION} \
    "

export ZEPHYR_BASE="${ZEPHYR_SRC_DIR}"

DEPENDS += "gperf-native"

# The makefiles are explicit about the flags they want, so don't unset
# them so zephyr flags actually get used.
# This is done here rather than in the task so that things still work
# in devshell.

python () {
    d.delVar('CFLAGS')
    d.delVar('CXXFLAGS')
    d.delVar('LDFLAGS')
}

OE_TERMINAL_EXPORTS += "ZEPHYR_BOARD"
OE_TERMINAL_EXPORTS += "ZEPHYR_APP_DIR"
OE_TERMINAL_EXPORTS += "ZEPHYR_BASE"

do_configure:prepend() {
    # Zephyr expects CPPFLAGS as cmake argument as and ignores env variables.
    unset CPPFLAGS
}
