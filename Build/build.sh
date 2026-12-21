#!/usr/bin/env bash
# LeafoleOS build script (Milestone 0.3: Networking and curl)
# Builds kernel (if needed), initramfs, GRUB-staged ISO tree, and a bootable x86_64 ISO.
#
# Usage:
#   ./Build/build.sh [options]
#
# Options:
#   --help                   Show this help
#   --jobs N                 Parallel jobs for kernel build (default: nproc)
#   --kernel-config PATH     Use an existing kernel .config (copied; existing .config backed up)
#   --kernel-defconfig NAME  Use a kernel defconfig when no .config exists (default: defconfig)
#   --skip-kernel            Do not build kernel; require an existing kernel image
#   --rebuild-initramfs      Rebuild initramfs/ISO staging only (implies --skip-kernel)
#   --install-deps           Install host build dependencies (apt-get) and download missing tools (busybox)
#   --output-dir PATH        Output directory (default: Build/output)
#   --iso-name NAME          ISO filename (default: leafoleos-<version>-x86_64.iso)
#
# Environment:
#   LEAFOLE_KERNEL_SRC         Override kernel source path (default: Kernel/linux or Kernel)
#   LEAFOLE_BUSYBOX            Path to a static busybox binary (recommended)
#   LEAFOLE_ALLOW_HOST_FALLBACK=1  Allow non-portable host-binary initramfs fallback (debug only)

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

# Prefer Kernel/linux (requested layout) but support Kernel/ as present in this repo.
if [ -d "$PROJECT_ROOT/Kernel/linux" ] && [ -f "$PROJECT_ROOT/Kernel/linux/Makefile" ]; then
	KERNEL_SRC_DEFAULT="$PROJECT_ROOT/Kernel/linux"
else
	KERNEL_SRC_DEFAULT="$PROJECT_ROOT/Kernel"
fi

OS_DIR="$PROJECT_ROOT/OS"
BUILD_DIR="$PROJECT_ROOT/Build"
INITRAMFS_WORK="$BUILD_DIR/initramfs"
ISO_DIR="$BUILD_DIR/iso"
OUTPUT_DIR="$BUILD_DIR/output"
CONFIG_FILE="$OS_DIR/config/leafole.conf"

KERNEL_CONFIG=""
KERNEL_DEFCONFIG="defconfig"
JOBS=""
SKIP_KERNEL=0
REBUILD_INITRAMFS=0
INSTALL_DEPS=0
ISO_NAME=""
BUSYBOX_BIN="${LEAFOLE_BUSYBOX:-}"
CURL_BIN="${LEAFOLE_CURL:-$(command -v curl 2>/dev/null || true)}"
CA_BUNDLE="${LEAFOLE_CA_BUNDLE:-}"
if [ -z "$CA_BUNDLE" ]; then
	for _ca in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/ca-bundle.pem; do
		[ -f "$_ca" ] && CA_BUNDLE="$_ca" && break
	done
fi

log()  { printf '[leafole-build] %s\n' "$*"; }
ok()   { printf '[leafole-build] [OK] %s\n' "$*"; }
warn() { printf '[leafole-build] [WARN] %s\n' "$*" >&2; }
err()  { printf '[leafole-build] [ERROR] %s\n' "$*" >&2; }
die()  { err "$*"; exit 1; }

usage() {
	sed -n '2,/^set -euo pipefail$/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
}

need_cmd() { command -v "$1" >/dev/null 2>&1; }

have_cmd() {
	local c="$1"
	need_cmd "$c"
}

fetch_url() {
	# fetch_url URL DEST
	local url="$1" dest="$2"
	if need_cmd curl; then
		curl -fsSL --retry 3 -o "$dest" "$url"
	elif need_cmd wget; then
		wget -q -O "$dest" "$url"
	else
		return 1
	fi
}

install_host_deps() {
	# Best-effort install of host packages needed to build the ISO.
	# Supports Debian/Ubuntu (apt-get). No-op if package manager unavailable.
	local pkgs=(
		build-essential bc flex bison libelf-dev libssl-dev libncurses-dev dwarves
		busybox-static cpio gzip xz-utils grub-pc-bin grub-common xorriso mtools
		curl ca-certificates
	)
	if need_cmd apt-get; then
		log "Installing build dependencies via apt-get (may require sudo)..."
		local SUDO=""
		if [ "$(id -u)" -ne 0 ]; then
			if need_cmd sudo; then SUDO="sudo"; else warn "Not root and sudo not found; cannot auto-install packages"; return 1; fi
		fi
		$SUDO apt-get update
		$SUDO apt-get install -y "${pkgs[@]}"
		ok "Host dependencies installed (apt-get)"
		return 0
	fi
	warn "No supported package manager found for auto-install (apt-get missing). Install manually: ${pkgs[*]}"
	return 1
}

ensure_busybox() {
	# Ensure a busybox binary is available. Downloads a static binary if missing.
	[ -n "$BUSYBOX_BIN" ] && [ -x "$BUSYBOX_BIN" ] && return 0
	if [ -z "$BUSYBOX_BIN" ] && need_cmd busybox; then BUSYBOX_BIN="$(command -v busybox)"; fi
	if [ -z "$BUSYBOX_BIN" ]; then
		for cand in /bin/busybox /usr/bin/busybox /usr/lib/initramfs-tools/bin/busybox /usr/lib/klibc/bin/busybox; do
			[ -x "$cand" ] && BUSYBOX_BIN="$cand" && break
		done
	fi
	[ -n "$BUSYBOX_BIN" ] && [ -x "$BUSYBOX_BIN" ] && return 0

	local arch bb_dir bb_dest url
	arch="$(uname -m 2>/dev/null || echo x86_64)"
	case "$arch" in
		x86_64|amd64) url="https://busybox.net/downloads/binaries/1.35.0-x86_64-linux-musl/busybox" ;;
		aarch64|arm64) url="https://busybox.net/downloads/binaries/1.35.0-aarch64-linux-musl/busybox" ;;
		*) warn "No known static busybox download URL for arch '$arch'"; return 1 ;;
	esac
	bb_dir="$BUILD_DIR/tools"
	bb_dest="$bb_dir/busybox-$arch"
	mkdir -p "$bb_dir"
	if [ -x "$bb_dest" ]; then
		BUSYBOX_BIN="$bb_dest"
		ok "Using cached busybox: $BUSYBOX_BIN"
		return 0
	fi
	log "Downloading static busybox ($arch)..."
	if fetch_url "$url" "$bb_dest.tmp"; then
		chmod +x "$bb_dest.tmp"
		mv -f "$bb_dest.tmp" "$bb_dest"
		BUSYBOX_BIN="$bb_dest"
		ok "Downloaded busybox: $BUSYBOX_BIN"
		return 0
	fi
	rm -f "$bb_dest.tmp" 2>/dev/null || true
	warn "Failed to download busybox from $url"
	return 1
}

# ---------- args ----------
while [ $# -gt 0 ]; do
	case "$1" in
		--help|-h) usage; exit 0 ;;
		--kernel-config)
			[ $# -ge 2 ] || die "--kernel-config requires a path"
			KERNEL_CONFIG="$2"; shift 2 ;;
		--kernel-defconfig)
			[ $# -ge 2 ] || die "--kernel-defconfig requires a name"
			KERNEL_DEFCONFIG="$2"; shift 2 ;;
		--jobs)
			[ $# -ge 2 ] || die "--jobs requires a number"
			JOBS="$2"; shift 2 ;;
		--skip-kernel)
			SKIP_KERNEL=1; shift ;;
		--rebuild-initramfs)
			REBUILD_INITRAMFS=1; SKIP_KERNEL=1; shift ;;
		--install-deps)
			INSTALL_DEPS=1; shift ;;
		--output-dir)
			[ $# -ge 2 ] || die "--output-dir requires a path"
			OUTPUT_DIR="$2"; shift 2 ;;
		--iso-name)
			[ $# -ge 2 ] || die "--iso-name requires a name"
			ISO_NAME="$2"; shift 2 ;;
		*)
			die "Unknown argument: $1 (use --help)" ;;
	esac
done

KERNEL_SRC="${LEAFOLE_KERNEL_SRC:-$KERNEL_SRC_DEFAULT}"

# ---------- load version ----------
LEAFOLE_VERSION="0.4.2-dev"
LEAFOLE_CODENAME="Terminal Experience"
if [ -f "$CONFIG_FILE" ]; then
	# shellcheck disable=SC1090
	. "$CONFIG_FILE"
fi
[ -n "$ISO_NAME" ] || ISO_NAME="leafoleos-${LEAFOLE_VERSION}-x86_64.iso"

# ---------- environment / deps ----------
log "LeafoleOS build starting (${LEAFOLE_VERSION} ${LEAFOLE_CODENAME})"
log "Project root: $PROJECT_ROOT"
log "Kernel source: $KERNEL_SRC"
log "Output dir:    $OUTPUT_DIR"
log "ISO name:      $ISO_NAME"
log "Include apt/dpkg: ${LEAFOLE_INCLUDE_APT:-1}"

if [ "${INSTALL_DEPS:-0}" = "1" ]; then
	install_host_deps || warn "--install-deps failed (continuing; some deps may still be missing)"
fi

if grep -qi microsoft /proc/version 2>/dev/null; then
	warn "Running under WSL. Building artifacts may work, but boot testing should be done on a Linux host or with QEMU on Windows. (Boot tests are not performed by this script.)"
fi

HOST_ARCH="$(uname -m 2>/dev/null || echo unknown)"
case "$HOST_ARCH" in
	x86_64|amd64) TARGET_ARCH="x86_64" ;;
	*)
		warn "Host arch is '$HOST_ARCH'. This milestone targets x86_64 ISO output; cross-builds may require extra toolchain/config."
		TARGET_ARCH="x86_64"
		;;
esac

MISSING_INITRAMFS=()
MISSING_KERNEL=()
MISSING_ISO=()

for cmd in bash find mkdir cp ln chmod cat readlink sed awk grep sort tr date du stat file; do
	need_cmd "$cmd" || MISSING_INITRAMFS+=("$cmd")
done

CPIO_BIN=""
if need_cmd cpio; then CPIO_BIN="cpio";
elif need_cmd bsdcpio; then CPIO_BIN="bsdcpio";
elif need_cmd python3; then CPIO_BIN="python3-cpio";
else MISSING_INITRAMFS+=("cpio (or bsdcpio, or python3 fallback)"); fi

COMPRESS_BIN=""
COMPRESS_EXT=""
if need_cmd gzip; then COMPRESS_BIN="gzip"; COMPRESS_EXT="gz";
elif need_cmd xz; then COMPRESS_BIN="xz"; COMPRESS_EXT="xz";
else MISSING_INITRAMFS+=("gzip (or xz-utils)"); fi

# BusyBox (required for portable boot image)
ALLOW_HOST_FALLBACK="${LEAFOLE_ALLOW_HOST_FALLBACK:-0}"
ensure_busybox || true
if [ -n "$BUSYBOX_BIN" ] && [ -x "$BUSYBOX_BIN" ]; then
	log "Using busybox: $BUSYBOX_BIN"
else
	if [ "$ALLOW_HOST_FALLBACK" = "1" ] && need_cmd sh; then
		warn "No busybox found. Falling back to host binaries because LEAFOLE_ALLOW_HOST_FALLBACK=1 (initramfs may be unbootable)."
	else
		MISSING_INITRAMFS+=("busybox-static (or set LEAFOLE_BUSYBOX=/path/to/busybox; run --install-deps or allow auto-download)")
	fi
