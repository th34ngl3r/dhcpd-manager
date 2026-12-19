#!/usr/bin/env bash
# ==============================================================================
# DHCPD Lease Manager
#
# Author:
#   th34ngl3r
#
# Created:
#   2026-12-18
#
# Description:
#   Interactive DOS-inspired terminal UI for inspecting and managing ISC dhcpd
#   lease records, resolving potential hardware manufacturers from MAC addresses
#   using a local-first IEEE OUI lookup with live API fallback, and safely
#   backing up/resetting the lease database.
#
# Key Behavior & Notes:
#   - Exact 80-column box alignment: Helper functions pad or truncate inner
#     lines to exact 78 visible characters between '|' borders so varying path
#     lengths never shift the right edge.
#   - Blood-red theme & blinking status: Uses a dark crimson/blood-red ANSI
#     color scheme and applies ANSI blink (\033[5m) to the RUNNING / STOPPED
#     service indicator on the title bar.
#   - Title bar status & runtime: Displays live dhcpd service status and
#     process/service uptime right after the version string on the title bar.
#   - Startup service check: Verifies whether dhcpd is currently running via
#     systemd, SysV service, or pgrep/process scan. If not running, displays a
#     sarcastic error message, waits 10 seconds, and exits cleanly.
#   - Lease parsing: ISC dhcpd appends state transitions over time to
#     dhcpd.leases and periodically rewrites/compacts the file. This script
#     tracks the most recent lease block per IPv4 address and sorts IPs
#     numerically by octet.
#   - Timestamps: Lease start, end, and cltt timestamps in dhcpd.leases are
#     recorded in UTC (often with a leading weekday digit, e.g., "5 2026/...").
#     Option 3 converts UTC timestamps to epoch seconds to calculate total
#     duration, remaining time, and local-timezone expiration.
#   - MAC vendor lookup: Normalizes MAC addresses to a 6-character uppercase
#     OUI prefix, checks /tmp/dhcp_mac_vendor_cache.tsv, checks ./oui.txt in
#     the current working directory next, and only queries the online API if
#     no local match is found.
#   - Purging leases: ISC dhcpd does not have a standard CLI command to force
#     clients to release leases over the network. Option 2 backs up the lease
#     file, stops dhcpd, truncates the lease file, and restarts dhcpd.
#
# Changelog:
#   v1.11 (2026-12-18)
#     - Fixed 80-column box border and menu row spacing so variable-length
#       file paths never misalign the right border.
#   v1.10 (2026-12-18)
#     - Added author (th34ngl3r) and creation date (2026-12-18) to script
#       header, menu metadata box, and Option 5 notes/changelog view.
#   v1.9 (2026-12-18)
#     - Switched ANSI theme to a blood-red palette and added blinking text to
#       the RUNNING / STOPPED service status on the title bar.
#   v1.8 (2026-12-18)
#     - Added service status and dhcpd run time on the title bar after v1.7.
#   v1.7 (2026-12-18)
#     - Added initial startup check to verify dhcpd is running; displays a
#       sarcastic error message, waits 10 seconds, and exits if stopped.
#   v1.6 (2026-12-18)
#     - Added Option 5 to display the embedded script changelog and notes
#       directly inside the terminal menu.
#   v1.5 (2026-12-18)
#     - Renamed banner/title from "MS-DOS Style DHCPD Lease Manager" to
#       "DHCPD Lease Manager".
#     - Added comprehensive inline documentation and a script changelog.
#   v1.4 (previous)
#     - Added clear_screen() with clear, tput, and ANSI escape fallback for
#       minimal environments lacking `clear`.
#   v1.3 (previous)
#     - Added immediate terminal clear on script launch.
#   v1.2 (previous)
#     - Saved/read IEEE oui.txt in the current working directory (./oui.txt)
#       and performed live online queries only when a MAC is not found locally.
#   v1.1 (previous)
#     - Added MAC address manufacturer lookup to Option 3 and added Option 4
#       for OUI download/refresh and single-MAC testing.
#   v1.0 (previous)
#     - Initial menu with list, purge/backup, and detailed view.
# ==============================================================================

SCRIPT_AUTHOR="th34ngl3r"
SCRIPT_CREATED="2026-12-18"

# ------------------------------------------------------------------------------
# Terminal & Screen Helpers
# ------------------------------------------------------------------------------

# Clears the terminal across minimal and full Linux installs.
# Tries `clear` first, then `tput clear`, and falls back to ANSI escape codes
# (\033[2J clears visible screen; \033[H moves cursor home).
clear_screen() {
    if command -v clear >/dev/null 2>&1; then
        clear 2>/dev/null || printf '\033[2J\033[H'
    elif command -v tput >/dev/null 2>&1 && tput clear >/dev/null 2>&1; then
        tput clear
    else
        printf '\033[2J\033[H'
    fi
}

# Clear terminal immediately on launch so prior shell output does not linger
clear_screen

# ------------------------------------------------------------------------------
# Path & Service Auto-Detection
# ------------------------------------------------------------------------------

