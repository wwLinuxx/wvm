#!/bin/zsh
# test-app.sh [APP] : does WVM.app work on a Mac that has none of the developer's things?
# Looks for paths and names that must not ship, and runs the programs where Homebrew and this project cannot be read.
set -uo pipefail
root=${0:A:h:h}; app=${1:-$root/.build/WVM.app}; app=${app:A}; rt=$app/Contents/Resources/runtime; fail=0
ok() { print "pass  $1" }; no() { print "FAIL  $1"; fail=1 }
work=$(mktemp -d); work=${work:A}; trap 'rm -rf -- "$work"' EXIT

codesign --verify --strict --deep "$app" 2>/dev/null && ok "signature" || no "signature"
names=$(codesign -dvv "$app" 2>&1 | grep -c '@'); (( names == 0 )) && ok "no email address in the signature" || no "the signature names an email address"
found=$(LC_ALL=C grep -rlaE -e "/Users/[A-Za-z0-9_.-]" -e "${USER}/Projects" "$app" | sed "s#$app/##") # not the rule in wvm that hides such paths in logs
[[ -z $found ]] && ok "no paths of a home folder" || no "paths of a home folder in: ${found//$'\n'/, }"

cp -cR "$app" "$work/WVM.app"; rt=$work/WVM.app/Contents/Resources/runtime
print -r -- "(version 1)(allow default)(deny file-read* (subpath \"/opt/homebrew\") (subpath \"/usr/local\") (subpath \"$root\"))" > "$work/profile"
alone() { sandbox-exec -f "$work/profile" "$@" }
alone /bin/ls /opt/homebrew > /dev/null 2>&1 && no "the closed-off test does not work"
for p in "$rt/WVM.app/Contents/MacOS/WVM --version" "$rt/bin/qemu-img --version" "$rt/bin/wvm version" "$rt/bin/wvm-tools --window-size" "$rt/bin/swtpm --version"; do
  text=$(alone ${=p} 2>&1) && ok "${${p%% *}:t}: ${text%%$'\n'*}" || no "${p##*/}: $text"
done
for lib in "$rt"/lib/*.dylib; do
  alone python3 -I -c 'import ctypes, sys; ctypes.CDLL(sys.argv[1])' "$lib" 2> "$work/error" || no "${lib:t}: $(tail -1 "$work/error")"
done; ok "$(print -l "$rt"/lib/*.dylib | wc -l | tr -d ' ') libraries loaded"
# a disk and a VM folder of its own
image=$work/base.vhd; alone "$rt/bin/qemu-img" create -q -f vpc "$image" 64M
WVM_HOME=$work/vms alone "$rt/bin/wvm" new "Test VM" --image "$image" > "$work/new" 2>&1 && ok "wvm new" || no "wvm new: $(<"$work/new")"
WVM_HOME=$work/vms alone "$rt/bin/wvm" check > "$work/check" 2>&1; grep -q 'x  ' "$work/check" && no "wvm check: $(grep 'x  ' "$work/check")" || ok "wvm check"
(( fail )) && { print "app: FAILED"; exit 1 } || print "app: all passed"
