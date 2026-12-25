#!/bin/zsh
# Collect everything a VM needs to run in .build/stage. tools/app.sh puts that folder into WVM.app as its runtime.
set -euo pipefail
root=${0:A:h:h}; build=${WVM_BUILD:-$root/.build}; st=$build/stage; qemu=$build/qemu; src=$root/src
[[ -x $qemu/qemu-system-x86_64 ]] || { print -u2 "QEMU is missing: run ./make.sh qemu"; exit 1 }
[[ -f $build/dxvk/out/libdxvk_d3d11.0.dylib ]] || { print -u2 "DXVK is missing: run ./make.sh dxvk"; exit 1 }
[[ -x $build/wvm/release/wvm ]] || { print -u2 "wvm is missing: run ./make.sh wvm"; exit 1 }
[[ -x $build/vmtools/wvm-tools ]] || { print -u2 "wvm-tools is missing: run ./make.sh vmtools"; exit 1 }
rm -rf -- "$st"; mkdir -p "$st"/{bin,lib,licenses,vulkan,pc-bios,templates} "$st/WVM.app/Contents/"{MacOS,Resources}
cp "$src/app/Info.plist" "$st/WVM.app/Contents/"
[[ -f $src/app/WVM.icns ]] && cp "$src/app/WVM.icns" "$st/WVM.app/Contents/Resources/"
cp "$qemu/qemu-system-x86_64" "$st/WVM.app/Contents/MacOS/WVM"
cp "$qemu/qemu-img" "$build/vmtools/wvm-tools" "$build/wvm/release/wvm" "$st/bin/"
cp "$src/app/start-vm" "$st/bin/"; cp "$src/app/settings.conf" "$st/templates/"
mkdir -p "$st/windows"; cp "$src/app/windows/pc-names.ps1" "$st/windows/"
cp "$build"/dxvk/out/*.dylib "$st/lib/"
print -r -- '{"file_format_version":"1.0.0","ICD":{"library_path":"../lib/libMoltenVK.dylib","api_version":"1.4.0","is_portability_driver":true}}' > "$st/vulkan/MoltenVK_icd.json"
# only what QEMU can load for this PC
for f in bios-256k.bin kvmvapic.bin vgabios-vmware.bin vgabios-stdvga.bin linuxboot_dma.bin efi-e1000e.rom; do cp "$src/qemu/pc-bios/$f" "$st/pc-bios/"; done
cp -R "$src/qemu/pc-bios/keymaps" "$st/pc-bios/"
logo=$(mktemp -t wvm-logo); sips -s format bmp -Z 288 "$src/app/WVM.icns" --out "$logo" > /dev/null
python3 -I "$root/tools/firmware-logo.py" "$src/firmware/edk2-x86_64-code.fd.bz2" "$logo" "$st/pc-bios/edk2-x86_64-code.fd"
python3 -I "$root/tools/firmware-logo.py" "$src/firmware/edk2-x86_64-secure-code.fd.bz2" "$logo" "$st/pc-bios/edk2-x86_64-secure-code.fd"; rm -f "$logo"
mkdir "$st/pc-bios/secure-boot"; cp "$src"/firmware/secure-boot/*.crt "$st/pc-bios/secure-boot/"
cp "$root/LICENSE" "$st/licenses/WVM-LICENSE"; cp "$src/qemu/COPYING" "$st/licenses/QEMU-COPYING"; cp "$src/qemu/pc-bios/edk2-licenses.txt" "$st/licenses/EDK2-LICENSES"; cp "$src/dxvk/LICENSE" "$st/licenses/DXVK-LICENSE"
H=$(brew --prefix); cp "$H/opt/swtpm/bin/swtpm" "$st/bin/"; chmod 755 "$st/bin/swtpm"; cp "$H/opt/swtpm/LICENSE" "$st/licenses/swtpm-LICENSE"
cp "$H/opt/molten-vk/LICENSE" "$st/licenses/MoltenVK-LICENSE"; cp "$H/opt/vulkan-loader/LICENSE.txt" "$st/licenses/Vulkan-Loader-LICENSE"
cp "$src/app/SOURCE.txt" "$st/licenses/"
strip -S "$st/WVM.app/Contents/MacOS/WVM" "$st"/bin/{qemu-img,wvm,wvm-tools,swtpm} 2>/dev/null   # debug entries hold paths of this Mac
python3 -I "$root/tools/bundle-libs.py" "$st"
for f in "$st"/lib/*.dylib; do codesign -f -s - "$f" 2>/dev/null; done
codesign -f -s - "$st/bin/qemu-img" "$st/bin/wvm-tools" "$st/bin/wvm" "$st/bin/swtpm" 2>/dev/null
codesign -f -s - --entitlements "$src/app/VM.entitlements" "$st/WVM.app" 2>/dev/null
codesign --verify --strict "$st/WVM.app"
print "WVM built $(date '+%Y-%m-%d %H:%M')" > "$st/VERSION"
du -sh "$st"