fi

# Kernel build deps (checked when we may build)
for cmd in make gcc ld bc flex bison perl; do
	need_cmd "$cmd" || MISSING_KERNEL+=("$cmd")
done
# pkg-config / headers are harder to detect portably; report common Debian packages.
# libelf/libssl/ncurses/dwarves checks are best-effort.
if ! need_cmd pkg-config; then
	: # not fatal by itself
fi
# Check for common header presence (best-effort)
if [ ! -e /usr/include/elf.h ] && [ ! -e /usr/local/include/elf.h ]; then
	MISSING_KERNEL+=("libelf-dev (elf.h not found)")
fi
if [ ! -e /usr/include/openssl/ssl.h ] && [ ! -e /usr/local/include/openssl/ssl.h ]; then
	MISSING_KERNEL+=("libssl-dev (openssl headers not found)")
fi
if [ ! -e /usr/include/ncurses.h ] && [ ! -e /usr/include/ncurses/ncurses.h ]; then
	# not required for non-menuconfig builds, but requested by milestone; warn as missing dep
	MISSING_KERNEL+=("libncurses-dev (ncurses headers not found)")
fi
if ! need_cmd pahole && ! need_cmd dwarves; then
	# pahole comes from dwarves; kernel build may require it depending on config
	MISSING_KERNEL+=("dwarves/pahole (recommended/required by some kernel configs)")
fi

# ISO deps (accept common names and explicit path overrides)
GRUB_MKRESCUE="${LEAFOLE_GRUB_MKRESCUE:-}"
if [ -n "$GRUB_MKRESCUE" ]; then
	if [ ! -x "$GRUB_MKRESCUE" ]; then
		MISSING_ISO+=("grub-mkrescue (LEAFOLE_GRUB_MKRESCUE is set but not executable: $GRUB_MKRESCUE)")
		GRUB_MKRESCUE=""
	fi
else
	for cmd in grub-mkrescue grub2-mkrescue; do
		if need_cmd "$cmd"; then GRUB_MKRESCUE="$(command -v "$cmd")"; break; fi
	done
fi
[ -n "$GRUB_MKRESCUE" ] || MISSING_ISO+=("grub-mkrescue (or grub2-mkrescue; from grub-common/grub-pc-bin)")

XORRISO="${LEAFOLE_XORRISO:-}"
if [ -n "$XORRISO" ]; then
	if [ ! -x "$XORRISO" ]; then
		MISSING_ISO+=("xorriso (LEAFOLE_XORRISO is set but not executable: $XORRISO)")
		XORRISO=""
	fi
else
	for cmd in xorriso xorrisofs; do
		if need_cmd "$cmd"; then XORRISO="$(command -v "$cmd")"; break; fi
	done
fi
[ -n "$XORRISO" ] || MISSING_ISO+=("xorriso")

if ! need_cmd mtools && ! need_cmd mformat; then
	MISSING_ISO+=("mtools")
fi

# grub-pc-bin provides i386-pc BIOS modules used by grub-mkrescue for BIOS-bootable ISO
GRUB_PC_DIR=""
for d in /usr/lib/grub/i386-pc /usr/share/grub/i386-pc /usr/local/lib/grub/i386-pc; do
	if [ -d "$d" ]; then GRUB_PC_DIR="$d"; break; fi
done
if [ -z "$GRUB_PC_DIR" ]; then
	MISSING_ISO+=("grub-pc-bin (grub i386-pc modules not found)")
fi

# curl/HTTPS (Milestone 0.3)
CURL_BIN="${LEAFOLE_CURL:-}"
if [ -z "$CURL_BIN" ] && need_cmd curl; then CURL_BIN="$(command -v curl)"; fi
CA_BUNDLE="${LEAFOLE_CA_BUNDLE:-}"
if [ -z "$CA_BUNDLE" ]; then
	for cand in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/cert.pem; do
		if [ -f "$cand" ]; then CA_BUNDLE="$cand"; break; fi
	done
fi
if [ -z "$CURL_BIN" ]; then
	MISSING_INITRAMFS+=("curl (install curl, or set LEAFOLE_CURL=/path/to/curl)")
fi
if [ -n "$CURL_BIN" ] && [ -z "$CA_BUNDLE" ]; then
	MISSING_INITRAMFS+=("ca-certificates (CA bundle not found; set LEAFOLE_CA_BUNDLE=/path/to/ca-bundle.crt)")
fi
if [ -n "$CURL_BIN" ] && ! need_cmd ldd; then
	MISSING_INITRAMFS+=("ldd (needed to copy curl shared library dependencies)")
fi


