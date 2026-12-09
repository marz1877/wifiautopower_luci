#!/bin/sh
# Shared helpers for WiFi Auto Power Adjust. Source this file; do not execute it.

WIFI_PROG="/usr/bin/WifiPowerAutoAdjust.sh"

# Read the enabled flag. A missing key means enabled (upgraded configs).
wifiautoadjust_enabled() {
    local enabled
    enabled=$(uci get wifiautoadjust.@settings[0].enabled 2>/dev/null)
    case "$enabled" in
        0|false|no|off) return 1 ;;
    esac
    return 0
}

# Cron, hotplug and init.d execute the main script directly, so the exec bit is required.
check_executable() {
    if [ ! -x "$WIFI_PROG" ]; then
        logger -t wifiautoadjust -p daemon.err \
            "ERROR: $WIFI_PROG is not executable, run: chmod 755 $WIFI_PROG"
        return 1
    fi
    return 0
}

# Extract the ESSID from iwinfo "info" output.
ssid_from_info() {
    printf '%s' "$1" | sed -n 's/.*ESSID: "\(.*\)".*/\1/p'
}
