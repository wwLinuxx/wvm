#!/bin/zsh
# .build/WVM.app -> .build/WindowsVirtualMachine.dmg: open it, drag WVM to Applications.
# With WVM_SIGN (see app.sh) and WVM_NOTARY (a profile of "xcrun notarytool store-credentials") Apple checks the DMG as
# well, and WVM then opens on other Macs without a question.
set -euo pipefail
root=${0:A:h:h}; build=${WVM_BUILD:-$root/.build}; app=$build/WVM.app; dmg=$build/WindowsVirtualMachine.dmg; name="Windows Virtual Machine"
[[ -d $app ]] || { print -u2 "WVM.app is missing: run ./make.sh app"; exit 1 }
work=$(mktemp -d); trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/files/.background"
cp -cR "$app" "$work/files/WVM.app"; ln -s /Applications "$work/files/Applications"
swift "$root/tools/dmg/background.swift" "$work/files/.background/background.tiff"
[[ -f $root/src/app/WVM.icns ]] && cp "$root/src/app/WVM.icns" "$work/files/.VolumeIcon.icns"
hdiutil create -quiet -volname "$name" -srcfolder "$work/files" -fs HFS+ -format UDRW -ov "$work/rw.dmg"
# Finder finds the background by the name of the volume, so the layout is written at the usual place in /Volumes
[[ -e "/Volumes/$name" ]] && { print -u2 "a volume \"$name\" is open already: eject it first"; exit 1 }
hdiutil attach -quiet -nobrowse -noautoopen "$work/rw.dmg"
python3 -I "$root/tools/dmg/layout.py" "/Volumes/$name" .background/background.tiff
[[ -f "/Volumes/$name/.VolumeIcon.icns" ]] && SetFile -a C "/Volumes/$name"
rm -rf -- "/Volumes/$name/.fseventsd"
hdiutil detach -quiet "/Volumes/$name"
hdiutil convert -quiet "$work/rw.dmg" -format ULFO -ov -o "$work/out.dmg"
[[ ${WVM_SIGN:--} == - ]] || codesign -f -s "$WVM_SIGN" --timestamp "$work/out.dmg"
if [[ -n ${WVM_NOTARY:-} ]]; then xcrun notarytool submit "$work/out.dmg" --keychain-profile "$WVM_NOTARY" --wait; xcrun stapler staple "$work/out.dmg"; fi
mv -f "$work/out.dmg" "$dmg"; hdiutil verify -quiet "$dmg"
print "$dmg: $(du -h "$dmg" | cut -f1 | tr -d ' ')"
