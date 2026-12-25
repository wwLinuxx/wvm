#!/bin/zsh
# Draw the icon (src/app/icon) and write src/app/WVM.icns. Takes about a minute of the graphics card.
set -euo pipefail
root=${0:A:h:h}; src=$root/src/app/icon; work=$(mktemp -d); trap 'rm -rf -- "$work"' EXIT; set=$work/WVM.iconset; mkdir "$set"
swiftc -O -o "$work/render" "$src/render.swift"
"$work/render" "$src/icon.metal" 0 1024 "${WVM_ICON_PASSES:-160}" "$work/big.png"
"$work/render" "$src/icon.metal" 1 1024 60 "$work/small.png"      # for 16 and 32 pixels: two plates, larger letters
for n in 16 32 128 256 512; do
  (( n <= 32 )) && from=$work/small.png || from=$work/big.png
  sips -s format png -z $n $n "$from" --out "$set/icon_${n}x$n.png" > /dev/null
  (( n == 16 )) || from=$work/big.png
  sips -s format png -z $((2*n)) $((2*n)) "$from" --out "$set/icon_${n}x$n@2x.png" > /dev/null
done
iconutil -c icns "$set" -o "$root/src/app/WVM.icns"
[[ -n ${1:-} ]] && cp "$work"/{big,small}.png "$1/"
print "written: src/app/WVM.icns"
