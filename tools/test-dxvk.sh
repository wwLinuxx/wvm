#!/bin/zsh
# test-dxvk.sh [WORD] : runs the Direct3D work of tools/test-vm/features.cpp on the Mac, without a VM, against DXVK and MoltenVK of
# the last build, and compares it with what WARP gave in Windows. WORD: only the kinds with that word in the name.
# test-dxvk.sh save   : gets the shaders and the results of WARP from the running test copy (once, and after changes in features.cpp).
set -e
root=${0:A:h:h}; T=$root/.build/test-dxvk; R=${WVM_BUILD:-$root/.build}/stage; mkdir -p "$T"; cd "$T"
if [[ ${1:-} == save ]]; then
  find "$root/.build/test-vm/results" -name 'reference-*' -delete 2>/dev/null || true
  WVM_TEST_ARGS=save "$root/tools/test-vm.sh" run "$root/tools/test-vm/features.ps1" 170 | tail -1
  f=$(find "$root/.build/test-vm/results" -name 'reference-*' | head -1); [[ -n $f ]] || { print -u2 "nothing came"; exit 1 }; mv "$f" features.dat; ls -lh features.dat; exit
fi
[[ -s features.dat ]] || { print -u2 "first: tools/test-vm.sh start, then tools/test-dxvk.sh save"; exit 1 }
I=$root/src/dxvk/include/native
[[ features -nt $root/tools/test-vm/features.cpp && features -nt $root/tools/test-dxvk/native.h ]] || clang++ -std=c++20 -O1 -w -I"$root/tools/test-dxvk" -I"$root/src/wsishim" -I$I/windows -I$I/directx "$root/tools/test-vm/features.cpp" -o features
# The same settings as in start-vm.
env $(sed -nE 's/^export (DXVK_[A-Z_]*=[^"$]*)$/\1/p' "$root/src/app/start-vm") DYLD_LIBRARY_PATH=$R/lib VK_DRIVER_FILES=$R/vulkan/MoltenVK_icd.json VK_ICD_FILENAMES=$R/vulkan/MoltenVK_icd.json \
  DXVK_WSI_DRIVER=SDL2 DXVK_LOG_PATH=none DXVK_LOG_LEVEL=${DXVK_LOG_LEVEL:-warn} ./features "$@" 2> now.txt || { tail -3 now.txt; exit 1 }
