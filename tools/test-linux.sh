#!/bin/zsh
# Tries a Linux in a throw-away VM in .build/test-linux, on the build in .build/stage.
#
#   tools/test-linux.sh ISO [CPUS] [SETTING=VALUE ...]   a new VM: installs Debian or Ubuntu Server without questions, or starts
#                                                        the live system of an Ubuntu desktop; then "check"
#   tools/test-linux.sh check                            checks the VM that runs, then shuts it down with its power button
#   tools/test-linux.sh start | stop                     the installed VM again, without its CD
#   tools/test-linux.sh run COMMAND                      runs a command as root in it (also: run < FILE)
#   tools/test-linux.sh shot FILE.png                    picture of its screen
#
# An installation needs about 10 minutes and the internet: Debian and Ubuntu load packages from their own servers.
# WVM_LINUX_DESKTOP=xfce (or gnome) also installs a desktop on Debian. The Linux in the VM has the user "test", password "test".
set -uo pipefail
root=${0:A:h:h}; build=${WVM_BUILD:-$root/.build}; T=$build/test-linux; vm=$T/linux; helpers=$root/tools/test-linux
web=8098 ssh_port=52222; export WVM_HOME=$T
die() { print -u2 "ERROR: $1"; exit 1 }
mon() { python3 -I "$root/tools/test-vm/monitor.py" "$vm/cache/vm.sock" "$@" }
up() { [[ -f $T/pid ]] && kill -0 "$(<$T/pid)" 2>/dev/null }
over_ssh() { ssh -F none -i "$T/key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -p $ssh_port test@127.0.0.1 "$@" }
in_vm() { # [COMMAND] : as root; without a command the script on stdin
  if [[ -f $T/live ]]; then python3 -I "$helpers/serial.py" "$T/serial" "${1:-$(cat)}"
  elif [[ -n ${1:-} ]]; then over_ssh "sudo -n sh -c ${(qq)1}"; else over_ssh "sudo -n sh -s"; fi
}
web_stop() { [[ -f $T/web.pid ]] && kill "$(<"$T/web.pid")" 2>/dev/null; rm -f "$T/web.pid" }
gone() { # SECONDS ; at the end a live system waits for the return key on its serial console
  for i in {1..$1}; do
    up || return 0
    [[ -f $T/live ]] && (( i % 10 == 0 )) && python3 -I -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.sendall(b"\n")' "$T/serial" 2>/dev/null
    sleep 1
  done; return 1
}

runtime() { # the build in the place where wvm looks for it
  [[ -x $build/stage/WVM.app/Contents/MacOS/WVM ]] || die "no build yet: ./make.sh"
  rm -rf -- "$T/runtime"; cp -cR "$build/stage" "$T/runtime"; cp "${WVM_START_VM:-$root/src/app/start-vm}" "$T/runtime/bin/start-vm"
  codesign -f -s - --entitlements "$root/src/app/VM.entitlements" "$T/runtime/WVM.app" 2>/dev/null # as in the app; bridged and host need it
}

start() { # [QEMU OPTIONS]
  up && die "it runs already: tools/test-linux.sh stop"
  runtime
  web_stop; nohup python3 -I -m http.server $web --bind 127.0.0.1 --directory "$T/web" > /dev/null 2>&1 & echo $! > "$T/web.pid"
  rm -f "$T/serial.log" # QEMU runs in the folder of the VM: a short path fits into a socket address
  WVM_DISPLAY=${WVM_DISPLAY:-none} WVM_PASTEBOARD=wvm-test nohup "$T/runtime/bin/start-vm" "$vm" \
    -chardev "socket,id=serial,path=../serial,server=on,wait=off,logfile=../serial.log" -serial chardev:serial "$@" > "$T/log" 2>&1 & echo $! > "$T/pid"
  sleep 2; up || { tail -5 "$T/log"; die "the VM stopped" }
}

broken() { [[ $(mon "hmp:info status" 2>/dev/null) == *internal-error* ]] } # the engine gave up: engine.log says why
stop() { web_stop; up || return 0; broken || mon hmp:system_powerdown; gone $(broken && print 1 || print 90) || { print "it did not shut down: closing it"; mon hmp:quit; gone 10 }; }

wait_for() { # SECONDS TEXT : until Linux answers
  local begin=$SECONDS
  while (( SECONDS - begin < $1 )); do
    up && ! broken || { grep -a hvdbt: "$T/log" | tail -3; die "the VM stopped; look at $T/log" }
    in_vm true > /dev/null 2>&1 && { print "$2 after $(( SECONDS - begin )) s"; return 0 }
    grep -aqF '[!!]' "$T/serial.log" 2> /dev/null && break # every question has its answer already, so the installer of Debian only asks after an error
    sleep 3
  done
  mon "shot:$T/screen.png"; die "no Linux after $(( SECONDS - begin )) s; look at $T/screen.png and $T/serial.log"
}

boot_cd() { # LINE... : types these lines into GRUB on the CD instead of taking an entry of its menu
  local begin=$SECONDS
  while true; do # "c" leaves the menu for the command line. We are there when a letter changes the picture and deleting it brings the old one back.
    up && (( SECONDS - begin < 90 )) || { mon "shot:$T/screen.png"; die "GRUB of the CD does not answer; look at $T/screen.png" }
    mon "shot:$T/1.png" text:c sleep:.2 "shot:$T/2.png" "hmp:sendkey backspace" sleep:.2 "shot:$T/3.png" 2> /dev/null
    cmp -s "$T/1.png" "$T/3.png" && ! cmp -s "$T/1.png" "$T/2.png" && break
  done
  for line in "$@" boot; do mon "text:$line" "hmp:sendkey ret" sleep:1; done
}

new() { # ISO CPUS SETTING...
  local iso=${1:A} cpus=${2:-8} name=${1:t:r}; shift; (( $# )) && shift
  [[ -r $iso ]] || die "cannot read $iso"
  stop; rm -rf -- "$T"; mkdir -p "$T/web" "$T/Shared"
  ssh-keygen -q -t ed25519 -N '' -C test -f "$T/key"; cp "$T/key.pub" "$T/web/key.pub"
  runtime; "$T/runtime/bin/wvm" new linux --iso "$iso" --disk 40 > "$T/log" 2>&1 || die "$(<"$T/log")"
  print -rl -- SYSTEM=linux CPU=$cpus "PORTS=$ssh_port:22" SOUND=off CLIPBOARD=on "SHARED_FOLDER=$T/Shared" "$@" >> "$vm/linux.wvm" # the last line with a name counts
  local console="console=tty0 console=ttyS0"
  case $name in
    debian-*)
      local desktop=${WVM_LINUX_DESKTOP:-}
      sed -e "s/@WEB@/$web/" -e "s/@DESKTOP@/${desktop:+, $desktop-desktop}/" -e "s/@PACKAGES@/${desktop:+ open-vm-tools-desktop mesa-utils}/" "$helpers/preseed.cfg" > "$T/web/preseed.cfg"
      start; boot_cd "linux /install.amd/vmlinuz auto=true priority=critical url=http://10.0.2.2:$web/preseed.cfg $console --- $console" "initrd /install.amd/initrd.gz" ;;
    ubuntu-*-server-*)
      sed -e "s#@KEY@#$(<"$T/key.pub")#" "$helpers/user-data" > "$T/web/user-data"; touch "$T/web/meta-data"
      start; boot_cd "linux /casper/vmlinuz autoinstall \"ds=nocloud-net;s=http://10.0.2.2:$web/\" $console --- $console" "initrd /casper/initrd" ;;
    *) touch "$T/live"; start
      boot_cd "linux /casper/vmlinuz boot=casper $console ---" "initrd /casper/initrd" ;;
  esac
  if [[ -f $T/live ]]; then wait_for 300 "$name: live system"; else wait_for 2400 "$name: installed and started again"; fi
}

