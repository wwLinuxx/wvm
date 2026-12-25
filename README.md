# WVM

A Mac app that runs ordinary **Windows and Linux for Intel and AMD PCs (amd64)** on Apple Silicon, with 3D acceleration in Windows. It
began as a way to develop a Win32 and WebView2 program on a Mac in the same x64 Windows it ships on, without an ARM edition of Windows.

WVM is a patched QEMU with an x86-64 → ARM64 translator that runs inside Apple's Hypervisor framework, and DirectX 9/11 translated to
Metal. It is based on ChimeraVM, QEMU and DXVK; see [docs/UPSTREAM.md](docs/UPSTREAM.md) for versions and for what was changed.

## Install and use

`WindowsVirtualMachine.dmg` holds everything WVM needs; no Homebrew, Xcode or other downloads. The Mac needs Apple Silicon and
macOS 27.

1. Open the DMG and drag **WVM** to **Applications**.
2. Open WVM and click **New VM**, or drop a file on the window. The dialog asks for the name, the folder of the VM, and one of these:
   - a disk that has Windows or Linux already (`.vhd`, `.vhdx`, `.vmdk`, `.vdi`, `.qcow2`): WVM reads it and never changes it, or
     copies it into the VM as a file of its own;
   - an ISO in the CD drive and a new, empty disk. A Windows CD asks for a key press before it starts. *Devices > Insert CD* changes the
     ISO at any time, also while the VM runs.

   *System* says whether the VM is for Windows or Linux. WVM sees it in the name of the file (`debian-13.2.0-amd64-netinst.iso`), and
   you can change it. A VM for Linux gets 4 GB of memory, 4 cores, a disk of 64 GB and a clock in UTC.
