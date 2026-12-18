#!/bin/sh
# LeafoleOS networking initialization
# Called by /init after /proc, /sys, /dev and /run are mounted.

[ -r /etc/leafole/leafole.conf ] && . /etc/leafole/leafole.conf
[ -r /usr/share/leafole/banner.sh ] && . /usr/share/leafole/banner.sh
command -v leafole_status >/dev/null 2>&1 || leafole_status() { printf ' [%s] %s\n' "$1" "$2"; }

LOG=/run/leafole-network.log
mkdir -p /run 2>/dev/null || true
: > "$LOG" 2>/dev/null || LOG=/tmp/leafole-network.log

log() {
	printf '%s %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo now)" "$*" >> "$LOG" 2>/dev/null || true
}

have_cmd() {
	command -v "$1" >/dev/null 2>&1
}

bring_up_loopback() {
	if have_cmd ip; then
		ip link set lo up >>"$LOG" 2>&1 || true
		ip addr show dev lo 2>/dev/null | grep -q '127.0.0.1' || ip addr add 127.0.0.1/8 dev lo >>"$LOG" 2>&1 || true
	elif have_cmd ifconfig; then
		ifconfig lo 127.0.0.1 up >>"$LOG" 2>&1 || true
	else
		log "No ip/ifconfig command available for loopback"
		return 1
	fi
}

detect_iface() {
	# Prefer first non-loopback interface.
	for p in /sys/class/net/*; do
		[ -e "$p" ] || continue
		iface="${p##*/}"
		[ "$iface" = "lo" ] && continue
		echo "$iface"
		return 0
	done
	return 1
}

wait_for_carrier() {
	_iface="$1"
	_tries="${2:-10}"
	_i=0
	while [ "$_i" -lt "$_tries" ]; do
		if [ -r "/sys/class/net/$_iface/carrier" ]; then
			_carrier="$(cat "/sys/class/net/$_iface/carrier" 2>/dev/null || echo 0)"
			if [ "$_carrier" = "1" ]; then
				log "$_iface carrier is up"
				return 0
			fi
		else
			log "$_iface carrier state unavailable"
			return 0
		fi
		_i=$((_i + 1))
		sleep 1
	done
	log "$_iface carrier did not report up after ${_tries}s (continuing anyway)"
	return 1
}

setup_dns_fallback() {
	# Only write fallback if no nameserver exists.
	if [ -s /etc/resolv.conf ] && grep -q '^[[:space:]]*nameserver' /etc/resolv.conf 2>/dev/null; then
		leafole_status ok "DNS resolver config present (/etc/resolv.conf)"
		return 0
	fi
	mkdir -p /etc 2>/dev/null || true
	cat > /etc/resolv.conf <<'DNS'
# Fallback DNS (may be overwritten by DHCP)
nameserver 10.0.2.3
nameserver 1.1.1.1
nameserver 8.8.8.8
DNS
	leafole_status ok "DNS fallback configured (/etc/resolv.conf)"
}

write_udhcpc_script() {
	UDHCPC_SCRIPT=/run/udhcpc.script
	cat > "$UDHCPC_SCRIPT" <<'UDS'
#!/bin/sh
# BusyBox udhcpc callback for LeafoleOS
RESOLV_CONF="/etc/resolv.conf"
LOG=/run/leafole-network.log
log() { printf '%s udhcpc[%s]: %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo now)" "$1" "$2" >> "$LOG" 2>/dev/null || true; }

mask2cidr() {
	_m="$1"
	[ -n "$_m" ] || { echo 24; return; }
	case "$_m" in
		255.255.255.255) echo 32 ;; 255.255.255.254) echo 31 ;; 255.255.255.252) echo 30 ;;
		255.255.255.248) echo 29 ;; 255.255.255.240) echo 28 ;; 255.255.255.224) echo 27 ;;
		255.255.255.192) echo 26 ;; 255.255.255.128) echo 25 ;; 255.255.255.0) echo 24 ;;
		255.255.254.0) echo 23 ;; 255.255.252.0) echo 22 ;; 255.255.248.0) echo 21 ;;
		255.255.240.0) echo 20 ;; 255.255.224.0) echo 19 ;; 255.255.192.0) echo 18 ;;
		255.255.128.0) echo 17 ;; 255.255.0.0) echo 16 ;; 255.254.0.0) echo 15 ;;
		255.252.0.0) echo 14 ;; 255.248.0.0) echo 13 ;; 255.240.0.0) echo 12 ;;
		255.224.0.0) echo 11 ;; 255.192.0.0) echo 10 ;; 255.128.0.0) echo 9 ;;
		255.0.0.0) echo 8 ;; 0.0.0.0) echo 0 ;; *) echo 24 ;;
	esac
}

