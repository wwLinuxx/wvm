#!/bin/zsh
# What this PC does not use stays out (--disable-...): every library that QEMU links goes into WVM.app.
# src/qemu + the engine library -> .build/qemu/qemu-system-x86_64 (native arm64)
set -euo pipefail
root=${0:A:h:h}; build=${WVM_BUILD:-$root/.build}; H=$(brew --prefix)
export PATH=$H/bin:$PATH PKG_CONFIG=$H/bin/pkg-config MACOSX_DEPLOYMENT_TARGET=26.0
[[ -f $build/engine/Package/.build/release/libEngine.a ]] || { print -u2 "engine library is missing: run ./make.sh engine"; exit 1 }
mkdir -p "$build/qemu"; cd "$build/qemu"
[[ -f build.ninja ]] || "$root/src/qemu/configure" --target-list=x86_64-softmmu \
  --enable-tcg --disable-hvf --enable-cocoa --enable-pixman --enable-slirp --enable-vmnet --enable-coreaudio \
  --enable-tools --disable-pvg --disable-docs --disable-guest-agent --disable-werror --disable-rust --disable-plugins \
  --disable-sdl --disable-gtk --disable-vnc --disable-curses --disable-libssh --disable-gnutls --disable-nettle --disable-gcrypt \
  --disable-vde --disable-curl --disable-capstone --disable-libusb --disable-usb-redir --disable-spice --disable-smartcard \
  --extra-cflags="-I$H/include -ffile-prefix-map=$root/=" --extra-objcflags="-I$H/include -ffile-prefix-map=$root/=" --extra-ldflags="-L$H/lib -Wl,-headerpad_max_install_names" \
  -Dvmsvga3d=enabled -Dvmport_ext=enabled -Dhvdbt_engine="$build/engine/Package" --python="$H/bin/python3"
nice ninja -j "${WVM_JOBS:-$(( $(sysctl -n hw.ncpu) - 4 ))}" qemu-system-x86_64 qemu-img
