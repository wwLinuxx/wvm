#!/bin/zsh
# test-page-tables.sh [QEMU] : do the engine and TCG agree on the page tables while several virtual CPUs change them?
# Starts tools/test-page-tables/{kernel,spaces,tables}.c side by side, on the QEMU in .build/qemu if none is given: with the engine, and once on TCG alone.
set -uo pipefail
root=${0:A:h:h}; src=$root/tools/test-page-tables; out=${WVM_BUILD:-$root/.build}/test-page-tables; qemu=${1:-${WVM_BUILD:-$root/.build}/qemu/qemu-system-x86_64}; fail=0; limit=60
[[ -x $qemu ]] || { echo "skip  page tables on TCG and in the engine: no QEMU yet (./make.sh qemu)"; exit 0 }
mkdir -p "$out"
for k in kernel spaces tables; do
  clang -target x86_64-unknown-none-elf -mcmodel=kernel -O2 -Wall -Werror -ffreestanding -fno-stack-protector -fno-pic -mno-red-zone -mno-sse \
    -fno-asynchronous-unwind-tables -DSECS=30 -c "$src/$k.c" -o "$out/$k.o" && python3 -I "$src/link.py" "$out/$k.o" "$out/$k" > /dev/null || { echo "FAIL  page tables: the test kernel $k does not build"; exit 1 }
done
run() { # KERNEL ENGINE CPUS
  local log=$out/log-$1-$2-$3 p
  LC_HVDBT=$2 LC_HVDBT_FAST_FLAGS=1 LC_HVDBT_FEX=0 ENGINE_TRACE=0 "$qemu" -L "$root/src/qemu/pc-bios" -M q35 \
    -accel tcg,thread=multi -cpu Westmere,hv_relaxed,hv_time,hv_vapic,hv_synic,hv_tlbflush -smp $3 -m 512 -display none -nodefaults -no-reboot -debugcon file:"$log" \
    -device isa-debug-exit,iobase=0xf4,iosize=4 -kernel "$out/$1" > /dev/null 2> "$log.errors" & p=$!
  # A QEMU whose virtual CPUs wait for each other for ever listens to no gentler signal.
  for (( i = 0; i < limit * 5; i++ )); do sleep 0.2; kill -0 $p 2>/dev/null || return 0; done; kill -9 $p 2>/dev/null
}
runs=("kernel 0 3" "kernel 1 3" "kernel 1 6" "spaces 1 3" "spaces 1 6" "tables 0 3" "tables 1 3" "tables 1 6")
for r in $runs; do rm -f "$out/log-${r// /-}"; done
for r in $runs; do run ${=r} & done; wait
for r in $runs; do
  w=(${=r}); log=$out/log-${r// /-}; name="page tables, $w[1], $w[3] CPUs, $([[ $w[2] == 1 ]] && echo "engine and TCG" || echo "TCG alone")"
  if grep -q '^done' "$log" && grep -q '^PASS' "$log" && ! grep -qE 'FAIL|WRONG' "$log"; then echo "pass  $name ($(grep -c '^PASS' "$log") tests)"
  else echo "FAIL  $name: $(grep -E 'FAIL|WRONG' "$log" | head -3 | cut -c1-200 | tr '\n' ' ')$(grep -q '^done' "$log" || echo "it did not finish in $limit s ")(log: $log)"; fail=1; fi
done
exit $fail