case "$1" in
	deconfig)
		log "$interface" "deconfig (keeping link up; clearing IPv4 only)"
		ip addr flush dev "$interface" scope global 2>/dev/null || true
		;;
	bound|renew)
		log "$interface" "lease $1 ip=$ip mask=${subnet:-$mask} router=$router dns=$dns"
		ip addr flush dev "$interface" scope global 2>/dev/null || true
		_prefix="$(mask2cidr "${subnet:-${mask:-255.255.255.0}}")"
		if ! ip addr add "$ip/$_prefix" dev "$interface" 2>>"$LOG"; then
			ifconfig "$interface" "$ip" netmask "${subnet:-${mask:-255.255.255.0}}" up 2>>"$LOG" || true
		fi
		ip link set "$interface" up 2>/dev/null || true
		if [ -n "$router" ]; then
			gw="$(echo "$router" | awk '{print $1}')"
			ip route replace default via "$gw" dev "$interface" 2>>"$LOG" || {
				route del default 2>/dev/null || true
				route add default gw "$gw" "$interface" 2>>"$LOG" || true
			}
		fi
		# Write DNS from lease (prefer DHCP-provided DNS; keep public fallback if none).
		{
			[ -n "$domain" ] && echo "search $domain"
			_seen=""
			for ns in $dns; do
				[ -n "$ns" ] || continue
				echo "nameserver $ns"
				_seen=1
			done
			if [ -z "$_seen" ]; then
				echo "nameserver 10.0.2.3"
				echo "nameserver 1.1.1.1"
			fi
		} > "$RESOLV_CONF" 2>/dev/null || true
		;;
esac
exit 0
UDS
	chmod 0755 "$UDHCPC_SCRIPT" 2>/dev/null || true
}

setup_interface() {
	iface="$1"
	[ -n "$iface" ] || return 1
	leafole_status wait "Configuring network interface: $iface"
	log "Configuring interface $iface"

	if have_cmd ip; then
		ip link set "$iface" up >>"$LOG" 2>&1 || true
	else
		ifconfig "$iface" up >>"$LOG" 2>&1 || true
	fi

	# Wait briefly for link/carrier (VirtualBox e1000 can take a moment).
	wait_for_carrier "$iface" 10 || true

	# DHCP (preferred) via busybox udhcpc.
	if have_cmd udhcpc; then
		write_udhcpc_script
		leafole_status wait "Requesting DHCP lease on $iface..."
		# -n: fail if no lease, -q: quit after lease, -t/-T retries.
		# One-shot keeps init simple and avoids a stray daemon messing with link state.
		if udhcpc -i "$iface" -s "$UDHCPC_SCRIPT" -n -q -t 5 -T 3 >>"$LOG" 2>&1; then
			leafole_status ok "DHCP lease acquired on $iface"
			log "DHCP success on $iface"
			return 0
		else
			leafole_status fail "DHCP failed on $iface (continuing without network)"
			log "DHCP failed on $iface"
		fi
	else
		leafole_status fail "udhcpc not available; cannot configure $iface via DHCP"
		log "udhcpc missing"
	fi

	return 1
}

