# Pinned cross-compilation of headless qemu-system-aarch64 for Android ARM64 (API 28+).
# Output: /out/libqemu_system_aarch64.so (PIE executable with 16KB page alignment)
# and /out/BUILD_INFO.txt (pinned versions, SHA-256 checksums, and licenses).

FROM ubuntu:24.04 AS builder

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    curl \
    git \
    meson \
    ninja-build \
    pkg-config \
    python3 \
    python3-packaging \
    python3-setuptools \
    unzip \
    xz-utils \
    bzip2 \
    file \
    && rm -rf /var/lib/apt/lists/*

# Pinned Android NDK r28b
ARG NDK_VERSION=r28b
ARG NDK_SHA1=f574d3165405bd59ffc5edaadac02689075a729f
WORKDIR /opt
RUN curl -fsSL -o ndk.zip "https://dl.google.com/android/repository/android-ndk-${NDK_VERSION}-linux.zip" \
    && echo "${NDK_SHA1}  ndk.zip" | sha1sum -c - \
    && unzip -q ndk.zip \
    && rm ndk.zip

ENV ANDROID_NDK_HOME=/opt/android-ndk-${NDK_VERSION}
ENV TOOLCHAIN=${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/linux-x86_64
ENV TARGET=aarch64-linux-android
ENV API=28
ENV SYSROOT=/opt/sysroot
ENV PATH="${TOOLCHAIN}/bin:${PATH}"

ENV CC=${TOOLCHAIN}/bin/${TARGET}${API}-clang
ENV CXX=${TOOLCHAIN}/bin/${TARGET}${API}-clang++
ENV AR=${TOOLCHAIN}/bin/llvm-ar
ENV RANLIB=${TOOLCHAIN}/bin/llvm-ranlib
ENV STRIP=${TOOLCHAIN}/bin/llvm-strip
ENV NM=${TOOLCHAIN}/bin/llvm-nm
ENV PKG_CONFIG_PATH=${SYSROOT}/lib/pkgconfig
ENV PKG_CONFIG_LIBDIR=${SYSROOT}/lib/pkgconfig

RUN mkdir -p /src ${SYSROOT}/include ${SYSROOT}/lib/pkgconfig /out

# Generate Meson cross file for Android ARM64
RUN cat > /opt/android-arm64.meson <<EOF
[binaries]
c = '${CC}'
cpp = '${CXX}'
ar = '${AR}'
strip = '${STRIP}'
pkg-config = 'pkg-config'

[built-in options]
c_args = ['-fPIC', '-O2', '-I${SYSROOT}/include']
cpp_args = ['-fPIC', '-O2', '-I${SYSROOT}/include']
c_link_args = ['-L${SYSROOT}/lib', '-Wl,-z,max-page-size=16384']
cpp_link_args = ['-L${SYSROOT}/lib', '-Wl,-z,max-page-size=16384']

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'armv8-a'
endian = 'little'
EOF

# 1. libffi 3.4.6 (MIT)
WORKDIR /src
ARG LIBFFI_VER=3.4.6
ARG LIBFFI_SHA256=b0dea9df23c863a7a50e825440f3ebffabd65df1497108e5d437747843895a4e
RUN curl -fsSL -o libffi.tar.gz "https://github.com/libffi/libffi/releases/download/v${LIBFFI_VER}/libffi-${LIBFFI_VER}.tar.gz" \
    && echo "${LIBFFI_SHA256}  libffi.tar.gz" | sha256sum -c - \
    && tar -xzf libffi.tar.gz \
    && cd libffi-${LIBFFI_VER} \
    && ./configure --host=${TARGET} --prefix=${SYSROOT} --enable-static --disable-shared --disable-docs \
       CFLAGS="-fPIC -O2" \
    && make -j"$(nproc)" && make install

COPY .sources/ /src/.sources/

# 2. pcre2 10.44 (BSD-3-Clause)
ARG PCRE2_VER=10.44
ARG PCRE2_SHA256=d34f02e113cf7193a1ebf2770d3ac527088d485d4e047ed10e5d217c6ef5de96
RUN echo "${PCRE2_SHA256}  /src/.sources/pcre2-${PCRE2_VER}.tar.bz2" | sha256sum -c - \
    && tar -xjf /src/.sources/pcre2-${PCRE2_VER}.tar.bz2 \
    && cd pcre2-${PCRE2_VER} \
    && ./configure --host=${TARGET} --prefix=${SYSROOT} --enable-static --disable-shared --disable-pcre2grep-callout \
       CFLAGS="-fPIC -O2" \
    && make -j"$(nproc)" && make install

# 3. glib 2.82.4 (LGPL-2.1-or-later)
ARG GLIB_VER=2.82.4
ARG GLIB_SHA256=37dd0877fe964cd15e9a2710b044a1830fb1bd93652a6d0cb6b8b2dff187c709
RUN echo "${GLIB_SHA256}  /src/.sources/glib-${GLIB_VER}.tar.xz" | sha256sum -c - \
    && tar -xf /src/.sources/glib-${GLIB_VER}.tar.xz \
    && cd glib-${GLIB_VER} \
    && meson setup build --cross-file /opt/android-arm64.meson \
       --prefix=${SYSROOT} --default-library=static \
       -Dtests=false -Dman-pages=disabled -Ddocumentation=false \
       -Dnls=disabled -Dlibmount=disabled -Dselinux=disabled -Dxattr=false \
    && ninja -C build && ninja -C build install

# 4. pixman 0.44.2 (MIT)
ARG PIXMAN_VER=0.44.2
ARG PIXMAN_SHA256=6349061ce1a338ab6952b92194d1b0377472244208d47ff25bef86fc71973466
RUN echo "${PIXMAN_SHA256}  /src/.sources/pixman-${PIXMAN_VER}.tar.gz" | sha256sum -c - \
    && tar -xzf /src/.sources/pixman-${PIXMAN_VER}.tar.gz \
    && cd pixman-${PIXMAN_VER} \
    && meson setup build --cross-file /opt/android-arm64.meson \
       --prefix=${SYSROOT} --default-library=static \
       -Dtests=disabled -Dgtk=disabled -Dlibpng=disabled \
    && ninja -C build && ninja -C build install

# 5. libslirp 4.8.0 (BSD-3-Clause)
ARG SLIRP_VER=4.8.0
ARG SLIRP_SHA256=1c2e3d30e41a055ed41f9d0b3234d0d143bc28f5ad84bb101413f830844df757
RUN echo "${SLIRP_SHA256}  /src/.sources/libslirp-v${SLIRP_VER}.tar.bz2" | sha256sum -c - \
    && tar -xjf /src/.sources/libslirp-v${SLIRP_VER}.tar.bz2 \
    && cd libslirp-v${SLIRP_VER} \
    && meson setup build --cross-file /opt/android-arm64.meson \
       --prefix=${SYSROOT} --default-library=static \
    && ninja -C build && ninja -C build install

# 6. QEMU 9.2.1 (GPL-2.0-only / GPL-2.0-or-later) - headless aarch64-softmmu only
RUN apt-get update && apt-get install -y --no-install-recommends python3-venv python3-pip && rm -rf /var/lib/apt/lists/*
ARG QEMU_VER=9.2.1
ARG QEMU_SHA256=72874fe9c395ced0c7fd7c22c43744072697f7ee1926a72237bd81784b2faf62
RUN echo "${QEMU_SHA256}  /src/.sources/qemu-${QEMU_VER}.tar.xz" | sha256sum -c - \
    && tar -xf /src/.sources/qemu-${QEMU_VER}.tar.xz \
    && cd qemu-${QEMU_VER} \
    && sed -i '/hostmem-shm\.c/d' backends/meson.build \
    && PKG_CONFIG="pkg-config --static" ./configure \
       --cross-prefix=${TARGET}${API}- \
       --host-cc=gcc \
       --cc=${CC} \
       --cxx=${CXX} \
       --target-list=aarch64-softmmu \
       --cpu=aarch64 \
       --enable-tcg \
       --enable-slirp \
       --enable-fdt=internal \
       --disable-tools \
       --disable-guest-agent \
       --disable-docs \
       --disable-sdl \
       --disable-gtk \
       --disable-vnc \
       --disable-spice \
       --disable-opengl \
       --disable-virglrenderer \
       --disable-alsa \
       --disable-pa \
       --disable-oss \
       --disable-jack \
       --disable-coreaudio \
       --disable-dsound \
       --disable-sndio \
       --disable-pipewire \
       --disable-curses \
       --disable-brlapi \
       --disable-libusb \
       --disable-usb-redir \
       --disable-xen \
       --disable-tpm \
       --disable-smartcard \
       --disable-capstone \
       --disable-plugins \
       --disable-user \
       --disable-linux-user \
       --disable-bsd-user \
       --disable-kvm \
       --disable-hvf \
       --disable-whpx \
       --disable-nvmm \
       --disable-cap-ng \
       --disable-attr \
       --disable-linux-aio \
       --disable-linux-io-uring \
       --disable-vhost-user \
       --disable-vhost-net \
       --disable-vhost-kernel \
       --disable-vhost-crypto \
       --disable-vhost-vdpa \
       --disable-werror \
       --extra-cflags="-fPIE -O2 -I${SYSROOT}/include" \
       --extra-ldflags="-pie -L${SYSROOT}/lib -Wl,-z,max-page-size=16384" \
    && ninja -C build qemu-system-aarch64 \
    && ${STRIP} -s build/qemu-system-aarch64 -o /out/libqemu_system_aarch64.so \
    && file /out/libqemu_system_aarch64.so \
    && ls -lh /out/libqemu_system_aarch64.so

RUN cat > /out/BUILD_INFO.txt <<EOF
Android NDK: ${NDK_VERSION} (API ${API}, aarch64-linux-android)
QEMU: ${QEMU_VER} (GPL-2.0-only / GPL-2.0-or-later)
libslirp: ${SLIRP_VER} (BSD-3-Clause)
pixman: ${PIXMAN_VER} (MIT)
glib: ${GLIB_VER} (LGPL-2.1-or-later)
pcre2: ${PCRE2_VER} (BSD-3-Clause)
libffi: ${LIBFFI_VER} (MIT)
EOF

FROM scratch AS artifact
COPY --from=builder /out/ /
