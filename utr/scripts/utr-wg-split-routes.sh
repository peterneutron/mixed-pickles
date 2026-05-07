#!/bin/sh
# Add UTR wireguard-client split-tunnel AllowedIPs routes to policy table 100.
#
# Run on the UTR after wireguard-client has brought wg0 up. The UniFi daemon
# marks LAN traffic into table 100 but does not add non-default AllowedIPs
# routes there, so split-tunnel LAN traffic misses wg0 unless these routes exist.

set -u

WG_IF="${WG_IF:-wg0}"
WG_TABLE="${WG_TABLE:-100}"
WG_RULE_PRIORITY="${WG_RULE_PRIORITY:-100}"
WG_MAIN_FALLBACK_PRIORITY="${WG_MAIN_FALLBACK_PRIORITY:-200}"
WG_CONFIG="${WG_CONFIG:-/tmp/wireguard-client.d/wg0.conf}"
WG_SYSTEM_CFG="${WG_SYSTEM_CFG:-/tmp/system.cfg}"
DRY_RUN=0
FORCE=0
ENSURE_MAIN_FALLBACK=auto

usage() {
	cat <<EOF
Usage: $0 [options]

Options:
  -i, --iface IFACE          WireGuard interface (default: ${WG_IF})
  -t, --table TABLE          Policy route table (default: ${WG_TABLE})
  -c, --config FILE          Fallback WireGuard config (default: ${WG_CONFIG})
      --system-cfg FILE      UniFi system.cfg fallback (default: ${WG_SYSTEM_CFG})
  -n, --dry-run              Print commands without applying them
      --force                Add routes even when an exact main-table route exists
      --ensure-main-fallback Ensure fwmark fallback to main table
      --no-main-fallback     Do not touch fwmark fallback to main table
  -h, --help                 Show this help

The script reads AllowedIPs from "wg show IFACE allowed-ips" first, then falls
back to wg0.conf and UniFi system.cfg. It adds only non-default, non-local CIDRs
to table TABLE.
EOF
}

log() {
	printf '%s\n' "$*"
}

warn() {
	printf 'WARN: %s\n' "$*" >&2
}

die() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

run() {
	if [ "$DRY_RUN" -eq 1 ]; then
		printf '+'
		printf ' %s' "$@"
		printf '\n'
		return 0
	fi
	"$@"
}

route_replace() {
	cidr="$1"
	case "$cidr" in
		*:*) run ip -6 route replace "$cidr" dev "$WG_IF" table "$WG_TABLE" ;;
		*)   run ip route replace "$cidr" dev "$WG_IF" table "$WG_TABLE" ;;
	esac
}

route_delete_default() {
	family="$1"
	case "$family" in
		ipv6)
			run ip -6 route del default dev "$WG_IF" table "$WG_TABLE" 2>/dev/null || true
			run ip -6 route del default table "$WG_TABLE" 2>/dev/null || true
			;;
		*)
			run ip route del default dev "$WG_IF" table "$WG_TABLE" 2>/dev/null || true
			run ip route del default table "$WG_TABLE" 2>/dev/null || true
			;;
	esac
}

allowed_has() {
	needle="$1"
	printf '%s\n' "$allowed" | grep -qx "$needle"
}

rule_exists() {
	mark_table="$1"
	priority="$2"
	ip rule show 2>/dev/null \
		| grep -q "fwmark 0x1000.*lookup ${mark_table}" \
		&& ip rule show 2>/dev/null | grep -q "^${priority}:"
}

ensure_rule() {
	mark_table="$1"
	priority="$2"
	if [ "$DRY_RUN" -eq 0 ] && rule_exists "$mark_table" "$priority"; then
		return 0
	fi
	run ip rule add fwmark 0x1000 table "$mark_table" priority "$priority" 2>/dev/null || true
}

main_route_exact_dev() {
	cidr="$1"
	case "$cidr" in
		*:*) ip -6 route show table main 2>/dev/null ;;
		*)   ip route show table main 2>/dev/null ;;
	esac | awk -v cidr="$cidr" '
		$1 == cidr {
			for (i = 1; i <= NF; i++) {
				if ($i == "dev" && (i + 1) <= NF) {
					print $(i + 1)
					exit
				}
			}
		}'
}

decode_base64_text() {
	text="$1"
	printf '%s' "$text" | base64 -d 2>/dev/null && return 0
	printf '%s' "$text" | base64 -D 2>/dev/null
}

