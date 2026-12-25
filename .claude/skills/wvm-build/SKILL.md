---
name: wvm-build
description: Build WVM (the x86 engine, QEMU, DXVK, the app) from source into .build/WVM.app, or make the DMG for other people. Use when asked to build, rebuild, compile or release WVM, or after changing anything in src/.
---

# Build WVM

All output goes to `.build/`; never build inside `src/`.

| Changed | Run |
|---|---|
| `src/engine` | `./make.sh qemu && ./make.sh app` (the engine is linked into QEMU) |
| `src/qemu`, `src/shared` | `./make.sh qemu && ./make.sh app` |
| `src/dxvk`, `src/wsishim` | `./make.sh dxvk && ./make.sh app` |
| `src/vmtools` | `./make.sh vmtools && ./make.sh app` |
| `src/wvm` | `./make.sh wvm && ./make.sh app` |
| `src/app` | `./make.sh app` (after `src/app/icon`: `tools/make-icon.sh` first) |
| a release | `./make.sh dmg` |
| nothing built yet | `./make.sh` (the first build takes several minutes) |

- `Disabling PIE`, setuptools and DXVK warnings are normal. Look for `error:` and `FAILED`.
- After a macOS, Xcode or Homebrew update that breaks the configure step, delete `.build/qemu` or `.build/dxvk` and build again.
- Changing the ARM code the translator writes (`emit_*.c`, `translate.c`, `tier2.c`) makes old translation caches wrong:
  raise `AOT_EMITTER_EPOCH` in `src/engine/Sources/CEngine/aot_cache.h`.
- Texts of `wvm` that people read (help, errors, the app, settings.conf) go through the skill `unslop:unslop`, docs register.
- Nothing in the app may come from Homebrew at run time: `tools/bundle-libs.py` copies the libraries and stops when a path still
  points outside. A new library in QEMU makes the app larger and needs a licence that fits GPL 2; OpenSSL 3 and later does not (swtpm has it, as a program of its own that QEMU only talks to).
- The app goes to other people: no personal paths, names or settings in `src/app`. Sign ad hoc or with a Developer ID; an
  "Apple Development" certificate would put the developer's email address into the app.
- A build is not finished until the tests of the skill `wvm-test` pass.