log_link_state() {
	_iface="$1"
	{
		echo "=== link: $_iface ==="
		ip -s link show "$_iface" 2>&1 || ifconfig "$_iface" 2>&1 || true
		if [ -r "/sys/class/net/$_iface/carrier" ]; then
			echo "carrier=$(cat "/sys/class/net/$_iface/carrier" 2>/dev/null || echo unknown)"
		fi
		if [ -r "/sys/class/net/$_iface/operstate" ]; then
			echo "operstate=$(cat "/sys/class/net/$_iface/operstate" 2>/dev/null || echo unknown)"
		fi
	} >> "$LOG" 2>/dev/null || true
}

connectivity_checks() {
	_gw=""
	_gw="$(ip route show default 2>/dev/null | awk '/default/ {print $3; exit}')"
	if [ -n "$_gw" ]; then
		leafole_status wait "Checking gateway connectivity ($_gw)..."
		if ping -c 1 -W 2 "$_gw" >>"$LOG" 2>&1; then
			leafole_status ok "Gateway reachable ($_gw)"
			log "Gateway reachable: $_gw"
		else
			leafole_status fail "Gateway not reachable ($_gw) (see $LOG)"
			log "Gateway NOT reachable: $_gw"
		fi
	else
		leafole_status fail "No default gateway configured"
		log "No default gateway found"
	fi

	# Informational external check (does not fail boot).
	if ping -c 1 -W 3 1.1.1.1 >>"$LOG" 2>&1; then
		leafole_status ok "External IPv4 connectivity OK (1.1.1.1)"
		log "External IPv4 connectivity OK"
	else
		leafole_status fail "External IPv4 connectivity check failed (1.1.1.1); DNS/internet may be unavailable"
		log "External IPv4 connectivity check failed"
	fi
}

main() {
	leafole_status wait "Initializing networking..."

	if [ ! -d /proc ] || [ ! -d /sys ]; then
		leafole_status fail "Networking skipped: /proc or /sys not mounted"
		return 0
	fi

	# Ensure basic /etc files.
	mkdir -p /etc 2>/dev/null || true
	[ -f /etc/hosts ] || cat > /etc/hosts <<'HOSTS'
127.0.0.1	localhost leafoleos
::1		localhost ip6-localhost ip6-loopback
HOSTS
	[ -f /etc/nsswitch.conf ] || cat > /etc/nsswitch.conf <<'NSS'
hosts: files dns
networks: files
NSS

	# Loopback
	if bring_up_loopback; then
		leafole_status ok "Loopback interface up (lo)"
	else
		leafole_status fail "Loopback setup failed (continuing)"
	fi

	setup_dns_fallback

	IFACE="$(detect_iface 2>/dev/null || true)"
	if [ -z "$IFACE" ]; then
		leafole_status fail "No network interface detected (continuing without network)"
		log "No non-loopback interface found"
		return 0
	fi

	setup_interface "$IFACE" || true
	log_link_state "$IFACE"
	connectivity_checks

	# Log resulting state (best effort).
	{
		echo "=== ip addr ==="
		ip addr show 2>&1 || ifconfig -a 2>&1 || true
		echo "=== route ==="
		ip route show 2>&1 || route -n 2>&1 || true
		echo "=== resolv.conf ==="
		cat /etc/resolv.conf 2>&1 || true
		echo "=== arp/neigh ==="
		ip neigh show 2>&1 || arp -an 2>&1 || true
		echo "=== dmesg (net) ==="
		dmesg 2>/dev/null | grep -Ei 'e1000|eth0|link is|dhcp|renamed|carrier|net' | tail -n 120 || true
	} >> "$LOG" 2>/dev/null || true

	leafole_status ok "Networking initialization finished (see $LOG)"
	return 0
}

main "$@"
