#!/bin/sh
# Runtime display backlight helper for the UniFi Travel Router.
#
# This only changes the live kernel backlight sysfs value. It does not persist
# across reboot and does not edit UniFi config.

set -u

BACKLIGHT_PATH="${BACKLIGHT_PATH:-}"
DRY_RUN=0

usage() {
	cat <<EOF
Usage: $0 [options] COMMAND

Commands:
  status    Show detected backlight path and current state
  on        Turn the display backlight on
  off       Turn the display backlight off
  toggle    Toggle the display backlight

Options:
  -p, --path PATH    Backlight sysfs path
                    (default: auto-detect under /sys/class/backlight)
  -n, --dry-run      Print the write that would be performed
  -h, --help         Show this help

Examples:
  $0 status
  $0 off
  $0 toggle
EOF
}

die() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

detect_backlight() {
	if [ -n "$BACKLIGHT_PATH" ]; then
		printf '%s\n' "$BACKLIGHT_PATH"
		return 0
	fi

	for path in \
		/sys/class/backlight/soc:backlight@bl0 \
		/sys/class/backlight/soc:backlight \
		/sys/class/backlight/backlight
	do
		if [ -w "$path/brightness" ] || [ -r "$path/brightness" ]; then
			printf '%s\n' "$path"
			return 0
		fi
	done

	for path in /sys/class/backlight/*; do
		[ -e "$path/brightness" ] || continue
		printf '%s\n' "$path"
		return 0
	done

	return 1
}

read_value() {
	file="$1"
	[ -r "$file" ] || return 1
	cat "$file"
}

write_brightness() {
	path="$1"
	value="$2"

	[ -e "$path/brightness" ] || die "missing $path/brightness"
	if [ "$DRY_RUN" -eq 1 ]; then
		printf '+ printf %s > %s/brightness\n' "$value" "$path"
		return 0
	fi
	[ -w "$path/brightness" ] || die "$path/brightness is not writable"
	printf '%s\n' "$value" > "$path/brightness"
}

state_from_value() {
	value="$1"
	case "$value" in
		0) printf 'off\n' ;;
		*) printf 'on\n' ;;
	esac
}

COMMAND=""

while [ "$#" -gt 0 ]; do
	case "$1" in
		-p|--path)
			[ "$#" -ge 2 ] || die "$1 requires a value"
			BACKLIGHT_PATH="$2"
			shift 2
			;;
		-n|--dry-run)
			DRY_RUN=1
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		status|on|off|toggle)
			[ -z "$COMMAND" ] || die "only one command may be specified"
			COMMAND="$1"
			shift
			;;
		*)
			die "unknown option or command: $1"
			;;
	esac
done

[ -n "$COMMAND" ] || {
	usage
	exit 1
}

BACKLIGHT_PATH="$(detect_backlight)" || die "no backlight device found"

current="$(read_value "$BACKLIGHT_PATH/actual_brightness" 2>/dev/null || true)"
if [ -z "$current" ]; then
	current="$(read_value "$BACKLIGHT_PATH/brightness" 2>/dev/null || true)"
fi
[ -n "$current" ] || die "could not read current brightness"

max="$(read_value "$BACKLIGHT_PATH/max_brightness" 2>/dev/null || true)"
[ -n "$max" ] || max=1
case "$max" in
	0) max=1 ;;
esac

case "$COMMAND" in
	status)
		printf 'path: %s\n' "$BACKLIGHT_PATH"
		printf 'brightness: %s\n' "$current"
		printf 'max_brightness: %s\n' "$max"
		printf 'state: %s\n' "$(state_from_value "$current")"
		;;
	on)
		write_brightness "$BACKLIGHT_PATH" "$max"
		printf 'state: on\n'
		;;
	off)
		write_brightness "$BACKLIGHT_PATH" 0
		printf 'state: off\n'
		;;
	toggle)
		case "$(state_from_value "$current")" in
			on)
				write_brightness "$BACKLIGHT_PATH" 0
				printf 'state: off\n'
				;;
			off)
				write_brightness "$BACKLIGHT_PATH" "$max"
				printf 'state: on\n'
				;;
		esac
		;;
esac