# Resolves the dhcpd.leases path using LEASE_FILE if set, or probes standard
# paths used across Debian/Ubuntu, RHEL/CentOS/Rocky, and BSD distributions.
detect_lease_file() {
    if [[ -n "${LEASE_FILE:-}" && -f "$LEASE_FILE" ]]; then
        echo "$LEASE_FILE"
        return
    fi

    local candidates=(
        "/var/lib/dhcp/dhcpd.leases"
        "/var/lib/dhcpd/dhcpd.leases"
        "/var/db/dhcpd/dhcpd.leases"
    )

    for path in "${candidates[@]}"; do
        if [[ -f "$path" ]]; then
            echo "$path"
            return
        fi
    done

    # Default fallback path shown in UI if no existing lease file is detected yet
    echo "/var/lib/dhcpd/dhcpd.leases"
}

LEASE_FILE="$(detect_lease_file)"

# Use ./oui.txt in the current working directory so each working folder can
# maintain its own local OUI database without requiring system-wide paths.
LOCAL_OUI_FILE="$(pwd)/oui.txt"
IEEE_OUI_URL="https://standards-oui.ieee.org/oui/oui.txt"
BACKUP_DIR="/var/backups/dhcpd-leases"

# Session/host cache (TSV: OUI6<TAB>VENDOR) to avoid repeated disk/API lookups
# for the same 6-character OUI prefix within or across runs.
VENDOR_CACHE_FILE="/tmp/dhcp_mac_vendor_cache.tsv"
touch "$VENDOR_CACHE_FILE" 2>/dev/null || true

# Blood-red VS Code-inspired ANSI color/highlight sequences
ESC=$'\033'
C_RESET="${ESC}[0m"
C_BLINK="${ESC}[5m"
C_DOS_BG="${ESC}[41;97m"      # Blood-red background, bright white text
C_DOS_HILITE="${ESC}[101;30m" # Bright crimson highlight bar, dark text
C_BORDER="${ESC}[31m"         # Crimson box borders
C_WARN="${ESC}[33m"           # Amber/rust warnings
C_ERR="${ESC}[91m"            # Bright crimson errors
C_OK="${ESC}[97m"             # Crisp bright highlight for active/confirmed items
C_DIM="${ESC}[90m"            # Muted charcoal-gray secondary text

# Waits for ENTER so the user can read output before the menu redraws
pause_key() {
    echo ""
    echo -en "${C_DIM}Press [ENTER] to return to the menu...${C_RESET}"
    read -r _
}

# Ensures destructive/service operations run with root privileges
require_root() {
    if [[ "$EUID" -ne 0 ]]; then
        echo -e "${C_ERR}[ERROR] Root privileges are required for this action. Run with sudo.${C_RESET}"
        return 1
    fi
    return 0
}

# Detects whether the host uses systemd or legacy SysV service management
get_service_ctl() {
    if command -v systemctl >/dev/null 2>&1; then
        echo "systemd"
    elif command -v service >/dev/null 2>&1; then
        echo "sysv"
    else
        echo "none"
    fi
}

# Identifies the dhcpd unit name (varies by distro: isc-dhcp-server, dhcpd, etc.)
detect_dhcpd_unit() {
    local svc_mode
    svc_mode="$(get_service_ctl)"
    if [[ "$svc_mode" == "systemd" ]]; then
        for unit in isc-dhcp-server dhcpd dhcpd4; do
            if systemctl list-unit-files --type=service 2>/dev/null | grep -q "^${unit}\.service"; then
                echo "$unit"
                return
            fi
        done
    fi
    echo "dhcpd"
}

DHCP_UNIT="$(detect_dhcpd_unit)"

# Formats a positive second count into "Xd YYh ZZm WWs"
format_duration() {
    local secs="$1"
    if [[ -z "$secs" || "$secs" -lt 0 ]]; then
        echo "Expired / N/A"
        return
    fi
    local days=$((secs / 86400))
    local hours=$(((secs % 86400) / 3600))
    local mins=$(((secs % 3600) / 60))
    local rem=$((secs % 60))
    printf "%dd %02dh %02dm %02ds" "$days" "$hours" "$mins" "$rem"
}

# Formats a positive second count compactly for the title bar (e.g. "2d 04h 12m")
format_compact_runtime() {
    local secs="$1"
    if [[ -z "$secs" || "$secs" -lt 0 ]]; then
        echo "N/A"
        return
    fi
    local days=$((secs / 86400))
    local hours=$(((secs % 86400) / 3600))
    local mins=$(((secs % 3600) / 60))
    if [[ "$days" -gt 0 ]]; then
        printf "%dd %02dh %02dm" "$days" "$hours" "$mins"
    else
        printf "%02dh %02dm" "$hours" "$mins"
    fi
}

