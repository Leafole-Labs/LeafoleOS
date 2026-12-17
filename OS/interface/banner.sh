#!/bin/sh
# LeafoleOS boot banner / visual identity.
# Sourced by init and shell; expects LEAFOLE_* vars to be set.

leafole_color() {
	# Use ANSI colors only when stdout is a terminal.
	if [ -t 1 ]; then
		case "$1" in
			green) printf '\033[1;32m' ;;
			dim)   printf '\033[2m' ;;
			bold)  printf '\033[1m' ;;
			reset) printf '\033[0m' ;;
			*)     printf '' ;;
		esac
	fi
}

leafole_banner() {
	_cg="$(leafole_color green)"
	_cd="$(leafole_color dim)"
	_cb="$(leafole_color bold)"
	_cr="$(leafole_color reset)"

	cat <<EOF
${_cg}
    _                 __      _       ___  ____  
   | |    ___  __ _ / _| ___ | | ___ / _ \/ ___| 
   | |   / _ \/ _\` | |_ / _ \| |/ _ \ | | \___ \ 
   | |__|  __/ (_| |  _| (_) | |  __/ |_| |___) |
   |_____\___|\__,_|_|  \___/|_|\___|\___/|____/ 
${_cr}
${_cb}   LeafoleOS${_cr} ${_cd}— An independent Linux distribution by Leafole Labs${_cr}
EOF
}

leafole_info_line() {
	_kver="$(uname -r 2>/dev/null || echo unknown)"
	_ver="${LEAFOLE_VERSION:-unknown}"
	_code="${LEAFOLE_CODENAME:-}"
	if [ -n "$_code" ]; then
		printf '   Version: %s (%s)    Kernel: %s\n' "$_ver" "$_code" "$_kver"
	else
		printf '   Version: %s    Kernel: %s\n' "$_ver" "$_kver"
	fi
}

leafole_status() {
	# Print a boot-status line: [ OK ] / [ .. ] / [FAIL]
	_state="$1"
	_msg="$2"
	case "$_state" in
		ok)   _tag="[  OK  ]" ;;
		wait) _tag="[  ..  ]" ;;
		fail) _tag="[ FAIL ]" ;;
		*)    _tag="[ INFO ]" ;;
	esac
	printf ' %s %s\n' "$_tag" "$_msg"
}
