#!/bin/zsh
# .build/stage + the WVMApp program -> .build/WVM.app, which needs nothing else on the Mac.
# WVM_SIGN names a "Developer ID Application" certificate; without it the app is signed for no one in particular (ad hoc).
set -euo pipefail
root=${0:A:h:h}; build=${WVM_BUILD:-$root/.build}; app=$build/WVM.app; in=$app/Contents; sign=${WVM_SIGN:--}
[[ -x $build/stage/bin/start-vm ]] || { print -u2 "the runtime is missing: run ./make.sh stage"; exit 1 }
[[ -x $build/wvm/release/WVMApp ]] || { print -u2 "WVMApp is missing: run ./make.sh wvm"; exit 1 }
rm -rf -- "$app"; mkdir -p "$in"/{MacOS,Resources}
cp "$root/src/app/WVM-Info.plist" "$in/Info.plist"; cp "$build/wvm/release/WVMApp" "$in/MacOS/WVM"
[[ -f $root/src/app/WVM.icns ]] && cp "$root/src/app/WVM.icns" "$in/Resources/"
cp -cR "$build/stage" "$in/Resources/runtime"
rt=$in/Resources/runtime
strip -x "$in/MacOS/WVM" 2>/dev/null
flags=(-f -s "$sign"); [[ $sign == - ]] || flags+=(--timestamp --options runtime)
# from the inside out: libraries, tools, the program of the VM, the app
codesign $flags "$rt"/lib/*.dylib 2>/dev/null
codesign $flags "$rt"/bin/{qemu-img,wvm,wvm-tools} 2>/dev/null
codesign $flags --entitlements "$root/src/app/VM.entitlements" "$rt/WVM.app" 2>/dev/null
codesign $flags "$app" 2>/dev/null
codesign --verify --strict --deep "$app"
print "$app: $(du -sh "$app" | cut -f1 | tr -d ' ')"
