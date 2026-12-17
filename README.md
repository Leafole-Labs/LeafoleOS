# LeafoleOS

**An independent Linux distribution by Leafole Labs.**

LeafoleOS is an independent operating system project built around the Linux kernel, with its own system architecture, software configuration, visual identity and build process.

The project aims to deliver a cohesive desktop operating system inspired by Debian and powered by KDE Plasma.

## Repository Structure

```text
LeafoleOS/
├── Kernel/          # Linux kernel source (upstream Linux tree in this repo)
│
├── OS/              # LeafoleOS userspace (init, shell, interface, config)
│
├── Build/           # Build scripts and generated artifacts
│
└── README.md
```

## Components

### Kernel

Contains the Linux kernel source code used as the base for LeafoleOS. The upstream kernel source is kept separate from LeafoleOS-specific userspace code.

### OS

The main development area of LeafoleOS userspace.

Current (Milestone 0.2) components include:

- Minimal `/init` (PID 1) userspace bootstrap
- LeafoleOS interactive shell
- Boot/interface branding
- System configuration

Planned components include:

- Package management
- KDE Plasma desktop environment
- Installer
- Additional system utilities and services

### Build

Contains build scripts and generated artifacts, including:

- Initramfs images
- Kernel boot artifacts (built/copied)
- Bootable ISO image (GRUB + kernel + initramfs)
- Build metadata

## Milestone 0.2 — First Boot ISO (pipeline)

This repository includes the Milestone 0.2 build pipeline to produce a bootable LeafoleOS x86_64 ISO:

- Kernel build (out-of-tree) from `Kernel/`
- Initramfs assembly with BusyBox + LeafoleOS userspace
- GRUB ISO staging (`Build/iso/boot/grub/grub.cfg`)
- ISO generation with `grub-mkrescue`/`xorriso`
- Static validation of initramfs and ISO contents

See:
- `OS/README.md`
- `Build/README.md`

> Important: no QEMU/boot/runtime test is performed by the build script in this milestone. Do not claim boot success without a real boot test.

## Quick build (Debian/Ubuntu)

```sh
sudo apt-get update
sudo apt-get install \
  build-essential bc flex bison libelf-dev libssl-dev libncurses-dev dwarves \
  busybox-static cpio gzip xz-utils grub-pc-bin grub-common xorriso mtools

chmod +x Build/build.sh
./Build/build.sh
```

Output (default): `Build/output/leafoleos-0.2.0-x86_64.iso`

## Philosophy

- **Independence:** maintain a distinct operating system identity.
- **Openness:** build on open-source software and transparent development.
- **Consistency:** provide an integrated desktop experience.
- **Maintainability:** keep components modular and independently manageable.

## Technology

| Component | Technology |
|---|---|
| Kernel | Linux |
| Distribution inspiration | Debian |
| Desktop environment | KDE Plasma (planned) |
| Build system | Shell scripts + kernel build tools + GRUB/xorriso |

## Project Status

<sub>Early development — architecture and foundations.</sub>

LeafoleOS is currently in its initial development stage. Components, technologies and implementation details are subject to change.

## License

Licensing will be defined according to the individual components and their respective upstream licenses.

---

**Leafole Labs**

*An operating system of our own.*
