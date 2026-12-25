#!/bin/zsh
# WVM build. Everything it makes goes to .build/; the sources are never written to.
#
#   ./make.sh            everything below down to "app"; dxvk only if it is missing
#   ./make.sh engine     the x86 -> ARM engine as a library
#   ./make.sh qemu       QEMU with the engine linked in (builds the engine first)
#   ./make.sh dxvk       DirectX -> Vulkan libraries, window shim, MoltenVK
#   ./make.sh vmtools    the helper for clipboard, shared folder, screen size and clock
#   ./make.sh wvm        the wvm command and the program of WVM.app
#   ./make.sh stage      collect the finished runtime in .build/stage
#   ./make.sh app        .build/WVM.app: the runtime and the program in one app that needs nothing else on the Mac
#   ./make.sh dmg        .build/WindowsVirtualMachine.dmg to give to others
#   ./make.sh source     .build/WindowsVirtualMachine-source.tar.xz, the source code as one file
#   ./make.sh test       tests of the engine and of wvm (quick; "test full" runs all of them, "test wvm" only the second)
#   ./make.sh clean      delete .build
set -euo pipefail
root=${0:A:h}
export WVM_ROOT=$root WVM_BUILD=${WVM_BUILD:-$root/.build}
mkdir -p "$WVM_BUILD"

step() { print -P "%B== $1%b"; }
engine() { step engine; zsh "$root/tools/build-engine.sh"; }
qemu()   { step qemu;   zsh "$root/tools/build-qemu.sh"; }
dxvk()   { step dxvk;   zsh "$root/tools/build-dxvk.sh"; }
vmtools() { step vmtools; zsh "$root/tools/build-vmtools.sh"; }
wvm()    { step wvm;    for p in wvm WVMApp; do swift build -c release --product $p --package-path "$root/src/wvm" --scratch-path "$WVM_BUILD/wvm" -Xswiftc -file-prefix-map -Xswiftc "$root/=" ; done; }
test_wvm() { step "test wvm"; swift test --parallel --num-workers 4 --package-path "$root/src/wvm" --scratch-path "$WVM_BUILD/wvm"; }
stage()  { step stage;  zsh "$root/tools/stage.sh"; }
app()    { step app;    zsh "$root/tools/app.sh"; }
dmg()    { step dmg;    zsh "$root/tools/dmg.sh"; }

case "${1:-all}" in
  all)    engine; qemu; vmtools; wvm; [[ -f $WVM_BUILD/dxvk/out/libdxvk_d3d11.0.dylib ]] || dxvk; stage; app ;;
  engine) engine ;;
  qemu)   engine; qemu ;;
  dxvk)   dxvk ;;
  vmtools) vmtools ;;
  wvm)    wvm ;;
  stage)  stage ;;
  app)    stage; app ;;
  dmg)    stage; app; dmg ;;
  source) step source; zsh "$root/tools/source.sh" ;;
  test)   shift; test_wvm; [[ ${1:-} == wvm ]] || { bad=0; zsh "$root/tools/test-page-tables.sh" || bad=1; zsh "$root/tools/test-engine.sh" "$@" || bad=1; exit $bad } ;;
  clean)  rm -rf -- "$root/.build" ;;
  *)      sed -n '2,16s/^# \{0,1\}//p' "$0"; exit 64 ;;
esac