system_wg_config() {
	[ -r "$WG_SYSTEM_CFG" ] || return 1
	cfg_b64="$(sed -n 's/^wireguard\.config=//p' "$WG_SYSTEM_CFG" | tail -n 1)"
	[ -n "$cfg_b64" ] || return 1
	decode_base64_text "$cfg_b64"
}

parse_allowed_ips() {
	awk '
		BEGIN { in_peer = 0 }
		/^[[:space:]]*\[/ {
			in_peer = ($0 ~ /^[[:space:]]*\[[Pp][Ee][Ee][Rr]\][[:space:]]*$/)
			next
		}
		in_peer && /^[[:space:]]*[Aa][Ll][Ll][Oo][Ww][Ee][Dd][Ii][Pp][Ss][[:space:]]*=/ {
			line = $0
			sub(/^[^=]*=/, "", line)
			sub(/[[:space:]]*[#;].*$/, "", line)
			gsub(/,/, " ", line)
			n = split(line, parts, /[[:space:]]+/)
			for (i = 1; i <= n; i++) {
				if (parts[i] != "") print parts[i]
			}
		}
	'
}

parse_interface_addresses() {
	awk '
		BEGIN { in_iface = 0 }
		/^[[:space:]]*\[/ {
			in_iface = ($0 ~ /^[[:space:]]*\[[Ii][Nn][Tt][Ee][Rr][Ff][Aa][Cc][Ee]\][[:space:]]*$/)
			next
		}
		in_iface && /^[[:space:]]*[Aa][Dd][Dd][Rr][Ee][Ss][Ss][[:space:]]*=/ {
			line = $0
			sub(/^[^=]*=/, "", line)
			sub(/[[:space:]]*[#;].*$/, "", line)
			gsub(/,/, " ", line)
			n = split(line, parts, /[[:space:]]+/)
			for (i = 1; i <= n; i++) {
				if (parts[i] != "") print parts[i]
			}
		}
	'
}

parse_killswitch() {
	awk -F= '
		/^[[:space:]]*[Kk][Ii][Ll][Ll][Ss][Ww][Ii][Tt][Cc][Hh][[:space:]]*=/ {
			v = $2
			gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
			print v
			exit
		}
	'
}

host_cidr_from_addr() {
	addr="$1"
	ip="${addr%%/*}"
	case "$ip" in
		*:*) printf '%s/128\n' "$ip" ;;
		*)   printf '%s/32\n' "$ip" ;;
	esac
}

local_host_cidrs() {
	if [ -d "/sys/class/net/$WG_IF" ]; then
		ip -4 addr show dev "$WG_IF" 2>/dev/null \
			| awk '/inet / { split($2, a, "/"); print a[1] "/32" }'
		ip -6 addr show dev "$WG_IF" 2>/dev/null \
			| awk '/inet6 / { split($2, a, "/"); if (a[1] !~ /^fe80:/) print a[1] "/128" }'
	fi
	if [ -r "$WG_CONFIG" ]; then
		parse_interface_addresses < "$WG_CONFIG" | while IFS= read -r addr; do
			host_cidr_from_addr "$addr"
		done
	fi
	system_wg_config 2>/dev/null | parse_interface_addresses | while IFS= read -r addr; do
		host_cidr_from_addr "$addr"
	done
}

is_local_host_cidr() {
	cidr="$1"
	local_host_cidrs | grep -qx "$cidr"
}

allowed_from_wg() {
	command -v wg >/dev/null 2>&1 || return 1
	wg show "$WG_IF" allowed-ips 2>/dev/null \
		| awk '{ for (i = 2; i <= NF; i++) print $i }'
}

allowed_from_config() {
	[ -r "$WG_CONFIG" ] || return 1
	parse_allowed_ips < "$WG_CONFIG"
}

allowed_from_system_cfg() {
	system_wg_config 2>/dev/null | parse_allowed_ips
}

kill_switch_enabled() {
	if command -v wireguard-client-cli >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
		value="$(wireguard-client-cli status 2>/dev/null | jq -r '.killswitch_enabled // empty' 2>/dev/null)"
		case "$value" in
			true|false) printf '%s\n' "$value"; return 0 ;;
		esac
	fi

	value=""
	if [ -r "$WG_CONFIG" ]; then
		value="$(parse_killswitch < "$WG_CONFIG" 2>/dev/null)"
	fi
	if [ -z "$value" ]; then
		value="$(system_wg_config 2>/dev/null | parse_killswitch)"
	fi
	case "$value" in
		false|False|FALSE|no|No|NO|0) printf 'false\n'; return 0 ;;
		true|True|TRUE|yes|Yes|YES|1) printf 'true\n'; return 0 ;;
	esac
	return 1
}

while [ $# -gt 0 ]; do
	case "$1" in
		-i|--iface)
			[ $# -ge 2 ] || die "$1 requires a value"
			WG_IF="$2"
			shift 2
			;;
		-t|--table)
			[ $# -ge 2 ] || die "$1 requires a value"
			WG_TABLE="$2"
			shift 2
			;;
		-c|--config)
			[ $# -ge 2 ] || die "$1 requires a value"
			WG_CONFIG="$2"
			shift 2
			;;
		--system-cfg)
			[ $# -ge 2 ] || die "$1 requires a value"
			WG_SYSTEM_CFG="$2"
			shift 2
			;;
		-n|--dry-run)
			DRY_RUN=1
			shift
			;;
		--force)
			FORCE=1
			shift
			;;
		--ensure-main-fallback)
			ENSURE_MAIN_FALLBACK=yes
			shift
			;;
		--no-main-fallback)
			ENSURE_MAIN_FALLBACK=no
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			die "unknown option: $1"
			;;
	esac
