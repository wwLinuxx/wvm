#!/bin/zsh
# A throw-away copy of a VM for trying a new build. The VM itself, its disk and the base image are only read.
#
#   tools/test-vm.sh create VM_FOLDER     copy the VM's disk and settings to .build/test-vm (Windows must be shut down)
#   tools/test-vm.sh start [CPUS]         start the copy, without a window, on the build in .build/stage
#   tools/test-vm.sh builds [CPUS]        restart it and count parallel C++ builds in 60 seconds
#   tools/test-vm.sh run FILE.ps1         run a PowerShell script in it; prints what the script sends with "Send".
#                                         WVM_TEST_ARGS="words" is $WvmArgs in the script
#   tools/test-vm.sh shot FILE.png        picture of its screen
#   tools/test-vm.sh reset                throw away what the copy changed
#   tools/test-vm.sh stop                 shut it down
#
# The copy has only the first disk, because Windows would write to the others, and no internet: it only reaches
# tools/test-vm/server.py on this Mac. Its settings are in .build/test-vm/vm/vm.wvm.
# WVM_START_VM=FILE tries another start-vm than the one in src/app; WVM_TEST_INTERNET=on lets NETWORK=nat reach the internet.
set -euo pipefail
root=${0:A:h:h}; build=${WVM_BUILD:-$root/.build}; T=$build/test-vm; vm=$T/vm
helpers=$root/tools/test-vm; results=$T/results; web=$T/web; qimg=$build/stage/bin/qemu-img
die() { print -u2 "ERROR: $1"; exit 1 }
settings_of() { # VM_FOLDER : NAME.wvm, or config/settings.conf of a VM from the first versions
  local file=$1/${1:t}.wvm; [[ -f $file ]] || file=($1/*.wvm(N[1])); [[ -n $file ]] || file=$1/config/settings.conf; [[ -f $file ]] && print -r -- "$file"
}
mon() { python3 -I "$helpers/monitor.py" "$vm/cache/vm.sock" "$@" }
up() { [[ -f $T/pid ]] && kill -0 "$(<$T/pid)" 2>/dev/null }
fresh_disk() { rm -f "$vm/disk/disk.qcow2"; "$qimg" create -q -f qcow2 -b "$(readlink "$T/base")" -F "$(<$T/base-format)" "$vm/disk/disk.qcow2"; cp "$T/base-vars.fd" "$vm/firmware/uefi-vars.fd" }

stop_server() { [[ -f $T/server.pid ]] && { kill "$(<$T/server.pid)" 2>/dev/null || true }; rm -f "$T/server.pid" "$T/server.port" }

stop() {
  up || return 0
  mon hmp:system_powerdown 2>/dev/null || true
  for i in {1..60}; do up || return 0; sleep 1; done
  print "Windows did not shut down in a minute: closing it"; mon hmp:quit || true; sleep 2
}

start() { # [CPUS]
  [[ -d $vm ]] || die "no copy yet: tools/test-vm.sh create VM_FOLDER"
  [[ -x $build/stage/WVM.app/Contents/MacOS/WVM ]] || die "no build yet: ./make.sh"
  stop
  rm -rf -- "$T/runtime"; cp -cR "$build/stage" "$T/runtime"; cp "${WVM_START_VM:-$root/src/app/start-vm}" "$T/runtime/bin/start-vm"
  codesign -f -s - --entitlements "$root/src/app/VM.entitlements" "$T/runtime/WVM.app" 2>/dev/null # as in the app; bridged and host need it
  [[ -f $vm/vm.wvm ]] || { mv "$vm/config/settings.conf" "$vm/vm.wvm"; rmdir "$vm/config" 2>/dev/null || true } # a copy from before NAME.wvm
  [[ -n ${1:-} ]] && sed -i '' "s/^CPU=.*/CPU=$1/" "$vm/vm.wvm"
  mkdir -p "$results" "$web" "$T/Shared"
  # Its own server on its own port: another copy, for example of another source tree, may have one too. Windows always asks 10.0.2.100:8099.
  stop_server; nohup python3 -I "$helpers/server.py" "$web" "$results" "$T/server.port" > /dev/null 2>&1 & echo $! > "$T/server.pid"
  for i in {1..50}; do [[ -s $T/server.port ]] && break; sleep 0.1; done; [[ -s $T/server.port ]] || die "server.py did not start"
  # With NETWORK=bridged or host the way to server.py is a second adapter.
  local net="guestfwd=tcp:10.0.2.100:8099-cmd:/usr/bin/nc 127.0.0.1 $(<$T/server.port)" second=()
  [[ ${WVM_TEST_INTERNET:-off} == on ]] || net="restrict=on,$net"
  grep -qE '^NETWORK="?(bridged|host)' "$vm/vm.wvm" && second=(-netdev "user,id=ctl,restrict=on,${net#restrict=on,}" -device e1000e,netdev=ctl,mac=52:54:00:00:80:99)
  # The folder is always "vm"; the title of the window should say which VM this is a copy of.
  [[ -f $T/name ]] && second+=(-name "guest=${$(<"$T/name")//,/,,} (test copy)")
  WVM_CRASH_TO_LOG=1 WVM_DISPLAY=${WVM_DISPLAY:-none} WVM_PASTEBOARD=wvm-test WVM_NET_OPTIONS=$net nohup "$T/runtime/bin/start-vm" "$vm" $second > "$T/log" 2>&1 & echo $! > "$T/pid"
  # start.log: where the time of a start goes. No more CPU time from one line to the next: Windows waited; much of it: it worked.
  local begin=$SECONDS size
  print "seconds cpu-time picture-bytes mac-load" > "$T/start.log"
  while (( SECONDS - begin < 90 )); do
    sleep 2; up || { tail -5 "$T/log"; die "the copy stopped" }
    mon "shot:$T/screen.png" 2>/dev/null || continue
    size=$(stat -f %z "$T/screen.png" 2>/dev/null || echo 0)
    print "$(( SECONDS - begin )) $(ps -o time= -p "$(<$T/pid)" | tr -d ' ') $size $(sysctl -n vm.loadavg | cut -d' ' -f2)" >> "$T/start.log"
    (( size > 200000 )) && { print "desktop after $(( SECONDS - begin )) s"; return 0 }
  done
  local why=$T/why-$(date +%H%M%S)
  print "no desktop yet; look at $T/screen.png. What it waits for (more in $why):"
  python3 -I "$helpers/why.py" "$vm/cache/vm.sock" "$why" || true; sample "$(<$T/pid)" 2 -file "$why/sample.txt" > /dev/null 2>&1 || true
  cp "$T/screen.png" "$T/start.log" "$vm"/logs/engine.log "$why/" 2>/dev/null || true
  # A Windows that is alive may only be slow, or wait for something that times out: that is a different fault from one that hangs.
  grep -q '^Windows is alive' "$why/summary.txt" 2>/dev/null || return 1
  while (( SECONDS - begin < 210 )); do
    sleep 2; up || return 1; mon "shot:$T/screen.png" 2>/dev/null || continue
    (( $(stat -f %z "$T/screen.png" 2>/dev/null || echo 0) > 200000 )) && { print "LATE: desktop only after $(( SECONDS - begin )) s" | tee -a "$why/summary.txt"; return 1 }
  done
  print "still no desktop after $(( SECONDS - begin )) s, though Windows is alive" | tee -a "$why/summary.txt"; return 1
}

run_script() { # FILE.ps1 SECONDS : the script runs in the signed-in Windows session
  local name=${1:t:r} f
  cp "$helpers"/*.cpp "$helpers"/*.html "$web/"
  { print -r -- "\$WvmArgs='${${WVM_TEST_ARGS:-}//[^A-Za-z0-9 -]/}'; function Send(\$text) { Invoke-WebRequest -UseBasicParsing -Method Post -Uri http://10.0.2.100:8099/$name -Body ([Text.Encoding]::UTF8.GetBytes([string]\$text)) | Out-Null }"; cat "$1" } > "$web/$name.ps1"
  find "$results" \( -name "$name-*" -o -name ".asked-$name" \) -delete
  # Soon after a start the network is not there yet: Windows asks until it gets the script. The keys arrive up to three seconds later than
  # they are sent; a picture that stops the VM before that makes a key repeat.
  mon run:10 "text:powershell -ep bypass -w hidden -c \"while(!(\$s=irm http://10.0.2.100:8099/$name.ps1)){sleep 1};iex \$s\"" sleep:4 "shot:$T/typed.png" hmp:"sendkey ret"
  for (( i = 0; i < $2; i++ )); do
    # Another window took the keys: once more. Twenty seconds are enough for the network after a start.
    (( i == 20 )) && [[ ! -e $results/.asked-$name ]] && mon hmp:"sendkey esc" run:10 "text:powershell -ep bypass -w hidden -c \"iex (irm http://10.0.2.100:8099/$name.ps1)\"" sleep:4 hmp:"sendkey ret"
    f=$(find "$results" -name "$name-*" | head -1); [[ -n $f ]] && { sleep 0.2; cat "$f"; print; return 0 }; sleep 1
  done
  die "no result from the copy; look at its screen"
}

case "${1:-}" in
  create) src=${2:?the VM folder}; src=${src:A}
    settings=$(settings_of "$src") && disk=($src/disk/disk.(qcow2|vhdx|vhd|vmdk|vdi|img)(N[1])) && [[ -n $disk ]] || die "not a VM folder: $src"
    lsof -t -- "$disk" > /dev/null 2>&1 && die "shut Windows down first: its disk is in use"
    stop; rm -rf -- "$T"; mkdir -p "$vm"/{disk,firmware,cache,logs}
    cp -c "$disk" "$T/base.${disk:e}"; cp "$src/firmware/uefi-vars.fd" "$T/base-vars.fd"; chmod 444 "$T/base.${disk:e}"
    ln -s "$T/base.${disk:e}" "$T/base"
    case ${disk:e} in vhd) print vpc ;; img) print raw ;; *) print -r -- ${disk:e} ;; esac > "$T/base-format"
    sed -e 's/^PORTS=.*/PORTS=""/' -e 's/^RAM_MB=.*/RAM_MB=8192/' -e 's/^SOUND=.*/SOUND=off/' -e 's/^DRIVER_CD=.*/DRIVER_CD=off/' \
        -e 's/^FULLSCREEN=.*/FULLSCREEN=off/' -E -e '/^[[:space:]]*DISK[2-5][[:space:]]*=/d' "$settings" > "$vm/vm.wvm"
    print -r -- "${src:t}" > "$T/name"
    fresh_disk; print "copy ready in $T" ;;
  start) start "${2:-}" ;;
  builds) start "${2:-}"; sleep 4; run_script "$helpers/builds.ps1" 120 ;;
  run) run_script "${2:?PowerShell file}" "${3:-60}" ;;
  shot) mon "shot:${2:?file name}" ;;
  reset) stop; fresh_disk ;;
  stop) stop; stop_server ;;
  *) sed -n '2,15s/^# \{0,1\}//p' "$0"; exit 64 ;;
esac; exit # on this line: zsh reads a script while it runs, and after an edit it would go on in the middle of another command
