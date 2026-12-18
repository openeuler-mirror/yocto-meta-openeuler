# The image inherits the default copy_openeuler_distro from
# meta-openeuler/recipes-core/images/openeuler-image-common.inc.
#
# Network: systemd-networkd is the only DHCP client. dhcpcd is installed as
# part of packagegroup-core-base-utils but its auto-start is disabled (see
# recipes-connectivity/dhcpcd/dhcpcd_%.bbappend) to avoid two DHCP clients
# managing the same interface.
