# phytium images use systemd-networkd as the only DHCP client.
# Disable auto-start of dhcpcd.service so that two DHCP clients do not
# manage the same interface at the same time (address/route conflicts).
SYSTEMD_AUTO_ENABLE:pn-dhcpcd = "disable"
