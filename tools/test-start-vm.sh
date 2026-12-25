#!/bin/zsh
# Tests src/app/start-vm without Windows or Linux: a fake runtime, whose QEMU only writes down its options.
#
#   tools/test-start-vm.sh [START_VM [SETTINGS.SWIFT]]     without arguments: the files in src
#
# 1. Bad and hostile settings: nothing in them runs, and each ends in one "ERROR: ..." line, before QEMU starts.
# 2. The options that QEMU and wvm-tools get for good settings.
# 3. The sockets, also on an ExFAT drive (a small image that is mounted in the temporary folder).
# 4. start-vm and WVMKit (Settings.swift) read the same values from 400 random files. Skipped without a Swift compiler.
emulate -R zsh; setopt extended_glob; zmodload zsh/net/socket
root=${0:A:h:h}; start=${1:-$root/src/app/start-vm}; start=${start:A}; swift=${2:-${start:h:h}/wvm/Sources/WVMKit/Settings.swift}; swift=${swift:A}
W=$(mktemp -d /private/tmp/wvm-start-test.XXXXXX) || exit 1
trap '[[ -d $W/exfat ]] && hdiutil detach -quiet -force "$W/exfat"; rm -rf -- "${W:?}"' EXIT
trap 'exit 1' INT TERM HUP
good=0 bad=0
ok() { (( ++good )) }
no() { (( ++bad )); print -r -- "FAILED: $1"; [[ -n $2 ]] && print -r -- "        $2" }

