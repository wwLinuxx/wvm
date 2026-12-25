#!/bin/zsh
# test-engine.sh [quick|full|smp] : the engine's own tests.
#   quick  one, three, six and eight virtual CPUs through the test kernel, plus integer, x87, SSE and AVX comparisons
#   smp    only the multi-core tests, and hot loops while another CPU takes their pages away
#   full   quick, then Tests/run-all.sh (several minutes)
set -uo pipefail
root=${0:A:h:h}; pkg=${WVM_BUILD:-$root/.build}/engine/Package; mode=${1:-quick}
zsh "$root/tools/build-engine.sh" --with-tests > "$pkg/../test-build.log" 2>&1 || { tail -20 "$pkg/../test-build.log"; exit 1 }
run=$pkg/.build/release/engine-run; img=$pkg/.build/images; log=$pkg/../test-logs; mkdir -p "$log"; fail=0
smp() { # VCPUS SHARE : SHARE=1 runs with code shared between address spaces, as in Windows
  local t=$log/smp-$1-$2; local -a e=(ENGINE_ALARM=90); [[ $2 == 1 ]] && e+=(ENGINE_SHARE=1)
  if env $e "$run" --smp $1 "$img/smp" > "$t" 2>&1 && ! grep -q FAIL "$t"; then echo "pass  $1 CPUs, sharing $2 ($(grep -c '^PASS' "$t") tests)"
  else echo "FAIL  $1 CPUs, sharing $2: $(tail -1 "$t")"; fail=1; fi
}
for c in "3 0" "6 0" "6 1" "8 1"; do smp ${=c}; done
[[ $mode == smp ]] && { python3 "$pkg/Tests/test-hot-loops.py" "$run" "$img/hot" || fail=1 }
if [[ $mode != smp ]]; then
  if ENGINE_ALARM=60 "$run" --kernel "$img/kernel" > "$log/kernel" 2>&1; then echo "pass  test kernel"; else echo "FAIL  test kernel"; fail=1; fi
  same() { # IMAGE : one CPU each, so these run side by side
    local a=$(arch -x86_64 "$img/flatrun" "$img/$1" 2>&1 | grep -v '^time') b=$("$run" "$img/$1" 2>&1 | grep -v '^time')
    if [[ -n $a && $a == $b ]]; then echo "pass  $1, same as Rosetta"; else echo "FAIL  $1"; fi > "$log/$1"
  }
  images=(t_sanity t_smc t_rep t_x87 t_x87_loads t_rem t_corpus_O0 t_corpus_O2 t_corpus_ssse3 fuzz vex)
  for t in $images; do same $t & done; wait
  # 32-bit systems get their x87 code from the translator instead of the monitor.
  if [[ $(VAG_X87_MODE=fast "$run" "$img/t_rem" 2>&1) == $(arch -x86_64 "$img/flatrun" "$img/t_rem" 2>&1) ]]; then echo "pass  t_rem, translated"; else echo "FAIL  t_rem, translated"; fail=1; fi
  for t in $images; do cat "$log/$t"; grep -q '^pass' "$log/$t" || fail=1; done
fi
[[ $mode == full ]] && { zsh "$pkg/Tests/run-all.sh" 2>&1 | tee "$log/run-all" | grep -E '^(pass|FAIL)|FAIL'; grep -q FAIL "$log/run-all" && fail=1 }
(( fail )) && { echo "engine tests: FAILED (logs: $log)"; exit 1 } || echo "engine tests: all passed"
