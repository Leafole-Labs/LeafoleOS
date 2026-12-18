#!/bin/sh
# LeafoleOS Plasma boot handoff (runs from initramfs)
# Mounts a separate graphical rootfs (squashfs) from boot media and switches into it.

[ -r /etc/leafole/leafole.conf ] && . /etc/leafole/leafole.conf
[ -r /usr/share/leafole/banner.sh ] && . /usr/share/leafole/banner.sh
command -v leafole_status >/dev/null 2>&1 || leafole_status() { printf ' [%s] %s\n' "$1" "$2"; }

LOG=/run/leafole-plasma.log
: > "$LOG" 2>/dev/null || LOG=/tmp/leafole-plasma.log
log() { printf '%s %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo now)" "$*" >>"$LOG" 2>/dev/null || true; }

have() { command -v "$1" >/dev/null 2>&1; }

find_boot_media() {
	# Try common CDROM/block devices. ISO is expected to contain /leafole/rootfs.squashfs.
	mkdir -p /mnt/bootmedia 2>/dev/null || true
	for dev in /dev/sr0 /dev/cdrom /dev/sr1 /dev/vda /dev/sda /dev/nvme0n1 /dev/sd* /dev/vd*; do
		[ -b "$dev" ] || continue
		umount /mnt/bootmedia 2>/dev/null || true
		if mount -o ro "$dev" /mnt/bootmedia >>"$LOG" 2>&1; then
			if [ -f /mnt/bootmedia/leafole/rootfs.squashfs ]; then
				echo "$dev"
				return 0
			fi
			umount /mnt/bootmedia 2>/dev/null || true
		fi
	done
	return 1
}

main() {
	leafole_status wait "Starting LeafoleOS graphical handoff (KDE Plasma)..."
	log "Plasma handoff started"

	if [ ! -f /proc/filesystems ]; then
		leafole_status fail "No /proc/filesystems; cannot continue"
		return 1
	fi

	DEV="$(find_boot_media || true)"
	if [ -z "$DEV" ]; then
		leafole_status fail "Graphical rootfs not found on boot media (/leafole/rootfs.squashfs)"
		log "Boot media not found"
		echo "Tip: boot the Terminal option, or rebuild ISO with Plasma rootfs included." >&2
		return 1
	fi
	leafole_status ok "Found boot media: $DEV"
	log "Found boot media $DEV"

	mkdir -p /newroot /mnt/rootfs 2>/dev/null || true
	if ! grep -qw squashfs /proc/filesystems 2>/dev/null; then
		leafole_status fail "Kernel has no squashfs support (needed for Plasma rootfs)"
		log "squashfs not supported by kernel"
		return 1
	fi
	if ! mount -t squashfs -o ro /mnt/bootmedia/leafole/rootfs.squashfs /mnt/rootfs >>"$LOG" 2>&1; then
		leafole_status fail "Failed to mount rootfs.squashfs (corrupt image or mount error)"
		log "mount squashfs failed"
		return 1
	fi
	leafole_status ok "Mounted graphical rootfs (squashfs)"

	# Prepare newroot: bind-mount squashfs and tmpfs overlays for writable areas.
	mount --bind /mnt/rootfs /newroot >>"$LOG" 2>&1 || {
		leafole_status fail "Could not bind-mount graphical rootfs"
		return 1
	}
	mkdir -p /newroot/run /newroot/tmp /newroot/var/tmp /newroot/root /newroot/proc /newroot/sys /newroot/dev /newroot/etc >>"$LOG" 2>&1 || true
	mount -t tmpfs tmpfs /newroot/run >>"$LOG" 2>&1 || true
	mount -t tmpfs tmpfs /newroot/tmp >>"$LOG" 2>&1 || true
	mount -t tmpfs tmpfs /newroot/var/tmp >>"$LOG" 2>&1 || true
	mount --bind /dev /newroot/dev >>"$LOG" 2>&1 || true
	mount -t proc proc /newroot/proc >>"$LOG" 2>&1 || true
	mount -t sysfs sysfs /newroot/sys >>"$LOG" 2>&1 || true
	mkdir -p /newroot/dev/pts 2>/dev/null || true
	mount -t devpts devpts /newroot/dev/pts >>"$LOG" 2>&1 || true
	# pass network state
	cp -f /etc/resolv.conf /newroot/etc/resolv.conf 2>/dev/null || true
	cp -f /etc/hosts /newroot/etc/hosts 2>/dev/null || true
	cp -f /etc/hostname /newroot/etc/hostname 2>/dev/null || true

	if [ ! -x /newroot/usr/lib/leafole/leafole-plasma-session ]; then
		log "rootfs missing /usr/lib/leafole/leafole-plasma-session"
		leafole_status fail "Graphical rootfs is missing Plasma startup script"
		echo "Missing /usr/lib/leafole/leafole-plasma-session in graphical rootfs" >&2
		return 1
	fi

	leafole_status ok "Handing off to graphical rootfs..."
	log "exec switch_root/chroot"
	if have switch_root; then
		exec switch_root /newroot /usr/lib/leafole/leafole-plasma-session
	fi
	exec chroot /newroot /usr/lib/leafole/leafole-plasma-session
}

main "$@" || {
	echo ""
	echo "[FAIL] Plasma boot could not start. Returning to terminal..."
	echo "See log: $LOG"
	return 1
}