done

if [ "$DRY_RUN" -eq 0 ] && [ ! -d "/sys/class/net/$WG_IF" ]; then
	die "$WG_IF does not exist; run this after wireguard-client connects"
fi

allowed="$(allowed_from_wg | sort -u)"
if [ -z "$allowed" ]; then
	allowed="$(allowed_from_config | sort -u)"
fi
if [ -z "$allowed" ]; then
	allowed="$(allowed_from_system_cfg | sort -u)"
fi
[ -n "$allowed" ] || die "no AllowedIPs found from wg, $WG_CONFIG, or $WG_SYSTEM_CFG"

log "Using interface ${WG_IF}, table ${WG_TABLE}"
ensure_rule "$WG_TABLE" "$WG_RULE_PRIORITY"

if allowed_has "0.0.0.0/0"; then
	log "keep IPv4 default route in table $WG_TABLE: AllowedIPs contains 0.0.0.0/0"
else
	route_delete_default ipv4
	log "removed IPv4 default route from table $WG_TABLE for split tunnel"
fi

if allowed_has "::/0"; then
	log "keep IPv6 default route in table $WG_TABLE: AllowedIPs contains ::/0"
else
	route_delete_default ipv6
	log "removed IPv6 default route from table $WG_TABLE for split tunnel"
fi

case "$ENSURE_MAIN_FALLBACK" in
	yes)
		ensure_rule main "$WG_MAIN_FALLBACK_PRIORITY"
		;;
	auto)
		ks="$(kill_switch_enabled 2>/dev/null || true)"
		if [ "$ks" = "false" ]; then
			ensure_rule main "$WG_MAIN_FALLBACK_PRIORITY"
		fi
		;;
esac

added=0
skipped=0

printf '%s\n' "$allowed" | while IFS= read -r cidr; do
	[ -n "$cidr" ] || continue
	case "$cidr" in
		0.0.0.0/0|::/0)
			log "skip default AllowedIPs route: $cidr"
			skipped=$((skipped + 1))
			continue
			;;
		*/*)
			;;
		*)
			warn "skip invalid-looking AllowedIPs entry: $cidr"
			skipped=$((skipped + 1))
			continue
			;;
	esac
	if is_local_host_cidr "$cidr"; then
		log "skip local interface address route: $cidr"
		skipped=$((skipped + 1))
		continue
	fi

	main_dev="$(main_route_exact_dev "$cidr")"
	if [ "$FORCE" -eq 0 ] && [ -n "$main_dev" ] && [ "$main_dev" != "$WG_IF" ]; then
		warn "skip $cidr: exact main-table route already uses dev $main_dev; use --force to override table $WG_TABLE"
		skipped=$((skipped + 1))
		continue
	fi

	if route_replace "$cidr"; then
		log "route table $WG_TABLE: $cidr dev $WG_IF"
		added=$((added + 1))
	else
		warn "failed to add route for $cidr"
	fi
done

log "Done. Check with: ip route show table $WG_TABLE"
