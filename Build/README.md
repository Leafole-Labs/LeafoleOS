# LeafoleOS — Build (Milestone 0.2: First Boot ISO)

This directory contains the build tooling for the Milestone 0.2 bootable ISO.

## What the build produces

Artifacts in `Build/output/`:

- `leafoleos-0.2.0-x86_64.iso` (default name) — bootable x86_64 ISO with GRUB
- `bzImage` — Linux kernel image used for the ISO
- `leafoleos-initramfs.cpio.gz` — LeafoleOS initramfs
- `build-info.txt` — build metadata (paths, sizes, SHA256)

Staging directories (generated):

- `Build/initramfs/` — initramfs work tree
- `Build/iso/` — ISO staging tree (contains `boot/grub/grub.cfg`)
- `Build/kernel-build/` — out-of-tree kernel build output (keeps `Kernel/` clean)

## Dependencies (Debian/Ubuntu)

The build script validates dependencies and prints missing items. It does **not** install packages automatically.

```sh
sudo apt-get update
sudo apt-get install \
  build-essential bc flex bison libelf-dev libssl-dev libncurses-dev dwarves \
  busybox-static cpio gzip xz-utils \
  grub-pc-bin grub-common xorriso mtools
```

Notes:
- `busybox-static` is strongly recommended (portable initramfs). If unavailable, set `LEAFOLE_BUSYBOX=/path/to/static/busybox`.
- `grub-pc-bin` is needed for BIOS/El Torito boot image modules used by `grub-mkrescue`.

## Build

From the project root:

```sh
chmod +x Build/build.sh
./Build/build.sh
```

### Options

```sh
./Build/build.sh --help
./Build/build.sh --jobs 8
./Build/build.sh --kernel-config /path/to/.config
./Build/build.sh --kernel-defconfig defconfig
./Build/build.sh --skip-kernel
./Build/build.sh --rebuild-initramfs
./Build/build.sh --output-dir /path/to/output
./Build/build.sh --iso-name leafoleos-custom.iso
```

### Environment overrides

- `LEAFOLE_KERNEL_SRC=/path/to/linux` — override kernel source (default: `Kernel/linux` if present, else `Kernel/`)
- `LEAFOLE_BUSYBOX=/path/to/busybox` — use a specific BusyBox binary
- `LEAFOLE_ALLOW_HOST_FALLBACK=1` — debug-only fallback to host binaries (may produce an unbootable initramfs)

## Kernel build behavior (Milestone 0.2)

- Uses the kernel source in `Kernel/` (or `Kernel/linux`).
- Builds out-of-tree into `Build/kernel-build/` to avoid dirtying the kernel source.
- Uses an explicit config:
  1. `--kernel-config PATH` (copied into build dir; existing build-dir `.config` backed up to `.config.leafole.bak`)
  2. existing `Build/kernel-build/.config`
  3. `--kernel-defconfig` (default `defconfig`)
- Runs `olddefconfig` and enforces key options for initramfs + serial console (best-effort via `scripts/config`):
  - `BLK_DEV_INITRD`, `RD_GZIP`
  - `DEVTMPFS`, `PROC_FS`, `SYSFS`, `TMPFS`
  - `TTY`, `SERIAL_8250`, `SERIAL_8250_CONSOLE`, `PRINTK`, `EARLY_PRINTK`
  - common virt drivers (`VIRTIO*`) and `ISO9660_FS`
- Builds `bzImage` with configurable parallel jobs (`--jobs`).

## Initramfs

The initramfs includes:
- `/init` (LeafoleOS PID 1)
- `/usr/bin/leafole-shell`
- `/usr/share/leafole/banner.sh`
- `/etc/leafole/leafole.conf`
- `/etc/os-release`
- BusyBox applets (preferred, static)

Validation performed by the build:
- required executables present in staging tree
- `cpio` archive created and non-empty
- archive contents checked for `/init`, shell, config, and `/bin/sh`

## ISO generation (GRUB)

The script stages:
- `Build/iso/boot/bzImage`
- `Build/iso/boot/initramfs.cpio.gz`
- `Build/iso/boot/grub/grub.cfg`

Then generates a BIOS-bootable ISO via `grub-mkrescue` + `xorriso`.

GRUB menu provides LeafoleOS entries with serial console parameters (`console=tty0 console=ttyS0,115200n8`).

## Static validation (no boot)

The build performs static checks only:
- dependency checks
- initramfs content listing validation
- ISO structure listing via `xorriso -indev ... -find` (checks kernel/initramfs/grub.cfg presence)

**No QEMU/boot/runtime test is executed by the build script.**

## QEMU test command (manual, not executed here)

```sh
qemu-system-x86_64 -cdrom Build/output/leafoleos-0.2.0-x86_64.iso -m 1024 -serial stdio
```

Alternative:
```sh
qemu-system-x86_64 -cdrom Build/output/leafoleos-0.2.0-x86_64.iso -nographic
```

## Known limitations

- Targets x86_64 BIOS/GRUB ISO flow (no UEFI/Secure Boot packaging in this milestone).
- No persistent installation, package manager, networking setup, or desktop.
- Kernel build depends on a full host toolchain and may take a long time.
- Static validation does not prove the ISO boots; a real boot test is still required.
