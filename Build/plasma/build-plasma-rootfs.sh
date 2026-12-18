#!/usr/bin/env bash
# Build a minimal Debian-based rootfs for LeafoleOS KDE Plasma boot option.
# This is a host-side build helper. It does NOT modify LeafoleOS initramfs.
#
# Requires root (debootstrap/chroot/mount) unless run in an equivalent container workflow.
# Does not install host dependencies automatically.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
OUTPUT_DIR="$PROJECT_ROOT/Build/output"
ROOTFS_DIR="$OUTPUT_DIR/rootfs-plasma"
SQUASH_OUT="$OUTPUT_DIR/rootfs.squashfs"
SUITE="${LEAFOLE_DEBIAN_SUITE:-bookworm}"
MIRROR="${LEAFOLE_DEBIAN_MIRROR:-http://deb.debian.org/debian}"
ARCH="${LEAFOLE_DEBIAN_ARCH:-amd64}"
INCLUDE_PKGS_DEFAULT="\
ca-certificates,\
dbus,\
dbus-user-session,\
systemd,\
systemd-sysv,\
udev,\
kmod,\
iproute2,\
iputils-ping,\
curl,\
wget,\
nano,\
bash,\
login,\
passwd,\
sudo,\
xserver-xorg-core,\
xserver-xorg-video-all,\
xserver-xorg-input-all,\
xinit,\
x11-xserver-utils,\
xserver-xorg-video-vmware,\
mesa-utils,\
libgl1-mesa-dri,\
plasma-desktop,\
kwin-x11,\
sddm,\
konsole,\
plasma-workspace,\
plasma-integration,\
kde-cli-tools,\
libkf5config-bin,\
xdg-utils,\
fonts-dejavu-core\
"
INCLUDE_PKGS="${LEAFOLE_PLASMA_PACKAGES:-$INCLUDE_PKGS_DEFAULT}"

log() { printf '[leafole-plasma-rootfs] %s\n' "$*"; }
die() { printf '[leafole-plasma-rootfs] [ERROR] %s\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "Missing required host tool: $1"; }

validate_packages() {
	local pkgs_csv="$1" pkg bad=0
	[ -n "$pkgs_csv" ] || return 0
	command -v python3 >/dev/null 2>&1 || {
		log "Package preflight skipped (python3 not available)."
		return 0
	}
	log "Validating package names against Debian $SUITE (packages.debian.org)..."
	while IFS= read -r pkg; do
		[ -n "$pkg" ] || continue
		python3 - "$pkg" "$SUITE" <<'PYCHECK'
import sys, urllib.request
pkg, suite = sys.argv[1], sys.argv[2]
url = f'https://packages.debian.org/{suite}/{pkg}'
try:
    req = urllib.request.Request(url, headers={'User-Agent': 'leafoleos-build-check/1.0'})
    with urllib.request.urlopen(req, timeout=15) as r:
        body = r.read(65536).decode('utf-8', 'ignore')
    # Debian returns a page even for missing packages; detect the explicit error markers.
    if 'No such package' in body or ('Error</h1>' in body and pkg in body):
        print(f'MISSING:{pkg}')
        sys.exit(2)
    if f'<h1>{pkg}' in body or f'Package: {pkg}' in body or f'/{suite}/{pkg}' in body:
        print(f'OK:{pkg}')
        sys.exit(0)
    # Unknown page shape: do not fail hard, but warn.
    print(f'WARN:{pkg}:unexpected-page-shape')
    sys.exit(0)
except Exception as e:
    print(f'WARN:{pkg}:{e}')
    sys.exit(0)
PYCHECK
		case $? in
			0) ;;
			2) bad=1 ;;
			*) ;;
		esac
	done <<PKGLIST
$(printf '%s' "$pkgs_csv" | tr ',' '
' | sed '/^$/d')
PKGLIST
	[ "$bad" -eq 0 ] || die "One or more packages are not available in Debian $SUITE. Fix INCLUDE_PKGS before debootstrap."
	log "Package preflight passed."
}

[ "$(id -u)" -eq 0 ] || die "Run as root (needed for debootstrap/chroot/mount)."
need debootstrap
need chroot
need mksquashfs

mkdir -p "$OUTPUT_DIR"

if [ -d "$ROOTFS_DIR" ] && [ "${LEAFOLE_PLASMA_REBUILD:-0}" != "1" ]; then
	log "Using existing rootfs dir: $ROOTFS_DIR (set LEAFOLE_PLASMA_REBUILD=1 to recreate)"