# Returns the elapsed runtime of dhcpd in human-readable form, or "N/A"
get_dhcpd_runtime() {
    local svc_mode now_ep start_ep
    svc_mode="$(get_service_ctl)"
    now_ep="$(date +%s)"

    # 1. Try systemd ActiveEnterTimestamp if available
    if [[ "$svc_mode" == "systemd" ]]; then
        local active_ts
        active_ts="$(systemctl show -p ActiveEnterTimestamp --value "${DHCP_UNIT}.service" 2>/dev/null || true)"
        if [[ -n "$active_ts" && "$active_ts" != "n/a" ]]; then
            start_ep="$(date -d "$active_ts" +%s 2>/dev/null || echo "")"
            if [[ -n "$start_ep" && "$now_ep" -ge "$start_ep" ]]; then
                format_compact_runtime $((now_ep - start_ep))
                return
            fi
        fi
    fi

    # 2. Fallback to process elapsed time (etimes) for dhcpd
    local pid etimes
    if command -v pgrep >/dev/null 2>&1; then
        pid="$(pgrep -xo "dhcpd" 2>/dev/null || true)"
    else
        pid="$(ps -eo pid=,comm= 2>/dev/null | awk '$2 == "dhcpd" { print $1; exit }')"
    fi

    if [[ -n "$pid" ]]; then
        etimes="$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "$etimes" =~ ^[0-9]+$ ]]; then
            format_compact_runtime "$etimes"
            return
        fi
    fi

    echo "N/A"
}

# Checks whether dhcpd is currently running using service managers first, then
# falling back to process table inspection so non-service launches are caught.
is_dhcpd_running() {
    local svc_mode
    svc_mode="$(get_service_ctl)"

    if [[ "$svc_mode" == "systemd" ]]; then
        if systemctl is-active --quiet "$DHCP_UNIT" 2>/dev/null; then
            return 0
        fi
    elif [[ "$svc_mode" == "sysv" ]]; then
        if service "$DHCP_UNIT" status >/dev/null 2>&1; then
            return 0
        fi
    fi

    if command -v pgrep >/dev/null 2>&1; then
        pgrep -x "dhcpd" >/dev/null 2>&1 && return 0
    elif ps -eo comm= 2>/dev/null | grep -qx "dhcpd"; then
        return 0
    fi

    return 1
}

# Runs before the menu starts; prints a sarcastic error message, waits 10
# seconds with a countdown, and exits if dhcpd is not running.
enforce_dhcpd_running_on_start() {
    if is_dhcpd_running; then
        return 0
    fi

    echo -e "${C_DOS_BG}================================================================================${C_RESET}"
    echo -e "${C_DOS_BG}  DHCPD LEASE MANAGER - STARTUP DIAGNOSTIC                                     ${C_RESET}"
    echo -e "${C_DOS_BG}================================================================================${C_RESET}"
    echo ""
    echo -e "${C_ERR}[FATAL SARCASM] Oh brilliant. You launched a DHCPD Lease Manager while dhcpd${C_RESET}"
    echo -e "${C_ERR}isn't even running. What's next—checking the oil in a car with no engine?${C_RESET}"
    echo ""
    echo -e "${C_WARN}Start '${DHCP_UNIT}' first, then try again like you meant it.${C_RESET}"
    echo ""

    local secs
    for ((secs = 10; secs >= 1; secs--)); do
        printf "\r${C_DIM}Self-destructing back to your shell in %2d second(s)...${C_RESET}" "$secs"
        sleep 1
    done
    echo ""
    clear_screen
    exit 1
}

enforce_dhcpd_running_on_start

# ------------------------------------------------------------------------------
# OUI Database Download & MAC Vendor Resolution
# ------------------------------------------------------------------------------

# Downloads IEEE's oui.txt via curl into ./oui.txt using a temporary file first
# so a failed or interrupted download never leaves a partial oui.txt behind.
download_local_oui() {
    if ! command -v curl >/dev/null 2>&1; then
        echo -e "${C_ERR}[ERROR] curl is not installed; cannot download oui.txt.${C_RESET}"
        return 1
    fi

    local target_dir tmp_file
    target_dir="$(dirname "$LOCAL_OUI_FILE")"
    mkdir -p "$target_dir" 2>/dev/null || true
    tmp_file="${LOCAL_OUI_FILE}.tmp.$$"

    echo "Downloading IEEE oui.txt to ${LOCAL_OUI_FILE} ..."
    if curl -fsSL --max-time 60 "$IEEE_OUI_URL" -o "$tmp_file" && [[ -s "$tmp_file" ]]; then
        mv "$tmp_file" "$LOCAL_OUI_FILE"
        echo -e "${C_OK}[OK] Saved oui.txt to ${LOCAL_OUI_FILE} ($(wc -l < "$LOCAL_OUI_FILE") lines).${C_RESET}"
        return 0
    else
        rm -f "$tmp_file"
        echo -e "${C_ERR}[ERROR] Failed to download oui.txt from ${IEEE_OUI_URL}.${C_RESET}"
        return 1
    fi
}

# Prompts to fetch ./oui.txt if missing when entering detailed lease inspection
ensure_local_oui_prompt() {
    if [[ -f "$LOCAL_OUI_FILE" && -s "$LOCAL_OUI_FILE" ]]; then
        return 0
    fi

    echo -e "${C_WARN}Local OUI file not found at: ${LOCAL_OUI_FILE}${C_RESET}"
    echo -n "Download oui.txt into the current directory now via curl? [Y/n]: "
    read -r ans
    case "${ans:-Y}" in
        y|Y|"")
            download_local_oui || true
            ;;
        *)
            echo -e "${C_DIM}Continuing without ./oui.txt (will fall back to live API queries).${C_RESET}"
            ;;
    esac
}

