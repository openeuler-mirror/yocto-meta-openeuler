# common image fs type for qemu targets
IMAGE_FSTYPES = "cpio.gz"
IMAGE_FSTYPES_DEBUGFS = "cpio.gz"

MACHINEOVERRIDES =. "qemuall:"

# support runqemu function
IMAGE_CLASSES += "qemuboot qemu-image"
EXTRA_IMAGEDEPENDS += "qemu-system-native qemu-helper-native:do_addto_recipe_sysroot"

# Slirp (QEMU user-mode networking), selected by the runqemu "slirp"
# positional (also passed through by "oebuild runqemu ... slirp").
# The subnet is
# deliberately aligned with the guest static network (os-base
# 10-eth-static.network: 192.168.7.2/24 via 192.168.7.1); slirp's
# default 10.0.2.0/24 would add a second default route via a different
# gateway. dhcpstart keeps .2 free for the static address and leases
# from .15. hostfwd binds to 127.0.0.1 only; runqemu may shift 2222 to
# the next free port.
QB_SLIRP_OPT ?= "-netdev user,id=net0,net=192.168.7.0/24,host=192.168.7.1,dhcpstart=192.168.7.15,hostfwd=tcp:127.0.0.1:2222-:22"
