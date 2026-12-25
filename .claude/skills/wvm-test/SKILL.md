---
name: wvm-test
description: Test a WVM build, with the engine test suite and in a throw-away copy of a Windows VM. Use after changing src/, before installing a build, or to measure speed.
---

# Test WVM

1. **Engine and `wvm`:** `./make.sh test` (`./make.sh test wvm` for `src/wvm` alone, about two minutes; `WVM_TEST_RUNTIME=$PWD/.build/stage` in front adds the tests with a real QEMU).
   After changes in `src/app/start-vm`: `tools/test-start-vm.sh`. After changes in `src/qemu/block/vhdx*`: `tools/test-vhdx.py`. Before a release: `tools/test-app.sh`, which runs the app without Homebrew and this project. The engine: multi-core tests with 3, 6 and 8 CPUs, the test kernel, and results compared with Rosetta.
   After changes in `target/i386/tcg/system/hvdbt.c`, `cputlb.c` or the flushes in `Monitor/`: `tools/test-page-tables.sh` (ten seconds; part of `./make.sh test`).
   After changes in `Monitor/`, page tables, locking or the translator run `./make.sh test full` as well (several minutes).
   After changes in the trackpad code of `src/qemu/ui/cocoa.m`: `tools/test-scroll.sh` (seconds, no VM).
   Multi-core faults are races: run `./make.sh test smp` three times before believing a pass.
2. **Windows, in a copy:**
   - `tools/test-vm.sh create "<VM folder>"` once. Windows in the real VM must be shut down.
   - `tools/test-vm.sh start 6`, then `tools/test-vm.sh shot .build/test-vm/screen.png` and look at the picture.
   - `tools/test-vm.sh run FILE.ps1` runs a PowerShell script in it; `Send "text"` in the script brings text back.
   - Before an install after changes in `Monitor/`: `WVM_TEST_ARGS="90" tools/test-vm.sh run tools/test-vm/churn.ps1 5700`, many short programs for 90 minutes. The faults of
     23 December came after 23 and 76 minutes of work, and builds alone (`stress.ps1`) never showed them.
   - Also before such an install: `WVM_TEST_ARGS=10 tools/test-vm.sh run tools/test-vm/move-pages.ps1 700`. It makes Windows move thousands of kernel stack pages
     in use; the fault behind the blue screens of 23 December shows in it within a minute.
   - After changes in `src/qemu/hw/display` or `src/dxvk`: `tools/test-vm.sh run tools/test-vm/present.ps1 60` must say `wrong 0`, `card.ps1 60` in the same way `wrong names 0`, and the picture hashes of
     `tools/test-vm.sh run tools/test-vm/gpu.ps1 400` must be those of the build before. After changes in `src/dxvk` first
     `tools/test-dxvk.sh` (seconds, no VM), then `features.ps1 110` in the copy: no `REMOVED`, `FAILED` or `NEITHER`, and `WRONG` and `MISSING` only for the
     limits in the README. `webgl.ps1 110` and then `tools/test-vm/webgl.py` do the same for Chrome and Firefox. `DXVK_TEST_GPU_ERROR="lose 1200 2500"` in
     front of `start` loses the GPU again and again: the desktop must stay whole, and `features.ps1` afterwards must say the same as before. `hang.ps1 50` hangs the real GPU for a moment and must end with `after: wrong 0`; never while another VM runs. `WVM_TEST_ZC=1` in front of `start` makes the copy present its
     frames as a VM with a window does; `VMVGA_TRACE_FILE=FILE` writes the commands of the graphics card to the log while FILE exists.
   - `WVM_HOME=.build/test-vm .build/stage/bin/wvm status` and the other `wvm` commands work on the copy as well.
   - `tools/test-vm.sh stop` when done.
3. **Linux, in a new VM:** `tools/test-linux.sh DEBIAN_OR_UBUNTU_SERVER.iso` installs it without questions, checks CPUs, disk, network, shared folder
   and shutdown, and prints `Linux: all passed`. About 20 minutes and the internet. Twice after changes in the engine: a fault may come only in one of two runs.
4. **Speed:** `tools/test-vm.sh builds 6` counts parallel C++ builds in 60 seconds. One run varies by about 10 %, more when the
   Mac is busy or on battery. Compare the old and the new build in turns, at least three runs each, with nothing else running.

`tests/guest/avx-state-test.c` checks that a thread never sees another thread's AVX registers. Build it for x86-64 Linux and run
it as init in a small VM.

Never test on the real VM first, and never write to a base image.
