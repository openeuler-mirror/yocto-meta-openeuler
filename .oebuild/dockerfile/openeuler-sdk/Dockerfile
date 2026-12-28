# Cross-compilation toolchain build container (openEuler 24.03 LTS SP4)
#
# Provides the host environment for all cross-compilation toolchain builds:
#   - GCC 12.3.1 (system default, for ct-ng and LLVM/Clang builds)
#   - crosstool-NG 1.29.0
#   - cmake 3.31.12 (for LLVM 17/19)
#   - ninja 1.13.2 (for LLVM build system)
#
# gcc-12/g++-12 are symlinks to the system GCC so existing LLVM/Clang build
# scripts keep working without building a second compiler from source.
#
# Build:
#   cd .oebuild/dockerfile/openeuler-sdk
#   docker build -t openeuler-sdk:latest .

FROM hub.oepkgs.net/openeuler/openeuler:24.03-lts-sp4

# Install toolchain build dependencies
RUN set -eux; \
    dnf -y install --setopt=install_weak_deps=False --setopt=tsflags=nodocs \
        --disablerepo=debuginfo --disablerepo=source --disablerepo=update-source \
        ca-certificates git tar binutils-devel gperf sqlite-devel libffi-devel xz-devel \
        zlib zlib-devel openssl-devel bzip2-devel ncurses-devel readline-devel \
        autoconf-archive chrpath gcc gcc-c++ patch flex autoconf automake m4 bison bc \
        libtool gettext-devel wget curl sudo shadow hostname rpcgen texinfo \
        libmpc-devel gmp-devel ninja-build make python3 python3-pip \
        help2man libstdc++-static libatomic diffstat diffutils lzip python3-devel rsync \
        xz unzip file which cmake iproute; \
    dnf clean all; \
    rm -rf /var/cache/dnf /var/cache/yum /var/lib/rpm/__db* /tmp/*

ARG user=openeuler
ARG group=openeuler
ARG uid=1000
ARG gid=1000

# Add build user, configure sudo, dirs and shell configs
RUN groupadd -g ${gid} ${group} && useradd -c "${user}" -d /home/${user} -u ${uid} -g ${gid} -m ${user} \
    && echo "${user} ALL=(ALL) NOPASSWD:ALL" >> /etc/sudoers \
    && mkdir -p /usr1 && chown -R ${user}:${group} /usr1 /opt && chmod -R 755 /usr1 /opt \
    && sed -i 's/TMOUT=300/TMOUT=/g' /etc/bashrc

# Configure pip to use Tsinghua mirror
RUN printf '[global]\nindex-url = https://pypi.tuna.tsinghua.edu.cn/simple\ntrusted-host = pypi.tuna.tsinghua.edu.cn\n' > /etc/pip.conf

# Expose GCC 12 under the gcc-12/g++-12 names expected by LLVM/Clang scripts
RUN ln -sf /usr/bin/gcc /usr/local/bin/gcc-12 && \
    ln -sf /usr/bin/g++ /usr/local/bin/g++-12 && \
    ln -sf /usr/bin/gcc-ar /usr/local/bin/gcc-ar-12 && \
    ln -sf /usr/bin/gcc-nm /usr/local/bin/gcc-nm-12 && \
    ln -sf /usr/bin/gcc-ranlib /usr/local/bin/gcc-ranlib-12 && \
    ln -sf /usr/bin/gcov /usr/local/bin/gcov-12

# Download and build crosstool-NG 1.29.0
ARG CTNG_VERSION=1.29.0
ARG CTNG_SHA256=1e0c5efcf2af674993b74a1783fe78727c8d34b500ebab07eb1bb0a45c8fcc87
ARG CTNG_URL=http://crosstool-ng.org/download/crosstool-ng
RUN set -eux; \
    cd /tmp; \
    wget -q "${CTNG_URL}/crosstool-ng-${CTNG_VERSION}.tar.xz"; \
    echo "${CTNG_SHA256}  crosstool-ng-${CTNG_VERSION}.tar.xz" | sha256sum -c -; \
    tar -xJf "crosstool-ng-${CTNG_VERSION}.tar.xz"; \
    cd "crosstool-ng-${CTNG_VERSION}"; \
    ./configure; \
    make -j"$(nproc)"; \
    make install; \
    cd /; \
    rm -rf "/tmp/crosstool-ng-${CTNG_VERSION}" "/tmp/crosstool-ng-${CTNG_VERSION}.tar.xz"

USER ${user}
WORKDIR /home/${user}

# Verify all tools are available
RUN gcc --version | head -1 && \
    gcc-12 --version | head -1 && \
    g++-12 --version | head -1 && \
    cmake --version | head -1 && \
    ninja --version && \
    ct-ng version | sed -n '1p' && \
    python3 --version