3. **Windows:** give WVM the ISO of VMware Tools as well
   (free, [packages.vmware.com](https://packages.vmware.com/tools/releases/latest/windows/)), open the CD drive in Windows and start
   `setup64.exe`. It has the drivers for graphics, copy and paste and the shared folder.

   **Linux:** it has the tools in its own packages: `sudo apt install open-vm-tools-desktop` in Debian and Ubuntu,
   `sudo dnf install open-vm-tools-desktop` in Fedora and Rocky Linux. A server without a desktop does not need them.

WVM contains neither Windows nor VMware Tools. Windows needs a licence of its own.

**The first time on another Mac.** The DMG from `./make.sh dmg` is not signed with a paid Apple developer account, so macOS says that
it cannot check WVM. The person opens System Settings > Privacy & Security and clicks *Open Anyway*, once. To get rid of that
question, see [Give it to others](#give-it-to-others).

## Build

```bash
brew install meson ninja pkgconf python glslang glib pixman libslirp libpng jpeg-turbo snappy lzo zstd dtc molten-vk vulkan-loader sdl2-compat swtpm
```

```bash
./make.sh
```

```bash
./make.sh test
```

This needs Xcode with command line tools (last built with Xcode 27.2 on an M4 Pro). All output goes to `.build/`.

| Command | Result |
|---|---|
| `./make.sh` | everything, up to `.build/WVM.app`; DXVK only if it is missing |
| `./make.sh engine` / `qemu` / `dxvk` / `vmtools` / `wvm` | one part; `qemu` builds the engine first, because it is linked in; `wvm` is the command and the app's own program |
| `./make.sh stage` | the runtime in `.build/stage`, with its libraries |
| `./make.sh app` | the runtime and `.build/WVM.app` |
| `./make.sh dmg` | the app and `.build/WindowsVirtualMachine.dmg` |
| `./make.sh source` | the source code as one file, `.build/WindowsVirtualMachine-source.tar.xz` |
| `./make.sh test [quick\|smp\|full\|wvm]` | tests of `wvm` and the engine: a few minutes, multi-core only, everything, or only `wvm` |
| `./make.sh clean` | deletes `.build` |

A full build takes several minutes, a rebuild after a change to the engine about half a minute. `WVM_JOBS` sets the number of
parallel jobs, `WVM_BUILD` another output folder.

### Give it to others

- **Source code:** WVM contains QEMU (GPL 2). Whoever gets the DMG from you has a right to the source code: pass it on, publish it, or offer it in
  writing. `./make.sh source` writes it into one file.
- **Without the question from macOS:** an Apple Developer account (paid, yearly) gives a *Developer ID Application* certificate. Save
  the login for Apple's check once with `xcrun notarytool store-credentials wvm`, then:

```bash
WVM_SIGN="Developer ID Application: NAME (TEAM)" WVM_NOTARY=wvm ./make.sh dmg
```

## Layout

| Path | Contents |
|---|---|
| `src/engine` | the translator: `Monitor/` (page tables, faults, runs in the VM at EL1), `Sources/CEngine` (decoder, code generation), `Sources/Engine` (Hypervisor framework), `Tests/` |
| `src/qemu` | QEMU: devices, the VMware SVGA graphics card, the Mac window (`ui/cocoa.m`), the engine's connection (`target/i386/tcg/system/hvdbt.c`) |
| `src/dxvk`, `src/wsishim` | DirectX 9/11 on Vulkan, and the small layer that connects it to QEMU |
| `src/vmtools` | the Mac side of VMware Tools (`wvm-tools`): clipboard, shared folder, screen size, clock |
| `src/wvm` | Swift: `WVMApp` (the app), `wvm` (the command) and `WVMKit`, which both use |
| `src/shared` | headers used by more than one module |
| `src/firmware` | the UEFI firmware, pinned |
| `src/app` | `start-vm` (the script that starts QEMU for a VM), the settings template, `Info.plist` files and the icon (`tools/make-icon.sh`) |
| `tools` | the scripts behind `make.sh`: build, `bundle-libs.py`, `app.sh`, `dmg.sh`; `test-vm.sh` and `test-linux.sh` for trying a build |
| `tests/guest` | tests that run inside a VM |
| `docs` | [UPSTREAM.md](docs/UPSTREAM.md) and the local changes as patches |
| `make.sh`, `install.sh` | build and test; put the app into Applications |
| `.build` | all build output; safe to delete |
| `.claude/skills` | how to build, test and install, for Claude Code |

## Test before installing

The disks of the VMs hold real work, so a new build first runs in a throw-away copy:

```bash
tools/test-vm.sh create ~/"WVM/Windows 11"
```

```bash
tools/test-vm.sh start 6
```

```bash
tools/test-vm.sh shot .build/test-vm/screen.png
```

`tools/test-vm.sh run tools/test-vm/disk.ps1` measures reading files; `scale.ps1` in the same folder sets the scale of the screen.
`gpu.ps1` measures Direct3D 9 and 11 and gives each picture a number, so two builds can be compared (it needs C++ in the VM).
`present.ps1` counts wrong pictures when drawing and presenting take turns; it must say `wrong 0`.
`features.ps1` does about 360 kinds of Direct3D 11 and Direct2D work on the graphics card and with WARP, the CPU renderer of Windows, and lists what
differs. `tools/test-dxvk.sh` does the same work on the Mac without a VM, in a second. With `DXVK_TEST_GPU_ERROR="lose 5000"` in
front of `tools/test-vm.sh start` the VM loses its GPU at that point; the desktop has to stay and programs have to go on. `hang.ps1` makes the real GPU hang
with an endless pixel shader; run it only while no other VM runs, because every program that draws can lose work. `webgl.ps1` compares WebGL 2 in the browsers of the VM; then `tools/test-vm/webgl.py`.
`disk-log.ps1` asks the disk for its statistics while a program writes, as Windows does after each start; it must say `events 0`.
`card.ps1` compares text drawn by Direct2D on the graphics card with the same text drawn by the CPU; it must say `wrong names 0`.
`DXVK_TEST_SLOW_PIPELINES=36x1000` in front of `start` lets each of the first 36 pipelines take 1 s longer: the desktop must still appear whole.

`create` needs Windows in the real VM shut down. It clones the disk (instant, takes no space at first) and never writes to the
original. The copy has no internet. `tools/test-vm.sh builds 6` measures parallel C++ builds, `reset` discards the copy's changes and
`stop` shuts it down.

`tools/test-linux.sh debian-12.iso` installs a Debian or Ubuntu Server in a new throw-away VM without questions and checks it: CPUs,
disk, network, shared folder and shutdown. It takes about 20 minutes and needs the internet.

## Install a build

```bash
./install.sh --dry-run
```

`./install.sh` puts `.build/WVM.app` into Applications; the app it replaces goes to the Trash. `--vms FOLDER` tells WVM where the VMs
are (without it: `~/WVM`). It links `wvm` into `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`, the first one that is in
`PATH`. It refuses to run while a VM is running, and never touches disks, settings or backups. To go back, take the old app out of the
Trash.

## The wvm command

| Command | What it does |
|---|---|
| `wvm start` / `wvm stop` | start a VM, shut it down |
| `wvm status`, `wvm list` | what runs and what it uses |
| `wvm settings`, `wvm set CPU=8 RAM=12G` | show and change settings; wrong values are refused |
| `wvm backup`, `wvm backups`, `wvm restore BACKUP` | copies of the disk and UEFI settings, for a VM that is off |
| `wvm pause`, `wvm resume`, `wvm reset` | hold the VM, go on, or restart it at once like the reset button of a PC |
| `wvm cd ISO`, `wvm cd --eject` | change the CD, also while the VM runs |
| `wvm disks`, `wvm disk create` / `grow` / `convert` / `compact` / `check` | see [Disks](#disks) |
| `wvm attach`, `wvm detach` | give a VM one more disk, take it out again |
| `wvm clone`, `wvm rename`, `wvm move` | copy a VM, give it another name, put it in another folder or on another drive |
| `wvm add`, `wvm remove` | put a VM on the list or take it off; its files stay |
| `wvm check` | looks for problems and says how to fix them |
| `wvm logs -f`, `wvm shot` | messages of the last run, a picture of the screen of the VM |
| `wvm new NAME --image FILE` / `--iso FILE` | a new VM on a disk that exists, or with a CD to install from; `--system linux` if the name of the file does not say it |

`wvm help COMMAND` explains each one. With several VMs, add a part of the name: `wvm start office`. `--json` gives the answer of
`status`, `list`, `settings`, `backups` and `check` in a form for scripts.

Backups exist only as commands. The app has no button for them, because a click on an old backup would take Windows back to that day. A
backup is on the same drive as the VM, so it helps when Windows breaks and not when the drive does.

## Between the Mac and the VM

These need VMware Tools in Windows, which are on the driver CD, or open-vm-tools in Linux.

- **Copy and paste** of text works in both directions. `CLIPBOARD=off` stops it.
- **Shared folder:** `SHARED_FOLDER` of the Mac is `\\vmware-host\Shared Folders\<name>` in Windows. It reads and writes about 400 MB/s.
  Linux shows it after `sudo mkdir -p /mnt/hgfs; sudo vmhgfs-fuse .host:/ /mnt/hgfs -o allow_other`.
- **Screen:** with `SCREEN=auto` the VM has as many pixels as the window, also after you resize it, so text is sharp. Windows keeps
  its own scale: set 150 % once in Settings > System > Display.
- **Clock:** the VM gets the Mac's time again when the Mac wakes up.

## Network

The same choices as in VirtualBox, under *Machine > VM Settings > Network* or as `NETWORK`. None of them asks for a password.

| Mode | The VM reaches | Who reaches the VM |
|---|---|---|
| NAT (`nat`) | the internet and your network, through the Mac | only this Mac, through `PORTS` |
| Bridged (`bridged`) | the internet and your network, with an address from the router | every device in your network |
| Host only (`host`) | this Mac | this Mac |
| Ports only (`isolated`) | nothing | this Mac, through `PORTS` |
| Off (`off`) | nothing, it has no adapter | nobody |

For ssh to a Linux VM set `PORTS=2222:22`, then `ssh -p 2222 NAME@localhost` on the Mac.

With *Bridged*, look up the address with `ipconfig` in Windows or `ip a` in Linux. Every device in your network can then try to sign in
to Remote Desktop or ssh if it is on, so use it only in a network you trust. It works over Wi-Fi and Ethernet; networks that ask for a
sign-in page or accept one device per user may refuse it.

## Disks

*Devices > Disks* lists the disks of all VMs. There you create a disk, make one larger, convert it to another format, check it, compact
it, and attach it to a VM. In the terminal: `wvm disks` and `wvm disk`.

| Format | Who else can open the file |
|---|---|
| VHDX (`.vhdx`), for new disks | Windows (double-click, or Disk Management > Attach VHD) and Hyper-V |
| VHD (`.vhd`) | the same, also older Windows; up to 2040 GB, slower in WVM |
| QCOW2 (`.qcow2`) | QEMU and programs based on it |
| VMDK (`.vmdk`) | VMware |
| VDI (`.vdi`) | VirtualBox |
| Raw (`.img`) | every program that reads whole disks |

- No disk is encrypted by WVM. If BitLocker is on in Windows, that encryption is in the disk and other PCs ask for its key.
- *Convert* writes one complete new file and leaves the old one alone. For a VM with a base image, the new file has both, so it is the
  way to get one VHDX with all of that Windows. Shut the VM down first.
- To use a disk on a Windows PC, convert it straight onto the exFAT drive. A VHDX that Finder copies there can be much larger, because
  its empty parts take space on such a drive.
- *Make Larger* gives the disk free space at its end. In Windows, Disk Management > Extend Volume adds it to a partition next to it. In
  Linux, `growpart` makes the partition larger and `resize2fs` (ext4) or `xfs_growfs` (XFS) the file system.
- *Compact* drops what is empty. A VHDX gives the space of deleted files back to the Mac by itself, in pieces of 1 MB. With Windows on
  another format, deleted files leave their data behind; `sdelete -z c:` from Microsoft clears it first.
- Do not open the disk of a VM elsewhere while the VM runs.

## A VM folder

*New VM* asks where to keep the VM: `~/WVM` at first, or any other folder or drive. *File > Add VM* puts a VM from another place in the
list, for example one from another Mac. `WVM_HOME=FOLDER` makes `wvm` and the app use only the VMs in that folder.

```
Windows 11 - .../
  Windows 11 - ....wvm           settings, below; opens the VM in WVM
  disk/disk.vhdx                 the disk of the VM (or disk.qcow2, .vhd, .vmdk, .vdi, .img)
  firmware/uefi-vars.fd          UEFI settings, with the keys for Secure Boot
  firmware/tpm/                  what the TPM chip remembers, such as the key of BitLocker
  drivers/                       CD with VMware Tools (graphics driver), for Windows
  cache/                         compiled shaders; safe to delete while the VM is off
  logs/engine.log                messages of the last run; tools.log: clipboard, shared folder, screen
  backup/                        copies of the disk, the UEFI settings and the memory of the TPM chip
Shared/                          the folder that the VM sees
```

A VM that reads a disk from somewhere else has a `disk.qcow2` with only what the VM has changed. The disk it reads is its
**base image**: never change, move or rename it, and keep its drive connected while the VM runs.

### Settings

The window of the VM only shows them. Change them under *Machine > VM Settings*, where *Save* writes them, or with `wvm set`. They are
lines in the file `NAME.wvm`, so a text editor works as well. WVM reads the file and never runs what is in it, but the settings of a VM
from somebody else can name any folder of your Mac as shared; *Add VM* lists what they open. Changes start to work after the VM
was shut down and started again.

| Setting | Values | Meaning |
|---|---|---|
| `SYSTEM` | `windows`, `linux` | what is installed in the VM; `windows` if the line is missing. WVM chooses the devices of the PC for it, so set it to what is on the disk. `wvm set SYSTEM=linux` and the app also change `CLOCK` and `DRIVER_CD` |
| `IMAGE` | path, `""` | the base image; `""` for a VM that has everything on its own disk. `disk.qcow2` already points to it; this is checked at the start, so that a missing drive gives a clear message |
| `INSTALL_CD` | path, `""` | ISO in the CD drive. *Devices > Insert CD* changes it while the VM runs |
| `BOOT` | `disk`, `cd` | what starts first; an empty disk always starts from the CD |
| `DISK2` to `DISK5` | path, `""` | more disks, in any format. The VM writes to them |
| `CACHE_IMAGE` | `on`, `off` | also keeps what the VM reads from the image in `disk.qcow2`, which grows by that much. For an image on a slow drive; off for a run when the Mac has less than 60 GB free |
| `RAM_MB` | 2048 to ⅔ of the Mac's RAM | memory for the VM |
| `CPU` | 1 to the Mac's core count | virtual CPUs; as many as the Mac has fast cores is a good choice |
| `CPU_MODEL` | `ultra9`, `i9` | the processor that the VM and its programs see: Intel Core Ultra 9 285K or Core i9-12900K. The instructions are the same (up to AVX2, no AVX-512), so it does not change the speed |
| `PC_NAMES` | `on`, `off` | what the PC and its devices are called, see [Secure Boot, TPM and names](#secure-boot-tpm-and-names) |
| `SECURE_BOOT` | `on`, `off` | the VM starts only signed systems |
| `TPM` | `on`, `off` | a TPM 2.0 chip |
| `ENGINE` | `hybrid`, `tcg` | `tcg` is QEMU's slow translator, for finding out whether the engine causes a problem |
| `GPU_3D` | `on`, `off` | 3D acceleration; needs VMware Tools in Windows |
| `NETWORK` | `nat`, `bridged`, `host`, `isolated`, `off` | see [Network](#network) |
| `BRIDGE` | `en0` ..., `""` | the adapter of the Mac for `bridged`; `""` takes the one in use |
| `MAC` | `52:54:00:12:34:56`, `""` | address of the network adapter |
| `PORTS` | `"macport:vmport ..."` | Mac ports that lead to the VM, reachable from this Mac only. `3389:3389` is Remote Desktop, `2222:22` is ssh |
| `SCREEN` | `auto`, `1920x1080` ... | `auto` follows the window; with a fixed size the picture grows with the window and keeps its proportions, see [Full screen](#full-screen) |
| `CLIPBOARD` | `on`, `off` | copy and paste between the Mac and the VM |
| `SHARED_FOLDER`, `2`, `3` | path, `""` | folders of the Mac that the VM sees; the first is `Shared` next to the VM if it is not set |
| `HEADLESS` | `on`, `off` | runs without a window, for Remote Desktop or ssh |
| `CLOCK` | `local`, `utc` | clock of the PC: `local` for Windows, `utc` for Linux |
| `FULLSCREEN`, `SOUND`, `DRIVER_CD` | `on`, `off` | |
| `NOTES` | text | your notes |

Closing the window asks what to do: keep the VM running in the background, or shut it down. *Machine > Run in Background* does the first
without a question, also from full screen. A click on the icon in the Dock, or *Open Window* in WVM, brings the window back. *Quit*
(Command-Q) ends the VM: *Shut Down* does it properly, *Force Quit* is like pulling the power cord.

### Secure Boot, TPM and names

These three are under *Machine > VM Settings > System*. Shut the VM down and start it again after a change.

- **Secure Boot** (`SECURE_BOOT`, off at first): the VM starts only systems that Microsoft has signed, or whose loader Microsoft has signed, such as
  Windows 10 and 11, Debian and Ubuntu. The first start with it puts Microsoft's certificates of 2011 and 2023 into the UEFI settings of the VM. Windows then
  refuses drivers with a test signature.
- **TPM 2.0 chip** (`TPM`, off at first): BitLocker and Windows Hello keep their keys in it. The chip is the program `swtpm`, and its memory is in `firmware/tpm`.
  Keep that folder with the disk: without it Windows opens a disk with BitLocker only with the recovery key.
- **Look like an ordinary PC** (`PC_NAMES`, off at first): the VM has the names of a PC with the board ASUS ROG STRIX Z890-E GAMING WIFI and its BIOS 3503 of
  4 December 2026, and Device Manager shows "SATA SSD" and "DVD-ROM". The ACPI tables name neither QEMU nor Bochs, and a program that asks the processor for a
  hypervisor gets the answer of a real one; the kernel of Windows still sees the Hyper-V interface, which it needs for its clock. With `off` all names are those of
  VMware and QEMU. Serial numbers and the processor stay the same, because licences are often bound to them.

The graphics card and VMware Tools have their names from their drivers. To change them, copy `pc-names.ps1` to the shared folder (*Show in Finder* under the switch, or
`src/app/windows`) and run it in Windows once, in a PowerShell window opened as administrator:

```powershell
powershell -ExecutionPolicy Bypass -File pc-names.ps1
```

The card is then called like the GeForce card that comes nearest to the GPU of the Mac in 3DMark Steel Nomad: RTX 3060 for an M4 Pro, RTX 4060 for an M5 Pro with 20 cores,
RTX 4070 for an M5 Max with 40. The table is in `card` in `src/app/start-vm`; the values for M2, M3 and Ultra chips are estimates. A task in Windows repeats this at each start, so the names
follow the Mac and the switch. `-Undo` removes everything again.

These are names only. The card has the same speed and features as before, without DirectX 12, DLSS and ray tracing. The files, processes and signatures of VMware Tools, the
numbers of the PCI devices and the empty serial numbers still show a VM to a program that looks closely, and an anti-cheat program may refuse it or block the account.

When BitLocker is on, Windows asks for the recovery key after a change of the first two.

### Full screen

Command-F turns full screen on and off, also while the pointer is over Windows. Move the pointer to the top edge of the screen for the
menu bar and the title bar with its buttons. The picture grows until it reaches the edges and keeps its proportions; what is left of the
screen stays black. *View > Zoom To Fit* off shows one pixel of Windows as one pixel of the screen, which is small on a Retina screen. WVM
remembers the choice.

## Speed

Measured on an M4 Pro (8 fast and 4 efficient cores), 24 GB, on 22 and 23 December 2026.

| Test | Result |
|---|---|
| from *Start* to the desktop of Windows 11, 8 virtual CPUs, 8 GB | 30 to 33 s |
| new data written to a VHDX in Windows | 710 to 790 MB/s |
| 4,800 small files written in Windows | about 6,400 per second |
| CPU rendering (AVX2 path tracer), 6 virtual CPUs | 14.1 Mrays/s, about 85 % of the same program built for ARM |
| the same with 8 / 10 virtual CPUs | 18.5 / 20.1 Mrays/s |
| WebView2 page animation | 60 frames per second |
| 14,174 files (2 GB) of Visual Studio, image on a USB SSD | 158 MB/s; with `CACHE_IMAGE` 141 MB/s the first time, 355 MB/s after that (one run each) |

Programs that start many processes, such as C++ builds, gain nothing from more than 6 virtual CPUs: 53, 54 and 52 finished builds
per minute with 6, 8 and 10 (average of three runs each, on battery). Rendering does gain, so a new VM gets as many virtual CPUs as
the Mac has fast cores, up to 8.

Linux gives every program a new address when it starts, and the engine then needs a new copy of its translated code. So work that
starts thousands of short programs is slow in Linux: `update-initramfs` in Debian 12 takes over two minutes. Long-running programs
are not affected.

## Limits

- DirectX 9, 10 and 11 at feature level 11.0. No DirectX 12, no Vulkan inside Windows, so games that need these do not start.
- Metal cannot do a few things of Direct3D 11, and they are missing or differ: border colours other than black, white and transparent, drawing to
  `B4G4R4A4`, textures of `R32G32B32`, eight samples per pixel (four are used), tessellation into lines, geometry shaders after tessellation, and stream output with
  several streams. `tools/test-vm/features.ps1` lists all differences to the CPU renderer of Windows.
- A program with an endless compute shader stops the picture of the VM until you close the VM: macOS never ends such a shader, and nothing else of
  WVM reaches the GPU meanwhile. An endless pixel shader costs one picture.
- No nested virtualization: Hyper-V, WSL 2 and Docker do not run inside Windows.
- Secure Boot and the TPM chip are off in a new VM. For an ISO, WVM switches off these checks of Windows 11 Setup; Microsoft does not support that. To install with
  the checks: `wvm new NAME --iso FILE --keep-checks TPM=on SECURE_BOOT=on`.
- Linux tested: Debian 12 and 13, Ubuntu Server 20.04 and the desktop of Ubuntu 22.04. The installer of Ubuntu Server 20.04.6 stops at its
  end when it also installs updates, because one package asks a question; the system is complete then. Fedora, Rocky Linux and AlmaLinux were not tried.
- Tested on one Mac, an M4 Pro. Other Apple Silicon Macs should work but were not tried.
- Windows Update may replace the graphics driver; reinstall VMware Tools if the screen falls back to a low resolution.

## Troubleshooting

| Problem | Try |
|---|---|
| anything | `wvm check` |
| `The base image is missing` | connect its drive, or correct `IMAGE` |
| a program crashes only in the VM | `ENGINE=tcg`. If the crash is gone, the engine is at fault: keep `logs/engine.log` |
| wrong or missing graphics | `GPU_3D=off`; delete `cache/` while the VM is off |
| Windows' clock is wrong | `wvm logs --tools`: is it connected? Otherwise Settings > Time & language > Sync now |
| text in Windows is tiny or huge | Settings > System > Display > Scale: 150 % for `SCREEN=auto` on a Retina screen, 100 % for 1920x1080 |

## Licences

The app shows all licences under Help > Licences. ChimeraVM and the engine: MIT ([LICENSE](LICENSE), copyright nfzerox). QEMU: GPL 2
(`src/qemu/COPYING`), and so is the finished program, because the engine is linked into it. DXVK: zlib (`src/dxvk/LICENSE`). EDK II firmware: BSD-2-Clause-Patent.
