#!/bin/bash
set -euo pipefail

PKG_NAME="${PKG_NAME:-krun-chielo}"
VERSION="${VERSION:-2.0.0}"

# renovate: datasource=github-tags depName=libkrun/libkrun
KRUN_VER=v2.0.0
# renovate: datasource=github-tags depName=libkrun/libkrunfw
FW_VER=v6.1.1
# renovate: datasource=github-tags depName=containers/crun
CRUN_VER=1.32

PREFIX="${PREFIX:-/opt/$PKG_NAME}"
CRUN_NAME="${CRUN_NAME:-crun-chielo}"
ROOT="$(cd "$(dirname "$0")" && pwd)"

VERSION_CODENAME=$(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release)
test -n "$VERSION_CODENAME"
PKG_VER="${VERSION}+${VERSION_CODENAME}+libkrun${KRUN_VER#v}+crun${CRUN_VER}+fw${FW_VER#v}"

ARCH="$(dpkg --print-architecture)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
DEBROOT="$WORK/debian/$PKG_NAME"
DEST="$DEBROOT$PREFIX"
JOBS="$(nproc)"

case "$ARCH" in
amd64) FW_ARCH=x86_64; MUSL_ARCH=x86_64 ;;
arm64) FW_ARCH=aarch64; MUSL_ARCH=aarch64 ;;
riscv64) FW_ARCH=riscv64; MUSL_ARCH=riscv64gc ;;
*)
  echo "unsupported arch: $ARCH" >&2
  exit 1
  ;;
esac

apt-get install --no-install-recommends -y \
  curl build-essential pkgconf python3 patch \
  libbz2-dev libclang-dev libjson-c-dev libcap-dev libseccomp-dev libsystemd-dev \
  patchelf
# ffier formats the generated libkrun client while building krun-init.
rustup component add rustfmt
rustup target add "$MUSL_ARCH-unknown-linux-musl"

download() {
  curl --retry 3 -fsSL "$1" -o "$2"
}

# Use the crun release tarball with its generated configure and bundled libocispec.
download "https://github.com/containers/crun/releases/download/$CRUN_VER/crun-$CRUN_VER.tar.gz" "$WORK/crun.tgz"
download "https://github.com/libkrun/libkrun/archive/refs/tags/$KRUN_VER.tar.gz" "$WORK/libkrun.tgz"
download "https://raw.githubusercontent.com/libkrun/libkrunfw/$FW_VER/Makefile" "$WORK/fw.mk"
download "https://github.com/libkrun/libkrunfw/releases/download/$FW_VER/libkrunfw-$FW_ARCH.tgz" "$WORK/fw.tgz"

mkdir "$WORK"/{crun,libkrun,libkrunfw}
tar -xzf "$WORK/crun.tgz" -C "$WORK/crun" --strip-components=1
tar -xzf "$WORK/libkrun.tgz" -C "$WORK/libkrun" --strip-components=1
tar -xzf "$WORK/fw.tgz" -C "$WORK/libkrunfw"
patch -d "$WORK/crun" -p1 --fuzz=0 --forward < "$ROOT/patches/crun-libkrun-2.patch"

read -r KERNEL_VER KERNEL_TAG <<<"$(
  sed -n '/^FULL_VERSION *=/p;/^KERNEL_VERSION *=/p;/^KERNEL_TAG *=/p' "$WORK/fw.mk" |
    make -f - -s --eval 'print:;@echo $(KERNEL_VERSION) $(KERNEL_TAG)' print
)"
if [[ -z "$KERNEL_VER" || -z "$KERNEL_TAG" ]]; then
  echo "Missing kernel version or tag in libkrunfw $FW_VER Makefile" >&2
  exit 1
fi
KERNEL_REMOTE="https://github.com/libkrun/linux/archive/refs/tags/$KERNEL_TAG.tar.gz"

make -C "$WORK/libkrun" -j"$JOBS" NET=1
RELEASE="$WORK/libkrun/target/release"
(
  cd "$WORK/crun"
  ./configure --with-libkrun \
    CPPFLAGS="-I$WORK/libkrun/include" \
    LIBS="-L$RELEASE -lkrun -lkrun_init -pthread"
  make -j"$JOBS"
)

mkdir -p "$DEST/bin" "$DEST/lib" "$DEBROOT/DEBIAN"
install -s -m755 "$WORK/crun/crun" "$DEST/bin/crun"
ln -s crun "$DEST/bin/krun"

# Install each shared object once, using its actual SONAME.
install_library() {
  local soname
  soname="$(patchelf --print-soname "$1")" || return 1
  install -m644 "$1" "$DEST/lib/$soname" || return 1
  echo "$soname"
}
CRUN_LIBKRUN_SO_NAME="$(install_library "$RELEASE/libkrun.so")"
INIT_SO_NAME="$(install_library "$RELEASE/libkrun_init.so")"
FW_LIB="$(find "$WORK/libkrunfw" -name 'libkrunfw.so.*' -type f -print -quit)"
KRUN_LIBFW_SO_NAME="$(install_library "$FW_LIB")"
strip --strip-unneeded "$DEST/lib/$CRUN_LIBKRUN_SO_NAME" "$DEST/lib/$INIT_SO_NAME"

