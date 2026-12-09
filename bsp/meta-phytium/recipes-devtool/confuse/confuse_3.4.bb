DESCRIPTION = "Library for parsing configuration files"
HOMEPAGE = "http://www.nongnu.org/confuse/"
LICENSE = "ISC"
SECTION = "libs"

LIC_FILES_CHKSUM = "file://LICENSE;md5=42fa47330d4051cd219f7d99d023de3a"

inherit oee-archive

SRC_URI = "file://${BP}.tar.xz"
SRC_URI[sha256sum] = "36bfa3928f9c323914c7c8317e8722cb22f41db69d7c9d4c24b4689fa955445d"

EXTRA_OECONF = "--enable-shared"

inherit autotools gettext binconfig pkgconfig lib_package

BBCLASSEXTEND = "native nativesdk"
