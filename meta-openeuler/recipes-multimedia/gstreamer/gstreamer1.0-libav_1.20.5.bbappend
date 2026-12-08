# gst-libav is not adapted in openEuler's manifest, so OPENEULER_LOCAL_NAME
# handling is skipped and the default URL-based fetch (gstreamer.freedesktop.org,
# using ${PV}) applies. Bump to match the 1.28 gstreamer stack in this branch;
# 1.20.5 is incompatible with the ffmpeg 6.x API (AV_CODEC_CAP_AUTO_THREADS was
# removed upstream).
PV = "1.28.8"

SRC_URI[sha256sum] = "98ad3d7f8932c495e268708903f1c3388d5f26a0db34727a9f861ee23b724177"
