#!/bin/zsh
# src/vmtools -> .build/vmtools/wvm-tools
set -euo pipefail
root=${0:A:h:h}; src=$root/src/vmtools; out=${WVM_BUILD:-$root/.build}/vmtools
mkdir -p "$out"
flags=(-arch arm64 -mmacosx-version-min=26.0 -O2 -Wall)
clang $flags -c "$src/VIMHGFSServer.c" -o "$out/hgfs.o"
clang $flags -fobjc-arc "$src/main.m" "$src/VIMVMwareToolsController.m" "$out/hgfs.o" -framework Cocoa -o "$out/wvm-tools"
codesign -f -s - "$out/wvm-tools" 2>/dev/null
