# LeafoleOS

**An independent Linux distribution by Leafole Labs.**

LeafoleOS is an independent operating system project built around the Linux kernel, with its own userspace, visual identity, init, shell, tooling and build process. It is **100% terminal** (no KDE/GNOME/X11/Wayland/GUI).

## Current version

**0.6.2-dev — Permission & Execution Fixes** (evolution of 0.6.1).

### What 0.6.2 adds over 0.6.1
- Correção no `leafole-shell`: resolução de comandos não falha mais quando `command -v` retorna nome de builtin/applet (caso busybox ash) — corrige falso `Permission denied` (ex.: `ls`).
- Expansão de variáveis/globs em comandos simples (`$PATH`, `*`, etc.) tratada corretamente.
- Carregamento opcional de `/etc/profile` e `~/.profile` (compatibilidade com instaladores que ajustam PATH).
- Build/initramfs: ownership de arquivos no initramfs empacotado normalizado para root:root; `/home` criado; `/root` com permissão 0700.

### What 0.6.1 added

### What 0.6.1 adds over 0.6.0
- `leafole-shell`: suporte a pipelines (`|`), redirecionamentos (`>`, `>>`, `<`, `2>`, `2>&1`) e execução de linhas compostas via shell do sistema (pipes/redirs reais).
- Execução de scripts: melhor tratamento de `./script.sh`/caminhos, shebang CRLF, mensagens de erro claras (não encontrado/permissão/interpreter ausente), suporte a `sh script.sh` e `bash script.sh`.
- Parser melhorado para aspas/argumentos em comandos simples.

### What 0.6.0 added

### What 0.6.0 adds over 0.5.1
- Expanded userspace tooling in the ISO (best-effort, packaged by build): `git`, `vim-tiny` (`vim`), `wget`, `less`, `tree`, `file`, `zip`, `unzip`, `tar`, `rsync`, `tmux`, `htop`, `iotop` (`iotop-c`), `lsof`, `strace`, `ethtool`, `traceroute`, `smartctl`, `lspci`, `lsusb`, `kmod` (`lsmod/modprobe/modinfo/insmod/rmmod/depmod`).
- Data/runtime files included where needed: git-core helpers, vim runtime (tiny), terminfo, `pci.ids`/`usb.ids`, smartmontools data, file magic DB.
- Build script: additive `install_expanded_userspace()` packaging step (uses host binaries and/or extracted official Debian/Ubuntu packages).

### What 0.5.1 already provided
- Official installer command: `los-install` (interactive TUI).
- Disk installation workflow (partition, format, copy system, configure, install GRUB).
- Installed-system boot path in init (`root=UUID/LABEL/device` handoff with `switch_root`, gated; ISO boot path preserved).
- Installer runtime tooling packaged in initramfs (best-effort): `sfdisk`, `mkfs.ext4`, `mkswap`, `e2fsck`, `rsync`, `grub-install` + i386-pc GRUB modules.

### Current status (honest)
- Implemented and syntax-checked: 0.6 userspace packaging, config/version bump, build script additive integration.
- Static checks performed: ISO build succeeded, required binaries present in initramfs, shared-library dependencies resolved for packaged tools.
- Not declared complete without real tests: boot/runtime behavior of all tools in LeafoleOS, hardware-dependent tools (smartctl/ethtool/lsusb/lspci/iotop/modprobe), and QEMU/VirtualBox boot tests.

## Requirements

### Minimum (target)
- x86_64 CPU (64-bit)
- 512 MB RAM (1 GB+ recommended for package operations)
- BIOS boot (i386-pc GRUB target). UEFI/CSM may work only in BIOS-compatible mode (not validated).
- Disk: 4 GB+ for a minimal installed system (more recommended for APT packages)
- Virtualization recommended for testing: QEMU or VirtualBox

### For building the ISO
- Debian/Ubuntu host (or compatible) with build deps
- Tools: `build-essential bc flex bison libelf-dev libssl-dev libncurses-dev dwarves busybox-static cpio gzip xz-utils curl ca-certificates grub-pc-bin grub-common xorriso mtools`
- Optional but used by installer runtime packaging: `rsync e2fsprogs util-linux grub-pc-bin`

## Build

```bash
./Build/build.sh --install-deps   # optional (Debian/Ubuntu)
./Build/build.sh                  # full build
./Build/build.sh --skip-kernel    # reuse existing bzImage, rebuild initramfs+ISO
./Build/build.sh --rebuild-initramfs
```

Output: `Build/output/leafoleos-<version>-x86_64.iso` (plus bzImage/initramfs/build-info).

The build script performs static validation and does not claim boot success without a real boot test.

## Boot (live ISO)

```bash
qemu-system-x86_64 -cdrom ./Build/output/leafoleos-0.5.1-dev-x86_64.iso -m 2048 -serial stdio
```

Live mode (no `root=` kernel arg) uses the existing initramfs flow and starts `leafole-shell`.

## Installation (`los-install`)

`los-install` is the official LeafoleOS installer.

```bash
los-install            # interactive TUI
los-install --help
los-install --version
```

### What the installer does
1. Checks requirements (root, required tools).
2. Detects disks (`lsblk`) and shows model/size.
3. Lets you select target disk manually.
4. Configures hostname, root password, optional user, swap size.
5. Shows summary and asks for explicit destructive confirmation (`ERASE` + disk path).
6. Partitions disk (MBR, BIOS layout: root ext4 + optional swap).
7. Formats partitions (`mkfs.ext4`, `mkswap`).
8. Copies the live LeafoleOS system to target.
9. Installs kernel/initramfs to target `/boot`.
10. Writes `/etc/fstab`, hostname/hosts, basic user entries.
11. Installs GRUB (i386-pc) to disk and writes GRUB config with `root=UUID=...`.
12. Verifies critical files and prints next steps.

