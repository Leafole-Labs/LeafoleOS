# LeafoleOS — OS (Milestone 0.2)

This directory contains the LeafoleOS userspace for the **Milestone 0.2: First Boot ISO** pipeline.

## Scope

Milestone 0.2 keeps the Milestone 0.1 boot/userspace foundation and makes it ready for ISO packaging:

- PID 1 init (`/init`) mounts core pseudo-filesystems and launches the shell
- LeafoleOS interactive shell with real command execution
- boot branding/status output
- config/identity files included in initramfs
- initramfs packaged for GRUB-booted ISO

Out of scope: KDE Plasma, Debian package integration, installer, persistent install.

## Layout

```text
OS/
├── config/
│   └── leafole.conf      # System identity and shell settings
├── init/
│   └── init              # PID 1 init script
├── interface/
│   └── banner.sh         # Boot banner / visual identity helpers
└── shell/
    └── leafole-shell     # Interactive LeafoleOS shell
```

## Runtime behavior

`OS/init/init`:
- mounts `/proc`, `/sys`, `/dev`, `/run` (with devtmpfs -> tmpfs fallback)
- mounts `/dev/pts` and `/tmp` when possible
- sets hostname/basic dirs and prints branded boot status
- starts `/usr/bin/leafole-shell` (fallback `/bin/sh`) in a supervised loop
- handles `reboot`/`poweroff` requests and offers recovery prompt on shell exit

`OS/shell/leafole-shell`:
- branded prompt and `help/version/sysinfo/uname` commands
- executes real system commands from PATH (BusyBox applets in image)
- basic history, `cd/pwd/echo/clear`, `reboot/poweroff/exit`

## Initramfs contents (assembled by `Build/build.sh`)

- `/init`
- `/usr/bin/leafole-shell`
- `/usr/share/leafole/banner.sh`
- `/etc/leafole/leafole.conf`
- `/etc/os-release`, `/etc/passwd`, `/etc/group`, `/etc/hostname`
- `/bin/busybox` + applet symlinks (preferred)

## Notes

- The environment is still initramfs-only (no persistent root filesystem).
- Boot success is not claimed by scripts/docs; only static artifact validation is performed by the build.