else
	validate_packages "$INCLUDE_PKGS"
	rm -rf "$ROOTFS_DIR"
	mkdir -p "$ROOTFS_DIR"
	log "Running debootstrap ($SUITE $ARCH)..."
	debootstrap --variant=minbase --arch="$ARCH" --include="$INCLUDE_PKGS" "$SUITE" "$ROOTFS_DIR" "$MIRROR"
fi

log "Configuring rootfs identity..."
printf 'leafoleos-plasma\n' > "$ROOTFS_DIR/etc/hostname"
cat > "$ROOTFS_DIR/etc/hosts" <<'HOSTS'
127.0.0.1	localhost leafoleos-plasma
::1		localhost ip6-localhost ip6-loopback
HOSTS
cat > "$ROOTFS_DIR/etc/os-release" <<'OSR'
NAME="LeafoleOS"
ID=leafoleos
PRETTY_NAME="LeafoleOS (KDE Plasma session)"
VERSION="0.4-dev"
OSR

# Basic locale fallback
mkdir -p "$ROOTFS_DIR/etc/default"
printf 'LANG=C.UTF-8\n' > "$ROOTFS_DIR/etc/default/locale"

# Ensure resolv.conf exists (will be replaced/bound at boot in practice)
if [ ! -e "$ROOTFS_DIR/etc/resolv.conf" ]; then
	printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "$ROOTFS_DIR/etc/resolv.conf"
fi

log "Installing LeafoleOS Plasma startup script..."
mkdir -p "$ROOTFS_DIR/usr/lib/leafole"
cat > "$ROOTFS_DIR/usr/lib/leafole/leafole-plasma-session" <<'SESSION'
#!/bin/sh
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export HOME=/root
export LANG=${LANG:-C.UTF-8}
mkdir -p /run /tmp /var/tmp
mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sysfs /sys 2>/dev/null || true
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mount -t tmpfs tmpfs /run 2>/dev/null || true
mount -t devpts devpts /dev/pts 2>/dev/null || true
# machine-id for dbus/logind
if command -v systemd-machine-id-setup >/dev/null 2>&1; then
  systemd-machine-id-setup >/tmp/machine-id.log 2>&1 || true
fi
if [ ! -s /etc/machine-id ] && command -v dbus-uuidgen >/dev/null 2>&1; then
  dbus-uuidgen --ensure=/etc/machine-id >/dev/null 2>&1 || true
fi
# start minimal services (best effort)
mkdir -p /run/dbus
if command -v dbus-daemon >/dev/null 2>&1; then
  dbus-daemon --system --fork >/tmp/dbus.log 2>&1 || true
fi
# Start a basic graphical session. Prefer SDDM if present; fallback to startplasma-x11.
if command -v sddm >/dev/null 2>&1; then
  echo "Starting SDDM..."
  exec sddm
fi
if command -v startplasma-x11 >/dev/null 2>&1; then
  echo "Starting Plasma (X11) as root (minimal demo session)..."
  export XDG_RUNTIME_DIR=/run/user/0
  mkdir -p "$XDG_RUNTIME_DIR"
  chmod 700 "$XDG_RUNTIME_DIR"
  exec startplasma-x11
fi
if command -v startplasma-wayland >/dev/null 2>&1; then
  echo "Starting Plasma (Wayland) as root (minimal demo session)..."
  export XDG_RUNTIME_DIR=/run/user/0
  mkdir -p "$XDG_RUNTIME_DIR"
  chmod 700 "$XDG_RUNTIME_DIR"
  exec startplasma-wayland
fi
echo "No Plasma session entrypoint found in rootfs." >&2
echo "Falling back to shell." >&2
exec /bin/sh
SESSION
chmod 0755 "$ROOTFS_DIR/usr/lib/leafole/leafole-plasma-session"

# Avoid shipping huge caches
rm -rf "$ROOTFS_DIR/var/cache/apt/archives"/*.deb "$ROOTFS_DIR/var/lib/apt/lists"/* 2>/dev/null || true
mkdir -p "$ROOTFS_DIR/var/lib/apt/lists/partial" "$ROOTFS_DIR/var/cache/apt/archives/partial"

log "Creating squashfs: $SQUASH_OUT"
rm -f "$SQUASH_OUT"
mksquashfs "$ROOTFS_DIR" "$SQUASH_OUT" -comp xz -e boot

log "Done. Squashfs size: $(du -h "$SQUASH_OUT" | awk '{print $1}')"
log "Next: ./Build/build.sh --skip-kernel --rebuild-initramfs (will include rootfs.squashfs if present)"