### Safety
- No automatic formatting.
- No silent disk selection.
- No assumption that `/dev/sda` is correct.
- Confirmation requires typing `ERASE` and the full disk path.
- Cancelling is safe before destructive confirmation.
- If verification fails, installation is reported as incomplete.

### After install
1. Reboot.
2. Remove ISO/CDROM.
3. Boot from disk (GRUB menu: "LeafoleOS (installed)").

## Persistence

### Installed system (real persistence)
When installed to disk, the system boots with `root=UUID=...` and the init performs a gated handoff (`switch_root`) to the real ext4 root filesystem. Filesystem changes are persistent because they are written to disk, including:
- `/home`, `/root`, `/etc`, `/var`, `/usr`, `/opt` (normal disk filesystem)
- APT/DPKG database and package files under the installed rootfs
- system configs, users, host files

### Live ISO persistence (existing mechanism)
The 0.4.2+ init hook remains available in live mode:
```text
leafole.persist=LABEL=LEAFOLEPERSIST
leafole.persist=/dev/sdXN
```
This live hook bind-mounts only `/root`, `/var`, and `/etc/apt,/etc/dpkg` (when present). It does **not** provide full persistence for `/home`, `/usr`, `/opt`, or all `/etc`. Use disk installation for full persistence.

## APT / DPKG

The image includes host-compatible APT/DPKG tooling (best effort, packaged by build). On an installed disk system, package state is on disk and should persist across reboots.

Typical commands:
```bash
apt update
apt install <package>
apt remove <package>
dpkg -l
```

## Expanded userspace (0.6)

Examples:
```bash
git --version
vim --version
wget --version
less --version
tree --version
file /bin/sh
zip --version
unzip -v
tar --version
rsync --version
tmux -V
htop --version
iotop --version
lsof -v
strace -V
ethtool --version
traceroute --version
smartctl --version
lspci --version
lsusb --version
lsmod
modprobe --version
```

Note: package compatibility depends on the bundled userland ABI and repositories configured in the image.

## Tools / commands

Built-in shell commands (leafole-shell): `help version sysinfo netinfo history cd pwd clear reboot poweroff exit` plus PATH execution, TAB completion, history.

Main LeafoleOS tools:
- `los-install` — official disk installer (new, 0.5.1)
- `lfm` — independent TUI file manager (does not replace `lm`)
- `lm` — original Leafole file manager
- `leafole-persist` — live persistence helper for existing `leafole.persist=` hook
- `leafole-disk` — disk/partition/mount inventory
- `leafole-netdiag` — network diagnostics
- `leafole-recover` — recovery diagnostics / fsck helper
- `leafole-logs` — boot/network/dmesg log viewer
- `sysfetch` — system summary
- `man` — manual pages
- `hostnamectl`, `lscpu` — minimal admin helpers

Also available (image-dependent): `nano`, `less`, `ps`, `top`, `free`, `df`, `du`, `uptime`, `ip`, `ping`, `curl`, `apt/dpkg`.

## Recovery

Useful commands:
```bash
leafole-recover check
leafole-recover logs
leafole-recover mounts
leafole-recover fsck /dev/sdXN   # target must be unmounted
leafole-disk
leafole-netdiag
leafole-logs all
```

If installed boot fails, boot the ISO, inspect disk with `leafole-disk`/`lsblk`/`blkid`, mount partitions manually, check `/boot/grub/grub.cfg` and `/etc/fstab`, and review logs.

## Development

### Repository structure
```text
LeafoleOS/
├── Build/                 # build script and artifacts
├── OS/
│   ├── bin/               # LeafoleOS commands (packaged by build)
│   ├── config/            # system config
│   ├── docs/              # project docs
│   ├── init/              # PID 1 init
│   ├── interface/         # banner/UI helpers
│   ├── man/               # man pages (packaged by build)
│   ├── network/           # network init
│   └── shell/             # leafole-shell
├── Kernel/                # Linux kernel source
└── README.md
```

### Protected core components (change only with explicit approval)
`OS/init/init`, `Build/build.sh`, `OS/shell/leafole-shell`, `OS/bin/lm`, `OS/network/init-network.sh`, `OS/interface/banner.sh`, `OS/config/leafole.conf`, `Build/initramfs/init`.

### Notes for 0.5.1
- `los-install` is packaged from `OS/bin` by the existing build process.
- The init contains a minimal, gated `root=` -> `switch_root` path for installed systems; live ISO boot remains the default when no `root=` is provided.
- The build script now also packages installer runtime tools (best effort).

## Limitations

- BIOS (i386-pc) GRUB install target; UEFI-only boot not implemented/validated.
- `los-install` currently uses a simple MBR layout (root + optional swap).
- No automatic disk selection/formatting; manual confirmation required.
- Installed-system login is minimal (root/user entries + shell); no full login manager.
- Real QEMU/VirtualBox installation+reboot+APT persistence tests must be executed before claiming full completion.
- Package compatibility depends on bundled toolchain/repo ABI.

## License

This repository contains components under different licenses (notably Linux kernel and third-party userspace tools). LeafoleOS-specific components should be documented with their respective licenses as the project evolves.
