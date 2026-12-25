---
name: wvm-install
description: Install a tested WVM build in Applications for the real Windows VMs, or go back to the previous one. Use when asked to install, deploy, update or roll back WVM.
---

# Install WVM

The VM disks hold the user's work. Before installing:

1. `./make.sh test` passes and the build has run in a copy (skill `wvm-test`).
2. Windows is shut down and WVM is closed. `install.sh` refuses while they run; do not force the VM off to get past that.
3. No backups of the VMs unless the owner asks for one (`wvm backup`; the VM must be off).
4. `./install.sh --dry-run`, read what it would do, then `./install.sh`. The first time add `--vms FOLDER` with the folder of the VMs.
5. `wvm check`, then `wvm start`. Check the desktop, the network, sound, copy and paste, the shared folder and `wvm logs`.

**Go back:** shut Windows down, close WVM and swap `/Applications/WVM.app` with the old one from the Trash.

Rules: the base image is only ever read; do not move, rename or change it, because `disk.qcow2` depends on it. Do not delete
backups or old apps without asking.
