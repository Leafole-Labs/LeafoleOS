# LeafoleOS — Build (Terminal ISO)

This directory contains the build tooling for the bootable LeafoleOS terminal ISO.

## What the build produces

Artifacts in `Build/output/`:

- `leafoleos-<version>-x86_64.iso` (default name) — bootable x86_64 ISO with GRUB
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
  busybox-static cpio gzip xz-utils curl ca-certificates \
  grub-pc-bin grub-common xorriso mtools
```

Notes:
- `busybox-static` is strongly recommended (portable initramfs). If unavailable, set `LEAFOLE_BUSYBOX=/path/to/static/busybox`.
- `grub-pc-bin` is needed for BIOS/El Torito boot image modules used by `grub-mkrescue`.
- `curl` and `ca-certificates` on the host are used to package runtime HTTPS support into the initramfs.

## Build

From the repository root:

```sh
./Build/build.sh
```

Useful modes:

```sh
# Reuse an existing kernel image (faster iteration)
./Build/build.sh --skip-kernel

# Rebuild initramfs + ISO only
./Build/build.sh --rebuild-initramfs

# Faster compile on multi-core hosts
./Build/build.sh --jobs 8
```

## Boot test (manual, not run by the script)

```sh
qemu-system-x86_64 -cdrom ./Build/output/leafoleos-0.3.0-x86_64.iso -m 2048 -serial stdio
```

The script only performs static validation (artifact presence, initramfs contents, ISO structure). It does **not** claim the ISO boots successfully.