# Strips colons, hyphens, dots, or whitespace and returns the 6-hex OUI prefix
mac_to_oui6() {
    local mac="$1"
    [[ -z "$mac" || "$mac" == "-" ]] && return 1
    local clean
    clean="$(echo "$mac" | tr -cd '0-9A-Fa-f' | tr '[:lower:]' '[:upper:]')"
    [[ "${#clean}" -lt 6 ]] && return 1
    echo "${clean:0:6}"
}

get_cached_vendor() {
    local oui6="$1"
    awk -F'\t' -v k="$oui6" '$1 == k { print $2; exit }' "$VENDOR_CACHE_FILE" 2>/dev/null
}

save_cached_vendor() {
    local oui6="$1" vendor="$2"
    [[ -z "$oui6" || -z "$vendor" ]] && return
    if [[ -w "$VENDOR_CACHE_FILE" ]]; then
        grep -v "^${oui6}"$'\t' "$VENDOR_CACHE_FILE" > "${VENDOR_CACHE_FILE}.tmp" 2>/dev/null || true
        printf "%s\t%s\n" "$oui6" "$vendor" >> "${VENDOR_CACHE_FILE}.tmp"
        mv "${VENDOR_CACHE_FILE}.tmp" "$VENDOR_CACHE_FILE" 2>/dev/null || true
    fi
}

# Searches ./oui.txt for standard IEEE formatting ("XX-XX-XX (hex)" or
# "XXXXXX (base 16)") and returns the manufacturer string if found.
lookup_oui_local() {
    local oui6="$1"
    [[ ! -f "$LOCAL_OUI_FILE" ]] && return 1

    local formatted_dash
    formatted_dash="${oui6:0:2}-${oui6:2:2}-${oui6:4:2}"

    awk -v h6="$oui6" -v hd="$formatted_dash" '
        BEGIN { IGNORECASE = 1 }
        $1 == hd && $2 == "(hex)" {
            $1 = ""; $2 = ""
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", $0)
            print $0
            exit
        }
        $1 == h6 && $2 == "(base" && $3 == "16)" {
            $1 = ""; $2 = ""; $3 = ""
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", $0)
            print $0
            exit
        }
    ' "$LOCAL_OUI_FILE"
}

# Performs a live online MAC lookup when no local ./oui.txt match exists.
# Includes a short delay to be polite to free rate-limited lookup APIs.
lookup_vendor_online() {
    local mac="$1"
    command -v curl >/dev/null 2>&1 || return 1

    sleep 1

    local resp
    resp="$(curl -fsS --max-time 5 "https://api.macvendors.com/${mac}" 2>/dev/null || true)"
    resp="$(echo "$resp" | tr -d '\r' | sed -E 's/^[[:space:]]+|[[:space:]]+$//')"
    if [[ -n "$resp" && "$resp" != *"Not Found"* && "$resp" != *"errors"* ]]; then
        echo "$resp"
        return 0
    fi
    return 1
}

# Lookup order:
#   1. /tmp cache (instant)
#   2. ./oui.txt local database (fast, offline)
#   3. Live online API fallback (only if not found in ./oui.txt)
resolve_mac_vendor() {
    local mac="$1"

    if [[ -z "$mac" || "$mac" == "-" ]]; then
        echo "N/A"
        return
    fi

    local oui6
    oui6="$(mac_to_oui6 "$mac")" || {
        echo "Invalid MAC"
        return
    }

    local cached
    cached="$(get_cached_vendor "$oui6")"
    if [[ -n "$cached" ]]; then
        echo "$cached (cached)"
        return
    fi

    local vendor=""
    if [[ -f "$LOCAL_OUI_FILE" ]]; then
        vendor="$(lookup_oui_local "$oui6" || true)"
        if [[ -n "$vendor" ]]; then
            save_cached_vendor "$oui6" "$vendor"
            echo "$vendor (local ./oui.txt)"
            return
        fi
    fi

    # Not found in ./oui.txt -> fall back to live query
    vendor="$(lookup_vendor_online "$mac" || true)"
    if [[ -n "$vendor" ]]; then
        save_cached_vendor "$oui6" "$vendor"
        echo "$vendor (live API fallback)"
        return
    fi

    echo "Unknown Manufacturer"
}

# ------------------------------------------------------------------------------
# Lease File Parsing & Time Formatting
# ------------------------------------------------------------------------------