check() {
  local bad=0 cpus=$(sed -n 's/^CPU=//p' "$vm/linux.wvm" | tail -1)
  print "from the Mac" > "$T/Shared/mac.txt"; rm -f "$T/Shared/linux.txt"
  { print "CPUS=$cpus HOST_TIME=$(date +%s) WEB=$web"; cat "$helpers/check.sh" } | in_vm | tee "$T/check"
  grep -q '^done' "$T/check" && ! grep -q '^FAILED' "$T/check" || bad=1
  if grep -q 'ok .*shared folder' "$T/check" && [[ "$(<"$T/Shared/linux.txt")" != "from Linux" ]]; then print "FAILED  the file from Linux is not in the shared folder"; bad=1; fi
  mon "shot:$T/screen.png"; local begin=$SECONDS; mon hmp:system_powerdown
  if gone 90; then print "ok      power button: off after $(( SECONDS - begin )) s"; else print "FAILED  power button: still on after 90 s"; bad=1; stop; fi
  web_stop; (( bad )) && print "Linux: FAILED" || print "Linux: all passed"; return $bad
}

case "${1:-}" in
  *.iso) new "$@" && check ;;
  check) up || die "it does not run"; check ;;
  start) shift; [[ -d $vm ]] || die "no VM yet: tools/test-linux.sh ISO"; [[ -f $T/live ]] || print 'INSTALL_CD=""' >> "$vm/linux.wvm"; start "$@"; wait_for 180 started ;;
  stop) stop ;;
  run) shift; in_vm "$@" ;;
  shot) mon "shot:${${2:?file name}:a}" ;;
  *) sed -n '2,15s/^# \{0,1\}//p' "$0"; exit 64 ;;
esac; exit # on this line: zsh reads a script while it runs
