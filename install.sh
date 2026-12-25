#!/bin/zsh
# Install .build/WVM.app in Applications.
#
#   ./install.sh [--vms FOLDER] [--to FOLDER] [--dry-run]
#
#   --vms FOLDER   the folder with the VMs; WVM remembers it (without it: what WVM uses now, or ~/WVM)
#   --to FOLDER    another place for the app (default: /Applications)
#
# Disks, settings, UEFI settings and backups of the VMs are not touched. The WVM.app it replaces goes to the Trash.
set -euo pipefail
root=${0:A:h}; app=${WVM_BUILD:-$root/.build}/WVM.app; to=/Applications; vms= dry=
while (( $# )); do case $1 in
  --vms) vms=${2:?--vms needs a folder}; shift 2 ;;
  --to) to=${2:?--to needs a folder}; shift 2 ;;
  --dry-run) dry=1; shift ;;
  *) sed -n '2,10s/^# \{0,1\}//p' "$0"; exit 64 ;;
esac; done
die() { print -u2 "ERROR: $1"; exit 1 }
run() { if [[ -n $dry ]]; then print -r -- "would run: ${(q-)@}"; else "$@"; fi }

[[ -x $app/Contents/MacOS/WVM ]] || die "nothing to install: run ./make.sh first"
codesign --verify --strict --deep "$app" || die "the build is not signed correctly: run ./make.sh app"
[[ -d $to && -w $to ]] || die "cannot write to $to"
[[ -z $vms || -d $vms ]] || die "folder not found: $vms"
to=${to:A} vms=${vms:+${vms:A}}
busy=$(ps -axo pid=,comm= | grep -E '/MacOS/(WVM|ChimeraVM)$' | grep -vF "$root/" || true)
[[ -z $busy ]] || die "WVM is running; shut Windows down and close WVM first:
$busy"

if [[ -e $to/WVM.app ]]; then run mv "$to/WVM.app" "$HOME/.Trash/WVM $(date +%Y-%m-%d-%H%M%S).app"; fi
run cp -R "$app" "$to/WVM.app"
[[ -n $vms ]] && run defaults write local.wwlinux.wvm folder "$vms"

# The wvm command: a link in the first of these folders that is in PATH. A file that is not our link stays as it is.
for bin in "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin; do
  (( ${path[(Ie)$bin]} )) && [[ -w $bin ]] || continue
  if [[ -e $bin/wvm && ! -L $bin/wvm ]]; then print "Not linked: $bin/wvm is another program"; break; fi
  run ln -sfn "$to/WVM.app/Contents/Resources/runtime/bin/wvm" "$bin/wvm"; print "Command: $bin/wvm"; break
done
print "Installed: $to/WVM.app"