# Parses dhcpd.leases into tab-separated rows containing the latest lease
# record per IP address, sorted numerically by IPv4 address.
parse_leases() {
    local file="$1"
    [[ ! -f "$file" ]] && return 1

    awk '
    function trim(s) {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
        gsub(/^"+|"+$/, "", s)
        return s
    }
    /^lease[[:space:]]+[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+[[:space:]]*\{/ {
        in_block = 1
        ip = $2
        state = "unknown"
        next_state = "-"
        mac = "-"
        hostname = "-"
        starts = "-"
        ends = "-"
        cltt = "-"
        uid = "-"
        ddns_fwd = "-"
        next
    }
    in_block {
        line = $0
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)

        if (line ~ /^binding state[[:space:]]+/) {
            sub(/^binding state[[:space:]]+/, "", line); sub(/;.*$/, "", line); state = trim(line)
        } else if (line ~ /^next binding state[[:space:]]+/) {
            sub(/^next binding state[[:space:]]+/, "", line); sub(/;.*$/, "", line); next_state = trim(line)
        } else if (line ~ /^hardware ethernet[[:space:]]+/) {
            sub(/^hardware ethernet[[:space:]]+/, "", line); sub(/;.*$/, "", line); mac = trim(line)
        } else if (line ~ /^client-hostname[[:space:]]+/) {
            sub(/^client-hostname[[:space:]]+/, "", line); sub(/;.*$/, "", line); hostname = trim(line)
        } else if (line ~ /^starts[[:space:]]+/) {
            sub(/^starts[[:space:]]+/, "", line); sub(/;.*$/, "", line); starts = trim(line)
        } else if (line ~ /^ends[[:space:]]+/) {
            sub(/^ends[[:space:]]+/, "", line); sub(/;.*$/, "", line); ends = trim(line)
        } else if (line ~ /^cltt[[:space:]]+/) {
            sub(/^cltt[[:space:]]+/, "", line); sub(/;.*$/, "", line); cltt = trim(line)
        } else if (line ~ /^uid[[:space:]]+/) {
            sub(/^uid[[:space:]]+/, "", line); sub(/;.*$/, "", line); uid = trim(line)
        } else if (line ~ /^set ddns-fwd-name[[:space:]]*=/) {
            sub(/^set ddns-fwd-name[[:space:]]*=[[:space:]]*/, "", line); sub(/;.*$/, "", line); ddns_fwd = trim(line)
        } else if (line ~ /^\}/) {
            # Overwrite earlier blocks for the same IP so only the latest state remains
            records[ip] = ip "\t" state "\t" next_state "\t" mac "\t" hostname "\t" starts "\t" ends "\t" cltt "\t" uid "\t" ddns_fwd
            in_block = 0
        }
    }
    END {
        n = 0
        for (ip in records) idx[++n] = ip
        for (i = 1; i <= n; i++) {
            for (j = i + 1; j <= n; j++) {
                split(idx[i], a, "."); split(idx[j], b, ".")
                va = (a[1]*16777216) + (a[2]*65536) + (a[3]*256) + a[4]
                vb = (b[1]*16777216) + (b[2]*65536) + (b[3]*256) + b[4]
                if (va > vb) { tmp = idx[i]; idx[i] = idx[j]; idx[j] = tmp }
            }
        }
        for (i = 1; i <= n; i++) print records[idx[i]]
    }
    ' "$file"
}

# Converts a dhcpd.leases UTC timestamp string into Unix epoch seconds
utc_to_epoch() {
    local ts="$1"
    [[ -z "$ts" || "$ts" == "-" || "$ts" == "never" ]] && { echo ""; return; }
    ts="$(echo "$ts" | sed -E 's/^[0-6][[:space:]]+//')"
    date -u -d "$ts UTC" +%s 2>/dev/null || echo ""
}

# ------------------------------------------------------------------------------
# Menu Actions
# ------------------------------------------------------------------------------

# Option 1: Compact summary table of all tracked leases
option_1_list_leases() {
    clear_screen
    echo -e "${C_DOS_HILITE} C:\\DHCPD\\LEASES.EXE - LIST ALL LEASES                                      ${C_RESET}"
    echo -e "${C_DIM}Source: ${LEASE_FILE} (latest state per IP; times in dhcpd.leases are UTC)${C_RESET}"
    echo ""

    if [[ ! -f "$LEASE_FILE" ]]; then
        echo -e "${C_ERR}Lease file not found: $LEASE_FILE${C_RESET}"
        pause_key
        return
    fi

    local data
    data="$(parse_leases "$LEASE_FILE")"
    if [[ -z "$data" ]]; then
        echo -e "${C_WARN}No lease entries found in $LEASE_FILE.${C_RESET}"
        pause_key
        return
    fi

    printf "%-16s %-10s %-18s %-22s %-20s\n" "IP ADDRESS" "STATE" "MAC ADDRESS" "HOSTNAME" "ENDS (UTC)"
    echo "--------------------------------------------------------------------------------------------"

    local count=0
    while IFS=$'\t' read -r ip state _ mac hostname _ ends _; do
        count=$((count + 1))
        local color="$C_RESET"
        case "$state" in
            active) color="$C_OK" ;;
            abandoned) color="$C_ERR" ;;
            free|backup|expired|released) color="$C_DIM" ;;
        esac
        printf "${color}%-16s %-10s %-18s %-22s %-20s${C_RESET}\n" \
            "$ip" "$state" "$mac" "${hostname:0:22}" "${ends:0:20}"
    done <<< "$data"

    echo "--------------------------------------------------------------------------------------------"
    echo -e "Total unique IPs tracked: ${C_OK}${count}${C_RESET}"
    pause_key
}