R="$W/run, time"; mkdir -p "$R"/{bin,lib,pc-bios,WVM.app/Contents/MacOS}; cp "$start" "$R/bin/start-vm"
cat > "$R/WVM.app/Contents/MacOS/WVM" <<E1
#!/bin/zsh -f
printf '%s\n' "\$@" > "$W/qemu.part"; print -r -- "\$PATH" > "$W/path"; mv "$W/qemu.part" "$W/qemu"
[[ -e "$W/listen" ]] || exit 0 # or it goes on as long as this file is there, with its sockets
zmodload zsh/net/socket zsh/zselect; a=\${@[\${@[(i)-qmp]}+1]}; p=\${\${a#unix:}%%,*}
rm -f \$p \${p:r}.sock; zsocket -l \$p && one=\$REPLY && zsocket -l \${p:r}.sock && two=\$REPLY && touch "$W/listening"
while [[ -e "$W/listen" ]] && (( SECONDS < 15 )); do
  for fd in \$one \$two; do zsocket -a -t \$fd 2>/dev/null && exec {REPLY}>&-; done; zselect -t 2 # not "sleep": it would hold the sockets for a moment after a crash
done
E1
cat > "$R/bin/wvm-tools" <<E1
#!/bin/zsh -f
[[ \$1 == --window-size ]] && { print 1600x1000; exit }
printf '%s\n' "\$@" > "$W/tools.part"; mv "$W/tools.part" "$W/tools"
E1
cat > "$R/bin/wvm" <<E1
#!/bin/zsh -f
[[ -e "$W/no keys" ]] && { print "no room"; exit 1 }; printf '%s\n' "\$@" > "$W/keys"
E1
cat > "$R/bin/swtpm" <<E1
#!/bin/zsh -f
[[ -e "$W/no chip" ]] && { print "it is locked" > logs/tpm.log; exit 1 }
printf '%s\n' "\$@" > "$W/chip"; zmodload zsh/net/socket; zsocket -l \${\${\${(M)@:#type=unixio*}#*path=}%%,*}
E1
chmod +x "$R/WVM.app/Contents/MacOS/WVM" "$R/bin"/*

VM="$W/VMs/Win, 11 = \$(id) (x) oʻzbekcha"
HIT="$W/HIT" # exists when something in a setting ran
fresh() { # a VM without settings
  rm -rf -- "${W:?}/VMs"; rm -f "$W/out"; mkdir -p "$VM"/{disk,firmware,drivers}; touch "$VM/disk/disk.qcow2" "$VM/firmware/uefi-vars.fd"
}
go() { # runs start-vm; $rc and $out are the result
  rm -f "$W/qemu" "$W/tools"; "$R/bin/start-vm" "$VM" > "$W/out" 2>&1; rc=$?; out=$(<"$W/out")
  [[ -e $HIT ]] && { no "a setting was run" "${(j:; :)lines}"; rm -f "$HIT" }
}
with() { fresh; lines=("$@"); print -rl -- "$@" > "$VM/${VM:t}.wvm"; go }
fails() { (( rc == 1 )) && [[ $out == "ERROR: "*"$2"* && $out != *$'\n'* && ! -e $W/qemu ]] && ok || no "$1: should refuse with \"$2\"" "rc=$rc $out" }
refused() { local want=$1; shift; with "$@"; fails "${(j:; :)@}" "$want" } # TEXT_IN_THE_MESSAGE LINE...
qemu() { # NAME TEXT... : the options have this text; "!TEXT": they do not
  local name=$1 p text; shift
  [[ -e $W/qemu ]] || { no "$name: QEMU did not start" "$out"; return }
  text=$'\n'$(<"$W/qemu")$'\n'
  for p in "$@"; do
    if [[ $p == !* ]]; then [[ $text != *"${p#!}"* ]] && ok || no "$name: must not have ${p#!}"
    else [[ $text == *"$p"* ]] && ok || no "$name: no $p"; fi
  done
}
shares() { # NAME NAME=PATH... : what wvm-tools got with --share
  local name=$1 i got; shift
  for i in {1..40}; do [[ -e $W/tools ]] && break; sleep .05; done
  got=$(awk 'share { print; share = 0; next } $0 == "--share" { share = 1 }' "$W/tools")
  [[ $got == "${(F)@}" ]] && ok || no "$name" "got $got"
}
until_there() { local i; for i in {1..60}; do [[ -e $1 ]] && return; sleep .05; done; return 1 }

# 1. Bad and hostile settings
evil=("\$(touch $HIT)" "\`touch $HIT\`" "x; touch $HIT" "a[\$(touch $HIT)]" "\${(e):-\$(touch $HIT)}" "x) ; touch $HIT ; (" 'x\nERROR: y\c')
for v in $evil; do
  for k in SYSTEM PC_NAMES SECURE_BOOT TPM RAM_MB CPU CPU_MODEL ENGINE NETWORK BOOT CLOCK GPU_3D SOUND HEADLESS CACHE_IMAGE CLIPBOARD DRIVER_CD FULLSCREEN SCREEN MAC PORTS; do refused $k "$k=\"$v\""; done
  refused "base image is missing" "IMAGE=\"$v\""; refused "ISO in the CD drive is missing" "INSTALL_CD='$v'"; refused "disk of the VM is missing" "DISK3=\"$v\""
  refused "BRIDGE must be" NETWORK=bridged "BRIDGE=\"$v\""
done
for v in 0 1 2047 99999999 99999999999999999999 -8192 8192.5 8G 0x2000 '' '8192 ' '1+8191' oʻn; do refused "RAM_MB must be between 2048 and" "RAM_MB=\"$v\""; done
for v in 0 999 -1 '' four 4,maxcpus=9 '2 2'; do refused "CPU must be between 1 and" "CPU=\"$v\""; done
for v in 799x600 5121x900 1920 1920x 1920x1080x32 1920,3d=off 99999999999x900 ''; do refused "SCREEN must be auto or" "SCREEN=\"$v\""; done
for v in 52:54:00:12:34 52:54:00:12:34:56:78 52-54-00-12-34-56 zz:54:00:12:34:56 52:54:00:12:34:56,id=x; do refused "MAC must look like" "MAC=\"$v\""; done
refused "even number" "MAC=53:54:00:12:34:56"
for v in 3389 3389: :3389 0:1 70000:1 1:70000 3389:3389:1 'a:b' '3390:3389,hostfwd=tcp::22-:22' 99999999999999999999:1; do refused "PORTS takes pairs" "PORTS=\"$v\""; done
refused "below 1024" 'PORTS="80:80"'; refused "13390 twice" 'PORTS="13390:3389 13390:22"'
refused "SYSTEM must be windows or linux" SYSTEM=macos; refused "SYSTEM must be windows or linux" 'SYSTEM=""'; refused "CLOCK must be local or utc" SYSTEM=linux 'CLOCK=""'
refused "ENGINE must be hybrid or tcg" ENGINE=HYBRID; refused "NETWORK must be nat or bridged or host or isolated or off" NETWORK=wifi; refused "CPU_MODEL must be ultra9 or i9" CPU_MODEL=i7
refused "The network adapter en77 of the Mac is missing" NETWORK=bridged BRIDGE=en77; refused "BRIDGE must be" NETWORK=bridged 'BRIDGE="en0,id=x"'
long=${(l:3000::x:)}; refused "ENGINE must be" "ENGINE=$long"; (( ${#out} < 700 )) && ok || no "a long value makes a long message"

touch "$W/plain.iso" "$W/two.vhdx" "$W/fixed.vhd"; ln "$W/two.vhdx" "$W/same.vhdx"; chmod 444 "$W/fixed.vhd"
refused "must be a qcow2, vhdx" "DISK2=$W/plain.iso"; refused "cannot be written to" "DISK5=$W/fixed.vhd"; refused "disk of the VM is missing" "DISK2=$W"
refused "DISK4 is in this VM twice" "DISK2=$W/two.vhdx" "DISK4=$W/two.vhdx"; refused "DISK3 is in this VM twice" "DISK2=$W/two.vhdx" "DISK3=$W/same.vhdx"
refused "ISO in the CD drive is missing" "INSTALL_CD=$W"; refused "Cannot use the shared folder" "SHARED_FOLDER=$W/plain.iso/x"

# The folder of the VM
fresh; rm -f "$W/qemu"
"$R/bin/start-vm" > "$W/out" 2>&1; rc=$? out=$(<"$W/out"); fails "without a folder" "Say which VM"
"$R/bin/start-vm" "$W/none" > "$W/out" 2>&1; rc=$? out=$(<"$W/out"); fails "a missing folder" "There is no folder"
go; fails "no settings file" "no settings file"
fresh; touch "$VM/a.wvm"; rm "$VM/disk/disk.qcow2"; go; fails "an empty folder disk" "The disk of the VM is missing"
fresh; touch "$VM/a.wvm"; rm -r "$VM/disk"; go; qemu "a VM without a disk" '!id=system' '!drive=system' '!disk/disk' id=cd,drive=cd1
ln -s "$W/not connected" "$VM/disk"; go; fails "the disk is on a drive that is not connected" "The disk of the VM is missing"
rm "$VM/disk"; print "IMAGE=$W/two.vhdx" > "$VM/a.wvm"; go; fails "an image, but no disk" "The disk of the VM is missing"
fresh; touch "$VM/a.wvm"; rm "$VM/firmware/uefi-vars.fd"; go; fails "no firmware settings" "UEFI settings"
for d in logs cache; do fresh; touch "$VM/a.wvm"; mkdir "$W/VMs/else"; ln -s "$W/VMs/else" "$VM/$d"; go; fails "$d is a link" "must be folders"; done
fresh; touch "$VM/a.wvm"; mkdir "$VM/logs" "$VM/cache"; print keep > "$W/VMs/mine"
for f in logs/tools.log logs/engine.log cache/vm.sock cache/vm.qmp cache/try.sock cache/hvdbt.aot; do ln -s "$W/VMs/mine" "$VM/$f"; done; go
[[ $rc == 0 && $(<"$W/VMs/mine") == keep && -z $(find "$VM/logs" "$VM/cache" -type l) ]] && ok || no "links in logs and cache lead out of the VM" "rc=$rc $out $(<"$W/VMs/mine")"

# 2. The options for good settings
with; qemu "nothing set" $'\n-m\n8192\n' $'\n-smp\n6,' "guest=${${VM:t}//,/,,}" base=localtime user,id=n0 "e1000e,id=net,netdev=n0"$'\n' 'xres=1600,yres=1000' zoom-to-fit=on,full-screen=off \
  "id=cd1,if=none,media=cdrom,readonly=on"$'\n' bus=ahci0.1,bootindex=2 bus=ahci0.0,drive=system,bootindex=1 "file=${R//,/,,}/pc-bios/" format=qcow2,l2-cache-size=16M,file=disk/disk.qcow2 '!id=disk2' '!hostfwd' '!restrict'
shares "the usual shared folder" "Shared=$W/VMs/Shared"
with RAM_MB=04096 CPU=02 SCREEN=1280x0800 HEADLESS=on CLOCK=utc BOOT=cd SOUND=off GPU_3D=off ENGINE=tcg
qemu "numbers and switches" $'\n-m\n4096\n' $'\n-smp\n2,' xres=1280,yres=800 $'\n-display\nnone\n' base=utc bus=ahci0.1,bootindex=0 3d=off '!coreaudio' '!cocoa'
features() { grep '^Westmere' "$W/qemu" | sed -E 's/model=.*,hv_relaxed/hv_relaxed/' }
with CPU_MODEL=ultra9; qemu ultra9 'model=198,stepping=2,model-id=Intel(R) Core(TM) Ultra 9 285K,hv_relaxed'; a=$(features)
with CPU_MODEL=i9; qemu i9 'model=151,stepping=2,model-id=12th Gen Intel(R) Core(TM) i9-12900K,hv_relaxed'
[[ -n $a && $a == "$(features)" ]] && ok || no "both processors must have the same features"
with 'PORTS="13390:3389  013391:22"' MAC=52:54:00:AB:cd:ef; qemu ports ,hostfwd=tcp:127.0.0.1:13390-:3389,hostfwd=tcp:127.0.0.1:13391-:22$'\n' e1000e,id=net,netdev=n0,mac=52:54:00:AB:cd:ef
with NETWORK=isolated PORTS=13390:3389; qemu isolated user,id=n0,hostfwd=tcp:127.0.0.1:13390-:3389,restrict=on
with NETWORK=off PORTS=13390:3389; qemu "no network" $'\n-nic\nnone\n' '!e1000e'
with NETWORK=host PORTS=13390:3389; qemu host $'\nvmnet-host,id=n0\n' e1000e,id=net,netdev=n0,mac=52:54:00: '!52:54:00:12:34:56' '!hostfwd'; a=$(grep e1000e "$W/qemu")
with NETWORK=bridged BRIDGE=lo0; qemu bridged vmnet-bridged,id=n0,ifname=lo0$'\n' e1000e,id=net,netdev=n0,mac=52:54:00:; [[ $a == "$(grep e1000e "$W/qemu")" ]] && ok || no "the MAC of a VM changes from start to start"
one=$VM; VM="$W/VMs/other"; with NETWORK=host; [[ $a != "$(grep e1000e "$W/qemu")" ]] && ok || no "two VMs have the same MAC"; VM=$one
with NETWORK=host MAC=52:54:00:00:00:02; qemu "own MAC" mac=52:54:00:00:00:02
with NETWORK=bridged; if [[ -e $W/qemu ]]; then grep -qE '^vmnet-bridged,id=n0,ifname=en[0-9]+$' "$W/qemu" && ok || no "bridged without BRIDGE"; else fails "bridged on a Mac without a network" "not connected"; fi

mkdir -p "$W/my, disks"; M="$W/my,, disks"; for f in a.vhdx b.VHD c.vmdk d.vdi "f, x.iso" "ў ʻ'.raw"; do touch "$W/my, disks/$f"; done
with "DISK2=\"$W/my, disks/a.vhdx\"" "DISK3='$W/my, disks/b.VHD'" "DISK4=\"$W/my, disks/c.vmdk\"" "DISK5=\"$W/my, disks/ў ʻ'.raw\"" "INSTALL_CD=\"$W/my, disks/f, x.iso\""
qemu "paths with commas, spaces and other letters" "id=disk2,if=none,format=vhdx,file=$M/a.vhdx,discard=unmap"$'\n' ide-hd,drive=disk2,bus=ide.0 "id=disk3,if=none,format=vpc,file=$M/b.VHD"$'\n' ide-hd,drive=disk3,bus=ide.2 \
  "id=disk4,if=none,format=vmdk,file=$M/c.vmdk"$'\n' ide-hd,drive=disk4,bus=ide.3 "id=disk5,if=none,format=raw,file=$M/ў ʻ'.raw"$'\n' ide-hd,drive=disk5,bus=ide.4 "id=cd1,if=none,media=cdrom,readonly=on,format=raw,file=$M/f,, x.iso"$'\n' '!id=cd2'
with "DISK4=\"$W/my, disks/d.vdi\""; qemu "only DISK4" format=vdi ide-hd,drive=disk4,bus=ide.3 '!disk2' '!disk3'
fresh; print 'DISK2="nbd:host.img"' > "$VM/a.wvm"; touch "$VM/nbd:host.img"; go; qemu "a name that looks like a server" "format=raw,file=${VM//,/,,}/nbd:host.img"
fresh; print -r -- "INSTALL_CD=$W/plain.iso" > "$VM/a.wvm"; touch "$VM/drivers/setup-answers.iso" "$VM/drivers/VMware-tools-windows.iso"; go; qemu "CDs" id=cd2, setup-answers.iso VMware-tools-windows.iso
fresh; touch "$VM/a.wvm" "$VM/disk/disk.vhdx"; go; fails "two first disks" "more than one first disk: disk/disk.qcow2, disk/disk.vhdx."
for f in vhdx:vhdx vhd:vpc vmdk:vmdk vdi:vdi img:raw; do
  fresh; print CACHE_IMAGE=on > "$VM/a.wvm"; mv "$VM/disk/disk.qcow2" "$VM/disk/disk.${f%:*}"; go; qemu "first disk ${f%:*}" "id=system,if=none,format=${f#*:},file=disk/disk.${f%:*},copy-on-read=off$([[ $f == vhdx* ]] && echo ,discard=unmap)"$'\n'
done
mkdir -p "$W/a/Work" "$W/b/work" "$W/c=d"
with "SHARED_FOLDER=$W/a/Work" "SHARED_FOLDER2=$W/b/work" "SHARED_FOLDER3=$W/c=d"; shares "names of shared folders" "Work=$W/a/Work" "work 2=$W/b/work" "c-d=$W/c=d"
with 'SHARED_FOLDER=""'; shares "no shared folder"

# The names of the PC, Secure Boot and the TPM chip
with "DISK2=$W/two.vhdx" PC_NAMES=on; qemu "the names of an ordinary PC" 'vendor=American Megatrends Inc.,version=3503,date=12/04/2026,release=35.3,uefi=on,vm=off' manufacturer=ASUS,product=System\ Product\ Name, \
  'manufacturer=ASUSTeK COMPUTER INC.,product=ROG STRIX Z890-E GAMING WIFI,' 'smbios-entry-point-type=64,x-oem-id=ALASKA,x-oem-table-id=A M I'$'\n' 'type=4,manufacturer=Intel(R) Corporation,version=Intel(R) Core(TM) Ultra 9 285K,' \
  'type=11,value=NVIDIA GeForce RTX ' "drive=system,bootindex=1,rotation_rate=1,model=SATA SSD,ver=1.0"$'\n' "drive=disk2,bus=ide.0,rotation_rate=1,model=SATA SSD,ver=1.0"$'\n' "bootindex=2,model=DVD-ROM,ver=1.0"$'\n' '!VMware V' '!serial=' \
  /edk2-x86_64-code.fd$'\n' '!secure' '!tpm' '!smm'
for pair in "M1:8 3050" "M1 Max:32 3060" "M3 Max:40 4060 Ti" "M4:10 3050" "M4 Pro:16 3060" "M4 Max:40 5060 Ti" "M5:10 3050" "M5 Pro:20 4060" "M5 Max:40 4070" "M5 Ultra:80 5070 Ti" "M4 Pro: 3050"; do
  export WVM_GPU="Apple ${pair%%:*}:${${pair#*:}%% *}"; with PC_NAMES=on; qemu "the card for $WVM_GPU" "type=11,value=NVIDIA GeForce RTX ${pair#*:* }"$'\n'; unset WVM_GPU
done
with "DISK2=$W/two.vhdx"; qemu "the names of VMware" "type=1,manufacturer=VMware,product=VMware Virtual Platform"$'\n' "drive=system,bootindex=1,rotation_rate=1"$'\n' "drive=disk2,bus=ide.0,rotation_rate=1"$'\n' bootindex=2$'\n' '!ASUS' '!NVIDIA' '!model=SATA' '!type=0,' '!x-oem'
rm -f "$W/keys" "$W/chip"; with SECURE_BOOT=on; qemu "Secure Boot" /edk2-x86_64-secure-code.fd$'\n' $'\nsmm=on\n' driver=cfi.pflash01,property=secure,value=on file=firmware/uefi-vars.fd '!tpm' '!edk2-x86_64-code'
[[ $(<"$W/keys") == $'uefi-keys\nfirmware/uefi-vars.fd\n'"$R/pc-bios/secure-boot" && ! -e $W/chip ]] && ok || no "Secure Boot: the keys" "$(<"$W/keys")"
rm -f "$W/keys"; with TPM=on; qemu "TPM" emulator,id=tpm0,chardev=tpm tpm-crb,tpmdev=tpm0 socket,id=tpm,path=/tmp/wvm-tools. /edk2-x86_64-code.fd$'\n'
[[ $(<"$W/chip") == *$'\ndir=firmware/tpm,mode=0600\n'*$'\n--terminate\n'* && -d $VM/firmware/tpm && ! -e $W/keys ]] && ok || no "TPM: its program" "$(<"$W/chip")"
touch "$W/no keys" "$W/no chip"; with SECURE_BOOT=on; fails "no keys" "Secure Boot: no room"; with TPM=on; fails "no TPM chip" "does not start. it is locked"; rm "$W/no keys" "$W/no chip"
fresh; print TPM=on > "$VM/a.wvm"; mkdir "$W/VMs/else"; ln -s "$W/VMs/else" "$VM/firmware/tpm"; go; fails "firmware/tpm is a link" "TPM: WVM cannot write"

# Linux: virtio devices, the clock in UTC, a VMware PC instead of Hyper-V. The rest is the same as for Windows.
with; a=$(<"$W/qemu"); with SYSTEM=windows; [[ $a == "$(<"$W/qemu")" ]] && ok || no "SYSTEM=windows must be the same as no SYSTEM"
qemu "Windows" base=localtime ide-hd,bus=ahci0.0,drive=system,bootindex=1,rotation_rate=1 +x2apic, hv_time e1000e, '!virtio' '!discard'
with SYSTEM=linux "DISK3=$W/two.vhdx"; qemu "Linux" base=utc virtio-blk-pci,drive=system,bootindex=1$'\n' "copy-on-read=off,discard=unmap"$'\n' virtio-net-pci,romfile=,addr=0x10,id=net,netdev=n0$'\n' \
  virtio-blk-pci,drive=disk3$'\n' "file=$W/two.vhdx,discard=unmap"$'\n' virtio-rng-pci ide-cd,id=cd,drive=cd1,bus=ahci0.1,bootindex=2 '-x2apic,model=198' vmware-svga '!hv_' '!e1000e' '!ide-hd' '!rotation_rate'
with SYSTEM=linux CLOCK=local MAC=52:54:00:AB:cd:ef PORTS=2222:22 DISK2= BOOT=cd; qemu "Linux with other settings" base=localtime addr=0x10,id=net,netdev=n0,mac=52:54:00:AB:cd:ef hostfwd=tcp:127.0.0.1:2222-:22 bootindex=0 '!disk2'
fresh; print -rl SYSTEM=linux "INSTALL_CD=$W/plain.iso" > "$VM/a.wvm"; touch "$VM/drivers/setup-answers.iso" "$VM/drivers/VMware-tools-windows.iso"; go; qemu "Linux without the CDs for Windows" id=cd1, '!id=cd2' '!id=cd0' '!drivers/'
with SYSTEM=linux NETWORK=host; qemu "Linux, host only" vmnet-host,id=n0 virtio-net-pci,romfile=,addr=0x10,id=net,netdev=n0,mac=52:54:00:
with SYSTEM=linux NETWORK=off; qemu "Linux without a network" $'\n-nic\nnone\n' '!virtio-net'

# The file: which one, and its lines
with 'PATH=/nowhere' 'names=x' 'VM=/' 'BIN=/usr/bin/false' 'IFS=8' RAM_MB=4096; qemu "other names in the file" $'\n-m\n4096\n'; [[ $(<"$W/path") == "$PATH" ]] && ok || no "PATH came from the file"
with CPU=1 CPU=3 '#CPU=4' 'xCPU=6' 'CPU =2 # two'; qemu "the last line wins" $'\n-smp\n2,'
fresh; printf 'RAM_MB=4096\r\nSCREEN="1280x800"\r\nCPU=3' > "$VM/a.wvm"; go; qemu "a file from Windows, last line without an end" $'\n-m\n4096\n' xres=1280, $'\n-smp\n3,'
fresh; mkdir "$VM/config"; print CPU=1 > "$VM/config/settings.conf"; go; qemu "config/settings.conf" $'\n-smp\n1,'
print CPU=2 > "$VM/z.wvm"; go; qemu "a .wvm with another name" $'\n-smp\n2,'; print CPU=3 > "$VM/${VM:t}.wvm"; go; qemu "NAME.wvm" $'\n-smp\n3,'

# 3. The sockets. The fake QEMU listens on them until "listen" is deleted, or until it is killed.
running() { # NAME FOLDER_OF_THE_SOCKETS(pattern) : starts the VM, tries its socket through cache/vm.qmp, starts it again, ends it
  local pid p folder i fd; rm -f "$W/listening" "$W/qemu"; touch "$W/listen"; "$R/bin/start-vm" "$VM" > "$W/first" 2>&1 & pid=$!
  until_there "$W/listening" || { no "$1: did not start" "$(<"$W/first")"; kill -9 $pid; return }
  p=$(grep -A1 -x -e -qmp "$W/qemu" | tail -1); folder=${${${p#unix:}%%,*}:h}
  [[ $folder == ${~2} ]] && ok || no "$1: the sockets are in $folder"
  [[ $folder != /* || $(stat -f %Lp $folder) == 700 ]] && ok || no "$1: others can open $folder"
  (cd "$VM/cache" && zsocket vm.qmp && zsocket vm.sock) 2>/dev/null && ok || no "$1: no way to the socket through cache/vm.qmp"
  sleep .2 # the fake QEMU has room for one waiting client
  mv "$W/qemu" "$W/qemu.first"; "$R/bin/start-vm" "$VM" > "$W/out" 2>&1; rc=$? out=$(<"$W/out"); fails "$1: a second start" "running already"; sleep .2
  (cd "$VM/cache" && zsocket vm.qmp) 2>/dev/null && ok || no "$1: the second start took the socket away"
  if [[ $3 == crash ]]; then kill -9 $pid; rm -f "$W/listen"; else rm -f "$W/listen"; fi; wait $pid 2>/dev/null
  for i in {1..40}; do [[ $folder != /* || ! -e $folder ]] && break; sleep .05; done
  [[ $folder != /* || ! -e $folder ]] && ok || no "$1: $folder is still there"
}
before=(/private/tmp/wvm-tools.*(N))
with; running "sockets" cache; running "sockets after a crash" cache crash; go; (( rc == 0 )) && ok || no "a start after a crash" "$out"
fresh; touch "$VM/a.wvm"; mkdir "$VM/cache"; zsocket -l "$W/foreign.sock"; listener=$REPLY; ln -s "$W/foreign.sock" "$VM/cache/vm.sock"; ln -s "$W/foreign.sock" "$VM/cache/vm.qmp"; go
(( rc == 0 )) && [[ -e $W/qemu && ! -L $VM/cache/vm.sock && ! -L $VM/cache/vm.qmp && -S $W/foreign.sock ]] && ok || no "links to the socket of another program" "$out"; exec {listener}>&-
mkdir "$W/exfat"
if hdiutil create -quiet -size 20m -fs ExFAT -volname WVMTEST "$W/exfat.dmg" && hdiutil attach -quiet -nobrowse -mountpoint "$W/exfat" "$W/exfat.dmg"; then
  VM="$W/exfat/Win 11"; fresh; print SHARED_FOLDER= > "$VM/Win 11.wvm"
  zsocket -l "$W/exfat/try" 2>/dev/null && print "note: this macOS has sockets on ExFAT"
  running "ExFAT" "/tmp/wvm-tools.*"; running "ExFAT after a crash" "/tmp/wvm-tools.*" crash; running "ExFAT, third start" "/tmp/wvm-tools.*"
  VM=$one
else no "cannot make an ExFAT image for the test"; fi
# Another VM, or this test in another window, may make and remove such folders meanwhile: what is left is a folder that stays and has no VM.
for i in {1..60}; do
  after=(/private/tmp/wvm-tools.*(N)); left=()
  for f in ${after:|before}; do zsocket "$f/vm.sock" 2>/dev/null && exec {REPLY}>&- || left+=($f); done
  [[ -z $left ]] && break; sleep .1
done
[[ -z $left ]] && ok || no "folders left in /tmp" "$left"

# 4. The same values as WVMKit
if [[ -f $swift ]] && command -v swiftc > /dev/null; then
  cat > "$W/main.swift" <<'S'
import Foundation
// read FOLDER NAME... : writes 400 files with random lines, and next to each what Settings reads from it. Without names: prints those that WVMKit has.
let folder = CommandLine.arguments[1], names = Array(CommandLine.arguments[2...])
if names.isEmpty { print(SettingKey.all.map(\.name).joined(separator: "\n")); exit(0) }
var seed: UInt64 = 20261222
func pick(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
let parts = ["\"", "\"", "'", " ", "\t", "#", "=", "$HOME/", "$HOME", "~/", "$(id)", "`id`", "\\", "\\n", "\\\"", ";", ",", "*", "[a-z]", "?", "/a b/c", "x", "42", "oʻzbek", "ў", "и\u{306}", "\u{a0}", "\u{2028}", "\u{3000}", "\u{85}", "\r", "%", "!", "{1..3}", "😀"]
func text() -> String { (0..<pick(6)).map { _ in parts[pick(parts.count)] }.joined() }
for n in 0..<400 {
    var file = ""
    for _ in 0..<12 {
        let name = pick(12) == 0 ? ["PATH", "cpu", "C-U", "", "X_9"][pick(5)] : names[pick(names.count)]
        let before = ["", "", "", "", " ", "\t", "#", "\u{a0}"][pick(8)], after = ["", "", "", "", " "][pick(5)], end = ["\n", "\n", "\n", "\r\n"][pick(4)]
        file += before + name + after + (pick(20) == 0 ? "" : "=") + ["", "\"", "'"][pick(3)] + text() + end
    }
    if pick(3) == 0 { file.removeLast() }
    try! file.write(toFile: "\(folder)/\(n).in", atomically: false, encoding: .utf8)
    let settings = Settings(text: try! String(contentsOfFile: "\(folder)/\(n).in", encoding: .utf8))
    try! names.map { "\($0)=\(settings.path($0) ?? "(none)")\n" }.joined().write(toFile: "\(folder)/\(n).swift", atomically: false, encoding: .utf8)
}
S
  mkdir "$W/fuzz"
  if swiftc -swift-version 5 -o "$W/read" "$swift" "$W/main.swift" 2> "$W/swift.log"; then
    # The part of start-vm that reads. "(none)" is a setting that is not in the file.
    { print 'emulate -R zsh -o extended_glob; LC_CTYPE=UTF-8'; sed -n '/^names=/,/)$/p' "$start"; print 'for f in $1/*.in; do for k in $names; do typeset "$k=(none)"; done; file=$f'
      sed -n '/^space=/,/^done < /p' "$start"; print 'for k in $names; do print -r -- "$k=${(P)k}"; done > ${f:r}.zsh; done' } > "$W/reader"
    names=($(zsh -fc "$(sed -n '/^names=/,/)$/p' "$start"); print \$names"))
    "$W/read" "$W/fuzz" $names; env -i HOME="$HOME" PATH="$PATH" /bin/zsh -f "$W/reader" "$W/fuzz"
    differ=0; for f in "$W"/fuzz/*.in; do
      cmp -s "${f:r}.swift" "${f:r}.zsh" && ok || { no "start-vm and WVMKit read ${f:t} differently" "$(diff "${f:r}.swift" "${f:r}.zsh" | head -4 | cat -v)"; (( ++differ > 4 )) && break }
    done
    known=($("$W/read" "$W/fuzz")); known=(${known:#NOTES}) # start-vm does not need the notes
    a=(${names:|known}) b=(${known:|names}); [[ -z $a$b ]] && ok || no "settings that only one of them knows" "start-vm: $a  WVMKit: $b"
  else no "Settings.swift does not compile by itself" "$(grep -m3 error "$W/swift.log")"; fi
else print "skipped: the comparison with WVMKit (no Swift compiler or no $swift)"; fi

print "start-vm: $good checks passed, $bad failed"; (( bad == 0 )); exit
