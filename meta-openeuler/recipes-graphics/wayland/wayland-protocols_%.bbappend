# bbfile: yocto-poky/meta/recipes-graphics/wayland/wayland-protocols_1.25.bb
# version in src-openEuler

PV = "1.44"

DEPENDS += "wayland-native"

UPSTREAM_CHECK_URI = "https://gitlab.freedesktop.org/wayland/wayland-protocols/-/tags"

SRC_URI = "file://${BP}.tar.xz \
"

SRC_URI[sha256sum] = "4d2b2a9e3e099d017dc8107bf1c334d27bb87d9e4aff19a0c8d856d17cd41ef0"