# Option 2: Backs up dhcpd.leases, stops dhcpd, clears the lease file, and
# restarts dhcpd if it was running. Requires explicit "YES" confirmation.
option_2_release_all_leases() {
    clear_screen
    echo -e "${C_DOS_HILITE} C:\\DHCPD\\PURGE.EXE - RELEASE / CLEAR ALL LEASES                           ${C_RESET}"
    echo ""

    if ! require_root; then
        pause_key
        return
    fi

    if [[ ! -f "$LEASE_FILE" ]]; then
        echo -e "${C_ERR}Lease file not found: $LEASE_FILE${C_RESET}"
        pause_key
        return
    fi

    echo -e "${C_WARN}WARNING: Clearing dhcpd.leases removes server lease tracking for all clients.${C_RESET}"
    echo -n "Type YES (in capitals) to back up and clear all leases: "
    read -r confirm

    if [[ "$confirm" != "YES" ]]; then
        echo -e "\n${C_WARN}Operation aborted. No changes were made.${C_RESET}"
        pause_key
        return
    fi

    mkdir -p "$BACKUP_DIR"
    local ts_stamp backup_path
    ts_stamp="$(date +%Y%m%d-%H%M%S)"
    backup_path="${BACKUP_DIR}/dhcpd.leases.${ts_stamp}.bak"

    cp -p "$LEASE_FILE" "$backup_path"
    echo -e "${C_OK}[OK] Backed up lease file to: $backup_path${C_RESET}"

    local svc_mode was_running=0
    svc_mode="$(get_service_ctl)"

    if [[ "$svc_mode" == "systemd" ]]; then
        if systemctl is-active --quiet "$DHCP_UNIT"; then
            was_running=1
            systemctl stop "$DHCP_UNIT"
        fi
    elif [[ "$svc_mode" == "sysv" ]]; then
        if service "$DHCP_UNIT" status >/dev/null 2>&1; then
            was_running=1
            service "$DHCP_UNIT" stop
        fi
    fi

    : > "$LEASE_FILE"
    echo -e "${C_OK}[OK] Truncated $LEASE_FILE${C_RESET}"

    if [[ "$was_running" -eq 1 ]]; then
        if [[ "$svc_mode" == "systemd" ]]; then
            systemctl start "$DHCP_UNIT"
        elif [[ "$svc_mode" == "sysv" ]]; then
            service "$DHCP_UNIT" start
        fi
        echo -e "${C_OK}[OK] ${DHCP_UNIT} restarted.${C_RESET}"
    fi

    pause_key
}

# Option 3: Detailed per-lease breakdown including calculated lease duration,
# remaining time, local expiration, and potential manufacturer via ./oui.txt
# (with live online API fallback when not found locally).
option_3_detailed_leases() {
    clear_screen
    echo -e "${C_DOS_HILITE} C:\\DHCPD\\LEASEINFO.EXE - DETAILED LEASE REPORT + MAC VENDOR             ${C_RESET}"
    echo -e "${C_DIM}Source: ${LEASE_FILE} | Local OUI: ${LOCAL_OUI_FILE}${C_RESET}"
    echo ""

    if [[ ! -f "$LEASE_FILE" ]]; then
        echo -e "${C_ERR}Lease file not found: $LEASE_FILE${C_RESET}"
        pause_key
        return
    fi

    ensure_local_oui_prompt
    echo ""

    local data
    data="$(parse_leases "$LEASE_FILE")"
    if [[ -z "$data" ]]; then
        echo -e "${C_WARN}No lease entries found in $LEASE_FILE.${C_RESET}"
        pause_key
        return
    fi

    local now_epoch idx=0
    now_epoch="$(date -u +%s)"

    while IFS=$'\t' read -r ip state next_state mac hostname starts ends cltt uid ddns_fwd; do
        idx=$((idx + 1))

        local vendor start_ep end_ep total_lease remaining local_end
        vendor="$(resolve_mac_vendor "$mac")"
        start_ep="$(utc_to_epoch "$starts")"
        end_ep="$(utc_to_epoch "$ends")"

        if [[ -n "$start_ep" && -n "$end_ep" ]]; then
            total_lease="$(format_duration $((end_ep - start_ep)))"
        else
            total_lease="N/A"
        fi

        if [[ "$ends" == "never" ]]; then
            remaining="Infinite (never expires)"
        elif [[ -n "$end_ep" ]]; then
            local rem_sec=$((end_ep - now_epoch))
            if [[ "$rem_sec" -gt 0 ]]; then
                remaining="$(format_duration "$rem_sec") remaining"
            else
                remaining="Expired ($(( -rem_sec ))s ago)"
            fi
        else
            remaining="N/A"
        fi

        local_end="N/A"
        if [[ -n "$end_ep" ]]; then
            local_end="$(date -d "@${end_ep}" '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null || echo "N/A")"
        fi

        echo -e "${C_BORDER}+------------------------------------------------------------------------------+${C_RESET}"
        printf "${C_BORDER}|${C_RESET} ${C_DOS_HILITE} LEASE #%-3d %-64s ${C_RESET} ${C_BORDER}|${C_RESET}\n" "$idx" "IP: $ip  [$state]"
        echo -e "${C_BORDER}+------------------------------------------------------------------------------+${C_RESET}"
        printf "  %-20s : %s\n" "IP Address" "$ip"
        printf "  %-20s : %s\n" "Hostname" "$hostname"
        printf "  %-20s : %s\n" "MAC Address" "$mac"
        printf "  %-20s : %s\n" "Potential Vendor" "$vendor"
        printf "  %-20s : %s\n" "Client UID" "$uid"
        printf "  %-20s : %s\n" "DDNS Fwd Name" "$ddns_fwd"
        printf "  %-20s : %s (Next: %s)\n" "Binding State" "$state" "$next_state"
        printf "  %-20s : %s\n" "Lease Duration" "$total_lease"
        printf "  %-20s : %s\n" "Starts (UTC)" "$starts"
        printf "  %-20s : %s\n" "Expires (UTC)" "$ends"
        printf "  %-20s : %s\n" "Expires (Local)" "$local_end"
        printf "  %-20s : %s\n" "Time Remaining" "$remaining"
        printf "  %-20s : %s\n" "Last Txn (cltt)" "$cltt"

        # Paginate every 3 leases to prevent long outputs from scrolling off screen
        if [[ $((idx % 3)) -eq 0 ]]; then
            echo ""
            echo -en "${C_DIM}--- Press [ENTER] for next leases (or 'q' + [ENTER] to stop) ---${C_RESET}"
            read -r cont
            if [[ "$cont" == "q" || "$cont" == "Q" ]]; then
                break
            fi
            echo ""
        fi
    done <<< "$data"

    pause_key
}

