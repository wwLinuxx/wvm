#!/bin/zsh
# The source code of WVM -> .build/WindowsVirtualMachine-source.tar.xz, for somebody who has the DMG and asks for it (QEMU is GPL 2).
set -euo pipefail
root=${0:A:h:h}; build=${WVM_BUILD:-$root/.build}; source=$build/WindowsVirtualMachine-source.tar.xz
tar -C "$root" --no-mac-metadata --exclude=.DS_Store -s '#^#WVM/#' -cf - README.md LICENSE make.sh install.sh src tools tests docs .claude/skills | xz -T0 -3 > "$source"
print "$source: $(du -h "$source" | cut -f1 | tr -d ' ')"
