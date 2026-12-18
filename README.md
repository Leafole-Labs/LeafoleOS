# LeafoleOS

**An independent Linux distribution by Leafole Labs.**

LeafoleOS is an independent operating system project built around the Linux kernel, with its own system architecture, userspace, visual identity, and build process.

The project currently targets a minimal, bootable, **terminal-first** x86_64 system with a custom init, a custom interactive shell, networking, package-management tooling, and a small set of terminal utilities.

## Current milestone

**0.4.2-dev — Terminal Experience** (terminal-only; no KDE/Plasma/GUI).

## What it includes

- Linux kernel (`bzImage`) + GRUB-bootable ISO.
- Minimal initramfs userspace with LeafoleOS `/init` (PID 1), branding, and config.
- `leafole-shell`: built-ins (`help`, `version`, `sysinfo`, `netinfo`, `history`, `reboot`, `poweroff`, ...), PATH command execution, **TAB autocomplete**, and **command history navigation (Up/Down)**.
- Networking bootstrap (DHCP + DNS + `curl`/HTTPS CA bundle).
- APT/DPKG toolchain bundled into the image (host-compatible binaries/libs, best-effort) for terminal package management.
- Terminal tools: `nano`, `man` (LeafoleOS man pages), `ps`/`top` (procps), `sysfetch`, `lm` (lightweight TUI file manager).
- Real (non-simulated) commands where provided; behavior follows the actual bundled binaries/scripts.

## Repository structure

```text
LeafoleOS/
├── Kernel/          # Linux kernel source (upstream tree used by this repo)
├── OS/              # LeafoleOS userspace (init, shell, interface, config, tools, man pages)
├── Build/           # Build scripts and generated artifacts
└── README.md
```

Key source locations:
- `OS/init/init` — PID 1 init
- `OS/shell/leafole-shell` — interactive shell / line editor
- `OS/bin/` — LeafoleOS utilities (`sysfetch`, `lm`, `man` wrapper)
- `OS/man/` — man pages
- `OS/config/leafole.conf` — system identity/version

## Build

```bash
./Build/build.sh --install-deps   # install host deps (apt-get) + auto-download busybox if missing
./Build/build.sh                  # build kernel (if needed) + initramfs + ISO
```

Common options:

```bash
./Build/build.sh --skip-kernel        # reuse existing bzImage, rebuild initramfs+ISO
./Build/build.sh --rebuild-initramfs  # same as above
./Build/build.sh --install-deps       # install host packages / download missing tools
./Build/build.sh --jobs 8
```

`Build/build.sh` downloads/caches a static BusyBox when none is found (`Build/tools/`, gitignored) and can install host build dependencies on Debian/Ubuntu systems. Output artifacts go to `Build/output/` (gitignored except `.gitkeep`).

See `Build/README.md` for details.

## Validation / integrity

The build performs static validation (required payload present, initramfs contents, ISO structure) and enforces artifact integrity checks (source `leafole-shell` / init / network script must match the packaged initramfs, and the ISO must contain the exact built initramfs).

The build script does **not** run QEMU/VirtualBox and does **not** claim boot success without a real boot test.

## Status

LeafoleOS is in early development.

Working/implemented (build-time/static validation in this repo):
- Out-of-tree kernel build, initramfs assembly, bootable ISO generation (GRUB).
- Custom init + shell with line editing, TAB completion, and Up/Down history.
- Networking bootstrap + curl/HTTPS.
- Bundled APT/DPKG toolchain and terminal utilities (nano/man/procps/sysfetch/lm).

Not claimed yet:
- Real hardware/VM boot success (no boot test executed by this environment).
- Persistent package state by default (live/initramfs is RAM-first; persistence is an experimental manual option).
- Full installer, desktop environment, or final package/update UX.

## Philosophy

LeafoleOS is not intended to be just a themed remake of another distribution. The project is focused on building a real, independent operating system with a clear identity, its own system structure, and a lean terminal-first experience.

## License

This repository contains components under different licenses (notably the Linux kernel source and third-party userspace tools). LeafoleOS-specific components should be documented with their respective licenses as the project evolves.
