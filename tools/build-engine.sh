#!/bin/zsh
# src/engine -> .build/engine/Package/.build/release/libEngine.a. "--with-tests" also builds the test runner and images.
set -euo pipefail
root=${0:A:h:h}; out=${WVM_BUILD:-$root/.build}/engine/Package
mkdir -p "$out"
# Built from a copy: Swift's module cache holds absolute paths, and the source folder stays clean.
rsync -a --delete --exclude=/.build --exclude=/.git --exclude=/Sources/CEngine/generated "$root/src/engine/" "$out/"
export VIM_QEMU_SOURCE="$root/src/qemu"
if [[ "${1:-}" == --with-tests ]]; then nice zsh "$out/build.sh" release; else nice zsh "$out/build.sh" release --library-only; fi
lipo "$out/.build/release/libEngine.a" -verify_arch arm64