print_missing() {
	local title="$1"; shift
	local arr=("$@")
	if [ ${#arr[@]} -gt 0 ]; then
		err "$title"
		for m in "${arr[@]}"; do err "  - $m"; done
		return 1
	fi
	return 0
}

DEPS_OK=1
print_missing "Missing required tools for initramfs assembly:" "${MISSING_INITRAMFS[@]}" || DEPS_OK=0
print_missing "Missing required tools for ISO generation:" "${MISSING_ISO[@]}" || DEPS_OK=0

# Kernel deps are only fatal if we need to build kernel
if [ "$SKIP_KERNEL" -eq 0 ]; then
	# Only complain now if no existing kernel image; but we don't know yet. Check image first.
	:
fi

if [ "$DEPS_OK" -ne 1 ]; then
	err ""
	err "Debian/Ubuntu install (Milestone 0.3):"
	err "  sudo apt-get update"
	err "  sudo apt-get install build-essential bc flex bison libelf-dev libssl-dev libncurses-dev dwarves \\"
	err "    busybox-static cpio gzip xz-utils grub-pc-bin grub-common xorriso mtools"
	err ""
	err "No packages were installed and no host system changes were made by this script."
	exit 2
fi

# ---------- kernel config validation ----------
validate_required_kernel_config() {
	local cfg="$1"
	[ -f "$cfg" ] || die "Kernel config not found for validation: $cfg"
	# Minimal options required for initramfs boot + serial/TTY console.
	local required=(BLK_DEV_INITRD RD_GZIP DEVTMPFS DEVTMPFS_MOUNT)
	local missing=() opt val
	for opt in "${required[@]}"; do
		val="$(grep -E "^CONFIG_${opt}=" "$cfg" | head -n1 || true)"
		if [ "$val" != "CONFIG_${opt}=y" ]; then
			[ -n "$val" ] || val="# CONFIG_${opt} is not set"
			missing+=("CONFIG_${opt}=y (current: ${val})")
		fi
	done
	if [ "${#missing[@]}" -gt 0 ]; then
		err "Kernel config validation failed ($cfg): required built-in options missing."
		for m in "${missing[@]}"; do err "  - $m"; done
		return 1
	fi
	ok "Kernel config validation passed ($cfg)"
	return 0
}

# ---------- resolve kernel image / build decision ----------
[ -d "$KERNEL_SRC" ] || die "Kernel source not found at: $KERNEL_SRC (set LEAFOLE_KERNEL_SRC to override)"
[ -f "$KERNEL_SRC/Makefile" ] || die "Kernel source does not look valid (missing Makefile): $KERNEL_SRC"

KERNEL_BUILD_DIR="$BUILD_DIR/kernel-build"
BZIMAGE_REL="arch/x86/boot/bzImage"

find_kernel_image() {
	local candidates=(
		"$KERNEL_BUILD_DIR/$BZIMAGE_REL"
		"$KERNEL_SRC/$BZIMAGE_REL"
		"$KERNEL_SRC/arch/x86/boot/bzImage"
	)
	for c in "${candidates[@]}"; do
		if [ -n "$c" ] && [ -f "$c" ]; then
			printf '%s\n' "$c"
			return 0
		fi
	done
	return 1
}

EXISTING_KERNEL="$(find_kernel_image || true)"

if [ "$SKIP_KERNEL" -eq 0 ]; then
	if [ -n "$EXISTING_KERNEL" ]; then
		ok "Found existing kernel image: $EXISTING_KERNEL"
		# If an existing build config is present, validate required options. If missing, force rebuild.
		if [ -f "$KERNEL_BUILD_DIR/.config" ]; then
			if ! validate_required_kernel_config "$KERNEL_BUILD_DIR/.config"; then
				warn "Existing kernel image may not satisfy required config; forcing kernel rebuild to apply/fix config."
				EXISTING_KERNEL=""
			fi
		fi
		if [ -n "$EXISTING_KERNEL" ]; then
			log "Skipping kernel build (use --skip-kernel explicitly or remove/build as needed)."
		fi
	fi
	if [ -z "$EXISTING_KERNEL" ]; then
		log "No usable existing kernel image found. Kernel build is required."
		if [ ${#MISSING_KERNEL[@]} -gt 0 ]; then
			print_missing "Cannot build kernel: missing required tools/libs:" "${MISSING_KERNEL[@]}" || true
			err ""
			err "Debian/Ubuntu install:"
			err "  sudo apt-get install build-essential bc flex bison libelf-dev libssl-dev libncurses-dev dwarves"
			err "Or provide a prebuilt kernel image at: $KERNEL_SRC/$BZIMAGE_REL"
			err "Or re-run with --skip-kernel once a kernel image exists."
			exit 3
		fi
	fi
else
	log "Skipping kernel build (--skip-kernel / --rebuild-initramfs)."
	if [ -z "$EXISTING_KERNEL" ]; then
		warn "No existing kernel image found. ISO can still be assembled only if a kernel image is supplied later; this build will fail before ISO generation."
	fi
	if [ -f "$KERNEL_BUILD_DIR/.config" ]; then
		# Validate config when present even for skip-kernel builds; this catches stale/missing options.
		validate_required_kernel_config "$KERNEL_BUILD_DIR/.config" || die "Aborting: kernel config missing required options. Rebuild kernel (without --skip-kernel) after fixing config."
	fi
fi

# ---------- stage 1-4: kernel config/build ----------
if [ "$SKIP_KERNEL" -eq 0 ] && [ -z "$EXISTING_KERNEL" ]; then
	if [ -z "$JOBS" ]; then
		if need_cmd nproc; then JOBS="$(nproc)"; else JOBS=2; fi
	fi

	mkdir -p "$KERNEL_BUILD_DIR"
	log "Kernel build dir: $KERNEL_BUILD_DIR (keeps kernel source clean)"

	# Preserve any existing .config in build dir.
	if [ -n "$KERNEL_CONFIG" ]; then
		[ -f "$KERNEL_CONFIG" ] || die "Kernel config not found: $KERNEL_CONFIG"
		if [ -f "$KERNEL_BUILD_DIR/.config" ]; then
			cp -f "$KERNEL_BUILD_DIR/.config" "$KERNEL_BUILD_DIR/.config.leafole.bak"
			warn "Backed up existing $KERNEL_BUILD_DIR/.config to .config.leafole.bak"
		fi
		cp -f "$KERNEL_CONFIG" "$KERNEL_BUILD_DIR/.config"
		ok "Copied kernel config from $KERNEL_CONFIG"
		( cd "$KERNEL_SRC" && make O="$KERNEL_BUILD_DIR" olddefconfig ) || die "make olddefconfig failed"
	elif [ -f "$KERNEL_BUILD_DIR/.config" ]; then
		ok "Using existing kernel build config: $KERNEL_BUILD_DIR/.config"
		( cd "$KERNEL_SRC" && make O="$KERNEL_BUILD_DIR" olddefconfig ) || die "make olddefconfig failed"
	else
		log "No .config found; generating '$KERNEL_DEFCONFIG' (O=$KERNEL_BUILD_DIR)..."
		( cd "$KERNEL_SRC" && make O="$KERNEL_BUILD_DIR" "$KERNEL_DEFCONFIG" ) || die "make $KERNEL_DEFCONFIG failed"
	fi

	# Ensure required options for initramfs + serial console boot + basic networking (best-effort).
	CONFIG_TOOL="$KERNEL_SRC/scripts/config"
	if [ -x "$CONFIG_TOOL" ]; then
		log "Enforcing required kernel options for initramfs/serial/networking..."
		(
			cd "$KERNEL_SRC"
			"$CONFIG_TOOL" --file "$KERNEL_BUILD_DIR/.config" \
				-e 64BIT -e X86_64 \
				-e BLK_DEV_INITRD -e RD_GZIP \
				-e PROC_FS -e SYSFS -e TMPFS -e DEVTMPFS -e DEVTMPFS_MOUNT \
				-e PRINTK -e EARLY_PRINTK \
				-e TTY -e SERIAL_8250 -e SERIAL_8250_CONSOLE \
				-e BINFMT_ELF -e BINFMT_SCRIPT \
				-e PACKET -e UNIX -e INET -e NETDEVICES -e NET_CORE -e ETHERNET \
				-e NET_VENDOR_INTEL -e E1000 -e E1000E \
				-e NET_VENDOR_AMD -e PCNET32 \
				-e NET_VENDOR_REALTEK -e 8139TOO -e 8139CP \
				-e NET_FAILOVER -e VIRTIO_NET \
				-e PCI -e PCI_MSI -e ACPI \
				-e VIRTIO -e VIRTIO_PCI -e VIRTIO_PCI_LEGACY -e VIRTIO_BLK -e VIRTIO_CONSOLE \
				-e SCSI -e BLK_DEV_SD -e BLK_DEV_SR -e CHR_DEV_SG \
				-e ATA -e SATA_AHCI -e ATA_PIIX -e PATA_AMD -e PATA_OLDPIIX \
				-e NVME_CORE -e BLK_DEV_NVME \
				-e USB_SUPPORT -e USB -e USB_XHCI_HCD -e USB_EHCI_HCD -e USB_OHCI_HCD -e USB_UHCI_HCD -e USB_STORAGE -e USB_UAS \
				-e MMC -e MMC_BLOCK -e MMC_SDHCI -e MMC_SDHCI_PCI \
				-e VIRTIO_SCSI -e SCSI_VIRTIO \
				-e ISO9660_FS \
				-e CMDLINE_BOOL 2>/dev/null || true
			# Ensure no initramfs source is baked in.
			"$CONFIG_TOOL" --file "$KERNEL_BUILD_DIR/.config" --set-str INITRAMFS_SOURCE "" 2>/dev/null || true
		)
		( cd "$KERNEL_SRC" && make O="$KERNEL_BUILD_DIR" olddefconfig ) >/dev/null || die "make olddefconfig failed after config enforcement"
		ok "Kernel config prepared"
		validate_required_kernel_config "$KERNEL_BUILD_DIR/.config" || die "Aborting due to missing required kernel config options."
	else
		warn "scripts/config not found; skipping explicit option enforcement (defconfig/config will be used as-is)."
		validate_required_kernel_config "$KERNEL_BUILD_DIR/.config" || die "Aborting due to missing required kernel config options."
	fi

	log "Building kernel (jobs=$JOBS, target=bzImage)..."
	( cd "$KERNEL_SRC" && make O="$KERNEL_BUILD_DIR" -j"$JOBS" bzImage ) || die "Kernel build failed (see output above for compiler/config errors)"
	ok "Kernel build finished"

	EXISTING_KERNEL="$(find_kernel_image || true)"
	[ -n "$EXISTING_KERNEL" ] || die "Kernel build completed but no bzImage was found."
fi

[ -n "$EXISTING_KERNEL" ] && [ -f "$EXISTING_KERNEL" ] || die "No kernel image available. Provide/build a kernel or place bzImage at $KERNEL_SRC/$BZIMAGE_REL."
ok "Using kernel image: $EXISTING_KERNEL"


pack_initramfs() {
	# Emits cpio newc archive to stdout from current directory.
	if [ "$CPIO_BIN" = "cpio" ]; then
		find . -print0 | cpio --null -o --format=newc --owner=+0:+0 2>/dev/null
	elif [ "$CPIO_BIN" = "bsdcpio" ]; then
		find . -print0 | bsdcpio --null -o --format=newc --uid 0 --gid 0 2>/dev/null
	elif [ "$CPIO_BIN" = "python3-cpio" ]; then
		python3 - <<'PYCPIO'
import os, sys, stat
def pad4(n): return (4 - (n % 4)) % 4
def cpio_newc(files):
    out = bytearray()
    ino = 1
    for path in files:
        st = os.lstat(path)
        name = path.encode('utf-8') + b'\x00'
        if stat.S_ISLNK(st.st_mode):
            data = os.readlink(path).encode('utf-8')
        elif stat.S_ISREG(st.st_mode):
            with open(path,'rb') as f: data = f.read()
        else:
            data = b''
        uid = 0
        gid = 0
        hdr = "070701{ino:08x}{mode:08x}{uid:08x}{gid:08x}{nlink:08x}{mtime:08x}{filesize:08x}{devmajor:08x}{devminor:08x}{rdevmajor:08x}{rdevminor:08x}{namesize:08x}{check:08x}".format(
            ino=ino%0xFFFFFFFF, mode=st.st_mode, uid=uid, gid=gid,
            nlink=st.st_nlink, mtime=int(st.st_mtime), filesize=len(data),
            devmajor=0, devminor=0, rdevmajor=0, rdevminor=0, namesize=len(name), check=0
        ).encode('ascii')
        out += hdr + name + (b'\x00'*pad4(len(hdr)+len(name)))
        out += data + (b'\x00'*pad4(len(data)))
        ino += 1
    # trailer
    for path in ['TRAILER!!!']:
        name = path.encode('utf-8') + b'\x00'
        hdr = ("070701" + "00000000"*13).encode('ascii')
        # fix namesize
        hdr = ("070701" + ("00000000"*12) + format(len(name),'08x') + "00000000").encode('ascii')
        out += hdr + name + (b'\x00'*pad4(len(hdr)+len(name)))
    # pad to 512
    out += b'\x00' * ((512 - (len(out) % 512)) % 512)
    sys.stdout.buffer.write(out)

files=[]
for root,dirs,fnames in os.walk('.'):
    dirs.sort(); fnames.sort()
    files.append(root)
    for d in dirs: files.append(os.path.join(root,d))
    for f in fnames: files.append(os.path.join(root,f))
# normalize and dedupe while preserving order
seen=set(); norm=[]
for p in files:
    if p == '.': p='.'
    if p not in seen:
        seen.add(p); norm.append(p)
cpio_newc(norm)
PYCPIO
	else
		die "No supported cpio packer available"
	fi
}

list_initramfs() {
	# Reads compressed initramfs from $1 and prints member names.
	local arc="$1"
	if [ "$COMPRESS_BIN" = "gzip" ]; then
		gzip -dc "$arc"
	else
		xz -dc "$arc"
	fi | (
		if need_cmd cpio; then
			cpio -t 2>/dev/null
		elif need_cmd bsdcpio; then
			bsdcpio -it 2>/dev/null
		elif need_cmd python3; then
			python3 - <<'PYLIST'
import sys
data=sys.stdin.buffer.read()
i=0; names=[]
while i+110 <= len(data):
    if data[i:i+6] not in (b'070701',b'070702'):
        # try to align
        j=data.find(b'070701', i+1)
        if j==-1: break
        i=j
        continue
    hdr=data[i:i+110]
    namesize=int(hdr[94:102],16)
    filesize=int(hdr[54:62],16)
    name_start=i+110
    name_end=name_start+namesize
    name=data[name_start:name_end].rstrip(b'\x00').decode('utf-8','ignore')
    if name == 'TRAILER!!!':
        break
    names.append(name)
    # pad header+name to 4, then data padded to 4
    def pad4(n): return (4 - (n % 4)) % 4
    i = name_end + pad4(110+namesize)
    i = i + filesize + pad4(filesize)
for n in names:
    print(n)
PYLIST
		else
			return 1
		fi
	)
}
# ---------- stage 5-6: initramfs assembly + validation ----------
log "Assembling initramfs..."

INITRAMFS_WORK_ABS="$(cd -- "$(dirname -- "$INITRAMFS_WORK")" && pwd)/$(basename -- "$INITRAMFS_WORK")"
case "$INITRAMFS_WORK_ABS" in
	"$BUILD_DIR"/initramfs) ;;
	*) die "Refusing to use unexpected initramfs work dir: $INITRAMFS_WORK_ABS" ;;
esac

mkdir -p "$INITRAMFS_WORK"
find "$INITRAMFS_WORK" -mindepth 1 -maxdepth 1 ! -name '.gitkeep' -exec rm -rf -- {} +

mkdir -p \
	"$INITRAMFS_WORK/bin" "$INITRAMFS_WORK/sbin" \
	"$INITRAMFS_WORK/etc/leafole" "$INITRAMFS_WORK/usr/bin" "$INITRAMFS_WORK/usr/sbin" \
	"$INITRAMFS_WORK/usr/share/leafole" \
	"$INITRAMFS_WORK/proc" "$INITRAMFS_WORK/sys" "$INITRAMFS_WORK/dev" \
	"$INITRAMFS_WORK/run" "$INITRAMFS_WORK/tmp" "$INITRAMFS_WORK/root" "$INITRAMFS_WORK/home" "$INITRAMFS_WORK/var/log"
chmod 1777 "$INITRAMFS_WORK/tmp"
chmod 0700 "$INITRAMFS_WORK/root"

# Required LeafoleOS payload
cp -f "$OS_DIR/init/init" "$INITRAMFS_WORK/init"
cp -f "$OS_DIR/shell/leafole-shell" "$INITRAMFS_WORK/usr/bin/leafole-shell"
cp -f "$OS_DIR/interface/banner.sh" "$INITRAMFS_WORK/usr/share/leafole/banner.sh"
cp -f "$OS_DIR/network/init-network.sh" "$INITRAMFS_WORK/usr/share/leafole/init-network.sh"
cp -f "$CONFIG_FILE" "$INITRAMFS_WORK/etc/leafole/leafole.conf"
chmod 0755 "$INITRAMFS_WORK/init" "$INITRAMFS_WORK/usr/bin/leafole-shell" "$INITRAMFS_WORK/usr/share/leafole/init-network.sh"
chmod 0644 "$INITRAMFS_WORK/usr/share/leafole/banner.sh" "$INITRAMFS_WORK/etc/leafole/leafole.conf"
ln -sf /usr/bin/leafole-shell "$INITRAMFS_WORK/bin/leafole-shell"

# LeafoleOS userspace tools (sysfetch, man wrapper, lm file manager)
mkdir -p "$INITRAMFS_WORK/usr/bin" "$INITRAMFS_WORK/usr/share/man"
if [ -d "$OS_DIR/bin" ]; then
	for _tool in "$OS_DIR/bin"/*; do
		[ -f "$_tool" ] || continue
		cp -f "$_tool" "$INITRAMFS_WORK/usr/bin/$(basename "$_tool")"
		chmod 0755 "$INITRAMFS_WORK/usr/bin/$(basename "$_tool")"
	done
fi
if [ -d "$OS_DIR/man" ]; then
	cp -a "$OS_DIR/man/." "$INITRAMFS_WORK/usr/share/man/"
	# Ensure man8 section exists (Debian/Ubuntu layout: /usr/share/man/man8)
	if [ -d "$OS_DIR/man/man8" ]; then
		mkdir -p "$INITRAMFS_WORK/usr/share/man/man8"
		cp -a "$OS_DIR/man/man8/." "$INITRAMFS_WORK/usr/share/man/man8/"
	fi
fi
# mc compatibility name (lightweight lm implementation)
if [ -x "$INITRAMFS_WORK/usr/bin/lm" ] && [ ! -e "$INITRAMFS_WORK/usr/bin/mc" ]; then
	ln -sf lm "$INITRAMFS_WORK/usr/bin/mc"
fi

cat > "$INITRAMFS_WORK/etc/os-release" <<OSREL
NAME="LeafoleOS"
PRETTY_NAME="LeafoleOS ${LEAFOLE_VERSION} (${LEAFOLE_CODENAME})"
ID=leafoleos
VERSION_ID="${LEAFOLE_VERSION}"
VERSION="${LEAFOLE_VERSION} (${LEAFOLE_CODENAME})"
HOME_URL="https://github.com/leafolelabs/LeafoleOS"
OSREL

cat > "$INITRAMFS_WORK/etc/passwd" <<'PASSWD'
root:x:0:0:LeafoleOS root:/root:/usr/bin/leafole-shell
PASSWD
cat > "$INITRAMFS_WORK/etc/group" <<'GROUP'
root:x:0:
tty:x:5:
GROUP
printf 'leafoleos\n' > "$INITRAMFS_WORK/etc/hostname"
cat > "$INITRAMFS_WORK/etc/hosts" <<'HOSTS'
127.0.0.1	localhost leafoleos
::1		localhost ip6-localhost ip6-loopback
HOSTS
cat > "$INITRAMFS_WORK/etc/nsswitch.conf" <<'NSS'
hosts: files dns
networks: files
NSS
cat > "$INITRAMFS_WORK/etc/resolv.conf" <<'DNS'
# Populated at boot by init-network.sh (DHCP) or kept as fallback.
nameserver 1.1.1.1
nameserver 8.8.8.8
DNS

install_busybox() {
	local bb="$1"
	[ -x "$bb" ] || die "BusyBox binary is not executable: $bb"
	cp -f "$bb" "$INITRAMFS_WORK/bin/busybox"
	chmod 0755 "$INITRAMFS_WORK/bin/busybox"

	local applets=""
	if "$bb" --list > /tmp/leafole-bb-list.$$ 2>/dev/null; then
		applets="$(tr '\n' ' ' < /tmp/leafole-bb-list.$$)"
		rm -f /tmp/leafole-bb-list.$$
	fi
	if [ -z "$applets" ]; then
		applets="sh ash ls cat echo cp mv rm mkdir rmdir ln pwd mount umount dmesg ps kill uname hostname clear reboot poweroff halt sync sleep grep sed awk head tail less more vi date find du df free id whoami env printf test [ true false switch_root"
	fi
	for app in $applets; do
		[ "$app" = "init" ] && continue
		[ -e "$INITRAMFS_WORK/bin/$app" ] || ln -sf busybox "$INITRAMFS_WORK/bin/$app"
	done
	[ -e "$INITRAMFS_WORK/bin/sh" ] || ln -sf busybox "$INITRAMFS_WORK/bin/sh"
}

install_host_fallback() {
	warn "Packaging host shell/utilities as fallback (non-portable)."
	local shbin=""
	for bin in /bin/sh /usr/bin/sh /bin/dash /bin/bash; do
		if [ -x "$bin" ]; then shbin="$bin"; break; fi
	done
	[ -n "$shbin" ] || die "No usable host shell found for fallback."
	cp -f "$shbin" "$INITRAMFS_WORK/bin/sh"
	chmod 0755 "$INITRAMFS_WORK/bin/sh"
	for cmd in mount umount mkdir ls cat echo cp mv rm ln pwd uname hostname clear reboot poweroff halt sync sleep ps dmesg grep sed awk head tail date find chmod kill; do
		local p
		p="$(command -v "$cmd" 2>/dev/null || true)"
		[ -n "$p" ] && [ -x "$p" ] && [ ! -e "$INITRAMFS_WORK/bin/$cmd" ] && cp -f "$p" "$INITRAMFS_WORK/bin/$cmd" 2>/dev/null || true
	done
}

copy_runtime_libs() {
	# Copy a binary and its shared library dependencies into initramfs.
	local bin="$1" destbin="$2"
	[ -x "$bin" ] || return 1
	mkdir -p "$(dirname "$INITRAMFS_WORK$destbin")"
	cp -f "$bin" "$INITRAMFS_WORK$destbin"
	chmod 0755 "$INITRAMFS_WORK$destbin"

	# Interpreter (dynamic linker)
	local interp
	interp="$(readelf -l "$bin" 2>/dev/null | awk '/interpreter/ {gsub(/[\[\]]/,"",$NF); print $NF; exit}')"
	if [ -n "$interp" ] && [ -e "$interp" ]; then
		mkdir -p "$INITRAMFS_WORK$(dirname "$interp")"
		cp -L "$interp" "$INITRAMFS_WORK$interp" 2>/dev/null || true
	fi

	# Shared libs from ldd
	ldd "$bin" 2>/dev/null | awk '/=> \// {print $3} /ld-linux/ && $1 ~ /^\// {print $1}' | while IFS= read -r lib; do
		[ -n "$lib" ] && [ -e "$lib" ] || continue
		mkdir -p "$INITRAMFS_WORK$(dirname "$lib")"
		cp -L "$lib" "$INITRAMFS_WORK$lib" 2>/dev/null || true
	done
}

copy_one_lib_file() {
	local lib="$1"
	[ -n "$lib" ] && [ -e "$lib" ] || return 0
	mkdir -p "$INITRAMFS_WORK$(dirname "$lib")"
	cp -L "$lib" "$INITRAMFS_WORK$lib" 2>/dev/null || true
}

copy_termcap_terminfo() {
	# Minimal terminfo entries needed by nano/top/less on common consoles.
	local ti_src="" base
	for ti_src in /usr/share/terminfo /lib/terminfo /etc/terminfo; do
		[ -d "$ti_src" ] && break
		ti_src=""
	done
	[ -n "$ti_src" ] || { warn "No terminfo directory found on host"; return 0; }
	mkdir -p "$INITRAMFS_WORK/usr/share/terminfo"
	for term in linux linux-16color xterm xterm-256color xterm-color vt100 vt102 vt220 ansi dumb screen screen-256color tmux tmux-256color; do
		# terminfo layout is usually <first-char>/<term>
		base="$(printf '%s' "$term" | cut -c1)"
		if [ -f "$ti_src/$base/$term" ]; then
			mkdir -p "$INITRAMFS_WORK/usr/share/terminfo/$base"
			cp -f "$ti_src/$base/$term" "$INITRAMFS_WORK/usr/share/terminfo/$base/$term"
		fi
	done
	# Some programs look here too
	[ -d "$INITRAMFS_WORK/usr/share/terminfo" ] && mkdir -p "$INITRAMFS_WORK/lib" && ln -sfn ../usr/share/terminfo "$INITRAMFS_WORK/lib/terminfo" 2>/dev/null || true
}

install_curl() {
	[ -n "$CURL_BIN" ] && [ -x "$CURL_BIN" ] || return 1
	log "Installing curl: $CURL_BIN"
	copy_runtime_libs "$CURL_BIN" "/usr/bin/curl"

	# DNS resolver NSS modules commonly needed by glibc programs
	for lib in /usr/lib/x86_64-linux-gnu/libnss_dns.so.2 /usr/lib/x86_64-linux-gnu/libnss_files.so.2 /usr/lib/x86_64-linux-gnu/libresolv.so.2 /lib/x86_64-linux-gnu/libnss_dns.so.2 /lib/x86_64-linux-gnu/libnss_files.so.2 /lib/x86_64-linux-gnu/libresolv.so.2; do
		copy_one_lib_file "$lib"
	done

	# CA certificates
	if [ -n "$CA_BUNDLE" ] && [ -f "$CA_BUNDLE" ]; then
		mkdir -p "$INITRAMFS_WORK/etc/ssl/certs"
		cp -f "$CA_BUNDLE" "$INITRAMFS_WORK/etc/ssl/certs/ca-certificates.crt"
		chmod 0644 "$INITRAMFS_WORK/etc/ssl/certs/ca-certificates.crt"
		# Common paths expected by OpenSSL/libcurl builds
		mkdir -p "$INITRAMFS_WORK/etc/ssl"
		ln -sf /etc/ssl/certs/ca-certificates.crt "$INITRAMFS_WORK/etc/ssl/cert.pem" 2>/dev/null || true
		mkdir -p "$INITRAMFS_WORK/usr/lib/ssl"
		ln -sf /etc/ssl/certs/ca-certificates.crt "$INITRAMFS_WORK/usr/lib/ssl/cert.pem" 2>/dev/null || true
		ln -sf /etc/ssl/certs "$INITRAMFS_WORK/usr/lib/ssl/certs" 2>/dev/null || true
	fi

	# Copy LeafoleOS man pages (man1-9, man7/leafole, man8/apt/apt-get/dpkg).
	mkdir -p "$INITRAMFS_WORK/usr/share/man"
	cp -a "$OS_DIR/man/." "$INITRAMFS_WORK/usr/share/man/"
	if [ -d "$OS_DIR/man/man8" ]; then
		mkdir -p "$INITRAMFS_WORK/usr/share/man/man8"
		cp -a "$OS_DIR/man/man8/." "$INITRAMFS_WORK/usr/share/man/man8/"
	fi

	# Validate curl deps were copied (static check; no runtime execution).
	missing_libs="$(ldd "$CURL_BIN" 2>/dev/null | awk '/not found/ {print $1}')"
	if [ -n "$missing_libs" ]; then
		err "curl has missing shared libraries on host:"
		printf '%s
' "$missing_libs" >&2
		return 1
	fi
	[ -x "$INITRAMFS_WORK/usr/bin/curl" ] || return 1
	[ -f "$INITRAMFS_WORK/etc/ssl/certs/ca-certificates.crt" ] || warn "CA bundle not present in initramfs; HTTPS validation may fail"
	ok "Installed curl and runtime dependencies"
}

install_apt_dpkg() {
	# Best-effort packaging of host apt/dpkg toolchain for a compatible live environment.
	# This uses host binaries/libs (same architecture) and does not install packages during build.
	local bins=(
		/usr/bin/apt /usr/bin/apt-get /usr/bin/apt-cache /usr/bin/apt-config /usr/bin/apt-mark /usr/bin/apt-cdrom /usr/bin/apt-key
		/usr/bin/dpkg /usr/bin/dpkg-deb /usr/bin/dpkg-query /usr/bin/dpkg-divert /usr/bin/dpkg-statoverride /usr/bin/dpkg-trigger /usr/bin/dpkg-realpath /usr/bin/dpkg-split /usr/bin/dpkg-maintscript-helper /usr/bin/update-alternatives
		/usr/bin/gpgv /usr/bin/gpg /usr/bin/tar /usr/bin/xz /usr/bin/gzip /usr/bin/bzip2 /usr/bin/lz4 /usr/bin/zstd /usr/bin/find /usr/bin/sort /usr/bin/md5sum /usr/bin/sha256sum
	)
	local b
	for b in "${bins[@]}"; do
		if [ -x "$b" ]; then
			copy_runtime_libs "$b" "$b" || true
		fi
	done

	# apt methods/helpers and dpkg helpers
	mkdir -p "$INITRAMFS_WORK/usr/lib/apt/methods" "$INITRAMFS_WORK/usr/lib/apt" "$INITRAMFS_WORK/usr/lib/dpkg" "$INITRAMFS_WORK/usr/libexec/dpkg" "$INITRAMFS_WORK/var/lib/dpkg/info" "$INITRAMFS_WORK/var/lib/dpkg/updates"
	for p in /usr/lib/apt/methods/* /usr/lib/apt/apt-helper /usr/lib/apt/apt-extracttemplates /usr/lib/apt/planners /usr/lib/apt/solvers; do
		[ -e "$p" ] || continue
		if [ -d "$p" ]; then
			mkdir -p "$INITRAMFS_WORK$p"
			cp -a "$p/." "$INITRAMFS_WORK$p/" 2>/dev/null || true
		else
			mkdir -p "$INITRAMFS_WORK$(dirname "$p")"
			cp -a "$p" "$INITRAMFS_WORK$p" 2>/dev/null || true
			[ -x "$p" ] && copy_runtime_libs "$p" "$p" 2>/dev/null || true
		fi
	done
	for p in /usr/libexec/dpkg/* /usr/lib/dpkg/*; do
		[ -e "$p" ] || continue
		if [ -d "$p" ]; then
			mkdir -p "$INITRAMFS_WORK$p"
			cp -a "$p/." "$INITRAMFS_WORK$p/" 2>/dev/null || true
		else
			mkdir -p "$INITRAMFS_WORK$(dirname "$p")"
			cp -a "$p" "$INITRAMFS_WORK$p" 2>/dev/null || true
			[ -x "$p" ] && copy_runtime_libs "$p" "$p" 2>/dev/null || true
		fi
	done

	# Keyrings (host + any debian/ubuntu keyrings present)
	mkdir -p "$INITRAMFS_WORK/usr/share/keyrings" "$INITRAMFS_WORK/etc/apt/trusted.gpg.d" "$INITRAMFS_WORK/etc/apt/keyrings"
	for k in /usr/share/keyrings/* /etc/apt/trusted.gpg.d/*; do
		[ -e "$k" ] || continue
		mkdir -p "$INITRAMFS_WORK$(dirname "$k")"
		cp -a "$k" "$INITRAMFS_WORK$k" 2>/dev/null || true
	done

	# APT/dpkg dirs
	mkdir -p \
		"$INITRAMFS_WORK/etc/apt/apt.conf.d" "$INITRAMFS_WORK/etc/apt/preferences.d" "$INITRAMFS_WORK/etc/apt/sources.list.d" \
		"$INITRAMFS_WORK/var/lib/apt/lists/partial" "$INITRAMFS_WORK/var/cache/apt/archives/partial" \
		"$INITRAMFS_WORK/var/lib/dpkg" "$INITRAMFS_WORK/var/lib/dpkg/alternatives" "$INITRAMFS_WORK/var/lib/dpkg/info" "$INITRAMFS_WORK/var/lib/dpkg/updates" \
		"$INITRAMFS_WORK/var/log/apt" "$INITRAMFS_WORK/var/log/dpkg"

	# Minimal apt config
	cat > "$INITRAMFS_WORK/etc/apt/apt.conf.d/01leafoleos" <<'APTCONF'
APT::Install-Recommends "0";
APT::Install-Suggests "0";
Acquire::Languages "none";
APT::Get::Assume-Yes "false";
APT::Sandbox::User "root";
Dir::State::status "/var/lib/dpkg/status";
APTCONF

	# Sources: Debian stable (requested). Use official keyring when available.
	# If only Ubuntu keyrings are available (common on the build host), also configure
	# a host-compatible Ubuntu source as fallback because the bundled apt/dpkg binaries
	# and libraries come from the build host and may be ABI-incompatible with Debian packages.
	if [ -f /usr/share/keyrings/debian-archive-keyring.gpg ]; then
		cat > "$INITRAMFS_WORK/etc/apt/sources.list.d/debian.sources" <<'SRC'
Types: deb
URIs: http://deb.debian.org/debian
Suites: stable stable-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://security.debian.org/debian-security
Suites: stable-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SRC
	elif [ -f /usr/share/keyrings/ubuntu-archive-keyring.gpg ]; then
		# Host-compatible fallback (documented limitation: host is Ubuntu, no Debian keyring present at build time).
		cat > "$INITRAMFS_WORK/etc/apt/sources.list.d/ubuntu.sources" <<'SRC'
Types: deb
URIs: http://archive.ubuntu.com/ubuntu
Suites: resolute resolute-updates resolute-security
Components: main universe
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
SRC
		cat > "$INITRAMFS_WORK/etc/apt/sources.list.d/debian.sources.disabled" <<'SRC'
# Debian stable (requested) - disabled because debian-archive-keyring.gpg was not present on build host.
# Install/provide /usr/share/keyrings/debian-archive-keyring.gpg and rename to debian.sources to enable.
Types: deb
URIs: http://deb.debian.org/debian
Suites: stable stable-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SRC
	else
		cat > "$INITRAMFS_WORK/etc/apt/sources.list" <<'SRC'
deb http://deb.debian.org/debian stable main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security stable-security main contrib non-free non-free-firmware
SRC
	fi

	# dpkg status/arch (minimal). Use host arch.
	local dpkg_arch
	dpkg_arch="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
	printf '%s\n' "$dpkg_arch" > "$INITRAMFS_WORK/var/lib/dpkg/arch"
	: > "$INITRAMFS_WORK/var/lib/dpkg/status"
	: > "$INITRAMFS_WORK/var/lib/dpkg/available"
	echo "1.0" > "$INITRAMFS_WORK/var/lib/dpkg/status-old" 2>/dev/null || true
	mkdir -p "$INITRAMFS_WORK/var/lib/dpkg/triggers"
	: > "$INITRAMFS_WORK/var/lib/dpkg/diversions"
	: > "$INITRAMFS_WORK/var/lib/dpkg/statoverride"

	# dpkg/apt expect some common dirs
	mkdir -p "$INITRAMFS_WORK/usr/share/dpkg" "$INITRAMFS_WORK/etc/dpkg/dpkg.cfg.d"
	if [ -d /usr/share/dpkg ]; then
		cp -a /usr/share/dpkg/. "$INITRAMFS_WORK/usr/share/dpkg/" 2>/dev/null || true
	fi
	if [ -f /etc/dpkg/dpkg.cfg ]; then
		cp -f /etc/dpkg/dpkg.cfg "$INITRAMFS_WORK/etc/dpkg/dpkg.cfg" 2>/dev/null || true
	fi

	# Ensure CA certs for HTTPS apt methods too
	if [ -n "$CA_BUNDLE" ] && [ -f "$CA_BUNDLE" ]; then
		mkdir -p "$INITRAMFS_WORK/etc/ssl/certs"
		cp -f "$CA_BUNDLE" "$INITRAMFS_WORK/etc/ssl/certs/ca-certificates.crt" 2>/dev/null || true
	fi

	# Runtime shell tools often used by maintainer scripts (best effort)
	for tool in bash sh tar gzip xz unxz dpkg-deb sed awk grep find sort cut tr head tail wc rm cp mv ln mkdir chmod chown touch uname stat readlink; do
		local tp
		tp="$(command -v "$tool" 2>/dev/null || true)"
		[ -n "$tp" ] && [ -x "$tp" ] || continue
		if [ ! -e "$INITRAMFS_WORK$tp" ]; then
			copy_runtime_libs "$tp" "$tp" 2>/dev/null || true
		fi
	done

	# Validate critical apt/dpkg presence
	[ -x "$INITRAMFS_WORK/usr/bin/apt-get" ] || { warn "apt-get not installed in initramfs (missing host binary?)"; return 1; }
	[ -x "$INITRAMFS_WORK/usr/bin/apt" ] || warn "apt frontend binary missing in initramfs"
	[ -x "$INITRAMFS_WORK/usr/bin/dpkg" ] || { warn "dpkg not installed in initramfs (missing host binary?)"; return 1; }
	[ -x "$INITRAMFS_WORK/usr/bin/dpkg-deb" ] || warn "dpkg-deb missing in initramfs"
	[ -x "$INITRAMFS_WORK/usr/bin/dpkg-query" ] || warn "dpkg-query missing in initramfs"
	[ -x "$INITRAMFS_WORK/usr/lib/apt/methods/http" ] || warn "APT http method missing in initramfs"
	[ -s "$INITRAMFS_WORK/var/lib/dpkg/status" ] || true
	ok "Installed apt/dpkg toolchain (host-compatible) and initialized package database structure"
}

if [ -n "$BUSYBOX_BIN" ] && [ -x "$BUSYBOX_BIN" ]; then
	install_busybox "$BUSYBOX_BIN"
	ok "Installed busybox: $BUSYBOX_BIN"
else
	[ "${LEAFOLE_ALLOW_HOST_FALLBACK:-0}" = "1" ] || die "No busybox available and host fallback not allowed."
	install_host_fallback
fi

if [ -n "$CURL_BIN" ] && [ -x "$CURL_BIN" ]; then
	install_curl || warn "Failed to install curl into initramfs"
else
	warn "curl not installed in initramfs (missing host curl)."
fi

if [ "${LEAFOLE_INCLUDE_APT:-1}" = "1" ]; then
	install_apt_dpkg || warn "Failed to fully install apt/dpkg toolchain (continuing; terminal image may lack package manager)"
else
	warn "Skipping apt/dpkg packaging (LEAFOLE_INCLUDE_APT=0)"
fi

install_terminal_tools() {
	# Real terminal tools (host-compatible binaries + runtime libs). Best-effort but validated.
	local bins=(
		/usr/bin/nano
		/usr/bin/less
		/usr/bin/ps /usr/bin/top /usr/bin/uptime /usr/bin/free /usr/bin/vmstat /usr/bin/watch /usr/bin/pgrep /usr/bin/pkill /usr/bin/pwdx /usr/bin/tload
		/usr/bin/clear /usr/bin/reset
	)
	local b
	for b in "${bins[@]}"; do
		if [ -x "$b" ]; then
			copy_runtime_libs "$b" "$b" || true
		fi
	done
	# Install host man only if LeafoleOS did not provide its own lightweight man wrapper.
	if [ ! -x "$INITRAMFS_WORK/usr/bin/man" ] && [ -x /usr/bin/man ]; then
		copy_runtime_libs /usr/bin/man /usr/bin/man || true
	fi

	# man-db runtime helpers/lib dir
	mkdir -p "$INITRAMFS_WORK/usr/lib/man-db" "$INITRAMFS_WORK/usr/libexec" "$INITRAMFS_WORK/var/cache/man" "$INITRAMFS_WORK/etc"
	for p in /usr/lib/man-db/* /usr/libexec/man-db* /etc/manpath.config; do
		[ -e "$p" ] || continue
		if [ -d "$p" ]; then
			mkdir -p "$INITRAMFS_WORK$p"
			cp -a "$p/." "$INITRAMFS_WORK$p/" 2>/dev/null || true
		else
			mkdir -p "$INITRAMFS_WORK$(dirname "$p")"
			cp -a "$p" "$INITRAMFS_WORK$p" 2>/dev/null || true
			[ -x "$p" ] && copy_runtime_libs "$p" "$p" 2>/dev/null || true
		fi
	done

	# Nano syntax files (small, useful). Keep only a minimal subset if present.
	mkdir -p "$INITRAMFS_WORK/usr/share/nano"
	if [ -d /usr/share/nano ]; then
		for f in /usr/share/nano/*.nanorc; do
			[ -f "$f" ] || continue
			cp -f "$f" "$INITRAMFS_WORK/usr/share/nano/" 2>/dev/null || true
		done
	fi
	# Basic nanorc
	if [ ! -f "$INITRAMFS_WORK/etc/nanorc" ]; then
		cat > "$INITRAMFS_WORK/etc/nanorc" <<'NANORC'
set linenumbers
set mouse
set softwrap
include "/usr/share/nano/*.nanorc"
NANORC
	fi

	copy_termcap_terminfo

	# Validation (warn by default, fail if explicitly required)
	[ -x "$INITRAMFS_WORK/usr/bin/nano" ] || warn "nano missing from initramfs"
	[ -x "$INITRAMFS_WORK/usr/bin/less" ] || warn "less missing from initramfs (man pager fallback may be limited)"
	[ -x "$INITRAMFS_WORK/usr/bin/top" ] || warn "top missing from initramfs (BusyBox top may still exist)"
	[ -x "$INITRAMFS_WORK/usr/bin/ps" ] || warn "ps missing from initramfs (BusyBox ps may still exist)"
	ok "Installed terminal tools (nano/man/less/procps where available)"
}

install_terminal_tools || warn "Failed to install terminal tools (continuing)"

install_expanded_userspace() {
	# 0.6.0 Expanded Userspace: package additional terminal tools (best-effort).
	# Prefer host binaries (same pattern as existing build) and fallback to extracted debs.
	local extra_root="${LEAFOLE_EXTRA_PKGS:-/tmp/leafoleos-pkgs}"
	local b

	copy_bin_if_present() {
		local src="$1" dest="$2"
		[ -x "$src" ] || return 1
		copy_runtime_libs "$src" "$dest" 2>/dev/null || return 1
		return 0
	}

	# Resolve binary: host first, then extracted package root.
	resolve_bin() {
		local name="$1" host="$2" fallback="$3"
		if [ -n "$host" ] && [ -x "$host" ]; then echo "$host"; return 0; fi
		if [ -n "$fallback" ] && [ -x "$fallback" ]; then echo "$fallback"; return 0; fi
		command -v "$name" 2>/dev/null && return 0
		return 1
	}

	# bash (needed for scripts/pipelines compatibility)
	for src in /usr/bin/bash /bin/bash "$extra_root/usr/bin/bash"; do
		[ -x "$src" ] && copy_bin_if_present "$src" /usr/bin/bash && break
	done
	[ -x "$INITRAMFS_WORK/usr/bin/bash" ] && [ ! -e "$INITRAMFS_WORK/bin/bash" ] && ln -sf ../usr/bin/bash "$INITRAMFS_WORK/bin/bash" 2>/dev/null || true

	# git
	if ! [ -x "$INITRAMFS_WORK/usr/bin/git" ]; then
		for src in /usr/bin/git "$extra_root/usr/bin/git"; do
			[ -x "$src" ] && copy_bin_if_present "$src" /usr/bin/git && break
		done
	fi
	# git helpers
	if [ -d /usr/lib/git-core ]; then
		mkdir -p "$INITRAMFS_WORK/usr/lib/git-core"
		for p in /usr/lib/git-core/*; do
			[ -e "$p" ] || continue
			if [ -d "$p" ]; then mkdir -p "$INITRAMFS_WORK$p"; cp -a "$p/." "$INITRAMFS_WORK$p/" 2>/dev/null || true
			else cp -a "$p" "$INITRAMFS_WORK$p" 2>/dev/null || true; [ -x "$p" ] && copy_runtime_libs "$p" "$p" 2>/dev/null || true; fi
		done
	fi
	[ -d "$extra_root/usr/lib/git-core" ] && mkdir -p "$INITRAMFS_WORK/usr/lib/git-core" && cp -a "$extra_root/usr/lib/git-core/." "$INITRAMFS_WORK/usr/lib/git-core/" 2>/dev/null || true
	for p in /usr/share/git-core /usr/libexec/git-core; do [ -d "$p" ] && mkdir -p "$INITRAMFS_WORK$p" && cp -a "$p/." "$INITRAMFS_WORK$p/" 2>/dev/null || true; done

	# vim-tiny
	if ! [ -x "$INITRAMFS_WORK/usr/bin/vim.tiny" ]; then
		for src in /usr/bin/vim.tiny "$extra_root/usr/bin/vim.tiny"; do
			[ -x "$src" ] && copy_bin_if_present "$src" /usr/bin/vim.tiny && break
		done
	fi
	if [ -x "$INITRAMFS_WORK/usr/bin/vim.tiny" ] && [ ! -e "$INITRAMFS_WORK/usr/bin/vim" ]; then
		ln -sf vim.tiny "$INITRAMFS_WORK/usr/bin/vim" 2>/dev/null || true
	fi
	for p in /usr/share/vim/vim91 /usr/share/vim/vim90 /usr/share/vim/vim82 "$extra_root/usr/share/vim/vim91" "$extra_root/usr/share/vim/vim90"; do
		[ -d "$p" ] && mkdir -p "$INITRAMFS_WORK$p" && cp -a "$p/." "$INITRAMFS_WORK$p/" 2>/dev/null || true
	done
	for p in /etc/vim/vimrc.tiny "$extra_root/etc/vim/vimrc.tiny"; do
		[ -f "$p" ] && mkdir -p "$INITRAMFS_WORK/etc/vim" && cp -f "$p" "$INITRAMFS_WORK/etc/vim/vimrc.tiny" 2>/dev/null || true
	done

	# wget (real binary preferred over busybox applet)
	for src in /usr/bin/wget "$extra_root/usr/bin/wget"; do
		[ -x "$src" ] && copy_bin_if_present "$src" /usr/bin/wget && break
	done

	# simple binaries
	for spec in \
		"tree:/usr/bin/tree:$extra_root/usr/bin/tree" \
		"file:/usr/bin/file:$extra_root/usr/bin/file" \
		"zip:/usr/bin/zip:$extra_root/usr/bin/zip" \
		"unzip:/usr/bin/unzip:$extra_root/usr/bin/unzip" \
		"tmux:/usr/bin/tmux:$extra_root/usr/bin/tmux" \
		"htop:/usr/bin/htop:$extra_root/usr/bin/htop" \
		"lsof:/usr/bin/lsof:$extra_root/usr/bin/lsof" \
		"strace:/usr/bin/strace:$extra_root/usr/bin/strace" \
		"ethtool:/usr/sbin/ethtool:$extra_root/usr/sbin/ethtool" \
		"smartctl:/usr/sbin/smartctl:$extra_root/usr/sbin/smartctl" \
		"lspci:/usr/bin/lspci:$extra_root/usr/bin/lspci" \
		"lsusb:/usr/bin/lsusb:$extra_root/usr/bin/lsusb" \
		"iotop-c:/usr/sbin/iotop-c:$extra_root/usr/sbin/iotop-c"; do
		name="${spec%%:*}"; rest="${spec#*:}"; hostp="${rest%%:*}"; fb="${rest#*:}"
		dest="/usr/bin/$name"
		case "$name" in ethtool|smartctl|iotop-c) dest="/usr/sbin/$name" ;; esac
		[ -x "$INITRAMFS_WORK$dest" ] && continue
		for src in "$hostp" "$fb"; do
			[ -x "$src" ] && copy_bin_if_present "$src" "$dest" && break
		done
	done

	# traceroute (binary name may be traceroute-nanog)
	if ! [ -x "$INITRAMFS_WORK/usr/bin/traceroute" ]; then
		for src in /usr/bin/traceroute /usr/bin/traceroute-nanog "$extra_root/usr/bin/traceroute-nanog" "$extra_root/usr/bin/traceroute"; do
			[ -x "$src" ] && copy_bin_if_present "$src" /usr/bin/traceroute && break
		done
	fi

	# iotop convenience symlink
	if [ -x "$INITRAMFS_WORK/usr/sbin/iotop-c" ] && [ ! -e "$INITRAMFS_WORK/usr/sbin/iotop" ]; then
		ln -sf iotop-c "$INITRAMFS_WORK/usr/sbin/iotop" 2>/dev/null || true
	fi
	if [ -x "$INITRAMFS_WORK/usr/sbin/iotop" ] && [ ! -e "$INITRAMFS_WORK/usr/bin/iotop" ]; then
		mkdir -p "$INITRAMFS_WORK/usr/bin"; ln -sf ../sbin/iotop "$INITRAMFS_WORK/usr/bin/iotop" 2>/dev/null || true
	fi

	# kmod tools (prefer host, also present in busybox)
	for t in lsmod modprobe modinfo insmod rmmod depmod; do
		for src in "/usr/sbin/$t" "/usr/bin/$t" "/sbin/$t" "/bin/$t" "$extra_root/usr/sbin/$t" "$extra_root/usr/bin/$t"; do
			[ -x "$src" ] && copy_bin_if_present "$src" "/usr/sbin/$t" && break
		done
	done

	# data files
	for f in /usr/share/misc/magic.mgc "$extra_root/usr/share/misc/magic.mgc" /usr/lib/file/magic.mgc "$extra_root/usr/lib/file/magic.mgc"; do
		[ -f "$f" ] && mkdir -p "$INITRAMFS_WORK$(dirname "$f")" && cp -f "$f" "$INITRAMFS_WORK$f" 2>/dev/null || true
	done
	for f in /usr/share/misc/pci.ids /usr/share/misc/pci.ids.gz "$extra_root/usr/share/misc/pci.ids" "$extra_root/usr/share/misc/pci.ids.gz"; do
		[ -f "$f" ] && mkdir -p "$INITRAMFS_WORK/usr/share/misc" && cp -f "$f" "$INITRAMFS_WORK/usr/share/misc/" 2>/dev/null || true
	done
	for f in /usr/share/misc/usb.ids /usr/share/misc/usb.ids.gz "$extra_root/usr/share/misc/usb.ids" "$extra_root/usr/share/misc/usb.ids.gz" /var/lib/usbutils/usb.ids "$extra_root/var/lib/usbutils/usb.ids"; do
		[ -f "$f" ] && mkdir -p "$INITRAMFS_WORK$(dirname "$f")" && cp -f "$f" "$INITRAMFS_WORK$(dirname "$f")/" 2>/dev/null || true
	done
	for p in /usr/share/smartmontools "$extra_root/usr/share/smartmontools"; do
		[ -d "$p" ] && mkdir -p "$INITRAMFS_WORK$p" && cp -a "$p/." "$INITRAMFS_WORK$p/" 2>/dev/null || true
	done
	for p in /usr/share/hwdata "$extra_root/usr/share/hwdata"; do
		[ -d "$p" ] && mkdir -p "$INITRAMFS_WORK$p" && cp -a "$p/." "$INITRAMFS_WORK$p/" 2>/dev/null || true
	done

	# Copy shared libs from extracted package root (covers libs missing on host ldd)
	if [ -d "$extra_root/usr/lib/x86_64-linux-gnu" ]; then
		mkdir -p "$INITRAMFS_WORK/usr/lib/x86_64-linux-gnu"
		for lib in "$extra_root/usr/lib/x86_64-linux-gnu"/*.so*; do
			[ -e "$lib" ] || continue
			_base="$(basename "$lib")"
			[ -e "$INITRAMFS_WORK/usr/lib/x86_64-linux-gnu/$_base" ] && continue
			cp -a "$lib" "$INITRAMFS_WORK/usr/lib/x86_64-linux-gnu/$_base" 2>/dev/null || true
		done
	fi
	if [ -d "$extra_root/lib/x86_64-linux-gnu" ]; then
		mkdir -p "$INITRAMFS_WORK/lib/x86_64-linux-gnu"
		for lib in "$extra_root/lib/x86_64-linux-gnu"/*.so*; do
			[ -e "$lib" ] || continue
			_base="$(basename "$lib")"
			[ -e "$INITRAMFS_WORK/lib/x86_64-linux-gnu/$_base" ] && continue
			cp -a "$lib" "$INITRAMFS_WORK/lib/x86_64-linux-gnu/$_base" 2>/dev/null || true
		done
	fi

	ok "Installed expanded userspace tools (0.6 best-effort)"
}

install_expanded_userspace || warn "Failed to install expanded userspace tools (continuing)"

install_installer_runtime() {
	# Additive: tools needed by los-install (disk install / GRUB / mkfs / copy).
	# Best-effort; warns on missing host tools.
	local bins=(
		/usr/sbin/sfdisk /usr/sbin/fdisk /usr/sbin/cfdisk
		/usr/sbin/mkfs.ext4 /usr/sbin/mke2fs /usr/sbin/mkfs.vfat /usr/sbin/mkswap
		/usr/sbin/e2fsck /usr/sbin/fsck.ext4 /usr/sbin/fsck /usr/sbin/resize2fs
		/usr/sbin/blkid /usr/bin/lsblk /usr/bin/findmnt
		/usr/bin/rsync /usr/bin/file /usr/bin/partprobe
		/usr/sbin/grub-install /usr/sbin/grub-bios-setup /usr/bin/grub-editenv /usr/sbin/grub-probe
		/usr/bin/lsb_release
		/usr/bin/chpasswd /usr/sbin/chpasswd /usr/sbin/useradd /usr/sbin/adduser /usr/sbin/usermod
	)
	local b
	for b in "${bins[@]}"; do
		if [ -x "$b" ]; then
			copy_runtime_libs "$b" "$b" || true
		fi
	done

	# GRUB modules/data needed by grub-install for BIOS i386-pc.
	for d in /usr/lib/grub/i386-pc /usr/share/grub; do
		if [ -d "$d" ]; then
			mkdir -p "$INITRAMFS_WORK$d"
			cp -a "$d/." "$INITRAMFS_WORK$d/" 2>/dev/null || true
			ok "Copied grub data: $d"
		fi
	done

	# Ensure basic sbin symlinks exist for installer use.
	for t in mkfs.ext4 mke2fs e2fsck fsck.ext4 sfdisk fdisk mkswap grub-install grub-bios-setup; do
		if [ -x "$INITRAMFS_WORK/usr/sbin/$t" ] && [ ! -e "$INITRAMFS_WORK/sbin/$t" ]; then
			mkdir -p "$INITRAMFS_WORK/sbin"
			ln -sf "../usr/sbin/$t" "$INITRAMFS_WORK/sbin/$t" 2>/dev/null || true
		fi
		if [ -x "$INITRAMFS_WORK/usr/bin/$t" ] && [ ! -e "$INITRAMFS_WORK/bin/$t" ]; then
			ln -sf "../usr/bin/$t" "$INITRAMFS_WORK/bin/$t" 2>/dev/null || true
		fi
	done

	# Validation (non-fatal warnings).
	[ -x "$INITRAMFS_WORK/usr/sbin/mkfs.ext4" ] || warn "mkfs.ext4 missing from initramfs (disk install cannot format ext4)"
	[ -x "$INITRAMFS_WORK/usr/sbin/sfdisk" ] || [ -x "$INITRAMFS_WORK/usr/sbin/fdisk" ] || warn "sfdisk/fdisk missing from initramfs (disk install cannot partition)"
	[ -x "$INITRAMFS_WORK/usr/sbin/grub-install" ] || warn "grub-install missing from initramfs (disk install cannot install bootloader)"
	[ -d "$INITRAMFS_WORK/usr/lib/grub/i386-pc" ] || warn "grub i386-pc modules missing from initramfs"
	ok "Installed installer runtime tools (best-effort)"
}

if [ "${LEAFOLE_INCLUDE_INSTALLER:-1}" = "1" ]; then
	install_installer_runtime || warn "Failed to install installer runtime tools (continuing)"
fi


# Validate required executables exist in initramfs.
REQUIRED_CMDS=(sh mount umount uname hostname cat ls ps dmesg clear reboot poweroff ip ping udhcpc)
for cmd in "${REQUIRED_CMDS[@]}"; do
	if [ ! -x "$INITRAMFS_WORK/bin/$cmd" ] && [ ! -L "$INITRAMFS_WORK/bin/$cmd" ] && [ ! -x "$INITRAMFS_WORK/usr/bin/$cmd" ]; then
		# last-chance copy from host only for fallback mode
		if [ "${LEAFOLE_ALLOW_HOST_FALLBACK:-0}" = "1" ] && command -v "$cmd" >/dev/null 2>&1; then
			cp -f "$(command -v "$cmd")" "$INITRAMFS_WORK/bin/$cmd" 2>/dev/null || true
		fi
	fi
	[ -x "$INITRAMFS_WORK/bin/$cmd" ] || [ -L "$INITRAMFS_WORK/bin/$cmd" ] || [ -x "$INITRAMFS_WORK/usr/bin/$cmd" ] || die "Required command missing from initramfs: $cmd"
done
[ -x "$INITRAMFS_WORK/init" ] || die "Initramfs /init is not executable"
[ -x "$INITRAMFS_WORK/usr/bin/leafole-shell" ] || die "LeafoleOS shell is not executable"
[ -x "$INITRAMFS_WORK/usr/share/leafole/init-network.sh" ] || die "Network init script missing from initramfs"
if [ -n "$CURL_BIN" ]; then
	[ -x "$INITRAMFS_WORK/usr/bin/curl" ] || die "curl was requested/found on host but is missing from initramfs"
fi
if [ "${LEAFOLE_INCLUDE_APT:-1}" = "1" ]; then
	[ -x "$INITRAMFS_WORK/usr/bin/apt-get" ] || warn "apt-get missing from initramfs"
	[ -x "$INITRAMFS_WORK/usr/bin/dpkg" ] || warn "dpkg missing from initramfs"
	[ -f "$INITRAMFS_WORK/var/lib/dpkg/status" ] || warn "dpkg status DB missing from initramfs"
	[ -d "$INITRAMFS_WORK/etc/apt" ] || warn "/etc/apt missing from initramfs"
fi
ok "Initramfs payload validated (required executables present)"

mkdir -p "$OUTPUT_DIR"
INITRAMFS_OUT="$OUTPUT_DIR/leafoleos-initramfs.cpio.${COMPRESS_EXT}"
log "Packing initramfs -> $INITRAMFS_OUT"
(
	cd "$INITRAMFS_WORK"
	pack_initramfs
) | "$COMPRESS_BIN" -9 > "$INITRAMFS_OUT"
[ -s "$INITRAMFS_OUT" ] || die "Initramfs archive is empty: $INITRAMFS_OUT"
ok "Initramfs created: $INITRAMFS_OUT ($(du -h "$INITRAMFS_OUT" | awk '{print $1}'))"

# Validate archive contents before proceeding.
LIST_FILE="/tmp/leafole-initramfs-list.$$"
list_initramfs "$INITRAMFS_OUT" > "$LIST_FILE" 2>/dev/null || true
grep -Eq '(^\./init$|^init$)' "$LIST_FILE" || { rm -f "$LIST_FILE"; die "Initramfs validation failed: /init missing from archive"; }
grep -Eq '(^\./usr/bin/leafole-shell$|^usr/bin/leafole-shell$)' "$LIST_FILE" || { rm -f "$LIST_FILE"; die "Initramfs validation failed: leafole-shell missing"; }
grep -Eq '(^\./etc/leafole/leafole.conf$|^etc/leafole/leafole.conf$)' "$LIST_FILE" || { rm -f "$LIST_FILE"; die "Initramfs validation failed: config missing"; }
grep -Eq '(^\./usr/share/leafole/init-network.sh$|^usr/share/leafole/init-network.sh$)' "$LIST_FILE" || { rm -f "$LIST_FILE"; die "Initramfs validation failed: init-network.sh missing"; }
grep -Eq '(^\./bin/sh$|^bin/sh$)' "$LIST_FILE" || { rm -f "$LIST_FILE"; die "Initramfs validation failed: /bin/sh missing"; }
if [ "${LEAFOLE_INCLUDE_APT:-1}" = "1" ]; then
	grep -Eq '(^\./usr/bin/apt-get$|^usr/bin/apt-get$)' "$LIST_FILE" || warn "Initramfs archive missing apt-get"
	grep -Eq '(^\./usr/bin/dpkg$|^usr/bin/dpkg$)' "$LIST_FILE" || warn "Initramfs archive missing dpkg"
	grep -Eq '(^\./var/lib/dpkg/status$|^var/lib/dpkg/status$)' "$LIST_FILE" || warn "Initramfs archive missing dpkg status DB"
	grep -Eq '(^\./etc/apt/apt.conf.d/01leafoleos$|^etc/apt/apt.conf.d/01leafoleos$)' "$LIST_FILE" || warn "Initramfs archive missing apt config"
fi
rm -f "$LIST_FILE"
ok "Initramfs archive contents validated"

# Hard verification: ensure packaged shell matches current source (prevents stale artifact reuse).
verify_initramfs_file_match() {
	local archive="$1" member="$2" source_file="$3"
	local tmp extracted
	tmp="$(mktemp -d /tmp/leafole-initramfs-verify.XXXXXX)" || die "Failed to create temp dir for initramfs verification"
	mkdir -p "$tmp/out"
	(
		cd "$tmp/out"
		case "$COMPRESS_BIN" in
			gzip) gzip -dc "$archive" ;;
			xz) xz -dc "$archive" ;;
			*) "$COMPRESS_BIN" -dc "$archive" ;;
		esac | cpio -id --quiet "$member" "./$member" 2>/dev/null
	) || { rm -rf "$tmp"; die "Failed to extract $member from $archive for verification"; }
	extracted="$tmp/out/$member"
	[ -f "$extracted" ] || extracted="$tmp/out/./$member"
	[ -f "$extracted" ] || { rm -rf "$tmp"; die "Verification failed: $member not found after extraction from $archive"; }
	if ! cmp -s "$source_file" "$extracted"; then
		echo "[leafole-build][ERROR] Packaged file does not match source: $member" >&2
		echo "  source: $source_file" >&2
		echo "  source sha256: $(sha256sum "$source_file" | awk '{print $1}')" >&2
		echo "  packaged sha256: $(sha256sum "$extracted" | awk '{print $1}')" >&2
		rm -rf "$tmp"
		die "Initramfs verification failed: stale or incorrect $member"
	fi
	rm -rf "$tmp"
	ok "Verified initramfs payload matches source: $member"
}

verify_initramfs_file_match "$INITRAMFS_OUT" "usr/bin/leafole-shell" "$OS_DIR/shell/leafole-shell"
verify_initramfs_file_match "$INITRAMFS_OUT" "init" "$OS_DIR/init/init"
verify_initramfs_file_match "$INITRAMFS_OUT" "usr/share/leafole/init-network.sh" "$OS_DIR/network/init-network.sh"


# ---------- stage 7-9: ISO staging + generation + validation ----------
log "Staging ISO tree..."

ISO_WORK="$ISO_DIR"
mkdir -p "$ISO_WORK/boot/grub"
# safe cleanup only inside Build/iso
find "$ISO_WORK" -mindepth 1 -maxdepth 1 ! -name '.gitkeep' -exec rm -rf -- {} +
mkdir -p "$ISO_WORK/boot/grub"

KERNEL_OUT="$OUTPUT_DIR/bzImage"
cp -f "$EXISTING_KERNEL" "$KERNEL_OUT"
chmod 0644 "$KERNEL_OUT"
ok "Kernel artifact staged: $KERNEL_OUT ($(du -h "$KERNEL_OUT" | awk '{print $1}'))"

cp -f "$KERNEL_OUT" "$ISO_WORK/boot/bzImage"
cp -f "$INITRAMFS_OUT" "$ISO_WORK/boot/initramfs.cpio.gz"
chmod 0644 "$ISO_WORK/boot/bzImage" "$ISO_WORK/boot/initramfs.cpio.gz"

# Hard verification: ISO staging must contain the exact initramfs just built.
cmp -s "$INITRAMFS_OUT" "$ISO_WORK/boot/initramfs.cpio.gz" || die "ISO staging verification failed: staged initramfs differs from built initramfs"
ok "Verified staged ISO initramfs matches built initramfs"

# GRUB config (branding + serial + kernel params)
# Default kernel cmdline (as requested): earlycon + tty0 + verbose logging.
LEAFOLE_KERNEL_CMDLINE="earlycon=uart,io,0x3f8,115200 console=tty0 ignore_loglevel loglevel=8"
cat > "$ISO_WORK/boot/grub/grub.cfg" <<GRUB
set default=0
set timeout=5

# Serial console support (headless / QEMU -nographic).
serial --unit=0 --speed=115200 --word=8 --parity=no --stop=1
terminal_input console serial
terminal_output console serial

menuentry "LeafoleOS — Terminal (default)" {
    echo "Loading LeafoleOS kernel..."
    linux /boot/bzImage ${LEAFOLE_KERNEL_CMDLINE}
    echo "Loading LeafoleOS initramfs..."
    initrd /boot/initramfs.cpio.gz
}

menuentry "LeafoleOS — Terminal (verbose)" {
    echo "Loading LeafoleOS kernel (verbose)..."
    linux /boot/bzImage ${LEAFOLE_KERNEL_CMDLINE}
    echo "Loading LeafoleOS initramfs..."
    initrd /boot/initramfs.cpio.gz
}
GRUB
ok "GRUB config written: $ISO_WORK/boot/grub/grub.cfg"


# Validate staging.
[ -s "$ISO_WORK/boot/bzImage" ] || die "ISO staging missing kernel image"
[ -s "$ISO_WORK/boot/initramfs.cpio.gz" ] || die "ISO staging missing initramfs"
[ -s "$ISO_WORK/boot/grub/grub.cfg" ] || die "ISO staging missing grub.cfg"
ok "ISO staging validated"

ISO_OUT="$OUTPUT_DIR/$ISO_NAME"
log "Generating bootable ISO -> $ISO_OUT"

# grub-mkrescue needs xorriso and mtools; already checked.
[ -n "${GRUB_MKRESCUE:-}" ] || die "Internal error: GRUB_MKRESCUE is not set (dependency validation should have failed earlier)."
[ -x "$GRUB_MKRESCUE" ] || die "grub-mkrescue not found/executable: $GRUB_MKRESCUE"
[ -n "${XORRISO:-}" ] || die "Internal error: XORRISO is not set (dependency validation should have failed earlier)."
[ -x "$XORRISO" ] || die "xorriso not found/executable: $XORRISO"
VOLID="LEAFOLEOS"
log "Using grub-mkrescue: $GRUB_MKRESCUE"
"$GRUB_MKRESCUE" -o "$ISO_OUT" "$ISO_WORK" -volid "$VOLID" 2>&1 | sed 's/^/[grub-mkrescue] /' || die "ISO generation failed ($GRUB_MKRESCUE/xorriso error)"

[ -s "$ISO_OUT" ] || die "ISO generation produced empty file: $ISO_OUT"
ok "ISO created: $ISO_OUT ($(du -h "$ISO_OUT" | awk '{print $1}'))"

# ---------- ISO integrity/static validation ----------
log "Validating ISO structure (static checks only; no boot/QEMU)..."
ISO_LIST="/tmp/leafole-iso-list.$$"
[ -n "${XORRISO:-}" ] && [ -x "$XORRISO" ] || die "xorriso not available for ISO validation: ${XORRISO:-<unset>}"
if "$XORRISO" -indev "$ISO_OUT" -find / -name '*' 2>/dev/null > "$ISO_LIST"; then
	grep -q '/boot/bzImage' "$ISO_LIST" || { rm -f "$ISO_LIST"; die "ISO validation failed: /boot/bzImage missing"; }
	grep -q '/boot/initramfs.cpio.gz' "$ISO_LIST" || { rm -f "$ISO_LIST"; die "ISO validation failed: /boot/initramfs.cpio.gz missing"; }
	grep -q '/boot/grub/grub.cfg' "$ISO_LIST" || { rm -f "$ISO_LIST"; die "ISO validation failed: /boot/grub/grub.cfg missing"; }
	# BIOS boot catalog presence is typical for grub-mkrescue output.
	if grep -q '/boot/grub/i386-pc/eltorito.img' "$ISO_LIST"; then
		ok "ISO contains BIOS El Torito boot image"
	else
		warn "El Torito boot image not found in ISO listing (may vary by grub-mkrescue layout)"
	fi
	rm -f "$ISO_LIST"
	ok "ISO structure validated"

	# Hard verification: extract initramfs from ISO and compare to built initramfs and source shell.
	ISO_EXTRACT_DIR="/tmp/leafole-iso-verify.$$"
	mkdir -p "$ISO_EXTRACT_DIR"
	"$XORRISO" -osirrox on -indev "$ISO_OUT" -extract /boot/initramfs.cpio.gz "$ISO_EXTRACT_DIR/initramfs.cpio.gz" >/tmp/leafole-iso-xorriso.$$ 2>&1 \
		|| { rm -f /tmp/leafole-iso-xorriso.$$; rm -rf "$ISO_EXTRACT_DIR"; die "ISO validation failed: could not extract /boot/initramfs.cpio.gz from ISO"; }
	rm -f /tmp/leafole-iso-xorriso.$$
	cmp -s "$INITRAMFS_OUT" "$ISO_EXTRACT_DIR/initramfs.cpio.gz" || {
		echo "[leafole-build][ERROR] ISO initramfs does not match built initramfs" >&2
		echo "  build initramfs sha256: $(sha256sum "$INITRAMFS_OUT" | awk '{print $1}')" >&2
		echo "  iso   initramfs sha256: $(sha256sum "$ISO_EXTRACT_DIR/initramfs.cpio.gz" | awk '{print $1}')" >&2
		rm -rf "$ISO_EXTRACT_DIR"
		die "ISO validation failed: initramfs inside ISO differs from built initramfs"
	}
	ok "Verified ISO initramfs matches built initramfs"

	# Also verify the shell inside the ISO initramfs matches current source.
	(
		cd "$ISO_EXTRACT_DIR"
		mkdir -p out
		cd out
		case "$COMPRESS_BIN" in
			gzip) gzip -dc "$ISO_EXTRACT_DIR/initramfs.cpio.gz" ;;
			xz) xz -dc "$ISO_EXTRACT_DIR/initramfs.cpio.gz" ;;
			*) "$COMPRESS_BIN" -dc "$ISO_EXTRACT_DIR/initramfs.cpio.gz" ;;
		esac | cpio -id --quiet "usr/bin/leafole-shell" 2>/dev/null
	) || { rm -rf "$ISO_EXTRACT_DIR"; die "ISO validation failed: could not extract shell from ISO initramfs"; }
	cmp -s "$OS_DIR/shell/leafole-shell" "$ISO_EXTRACT_DIR/out/usr/bin/leafole-shell" || {
		echo "[leafole-build][ERROR] Shell inside ISO initramfs does not match source" >&2
		echo "  source sha256: $(sha256sum "$OS_DIR/shell/leafole-shell" | awk '{print $1}')" >&2
		echo "  iso shell sha256: $(sha256sum "$ISO_EXTRACT_DIR/out/usr/bin/leafole-shell" | awk '{print $1}')" >&2
		rm -rf "$ISO_EXTRACT_DIR"
		die "ISO validation failed: stale shell inside ISO initramfs"
	}
	rm -rf "$ISO_EXTRACT_DIR"
	ok "Verified shell inside ISO initramfs matches source"
else
	rm -f "$ISO_LIST"
	warn "Could not inspect ISO contents with xorriso; file exists but structural listing check was skipped."
fi

# ---------- metadata ----------
BUILD_INFO="$OUTPUT_DIR/build-info.txt"
ISO_SIZE_BYTES="$(stat -c '%s' "$ISO_OUT" 2>/dev/null || stat -f '%z' "$ISO_OUT" 2>/dev/null || echo unknown)"
ISO_SHA256="$(sha256sum "$ISO_OUT" 2>/dev/null | awk '{print $1}' || shasum -a 256 "$ISO_OUT" 2>/dev/null | awk '{print $1}' || echo unavailable)"
{
	echo "LeafoleOS build artifact"
	echo "milestone=0.4.2-dev"
	echo "date_utc=$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date)"
	echo "host_arch=$(uname -m)"
	echo "target_arch=$TARGET_ARCH"
	echo "kernel_source=$KERNEL_SRC"
	echo "kernel_image=$KERNEL_OUT"
	echo "initramfs=$INITRAMFS_OUT"
	echo "iso=$ISO_OUT"
	echo "iso_size_bytes=$ISO_SIZE_BYTES"
	echo "iso_sha256=$ISO_SHA256"
	echo "busybox=${BUSYBOX_BIN:-host-fallback}"
	echo "version=$LEAFOLE_VERSION"
	echo "codename=$LEAFOLE_CODENAME"
} > "$BUILD_INFO"
ok "Wrote build metadata: $BUILD_INFO"

# ---------- summary ----------
echo ""
echo "========================================="
echo " LeafoleOS build complete"
echo "========================================="
echo " Kernel:    $KERNEL_OUT"
echo " Initramfs: $INITRAMFS_OUT"
echo " ISO:       $ISO_OUT"
echo " ISO size:  $(du -h "$ISO_OUT" | awk '{print $1}') ($ISO_SIZE_BYTES bytes)"
echo " SHA256:    $ISO_SHA256"
echo " Metadata:  $BUILD_INFO"
echo ""
echo "QEMU test (NOT executed by this script):"
echo "  qemu-system-x86_64 -cdrom \"$ISO_OUT\" -m 2048 -serial stdio"
echo ""
echo "IMPORTANT: No boot test was performed. Do not claim boot success without a real boot test."
echo "========================================="
