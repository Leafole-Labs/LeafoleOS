# LeafoleOS

**An independent Linux distribution by Leafole Labs.**

LeafoleOS is an independent operating system project built around the Linux kernel, with its own system architecture, software configuration, visual identity and build process.

The project currently targets a minimal, bootable terminal-first system with a custom init, shell, and networking tools.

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

Current components include:

- Minimal `/init` (PID 1) userspace bootstrap
- LeafoleOS interactive shell
- Boot/interface branding
- Basic networking bootstrap (DHCP + DNS + `curl`)
- System configuration

Planned components include:

- Package management
- Installer
- Additional system utilities and services

### Build

Contains build scripts and generated artifacts.

- `Build/build.sh`: builds kernel (if needed), initramfs, and a bootable ISO
- Output artifacts: `Build/output/`

See `Build/README.md` for dependencies and usage.

## Milestone 0.3 (Terminal Boot + Networking)

The current milestone builds a bootable x86_64 ISO that boots into a minimal LeafoleOS userspace and provides:

- GRUB boot menu (terminal default + verbose)
- Linux kernel (`bzImage`)
- LeafoleOS initramfs (`init` + shell + branding + config)
- Automatic network bring-up (best effort) and `curl`/HTTPS support in initramfs

The build script does **not** run QEMU/VirtualBox and does **not** claim boot success without a real boot test.

## Quick Build

```bash
./Build/build.sh
```

Common options:

```bash
./Build/build.sh --skip-kernel        # reuse existing bzImage, rebuild initramfs+ISO
./Build/build.sh --rebuild-initramfs  # same as above
./Build/build.sh --jobs 8
```

## Status

LeafoleOS is in early development.

What works now (build-time/static validation):

- Out-of-tree kernel build support (keeps `Kernel/` clean)
- Initramfs assembly with LeafoleOS `/init`, shell, branding and config
- Bootable ISO generation via `grub-mkrescue`
- Static checks for required files in initramfs/ISO

What is **not** claimed yet:

- Real hardware/VM boot success (no boot test executed by this environment)
- Full installer / package manager / desktop environment

## Philosophy

LeafoleOS is not intended to be just a themed remake of another distribution.

The project is focused on building a real, independent operating system with:

- A clear identity
- Its own system structure
- Its own userspace direction
- A strong visual experience
- Long-term technical independence

## Project Vision

LeafoleOS is part of a larger ecosystem by Leafole Labs and is intended to evolve into a complete operating system platform.

## License

The repository may contain components under different licenses, especially the Linux kernel source and other third-party software.

LeafoleOS-specific components should be documented with their respective licenses as the project evolves.