# Option 4: Download/refresh ./oui.txt via curl or test a single MAC address
option_4_oui_tools() {
    clear_screen
    echo -e "${C_DOS_HILITE} C:\\DHCPD\\OUITOOL.EXE - DOWNLOAD ./OUI.TXT & TEST MAC LOOKUP              ${C_RESET}"
    echo -e "${C_DIM}Current directory OUI target: ${LOCAL_OUI_FILE}${C_RESET}"
    echo ""
    echo "  [D] Download / refresh oui.txt into current working directory via curl"
    echo "  [M] Look up a single MAC address (checks ./oui.txt first, then live API)"
    echo "  [B] Back to main menu"
    echo -n "Select action [D/M/B]: "
    read -r act

    case "$act" in
        d|D)
            echo ""
            download_local_oui || true
            pause_key
            ;;
        m|M)
            echo ""
            echo -n "Enter MAC address (e.g. 00:1A:2B:3C:4D:5E): "
            read -r test_mac
            if [[ -z "$test_mac" ]]; then
                echo -e "${C_WARN}No MAC address entered.${C_RESET}"
            else
                local result
                result="$(resolve_mac_vendor "$test_mac")"
                echo -e "Result: ${C_OK}${result}${C_RESET}"
            fi
            pause_key
            ;;
        *)
            return
            ;;
    esac
}

# Option 5: Display embedded operational notes and script changelog
option_5_changelog_and_notes() {
    clear_screen
    echo -e "${C_DOS_HILITE} C:\\DHCPD\\README.EXE - CHANGELOG & OPERATIONAL NOTES                       ${C_RESET}"
    echo -e "${C_DIM}Author: ${SCRIPT_AUTHOR} | Created: ${SCRIPT_CREATED}${C_RESET}"
    echo ""
    echo -e "${C_OK}OPERATIONAL NOTES:${C_RESET}"
    echo "  * Box alignment: Inner lines are padded/truncated to 78 chars between '|'."
    echo "  * Author & creation: Written by ${SCRIPT_AUTHOR}, created ${SCRIPT_CREATED}."
    echo "  * Blood-red theme & blink: Uses a dark crimson ANSI scheme and blinks the"
    echo "    RUNNING / STOPPED status label on the title bar."
    echo "  * Title bar status & runtime: Displays live dhcpd service status and"
    echo "    process/service uptime right after v1.7 on the title bar."
    echo "  * Startup check: Verifies dhcpd is running; prints a sarcastic message,"
    echo "    waits 10 seconds, and exits if stopped."
    echo "  * Lease parsing: Reads latest lease block per IP from dhcpd.leases and"
    echo "    sorts IPv4 addresses numerically by octet."
    echo "  * Timestamps: dhcpd.leases records times in UTC; Option 3 computes"
    echo "    duration, remaining time, and local expiration."
    echo "  * MAC vendor lookup: Checks /tmp cache, then ./oui.txt, and falls back"
    echo "    to a live online lookup only when no local match is found."
    echo "  * Purging leases: Option 2 backs up dhcpd.leases, stops dhcpd,"
    echo "    truncates the lease file, and restarts dhcpd."
    echo ""
    echo -e "${C_OK}CHANGELOG:${C_RESET}"
    echo "  v1.11 (2026-12-18) - Fixed 80-column box border and menu row spacing."
    echo "  v1.10 (2026-12-18) - Added author (th34ngl3r) and creation date"
    echo "                       (2026-12-18) to metadata, menu, and notes."
    echo "  v1.9 (2026-12-18)  - Applied blood-red theme and blinking status on"
    echo "                       RUNNING / STOPPED title bar indicator."
    echo "  v1.8 (2026-12-18)  - Added service status and dhcpd run time on the"
    echo "                       title bar after v1.7."
    echo "  v1.7 (2026-12-18)  - Added startup check for running dhcpd with a 10s"
    echo "                       sarcastic exit countdown if not running."
    echo "  v1.6 (2026-12-18)  - Added Option 5 to view notes and changelog in-menu."
    echo "  v1.5 (2026-12-18)  - Renamed to DHCPD Lease Manager; added header notes"
    echo "                       and detailed inline comments."
    echo "  v1.4               - Added clear_screen() with clear, tput, and ANSI fallback."
    echo "  v1.3               - Added immediate terminal clear on script launch."
    echo "  v1.2               - Saved/read ./oui.txt in current working directory"
    echo "                       with live API fallback when not found locally."
    echo "  v1.1               - Added MAC manufacturer lookup in Option 3 and Option 4."
    echo "  v1.0               - Initial menu with list, purge/backup, and detailed view."
    pause_key
}

