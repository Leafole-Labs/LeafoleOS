# LeafoleOS — OS (Terminal userspace)

This directory contains the LeafoleOS terminal userspace used by the bootable ISO.

## Scope

- PID 1 init (`/init`) mounts core pseudo-filesystems and launches the shell
- LeafoleOS interactive shell with real command execution
- boot branding/status output
- basic network bootstrap (DHCP/DNS/logging) and packaged `curl`
- config/identity files included in initramfs
- initramfs packaged for GRUB-booted ISO

Out of scope: installer, package manager, persistent install.

## Layout

```text
OS/
├── config/
│   └── leafole.conf       # System identity and shell settings
├── init/
│   └── init               # PID 1 init script
├── interface/
│   └── banner.sh          # Boot banner / visual identity helpers
├── network/
│   └── init-network.sh    # Best-effort DHCP/DNS/network diagnostics
└── shell/
    └── leafole-shell      # Interactive LeafoleOS shell
```

## Runtime behavior

`OS/init/init`:
- mounts `/proc`, `/sys`, `/dev`, `/run` (with devtmpfs -> tmpfs fallback)
- mounts `/dev/pts` and `/tmp` when possible
- binds stdio to `/dev/console` and applies sane tty settings (Ctrl+C handling)
- sets hostname/basic dirs and prints branded boot status
- starts network initialization (best effort, non-blocking)
- starts `/usr/bin/leafole-shell` (fallback `/bin/sh`) in a supervised loop
- handles `reboot`/`poweroff` requests and offers recovery prompt on shell exit

`OS/shell/leafole-shell`:
- branded prompt and `help/version/sysinfo/netinfo/uname` commands
- executes real system commands from PATH (BusyBox applets in image)
- basic history, `cd/pwd/echo/clear`, `reboot/poweroff/exit`

## Initramfs contents (assembled by `Build/build.sh`)

- `/init`
- `/usr/bin/leafole-shell`
- `/usr/share/leafole/banner.sh`
- `/usr/share/leafole/init-network.sh`
- `/etc/leafole/leafole.conf`
- `/etc/os-release`, `/etc/passwd`, `/etc/group`, `/etc/hostname`, `/etc/resolv.conf`, `/etc/nsswitch.conf`
- `/bin/busybox` + applet symlinks (preferred)
- `/usr/bin/curl` + runtime libs/CA bundle when available on build host

## Notes

- The environment is still initramfs-only (no persistent root filesystem).
- Boot/runtime success is not claimed by scripts/docs without a real boot test.
