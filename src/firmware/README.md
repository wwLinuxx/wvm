# UEFI firmware

`edk2-x86_64-code.fd.bz2` is EDK II edk2-stable202608 as QEMU builds it (no Secure Boot), a copy of the file in `src/qemu/pc-bios`.

It is pinned here because every VM keeps its boot settings in a `uefi-vars.fd` that the firmware must be able to read. After a
change, start a Windows VM that was installed before several times, and a VM without a system. The size of the unpacked file and of
the variable store must stay the same.

SHA-256 of the unpacked file: `3c50ff1f61152d1d859c091714b2eb491fcaba53aefdb6449714de12cc31dfae`

Until December 2026 WVM had edk2-stable202408 from Homebrew's QEMU. The newer one was taken for one thing: without a system to start,
the old one opened the UEFI shell, the new one says so and offers its boot menu. The shell is in that menu ("EFI Internal Shell").

The build changes the logo and two texts (`tools/firmware-logo.py`): the logo is on the screen when a VM starts, and Windows keeps it
while it loads. Nothing else in the firmware changes.

## Secure Boot

`edk2-x86_64-secure-code.fd.bz2` is the same version with Secure Boot and SMM, also a copy from `src/qemu/pc-bios`. A VM with `SECURE_BOOT=on` starts with it. Both files
read the same `uefi-vars.fd`, so the setting can go on and off. SHA-256 of the unpacked file: `1e2520561f1b75208f62241c2ba3f7fb79dde151d21e02bdcfec6c1ac66c845f`

`secure-boot/` has the certificates that `wvm` writes into `uefi-vars.fd` (`src/wvm/Sources/WVMKit/SecureBoot.swift`). All but one are Microsoft's, from
`https://www.microsoft.com/pkiops/certs/` on 2026-12-25:

| File | Certificate | SHA-1 | For |
|---|---|---|---|
| `windows-2011.crt` | Microsoft Windows Production PCA 2011 | 580a6f4cc4e4b669b9ebdc1b2b3e087b80d0678d | Windows |
| `windows-2023.crt` | Windows UEFI CA 2023 | 45a0fa32604773c82433c3b7d59e7466b3ac0c67 | Windows |
| `uefi-2011.crt` | Microsoft Corporation UEFI CA 2011 | 46def63b5ce61cf8ba0de2e6639c1019d0ed14f3 | Linux and others |
| `uefi-2023.crt` | Microsoft UEFI CA 2023 | b5eeb4a6706048073f0ed296e7f580a790b59eaa | Linux and others |
| `option-rom-2023.crt` | Microsoft Option ROM UEFI CA 2023 | 3fb39e2b8bd183bf9e4594e72183ca60afcd4277 | firmware of cards |
| `kek-2011.crt` | Microsoft Corporation KEK CA 2011 | 31590bfd89c9d74ed087dfac66334b3931254b30 | updates of the lists |
| `kek-2023.crt` | Microsoft Corporation KEK 2K CA 2023 | 459ab6fb5e284d272d5e3e6abc8ed663829d632b | updates of the lists |
| `platform.crt` | WVM Platform Key | made for WVM | the PC itself |

Those of 2011 ended in 2026. The firmware does not look at the date, and Windows and Linux signed before that still need them. The private key of `platform.crt` was
never written down, so nobody can sign a change of the keys; the menu of the firmware can still remove them.

Licence: `src/qemu/pc-bios/edk2-licenses.txt`