# Prints a single bordered row with exact 78-character inner width (80 total)
print_box_line() {
    local text="$1"
    local inner_w=78
    if [[ "${#text}" -gt "$inner_w" ]]; then
        text="${text:0:$((inner_w - 3))}..."
    fi
    printf "${C_BORDER}|${C_RESET}%-${inner_w}s${C_BORDER}|${C_RESET}\n" "$text"
}

# Prints a highlighted-key menu entry inside the exact 78-character inner box
print_menu_item() {
    local key_str="$1"
    local desc_str="$2"
    local inner_w=78
    local lead="    "
    local gap=" "
    # Visible length: 4 + len(key_str) + 1 + len(desc_str)
    local used=$(( ${#lead} + ${#key_str} + ${#gap} + ${#desc_str} ))
    if [[ "$used" -gt "$inner_w" ]]; then
        local max_desc=$((inner_w - ${#lead} - ${#key_str} - ${#gap} - 3))
        if [[ "$max_desc" -gt 0 ]]; then
            desc_str="${desc_str:0:$max_desc}..."
        else
            desc_str=""
        fi
        used=$(( ${#lead} + ${#key_str} + ${#gap} + ${#desc_str} ))
    fi
    local pad_len=$((inner_w - used))
    local pad
    pad="$(printf '%*s' "$pad_len" '')"
    echo -e "${C_BORDER}|${C_RESET}${lead}${C_DOS_HILITE}${key_str}${C_RESET}${gap}${desc_str}${pad}${C_BORDER}|${C_RESET}"
}

# Renders the main DHCPD Lease Manager menu screen
draw_dos_menu() {
    clear_screen
    local svc_status svc_runtime blink_status prefix suffix pad_len padding clock_str
    if is_dhcpd_running; then
        svc_status="RUNNING"
        svc_runtime="$(get_dhcpd_runtime)"
    else
        svc_status="STOPPED"
        svc_runtime="N/A"
    fi

    clock_str="$(date '+%H:%M:%S')"
    prefix="  DHCPD LEASE MANAGER v1.11 | "
    suffix=" (${svc_runtime}) | ${clock_str}"
    blink_status="${C_BLINK}${svc_status}${C_DOS_BG}"

    local visible_len=$(( ${#prefix} + ${#svc_status} + ${#suffix} ))
    pad_len=$((80 - visible_len))
    if [[ "$pad_len" -lt 0 ]]; then
        pad_len=0
    fi
    padding="$(printf '%*s' "$pad_len" '')"

    echo -e "${C_DOS_BG}================================================================================${C_RESET}"
    echo -e "${C_DOS_BG}${prefix}${blink_status}${suffix}${padding}${C_RESET}"
    echo -e "${C_DOS_BG}================================================================================${C_RESET}"
    echo -e "${C_BORDER}+------------------------------------------------------------------------------+${C_RESET}"
    print_box_line "  Author   : ${SCRIPT_AUTHOR} (Created: ${SCRIPT_CREATED})"
    print_box_line "  Lease DB : ${LEASE_FILE}"
    print_box_line "  Local OUI: ${LOCAL_OUI_FILE}"
    echo -e "${C_BORDER}+------------------------------------------------------------------------------+${C_RESET}"
    print_box_line ""
    print_menu_item " 1) " "List all leases"
    print_menu_item " 2) " "Release all leases (backup & clear dhcpd.leases)"
    print_menu_item " 3) " "Detailed lease info (checks ./oui.txt first, live API if missing)"
    print_menu_item " 4) " "Download/update ./oui.txt via curl or test a single MAC"
    print_menu_item " 5) " "View changelog & operational notes"
    print_menu_item " Q) " "Exit to shell"
    print_box_line ""
    echo -e "${C_BORDER}+------------------------------------------------------------------------------+${C_RESET}"
    echo -n "Select option [1-5, Q]: "
}

# Main interactive loop
while true; do
    draw_dos_menu
    read -r choice
    case "$choice" in
        1) option_1_list_leases ;;
        2) option_2_release_all_leases ;;
        3) option_3_detailed_leases ;;
        4) option_4_oui_tools ;;
        5) option_5_changelog_and_notes ;;
        q|Q|exit|EXIT)
            clear_screen
            echo "Exiting DHCPD Lease Manager."
            exit 0
            ;;
        *)
            echo -e "\n${C_ERR}Bad command or file name. Choose 1, 2, 3, 4, 5, or Q.${C_RESET}"
            sleep 1
            ;;
    esac
done