# crun re-executes itself from a memfd, so its search path must be absolute.
patchelf --set-rpath "$PREFIX/lib" "$DEST/bin/crun"
patchelf --set-rpath '$ORIGIN' "$DEST/lib/$CRUN_LIBKRUN_SO_NAME"

# Exercise both dynamically loaded interfaces even on builders without KVM.
cc -I"$WORK/libkrun/include" "$ROOT/tests/guest.c" -o "$WORK/guest" \
  -Wl,-rpath,"$DEST/lib" "$DEST/lib/$CRUN_LIBKRUN_SO_NAME" "$DEST/lib/$INIT_SO_NAME"
"$WORK/guest"

mkdir -p "$DEBROOT/etc/containers/containers.conf.d"
cat >"$DEBROOT/etc/containers/containers.conf.d/47-$PKG_NAME.conf" <<EOF
[engine.runtimes]
$CRUN_NAME = ["$PREFIX/bin/crun"]
$PKG_NAME = ["$PREFIX/bin/krun"]
EOF

# Resolve Debian dependencies while excluding our private shared libraries.
touch "$WORK/debian/control"
for lib in "$CRUN_LIBKRUN_SO_NAME" "$INIT_SO_NAME"; do
  echo "${lib%.so.*} ${lib##*.} $PKG_NAME"
done >"$WORK/debian/shlibs.local"
deps="$(
  cd "$WORK"
  dpkg-shlibdeps -O -l"$DEST/lib" -x"$PKG_NAME" "$DEST/bin/crun" "$DEST"/lib/*
)"
DEP_LINE="${deps#shlibs:Depends=}"

cat >"$DEBROOT/DEBIAN/control" <<EOF
Package: $PKG_NAME
Version: $PKG_VER
Section: admin
Priority: optional
Architecture: $ARCH
Maintainer: Chielo <mail@chielo.org>
Depends: $DEP_LINE
Description: crun and krun OCI runtimes at $PREFIX
EOF

docdir="$DEBROOT/usr/share/doc/$PKG_NAME"
install -d -m0755 "$docdir"
cat >"$docdir/copyright" <<EOF
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: $PKG_NAME
Source: https://github.com/ChieloNewctle/krun-debian
Comment:
 crun includes the libkrun 2 handler patch from the packaging repository.
 Corresponding source:
   packaging: https://github.com/ChieloNewctle/krun-debian
   crun ${CRUN_VER}: https://github.com/containers/crun/releases/download/${CRUN_VER}/crun-${CRUN_VER}.tar.gz
   libkrun ${KRUN_VER}: https://github.com/libkrun/libkrun/archive/refs/tags/${KRUN_VER}.tar.gz
   libkrunfw ${FW_VER}: https://github.com/libkrun/libkrunfw/archive/refs/tags/${FW_VER}.tar.gz
   guest kernel ${KERNEL_VER}: ${KERNEL_REMOTE}

Files: *
Copyright: 2026 Chielo <mail@chielo.org>
License: MIT

Files: ${PREFIX#/}/bin/*
Copyright: crun contributors
License: GPL-2.0-or-later
Comment: Built from containers/crun ${CRUN_VER}.

Files: ${PREFIX#/}/lib/${CRUN_LIBKRUN_SO_NAME} ${PREFIX#/}/lib/${INIT_SO_NAME}
Copyright: libkrun contributors
License: Apache-2.0
Comment: Built from libkrun/libkrun ${KRUN_VER}.

Files: ${PREFIX#/}/lib/${KRUN_LIBFW_SO_NAME}
Copyright: libkrunfw contributors
           Linux kernel contributors
License: LGPL-2.1-only and GPL-2.0-only
Comment: From libkrun/libkrunfw ${FW_VER} release, guest kernel ${KERNEL_VER}.

License: MIT
 Permission is hereby granted, free of charge, to any person obtaining a
 copy of this software and associated documentation files (the "Software"),
 to deal in the Software without restriction, including without limitation
 the rights to use, copy, modify, merge, publish, distribute, sublicense,
 and/or sell copies of the Software, and to permit persons to whom the
 Software is furnished to do so, subject to the following conditions:
 .
 The above copyright notice and this permission notice shall be included
 in all copies or substantial portions of the Software.
 .
 THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
 OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
 DEALINGS IN THE SOFTWARE.

License: GPL-2.0-or-later
 On Debian systems, /usr/share/common-licenses/GPL-2.
 https://www.gnu.org/licenses/old-licenses/gpl-2.0.html

License: GPL-2.0-only
 On Debian systems, /usr/share/common-licenses/GPL-2.
 https://www.gnu.org/licenses/old-licenses/gpl-2.0.html

License: LGPL-2.1-only
 On Debian systems, /usr/share/common-licenses/LGPL-2.1.
 https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html

License: Apache-2.0
 On Debian systems, /usr/share/common-licenses/Apache-2.0.
 https://www.apache.org/licenses/LICENSE-2.0
EOF

DEB="${PKG_NAME}_${PKG_VER}_${ARCH}.deb"
dpkg-deb --root-owner-group --build "$DEBROOT" "$DEB"
dpkg-deb -c "$DEB"
echo "built $DEB"
