# Checks a Linux from the inside. Runs as root with sh; test-linux.sh puts CPUS, HOST_TIME and WEB in front.
ok() { echo "ok      $*"; }
no() { echo "FAILED  $*"; }
. /etc/os-release; echo "$PRETTY_NAME, kernel $(uname -r), $(systemd-detect-virt), clock $(cat /sys/devices/system/clocksource/clocksource0/current_clocksource), started in $(systemd-analyze 2>/dev/null | sed -n 's/.*= //p')"
cd "$(mktemp -d)" || exit

[ "$(nproc)" = "$CPUS" ] && ok "$CPUS processors" || no "$(nproc) processors, not $CPUS"

off=$(( $(date +%s) - HOST_TIME )); [ $off -ge -2 ] && [ $off -le 9 ] && ok "clock" || no "the clock is $off s off"
off=$(( $(cat /sys/class/rtc/rtc0/since_epoch) - $(date +%s) )); [ $off -ge -2 ] && [ $off -le 2 ] && ok "clock of the PC in UTC" || no "the clock of the PC is $off s off UTC"

# The same encrypted 256 MB on every processor at once; the sum is the one that a real PC gets.
i=0; while [ $i -lt "$CPUS" ]; do head -c 256M /dev/zero | openssl enc -aes-256-ctr -K 00010203 -iv 0405 2>/dev/null | sha256sum > sum$i & i=$((i + 1)); done; wait
[ "$(cat sum* | sort -u)" = "b4697250cdebfd4b876a353bf03e213cd3a092574ae06298f51122470029a02d  -" ] && ok "AES and SHA on all processors" || no "AES or SHA: $(cat sum* | sort | uniq -c)"

head -c 512M /dev/urandom > data; sum=$(sha256sum < data); sync; echo 3 > /proc/sys/vm/drop_caches
[ "$(sha256sum < data)" = "$sum" ] && ok "disk" || no "the disk gave other data back"
rm data; sync
if [ "$(findmnt -n -o FSTYPE /)" != overlay ]; then trimmed=$(fstrim -v / 2>&1) && ok "TRIM: $trimmed" || no "TRIM: $trimmed"; fi # a live system has no disk

if command -v curl > /dev/null; then curl -sf http://10.0.2.2:$WEB/key.pub | grep -q ssh-ed25519 && ok "network" || no "network"; fi

if command -v vmware-hgfsclient > /dev/null; then
  pidof vmtoolsd > /dev/null && ok "open-vm-tools runs" || no "open-vm-tools does not run"
  mkdir share; vmhgfs-fuse .host:/ share && echo "from Linux" > share/Shared/linux.txt && [ "$(cat share/Shared/mac.txt)" = "from the Mac" ] && ok "shared folder" || no "shared folder"
  umount share
fi

echo "Kernel messages:"; dmesg -l emerg,alert,crit,err,warn
dmesg | grep -E 'BUG:|WARNING:|Oops|general protection|segfault|trap |soft lockup|rcu.*stall|hung task|I/O error|unstable|call trace' > bad; [ -s bad ] && no "the kernel complains: $(head -3 bad)" || ok "kernel log"
echo done
