# LeafoleOS Plasma rootfs (experimental / optional)

This directory contains tooling to build a **separate graphical root filesystem** for the optional
`LeafoleOS — KDE Plasma` GRUB boot entry.

Design goals:
- Do **not** put Plasma inside the initramfs.
- Keep the default Terminal boot path unchanged.
- Keep the Plasma package selection minimal (no `kde-full` / `kde-standard`).

## Host requirements (build-time only)

- Debian/Ubuntu host with: `debootstrap`, `mksquashfs` (squashfs-tools), `chroot`, `mount` (or rootless alternative)
- Network access to Debian mirrors
- Enough disk space for a small rootfs

The build script does **not** auto-install host packages.

## Build

```sh
sudo ./Build/plasma/build-plasma-rootfs.sh
```

Outputs (default):
- `Build/output/rootfs-plasma/` (staged rootfs dir)
- `Build/output/rootfs.squashfs` (used by `Build/build.sh` when present)

Then rebuild the ISO:

```sh
./Build/build.sh --skip-kernel --rebuild-initramfs
```

If `Build/output/rootfs.squashfs` exists, it is copied into the ISO at `/leafole/rootfs.squashfs`.
