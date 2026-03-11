#!/bin/bash
# dell-fan-control.sh
# Persistently enforces a target fan speed on Dell PowerEdge R720/R720XD,
# fighting back against iDRAC's tendency to override manual control when
# non-Dell PCIe cards (e.g. LSI HBAs) are present.
#
# Usage:
#   sudo bash dell-fan-control.sh            # run once (uses defaults)
#   sudo bash dell-fan-control.sh --daemon   # loop forever (for systemd)
#   sudo bash dell-fan-control.sh --install  # install as a systemd service
#
# Environment overrides (export before running, or set below):
#   FAN_SPEED=20        # target fan speed as a percentage (1–100)
#   CHECK_INTERVAL=60   # seconds between iDRAC override checks
#   TEMP_LIMIT=65       # CPU inlet °C above which we let iDRAC take over

set -euo pipefail

# ── Configuration (edit these or override via environment) ────────────────────
FAN_SPEED="${FAN_SPEED:-20}"          # % — 20 is quiet but safe for most loads
CHECK_INTERVAL="${CHECK_INTERVAL:-60}" # seconds
TEMP_LIMIT="${TEMP_LIMIT:-65}"        # hand back to iDRAC above this °C
IPMITOOL="${IPMITOOL:-ipmitool}"

# ── Colour helpers ────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
info()  { echo -e "$(date '+%H:%M:%S') ${GREEN}[INFO]${NC}  $*"; }
warn()  { echo -e "$(date '+%H:%M:%S') ${YELLOW}[WARN]${NC}  $*"; }
error() { echo -e "$(date '+%H:%M:%S') ${RED}[ERROR]${NC} $*"; exit 1; }

# ── Sanity checks ─────────────────────────────────────────────────────────────
[[ $EUID -ne 0 ]] && error "Run as root."
command -v "$IPMITOOL" &>/dev/null || error "ipmitool not found. Run: apt install ipmitool"

# ── Convert % to hex ──────────────────────────────────────────────────────────
pct_to_hex() {
    local pct=$1
    [[ $pct -lt 1  ]] && pct=1
    [[ $pct -gt 100 ]] && pct=100
    printf '0x%02x' "$pct"
}

# ── Fan control primitives ────────────────────────────────────────────────────
fan_manual() {
    $IPMITOOL raw 0x30 0x30 0x01 0x00 &>/dev/null
}

fan_auto() {
    $IPMITOOL raw 0x30 0x30 0x01 0x01 &>/dev/null
}

fan_set() {
    local hex
    hex=$(pct_to_hex "$1")
    $IPMITOOL raw 0x30 0x30 0x02 0xff "$hex" &>/dev/null
}

# ── Read current inlet temperature ───────────────────────────────────────────
get_inlet_temp() {
    # Returns integer °C, or 0 on failure
    $IPMITOOL sdr type Temperature 2>/dev/null \
        | grep -i "inlet\|ambient" \
        | grep -oP '\d+(?= degrees)' \
        | head -1 \
        || echo 0
}

# ── Apply manual fan speed ────────────────────────────────────────────────────
apply_fan_speed() {
    local speed=$1
    fan_manual
    fan_set "$speed"
    info "Fan speed set to ${speed}%  ($(pct_to_hex "$speed"))"
}

# ── Read actual RPM for confirmation ─────────────────────────────────────────
show_fan_status() {
    echo -e "\n${CYAN}Current fan readings:${NC}"
    $IPMITOOL sdr type Fan 2>/dev/null | grep -v "^$" || true
    echo ""
}

# ── One-shot apply ────────────────────────────────────────────────────────────
run_once() {
    info "Applying manual fan control at ${FAN_SPEED}%..."
    apply_fan_speed "$FAN_SPEED"
    show_fan_status
}

# ── Daemon loop (re-applies every CHECK_INTERVAL seconds) ────────────────────
run_daemon() {
    info "Starting fan control daemon (target=${FAN_SPEED}%, interval=${CHECK_INTERVAL}s, temp_limit=${TEMP_LIMIT}°C)"
    local auto_mode=0

    while true; do
        local temp
        temp=$(get_inlet_temp)

        if [[ $temp -ge $TEMP_LIMIT ]]; then
            if [[ $auto_mode -eq 0 ]]; then
                warn "Inlet temp ${temp}°C ≥ ${TEMP_LIMIT}°C — handing control back to iDRAC."
                fan_auto
                auto_mode=1
            fi
        else
            if [[ $auto_mode -eq 1 ]]; then
                info "Temp back to ${temp}°C — resuming manual control."
                auto_mode=0
            fi
            # Always re-apply in case iDRAC grabbed control due to a PCIe card event
            apply_fan_speed "$FAN_SPEED"
        fi

        sleep "$CHECK_INTERVAL"
    done
}

# ── Install as systemd service ────────────────────────────────────────────────
install_service() {
    local script_dest="/usr/local/sbin/dell-fan-control.sh"
    local service_file="/etc/systemd/system/dell-fan-control.service"

    info "Copying script to $script_dest..."
    cp "$0" "$script_dest"
    chmod +x "$script_dest"

    info "Writing systemd unit to $service_file..."
    cat > "$service_file" <<EOF
[Unit]
Description=Dell R720XD Fan Speed Controller
After=network.target

[Service]
Type=simple
Environment="FAN_SPEED=${FAN_SPEED}"
Environment="CHECK_INTERVAL=${CHECK_INTERVAL}"
Environment="TEMP_LIMIT=${TEMP_LIMIT}"
ExecStart=/usr/local/sbin/dell-fan-control.sh --daemon
ExecStop=/usr/bin/ipmitool raw 0x30 0x30 0x01 0x01
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    systemctl enable --now dell-fan-control.service
    info "Service installed and started."
    info "To change fan speed: edit FAN_SPEED in $service_file then 'systemctl restart dell-fan-control'"
    systemctl status dell-fan-control.service --no-pager
}

# ── Restore auto on SIGTERM/SIGINT (clean exit) ───────────────────────────────
trap 'warn "Caught signal — restoring iDRAC auto fan control."; fan_auto; exit 0' SIGTERM SIGINT

# ── Entry point ───────────────────────────────────────────────────────────────
case "${1:-}" in
    --daemon)  run_daemon ;;
    --install) install_service ;;
    --status)  show_fan_status ;;
    --auto)    fan_auto; info "iDRAC auto fan control restored." ;;
    *)         run_once ;;
esac
