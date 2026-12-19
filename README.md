# DHCPD Lease Manager

**Author:** th34ngl3r  
**Created:** 2026-12-18  
**Script:** `dhcp_info.sh`

An interactive, terminal-inspired user interface (TUI) written in Bash for inspecting and managing ISC `dhcpd` leases on Linux/BSD servers. Styled with a blood-red/crimson ANSI theme and exact 80-column box alignment, it includes a live service status and runtime indicator on the title bar, a startup service check, local-first IEEE OUI MAC vendor lookups with online fallback, and safe backup/reset tooling for `dhcpd.leases`.

---

## Features

* **Title Bar Live Status & Runtime:** Displays the `RUNNING` / `STOPPED` status (with ANSI blink) and `dhcpd` service/process uptime alongside the current clock.
* **Startup Service Guard:** Checks whether `dhcpd` is running via `systemd`, SysV `service`, or process lookup (`pgrep` / `ps`) before launching the menu. If stopped, displays a sarcastic diagnostic message, runs a 10-second countdown, and exits.
* **Cross-Environment Screen Clearing:** Uses `clear_screen()` with fallbacks across `clear`, `tput clear`, and raw ANSI escape sequences (`\033[2J\033[H`) for minimal server images.
* **Option 1 — List All Leases:** Parses `dhcpd.leases`, keeps the latest binding record per IPv4 address, sorts IPs numerically by octet, and displays a color-coded summary table.
* **Option 2 — Release / Clear All Leases:** Requires root privileges (`sudo`) and explicit `YES` confirmation, backs up `dhcpd.leases` to `/var/backups/dhcpd-leases`, stops `dhcpd`, truncates the lease file, and restarts `dhcpd` if it was active.
* **Option 3 — Detailed Lease Report + MAC Vendor:** Shows per-lease metadata (IP, MAC, hostname, client UID, DDNS forward name, binding states, total lease duration, UTC & local expiration timestamps, remaining time, and `cltt`), paginated every 3 leases, and resolves hardware vendors using a local-first lookup order:
  1. `/tmp/dhcp_mac_vendor_cache.tsv`
  2. `./oui.txt` in the current working directory
  3. Live online API fallback (`api.macvendors.com`) when not found locally
* **Option 4 — OUI Tools (`./oui.txt` & Single MAC Lookup):** Downloads/refreshes IEEE's `oui.txt` into the current working directory via `curl` (using an atomic temporary file) or tests a single MAC address on demand.
* **Option 5 — Changelog & Operational Notes:** Displays embedded operational notes and version history directly inside the terminal UI.

---

## Requirements & Compatibility

* **Shell & Core Utilities:** `bash`, `awk`, `sed`, `grep`, `date`, `printf`, and `ps` (or `pgrep`).
* **Optional Utilities:** `curl` (for downloading `./oui.txt` and live API fallback lookups), `systemctl` or `service` (for service status, uptime, and stop/start during lease purges), `clear` or `tput` (optional; `clear_screen()` falls back to ANSI escapes).
* **Lease File Auto-Detection:** Checks `LEASE_FILE` if exported in the environment, otherwise probes:
  * `/var/lib/dhcp/dhcpd.leases`
  * `/var/lib/dhcpd/dhcpd.leases`
  * `/var/db/dhcpd/dhcpd.leases`

---

## Installation & Usage

1. Clone or copy `dhcp_info.sh` onto your server and make it executable:

   ```bash
   chmod +x dhcp_info.sh
   ```

2. Run the script (use `sudo` if you plan to use **Option 2** to back up, clear, and restart `dhcpd`):

   ```bash
   ./dhcp_info.sh
   ```

   To point to a custom lease file location:

   ```bash
   LEASE_FILE=/custom/path/dhcpd.leases ./dhcp_info.sh
   ```

---

## Menu Overview

| Key | Action | Notes |
| :--- | :--- | :--- |
| `1` | **List all leases** | Latest lease state per IPv4 address, sorted numerically |
| `2` | **Release all leases** | Requires `root` + `YES` confirmation; creates timestamped `.bak` in `/var/backups/dhcpd-leases` |
| `3` | **Detailed lease info** | Prompts to download `./oui.txt` if missing; paginates every 3 leases |
| `4` | **OUI tools** | `[D]` download/refresh `./oui.txt` via `curl` or `[M]` test a single MAC address |
| `5` | **View changelog & operational notes** | Displays embedded notes and release history |
| `Q` | **Exit to shell** | Cleanly exits the interactive loop |

---

## Operational Notes

* **How `dhcpd.leases` Works:** ISC `dhcpd` appends lease state changes over time and periodically compacts the file. Parsing tracks the final block seen for each IPv4 address so historical transitions do not mask current state.
* **Purging Leases vs. Client Renewal:** Clearing `dhcpd.leases` resets server-side lease tracking after backing up the file and restarting `dhcpd`; existing clients retain their current IP until their lease renews or expires unless refreshed on the client side.
* **Terminal Blinking & Colors:** The title bar status uses ANSI blink (`\033[5m`) and a dark crimson palette (`\033[41;97m`). Some terminal emulators or multiplexers (`tmux` / `screen`) may disable text blinking depending on client settings.

---

## Changelog

* **v1.11** — Fixed 80-column box border and menu row spacing so variable-length file paths never misalign the right border.
* **v1.10** — Added author (`th34ngl3r`) and creation date (`2026-12-18`) to metadata, menu, and notes.
* **v1.9** — Applied blood-red theme and blinking status on `RUNNING` / `STOPPED` title bar indicator.
* **v1.8** — Added service status and `dhcpd` run time on the title bar.
* **v1.7** — Added initial startup check for running `dhcpd` with a 10-second sarcastic exit countdown if stopped.
* **v1.6** — Added Option 5 to view notes and changelog in-menu.
* **v1.5** — Renamed to **DHCPD Lease Manager**; added header notes and detailed inline comments.
* **v1.4** — Added `clear_screen()` with `clear`, `tput`, and ANSI escape fallback.
* **v1.3** — Added immediate terminal clear on script launch.
* **v1.2** — Saved/read `./oui.txt` in the current working directory with live API fallback when not found locally.
* **v1.1** — Added MAC manufacturer lookup in Option 3 and added Option 4 for OUI download/refresh and single-MAC testing.
* **v1.0** — Initial menu with list, purge/backup, and detailed view.
