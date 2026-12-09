#!/bin/sh
#v1.7 - Added input validation, error handling, semaphore atomicity, dynamic PHY detection

COMMON_LIB="/usr/share/wifiautoadjust/common.sh"
[ -f "$COMMON_LIB" ] && . "$COMMON_LIB"

# One timestamp per run, reused by cache, state, idle and semaphore checks
RUN_TIMESTAMP=$(date +%s)

# Routine tracing is off unless DEBUG=1; functional printf calls stay direct
DEBUG=${DEBUG:-false}
dbg() {
    is_true "$DEBUG" && printf "$@"
}

# Parse mode arguments anywhere on the command line (hotplug passes "bypass" as $3)
BYPASS_SEMAPHORE=false
SKIP_SEMAPHORE=false
BOOT_MODE=false
SKIP_NIGHT_CHECK=false
NIGHT_ONLY=false
CLEAR_CACHE=false
REFRESH_HARDWARE=false
for arg in "$@"; do
    case "$arg" in
        bypass)
            BYPASS_SEMAPHORE=true
            ;;
        boot)
            BOOT_MODE=true
            ;;
        boot-max)
            BOOT_MODE=true
            SKIP_NIGHT_CHECK=true
            ;;
        night-only)
            NIGHT_ONLY=true
            ;;
        clear-cache)
            CLEAR_CACHE=true
            ;;
        refresh_hardware)
            REFRESH_HARDWARE=true
            ;;
    esac
done

# Plain scheduled runs wait until the delayed boot steps have finished.
# Explicit modes (boot, hotplug bypass, maintenance) are not held.
if [ "$BYPASS_SEMAPHORE" = false ] && [ "$BOOT_MODE" = false ] && [ "$NIGHT_ONLY" = false ] && [ "$REFRESH_HARDWARE" != true ] && [ "$CLEAR_CACHE" != true ] && [ -f "$NORMAL_HOLD_FILE" ]; then
    hold_until=$(cat "$NORMAL_HOLD_FILE" 2>/dev/null)
    case "$hold_until" in
        ''|*[!0-9]*) hold_until=0 ;;
    esac
    if [ "$RUN_TIMESTAMP" -lt "$hold_until" ]; then
        exit 0
    fi
fi

# Check enabled status (skip for bypass mode and for maintenance actions)
if [ "$BYPASS_SEMAPHORE" = false ] && [ "$CLEAR_CACHE" != true ] && ! wifiautoadjust_enabled; then
	logger "WiFi Auto Power Adjust: Service disabled in UCI config, exiting"
	exit 0
fi

# The startup pass must always run, even if a stale semaphore survived.
# Hotplug bypass still honours the semaphore, so power cannot flap on every lease event.
if [ "$BOOT_MODE" = true ]; then
    BYPASS_SEMAPHORE=true
    SKIP_SEMAPHORE=true
fi

# Cleanup function for temp files and state
cleanup() {
    rm -f /tmp/phy*_contains
    rm -f /tmp/wifiautoadjust_*_lock
}
trap cleanup EXIT INT TERM

# Function to validate numeric input
validate_numeric() {
    local value="$1"
    local min="$2"
    local max="$3"
    local name="$4"
    
    if [ -z "$value" ]; then
        echo "Error: $name is not set"
        return 1
    fi
    
    # Remove any whitespace
    value=$(echo "$value" | tr -d '[:space:]')
    
    # Check if numeric using shell arithmetic (handles negative numbers)
    if ! [ "$value" -eq "$value" ] 2>/dev/null; then
        echo "Error: $name must be numeric (got: '$value')"
        return 1
    fi
    
    if [ -n "$min" ] && [ "$value" -lt "$min" ]; then
        echo "Error: $name must be >= $min (got: $value)"
        return 1
    fi
    
    if [ -n "$max" ] && [ "$value" -gt "$max" ]; then
        echo "Error: $name must be <= $max (got: $value)"
        return 1
    fi
    
    return 0
}

# Function to validate boolean input
validate_boolean() {
    local value="$1"
    local name="$2"
    
    case "$value" in
        true|false|yes|no|1|0)
            return 0
            ;;
        *)
            echo "Error: $name must be true/false/yes/no/1/0 (got: $value)"
            return 1
            ;;
    esac
}

# Function to test boolean values (1/0, true/false, yes/no, on)
is_true() {
    case "$1" in
        1|true|yes|on)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# Function to validate HH:MM time input
validate_time() {
    local value="$1"
    local name="$2"

    case "$value" in
        [01][0-9]:[0-5][0-9]|2[0-3]:[0-5][0-9])
            return 0
            ;;
        *)
            echo "Error: $name must be HH:MM in 24-hour time (got: $value)"
            return 1
            ;;
    esac
}

# Hardware cache file (permanent location)
HARDWARE_CACHE_FILE="/etc/wifiautoadjust/hardware.cache"

# Function to detect and cache hardware info
detect_and_cache_hardware() {
    local force_refresh="${1:-false}"
    
    # Use cache if exists and not forcing refresh
    if [ "$force_refresh" != "true" ] && [ -f "$HARDWARE_CACHE_FILE" ]; then
        logger -t "$TAG" -p "$PRIO" "Using cached hardware info"
        return 0
    fi
    
    logger -t "$TAG" -p "$PRIO" "Detecting hardware capabilities..."
    
    # Create cache directory if needed
    mkdir -p "$(dirname "$HARDWARE_CACHE_FILE")"
    
    # Detect PHYs and their max power
    local phy0_max=3000
    local phy1_max=3000
    
    if command -v iw >/dev/null 2>&1; then
        phy0_max=$(iw phy phy0 info 2>/dev/null | awk '/^[[:space:]]*TX Power/ {print $3 * 100}')
        phy1_max=$(iw phy phy1 info 2>/dev/null | awk '/^[[:space:]]*TX Power/ {print $3 * 100}')
    fi
    
    # Use defaults if detection failed
    phy0_max=${phy0_max:-3000}
    phy1_max=${phy1_max:-3000}
    
    # Write to cache (atomic)
    local temp_file="${HARDWARE_CACHE_FILE}.tmp"
    echo "phy0_max:${phy0_max}" > "$temp_file"
    echo "phy1_max:${phy1_max}" >> "$temp_file"
    echo "detected:$RUN_TIMESTAMP" >> "$temp_file"
    mv "$temp_file" "$HARDWARE_CACHE_FILE"
    
    logger -t "$TAG" -p "$PRIO" "Hardware cached: phy0_max=${phy0_max}, phy1_max=${phy1_max}"
}

# Function to get max power from hardware cache
get_hardware_max_power() {
    local phy="$1"
    local phy_key="${phy}_max"
    
    # Detect only once; repeated calls read the existing cache silently
    [ -f "$HARDWARE_CACHE_FILE" ] || detect_and_cache_hardware false
    
    # Read from cache with shell builtins only
    if [ -f "$HARDWARE_CACHE_FILE" ]; then
        while IFS=: read -r key value rest; do
            if [ "$key" = "$phy_key" ]; then
                echo "$value"
                return 0
            fi
        done < "$HARDWARE_CACHE_FILE"
    fi
    echo "3000"
}

# Function to validate configuration
validate_config() {
    local errors=0
    
    # Get hardware limits
    local hw_max_phy0=$(get_hardware_max_power "phy0")
    local hw_max_phy1=$(get_hardware_max_power "phy1")
    
    logger -t "$TAG" -p "$PRIO" "Hardware max power: phy0=${hw_max_phy0}, phy1=${hw_max_phy1}"
    
    # Validate against hardware limits
    if [ "$MAX_POWER_PHY0" -gt "$hw_max_phy0" ]; then
        echo "Error: MAX_POWER_PHY0 ($MAX_POWER_PHY0) exceeds hardware limit ($hw_max_phy0)"
        MAX_POWER_PHY0=$hw_max_phy0
        echo "Warning: Adjusted MAX_POWER_PHY0 to hardware limit: $hw_max_phy0"
    fi
    
    if [ "$MAX_POWER_PHY1" -gt "$hw_max_phy1" ]; then
        echo "Error: MAX_POWER_PHY1 ($MAX_POWER_PHY1) exceeds hardware limit ($hw_max_phy1)"
        MAX_POWER_PHY1=$hw_max_phy1
        echo "Warning: Adjusted MAX_POWER_PHY1 to hardware limit: $hw_max_phy1"
    fi
    
    validate_numeric "$MIN_POWER_PHY0" 100 "$hw_max_phy0" "MIN_POWER_PHY0" || errors=$((errors + 1))
    validate_numeric "$MIN_POWER_PHY1" 100 "$hw_max_phy1" "MIN_POWER_PHY1" || errors=$((errors + 1))
    validate_numeric "$MAX_POWER_PHY0" 100 "$hw_max_phy0" "MAX_POWER_PHY0" || errors=$((errors + 1))
    validate_numeric "$MAX_POWER_PHY1" 100 "$hw_max_phy1" "MAX_POWER_PHY1" || errors=$((errors + 1))
    validate_numeric "$DELAY" 0 3600 "DELAY" || errors=$((errors + 1))
    validate_numeric "$SEMAPHORE_DELAY" 0 3600 "SEMAPHORE_DELAY" || errors=$((errors + 1))
    validate_numeric "$BANDWIDTH_THRESHOLD_KBPS" 0 1000000 "BANDWIDTH_THRESHOLD_KBPS" || errors=$((errors + 1))
    validate_numeric "$BANDWIDTH_CHECK_INTERVAL" 1 60 "BANDWIDTH_CHECK_INTERVAL" || errors=$((errors + 1))
    validate_numeric "$RSSI_THRESHOLD" -100 0 "RSSI_THRESHOLD" || errors=$((errors + 1))
    validate_numeric "$RSSI_BOOST_POWER" 100 30000 "RSSI_BOOST_POWER" || errors=$((errors + 1))
    validate_numeric "$WEAK_CLIENT_MAX_INACTIVE_MS" 0 604800000 "WEAK_CLIENT_MAX_INACTIVE_MS" || errors=$((errors + 1))
    validate_numeric "$SNR_THRESHOLD" -100 100 "SNR_THRESHOLD" || errors=$((errors + 1))
    validate_numeric "$RETRY_RATE_THRESHOLD" 0 100 "RETRY_RATE_THRESHOLD" || errors=$((errors + 1))
    validate_numeric "$TX_FAIL_RATE_THRESHOLD" 0 100 "TX_FAIL_RATE_THRESHOLD" || errors=$((errors + 1))
    validate_numeric "$BOOST_SCORE_THRESHOLD" 0 100 "BOOST_SCORE_THRESHOLD" || errors=$((errors + 1))
    validate_boolean "$WEAK_CLIENT_ACTIVITY_CHECK" "WEAK_CLIENT_ACTIVITY_CHECK" || errors=$((errors + 1))
    validate_boolean "$SCORE_BASED_CHECK" "SCORE_BASED_CHECK" || errors=$((errors + 1))
    validate_boolean "$LINK_QUALITY_CHECK" "LINK_QUALITY_CHECK" || errors=$((errors + 1))
    validate_boolean "$SIGNAL_QUALITY_CHECK" "SIGNAL_QUALITY_CHECK" || errors=$((errors + 1))
    validate_boolean "$BOOT_MAX_POWER" "BOOT_MAX_POWER" || errors=$((errors + 1))
    validate_boolean "$NIGHT_MODE_ENABLED" "NIGHT_MODE_ENABLED" || errors=$((errors + 1))
    validate_time "$NIGHT_OFF_TIME" "NIGHT_OFF_TIME" || errors=$((errors + 1))
    validate_time "$NIGHT_ON_TIME" "NIGHT_ON_TIME" || errors=$((errors + 1))
    case "$NIGHT_RADIO" in
        radio0|radio1|both)
            ;;
        *)
            echo "Error: NIGHT_RADIO must be radio0, radio1 or both (got: $NIGHT_RADIO)"
            errors=$((errors + 1))
            ;;
    esac
    case "$NIGHT_RADIO0_PHY" in
        phy[0-9]*) ;;
        *) echo "Error: NIGHT_RADIO0_PHY must be phyN (got: $NIGHT_RADIO0_PHY)"; errors=$((errors + 1)) ;;
    esac
    case "$NIGHT_RADIO1_PHY" in
        phy[0-9]*) ;;
        *) echo "Error: NIGHT_RADIO1_PHY must be phyN (got: $NIGHT_RADIO1_PHY)"; errors=$((errors + 1)) ;;
    esac
    
    # Validate MIN < MAX for each PHY
    if [ "$MIN_POWER_PHY0" -ge "$MAX_POWER_PHY0" ]; then
        echo "Error: MIN_POWER_PHY0 ($MIN_POWER_PHY0) must be < MAX_POWER_PHY0 ($MAX_POWER_PHY0)"
        errors=$((errors + 1))
    fi
    
    if [ "$MIN_POWER_PHY1" -ge "$MAX_POWER_PHY1" ]; then
        echo "Error: MIN_POWER_PHY1 ($MIN_POWER_PHY1) must be < MAX_POWER_PHY1 ($MAX_POWER_PHY1)"
        errors=$((errors + 1))
    fi
    
    if [ $errors -gt 0 ]; then
        echo "Configuration validation failed with $errors error(s)"
        return 1
    fi
    
    return 0
}

# Function to acquire lock with timeout
acquire_lock() {
    local lock_file="$1"
    local timeout=${2:-30}
    local count=0
    
    while [ $count -lt $timeout ]; do
        if ( set -o noclobber; echo "$$" > "$lock_file" ) 2>/dev/null; then
            return 0
        fi
        sleep 1
        count=$((count + 1))
    done
    
    echo "Failed to acquire lock $lock_file after $timeout seconds"
    return 1
}

# Function to release lock
release_lock() {
    local lock_file="$1"
    rm -f "$lock_file" 2>/dev/null
}

# Load configuration from file if exists
CONFIG_FILE="/etc/WifiAutoPower.conf"
if [ -f "$CONFIG_FILE" ]; then
    . "$CONFIG_FILE"
fi

# Load UCI configuration with one process and parse it in the shell
if command -v uci >/dev/null 2>&1; then
    UCI_CONFIG=$(uci show wifiautoadjust.@settings[0] 2>/dev/null)
    if [ -n "$UCI_CONFIG" ]; then
        while IFS= read -r line; do
            pair=${line##*.}
            key=${pair%%=*}
            value=${pair#*=}
            value=${value#\'}
            value=${value%\'}
            case "$key" in
                tag) TAG=$value ;;
                prio) PRIO=$value ;;
                boot_max_power) BOOT_MAX_POWER=$value ;;
                min_power_phy0) MIN_POWER_PHY0=$value ;;
                min_power_phy1) MIN_POWER_PHY1=$value ;;
                med_power_phy0) MED_POWER_PHY0=$value ;;
                med_power_phy1) MED_POWER_PHY1=$value ;;
                max_power_phy0) MAX_POWER_PHY0=$value ;;
                max_power_phy1) MAX_POWER_PHY1=$value ;;
                delay) DELAY=$value ;;
                semaphore_delay) SEMAPHORE_DELAY=$value ;;
                ssids_to_ignore) SSIDS_TO_IGNORE=$value ;;
                ipset_mac_ignore) IPSET_MAC_IGNORE=$value ;;
                bandwidth_threshold_kbps) BANDWIDTH_THRESHOLD_KBPS=$value ;;
                med_bandwidth_threshold_kbps) MED_BANDWIDTH_THRESHOLD_KBPS=$value ;;
                bandwidth_check_interval) BANDWIDTH_CHECK_INTERVAL=$value ;;
                signal_quality_check) SIGNAL_QUALITY_CHECK=$value ;;
                rssi_threshold) RSSI_THRESHOLD=$value ;;
                rssi_boost_power) RSSI_BOOST_POWER=$value ;;
                weak_client_activity_check) WEAK_CLIENT_ACTIVITY_CHECK=$value ;;
                weak_client_max_inactive_ms) WEAK_CLIENT_MAX_INACTIVE_MS=$value ;;
                link_quality_check) LINK_QUALITY_CHECK=$value ;;
                snr_threshold) SNR_THRESHOLD=$value ;;
                retry_rate_threshold) RETRY_RATE_THRESHOLD=$value ;;
                tx_fail_rate_threshold) TX_FAIL_RATE_THRESHOLD=$value ;;
                score_based_check) SCORE_BASED_CHECK=$value ;;
                boost_score_threshold) BOOST_SCORE_THRESHOLD=$value ;;
                idle_timeout_enabled) IDLE_TIMEOUT_ENABLED=$value ;;
                idle_timeout_minutes) IDLE_TIMEOUT_MINUTES=$value ;;
                idle_power_phy0) IDLE_POWER_PHY0=$value ;;
                idle_power_phy1) IDLE_POWER_PHY1=$value ;;
                cache_iwinfo_enabled) CACHE_IWINFO_ENABLED=$value ;;
                night_mode_enabled) NIGHT_MODE_ENABLED=$value ;;
                night_off_time) NIGHT_OFF_TIME=$value ;;
                night_on_time) NIGHT_ON_TIME=$value ;;
                night_radio) NIGHT_RADIO=$value ;;
                night_radio0_phy) NIGHT_RADIO0_PHY=$value ;;
                night_radio1_phy) NIGHT_RADIO1_PHY=$value ;;
            esac
        done <<EOF
$UCI_CONFIG
EOF
    fi
fi

# Set defaults for undefined variables
TAG=${TAG:-"WIFIPOWER"}
PRIO=${PRIO:-"daemon.info"}
BOOT_MAX_POWER=${BOOT_MAX_POWER:-"1"}
MIN_POWER_PHY0=${MIN_POWER_PHY0:-"1000"}
MIN_POWER_PHY1=${MIN_POWER_PHY1:-"1000"}
MED_POWER_PHY0=${MED_POWER_PHY0:-"1200"}
MED_POWER_PHY1=${MED_POWER_PHY1:-"1200"}
MAX_POWER_PHY0=${MAX_POWER_PHY0:-"2000"}
MAX_POWER_PHY1=${MAX_POWER_PHY1:-"2100"}
DELAY=${DELAY:-"0"}
SEMAPHORE_DELAY=${SEMAPHORE_DELAY:-"300"}
SEMAPHORE_2G_FILE=${SEMAPHORE_2G_FILE:-"/tmp/cronjob_semaphore_2g"}
SEMAPHORE_5G_FILE=${SEMAPHORE_5G_FILE:-"/tmp/cronjob_semaphore_5g"}
SSIDS_TO_IGNORE=${SSIDS_TO_IGNORE:-""}
IPSET_MAC_IGNORE=${IPSET_MAC_IGNORE:-""}
BANDWIDTH_THRESHOLD_KBPS=${BANDWIDTH_THRESHOLD_KBPS:-"100"}
MED_BANDWIDTH_THRESHOLD_KBPS=${MED_BANDWIDTH_THRESHOLD_KBPS:-"1000"}
BANDWIDTH_CHECK_INTERVAL=${BANDWIDTH_CHECK_INTERVAL:-"5"}
SIGNAL_QUALITY_CHECK=${SIGNAL_QUALITY_CHECK:-"false"}
RSSI_THRESHOLD=${RSSI_THRESHOLD:-"-70"}
RSSI_BOOST_POWER=${RSSI_BOOST_POWER:-"1800"}
WEAK_CLIENT_ACTIVITY_CHECK=${WEAK_CLIENT_ACTIVITY_CHECK:-"false"}
WEAK_CLIENT_MAX_INACTIVE_MS=${WEAK_CLIENT_MAX_INACTIVE_MS:-"60000"}
LINK_QUALITY_CHECK=${LINK_QUALITY_CHECK:-"false"}
SNR_THRESHOLD=${SNR_THRESHOLD:-"15"}
RETRY_RATE_THRESHOLD=${RETRY_RATE_THRESHOLD:-"30"}
TX_FAIL_RATE_THRESHOLD=${TX_FAIL_RATE_THRESHOLD:-"10"}
SCORE_BASED_CHECK=${SCORE_BASED_CHECK:-"0"}
BOOST_SCORE_THRESHOLD=${BOOST_SCORE_THRESHOLD:-"6"}
IDLE_TIMEOUT_ENABLED=${IDLE_TIMEOUT_ENABLED:-"false"}
IDLE_TIMEOUT_MINUTES=${IDLE_TIMEOUT_MINUTES:-"60"}
IDLE_POWER_PHY0=${IDLE_POWER_PHY0:-"1000"}
IDLE_POWER_PHY1=${IDLE_POWER_PHY1:-"1000"}
CACHE_IWINFO_ENABLED=${CACHE_IWINFO_ENABLED:-"true"}
NIGHT_MODE_ENABLED=${NIGHT_MODE_ENABLED:-"false"}
NIGHT_OFF_TIME=${NIGHT_OFF_TIME:-"23:00"}
NIGHT_ON_TIME=${NIGHT_ON_TIME:-"07:00"}
NIGHT_RADIO=${NIGHT_RADIO:-"radio1"}
NIGHT_RADIO0_PHY=${NIGHT_RADIO0_PHY:-"phy0"}
NIGHT_RADIO1_PHY=${NIGHT_RADIO1_PHY:-"phy1"}

# Validate configuration
if ! validate_config; then
    logger -t "$TAG" -p "$PRIO" "Configuration validation failed, exiting"
    exit 1
fi

# State file prefix for tracking power changes (one file per PHY)
STATE_FILE_PREFIX="/tmp/wifiautoadjust"

# State file for tracking idle timeout
IDLE_STATE_FILE="/tmp/wifiautoadjust_idle.state"

# State file for night mode (records the radio that was turned off)
NIGHT_MODE_STATE_FILE="/tmp/wifiautoadjust_night.state"

# PHYs turned down by night mode (boot max power must skip these)
NIGHT_OFF_PHYS=""

# init.d writes the end of the boot sequence here; plain cron runs wait for it
NORMAL_HOLD_FILE="/tmp/wifiautoadjust_normal_hold"

# Cache file for iwinfo results
IWINFO_CACHE_FILE="/tmp/wifiautoadjust_iwinfo.cache"

# Function to set TX power for a PHY
apply_power() {
    local phy="$1"
    local power="$2"

    iw phy "$phy" set txpower fixed "$power" 2>/dev/null || {
        echo "Failed to set power for $phy to $power"
        return 1
    }
}

# Cleanup function for signal handlers
cleanup_and_restore() {
    logger -t "$TAG" -p "$PRIO" "Signal received, cleaning up..."
    
    # Remove cache files
    rm -f "$IWINFO_CACHE_FILE"
    
    # Per-PHY lock files are removed by the EXIT trap (cleanup). Do not touch
    # the semaphore files here: they throttle the next run.
    
    # Restore previous power for each PHY that has a state file
    local state_file state phy power
    for state_file in ${STATE_FILE_PREFIX}_*.state; do
        [ -f "$state_file" ] || continue
        phy=$(cut -d':' -f1 "$state_file")
        state=$(read_state "$phy")
        [ -z "$state" ] && continue
        power=$(echo "$state" | cut -d':' -f2)
        logger -t "$TAG" -p "$PRIO" "Restoring power for $phy to $power"
        apply_power "$phy" "$power" 2>/dev/null
    done
    
    exit 0
}

# Set up signal traps
trap cleanup_and_restore SIGTERM SIGINT

# Function to read state with validation
read_state() {
    local phy="$1"
    local state_file="${STATE_FILE_PREFIX}_${phy}.state"
    if [ -f "$state_file" ]; then
        # Validate state file format (phy:power:timestamp)
        if grep -qE '^[^:]+:[0-9]+:[0-9]+$' "$state_file"; then
            cat "$state_file"
        else
            logger -t "$TAG" -p "$PRIO" "State file corrupted, resetting"
            rm -f "$state_file"
        fi
    fi
}

# Function to write state atomically
write_state() {
    local phy="$1"
    local power="$2"
    local state_file="${STATE_FILE_PREFIX}_${phy}.state"
    local temp_file="${state_file}.tmp"
    local timestamp=$RUN_TIMESTAMP
    
    # Write to temp file first
    echo "${phy}:${power}:${timestamp}" > "$temp_file"
    
    # Atomic move (guaranteed to be complete or not happen)
    mv "$temp_file" "$state_file"
}

# Build a shell-safe variable name for an in-memory cache key
iwinfo_cache_var() {
    local key="$1" out="" c
    while [ -n "$key" ]; do
        c=${key%"${key#?}"}
        key=${key#?}
        case "$c" in
            [A-Za-z0-9_]) out="${out}${c}" ;;
            *) out="${out}_" ;;
        esac
    done
    printf 'IWINFO_CACHE_%s' "$out"
}

# In-memory iwinfo cache: results live only for this run, no disk I/O or stale data
get_cached_iwinfo() {
    local var
    is_true "$CACHE_IWINFO_ENABLED" || return 1
    var=$(iwinfo_cache_var "$1")
    eval "local cached=\${$var+x}"
    [ -n "$cached" ] || return 1
    eval "printf '%s\n' \"\$$var\""
    return 0
}

set_cached_iwinfo() {
    local var
    is_true "$CACHE_IWINFO_ENABLED" || return 0
    var=$(iwinfo_cache_var "$1")
    eval "$var=\$2"
}

# Remove the legacy disk cache left by older versions
clear_iwinfo_cache() {
    rm -f "$IWINFO_CACHE_FILE"
    logger -t "$TAG" -p "$PRIO" "IWINFO cache cleared"
}

# Maintenance action: clear the iwinfo cache and exit
if [ "$CLEAR_CACHE" = true ]; then
    clear_iwinfo_cache
    exit 0
fi

# Function to check idle timeout using the station result already gathered
check_idle_timeout() {
    local stations_present="$1"

    if ! is_true "$IDLE_TIMEOUT_ENABLED"; then
        return 1
    fi
    
    local current_time=$RUN_TIMESTAMP
    local idle_start_time=0
    
    # Read idle state
    if [ -f "$IDLE_STATE_FILE" ]; then
        idle_start_time=$(cat "$IDLE_STATE_FILE")
    fi
    
    if [ "$stations_present" = true ]; then
        # Stations present, reset idle timer
        echo "$current_time" > "$IDLE_STATE_FILE"
        return 1
    fi
    
    # No stations, check if timeout exceeded
    if [ "$idle_start_time" -eq 0 ]; then
        # First time with no stations, start timer
        echo "$current_time" > "$IDLE_STATE_FILE"
        return 1
    fi
    
    local elapsed=$((current_time - idle_start_time))
    local timeout_seconds=$((IDLE_TIMEOUT_MINUTES * 60))
    
    if [ "$elapsed" -ge "$timeout_seconds" ]; then
        printf "Idle timeout exceeded (${elapsed}s >= ${timeout_seconds}s), using idle power\n"
        return 0
    fi
    
    return 1
}

# Function to test whether now is inside the night-mode off window
is_in_night_window() {
    # Prefix with 1 and subtract 10000 so values never start with 0
    # (ash/dash treat leading-zero numbers as octal)
    local now=$((1$(date +%H%M) - 10000))
    local off=$((1$(echo "$NIGHT_OFF_TIME" | tr -d ':') - 10000))
    local on=$((1$(echo "$NIGHT_ON_TIME" | tr -d ':') - 10000))

    # Identical times mean the window is disabled
    if [ "$off" -eq "$on" ]; then
        return 1
    fi

    if [ "$off" -lt "$on" ]; then
        [ "$now" -ge "$off" ] && [ "$now" -lt "$on" ]
    else
        [ "$now" -ge "$off" ] || [ "$now" -lt "$on" ]
    fi
}

# Map a night-mode radio name to the PHY, using the explicit UCI mapping
night_radio_to_phys() {
    case "$1" in
        radio0) echo "$NIGHT_RADIO0_PHY" ;;
        radio1) echo "$NIGHT_RADIO1_PHY" ;;
        both)   echo "$NIGHT_RADIO0_PHY $NIGHT_RADIO1_PHY" ;;
    esac
}

# Bring a night-mode radio back up and clear its state
restore_night_radio() {
    local radio="$1"
    local message="$2"
    logger -t "$TAG" -p "$PRIO" "$message"
    if [ "$radio" = "both" ]; then
        wifi up
    else
        wifi up "$radio"
    fi
    rm -f "$NIGHT_MODE_STATE_FILE"
    NIGHT_OFF_PHYS=""
}

# Function to turn the night radio off/on once per transition
apply_night_mode() {
    local was_off=false
    local previous_radio="$NIGHT_RADIO"
    local target

    NIGHT_OFF_PHYS=""
    if [ -f "$NIGHT_MODE_STATE_FILE" ]; then
        was_off=true
        previous_radio=$(cat "$NIGHT_MODE_STATE_FILE")
        NIGHT_OFF_PHYS=$(night_radio_to_phys "$previous_radio")
    fi

    # Service option disabled: restore the radio we turned off
    if ! is_true "$NIGHT_MODE_ENABLED"; then
        if [ "$was_off" = true ]; then
            restore_night_radio "$previous_radio" "Night mode disabled, turning on $previous_radio"
        fi
        return 0
    fi

    if is_in_night_window; then
        if [ "$was_off" = false ]; then
            target="$NIGHT_RADIO"
            # Boost 2.4GHz before 5GHz goes down so clients fall back to a strong signal
            case "$target" in
                radio1|both)
                    logger -t "$TAG" -p "$PRIO" "Night mode: setting 2.4GHz to max power $MAX_POWER_PHY0 before turning off $target"
                    apply_power "phy0" "$MAX_POWER_PHY0"
                    ;;
            esac
            logger -t "$TAG" -p "$PRIO" "Night mode: turning off $target"
            if [ "$target" = "both" ]; then
                wifi down
            else
                wifi down "$target"
            fi
            echo "$target" > "$NIGHT_MODE_STATE_FILE"
            NIGHT_OFF_PHYS=$(night_radio_to_phys "$target")
        fi
    else
        if [ "$was_off" = true ]; then
            restore_night_radio "$previous_radio" "Night mode: turning on $previous_radio"
        fi
    fi
}

# Night-only startup step: apply the night window without touching power levels
if [ "$NIGHT_ONLY" = true ]; then
    apply_night_mode
    exit 0
fi

# Clear existing temp files before writing
rm -f /tmp/phy*_contains

# Set POWER from the cached bandwidth decision
power_from_bandwidth() {
    BANDWIDTH_LEVEL=$BANDWIDTH_NEEDED_CACHE
    dbg "Bandwidth level: $BANDWIDTH_LEVEL\n"
    case "$BANDWIDTH_LEVEL" in
        high)
            POWER=$MAX_POWER
            dbg "High bandwidth (Download), using max power: ${MAX_POWER}\n"
            ;;
        medium)
            POWER=$MED_POWER
            dbg "Medium bandwidth (Using), using med power: ${MED_POWER}\n"
            ;;
        *)
            POWER=$MIN_POWER
            dbg "Low bandwidth (Idle), using min power: ${MIN_POWER}\n"
            ;;
    esac
}

# Function to process a single PHY (for parallel processing)
process_phy() {
    local phy="$1"
    local interfaces="$2"
    local lock_file="/tmp/wifiautoadjust_${phy}_lock"
    local lock_acquired=false
    
    # Acquire lock for this PHY
    if ! acquire_lock "$lock_file" 30; then
        echo "Failed to acquire lock for $phy, skipping"
        return 1
    fi
    lock_acquired=true
    
    # Set the minimum, medium, and maximum radio power based on PHY
    case "$phy" in
    "phy0")
        MIN_POWER=$MIN_POWER_PHY0
        MED_POWER=$MED_POWER_PHY0
        MAX_POWER=$MAX_POWER_PHY0
        IDLE_POWER=$IDLE_POWER_PHY0
        ;;
    "phy1")
        MIN_POWER=$MIN_POWER_PHY1
        MED_POWER=$MED_POWER_PHY1
        MAX_POWER=$MAX_POWER_PHY1
        IDLE_POWER=$IDLE_POWER_PHY1
        ;;
    *)
        # Dynamic PHY: use phy0 defaults as fallback
        MIN_POWER=$MIN_POWER_PHY0
        MED_POWER=$MED_POWER_PHY0
        MAX_POWER=$MAX_POWER_PHY0
        IDLE_POWER=$IDLE_POWER_PHY0
        ;;
    esac

    # Boot: put the radio at the configured maximum right away, before any
    # client/bandwidth inspection. A radio night mode just turned down stays down.
    if [ "$BOOT_MODE" = true ] && is_true "$BOOT_MAX_POWER"; then
        case " $NIGHT_OFF_PHYS " in
            *" $phy "*)
                logger -t "$TAG" -p "$PRIO" "Boot: $phy left down by night mode"
                release_lock "$lock_file"
                return 0
                ;;
        esac
        logger -t "$TAG" -p "$PRIO" "Boot: $phy set to max power: $MAX_POWER"
        if ! apply_power "$phy" "$MAX_POWER"; then
            release_lock "$lock_file"
            return 1
        fi
        write_state "$phy" "$MAX_POWER"
        release_lock "$lock_file"
        return 0
    fi

    CONTAINS="$interfaces"
    POWER=$MIN_POWER
    
    # Get first interface from CONTAINS for iwinfo commands
    FIRST_INTERFACE=$(echo $CONTAINS | awk '{print $1}')
    
    # Get current power with validation (use interface name, not PHY name)
    if [ -n "$FIRST_INTERFACE" ]; then
        TXP_OUTPUT=$(safe_iwinfo "txp" "$FIRST_INTERFACE")
        if [ $? -eq 0 ]; then
            # iwinfo marks the active level with a standalone "*" field, e.g. "* 21 dbm"
            TXP_RAW=$(printf '%s\n' "$TXP_OUTPUT" | awk '/\*/ {
                for (i = 1; i <= NF; i++)
                    if ($i == "*") { print $(i + 1); exit }
            }')
            if [ -n "$TXP_RAW" ] && [ "$TXP_RAW" -eq "$TXP_RAW" ] 2>/dev/null; then
                CURRENT_POWER=$(($TXP_RAW * 100))
            else
                CURRENT_POWER=$MIN_POWER
            fi
        else
            echo "Failed to get current power for $FIRST_INTERFACE, using MIN_POWER"
            CURRENT_POWER=$MIN_POWER
        fi
    else
        CURRENT_POWER=$MIN_POWER
    fi

    # Check for connected stations (excluding ignored SSIDs and MAC addresses)
    STATIONS_PRESENT=false
    dbg "Checking interfaces: $CONTAINS\n"
    POWER=$MIN_POWER  # Initialize power to minimum
    
    for INTERFACE in $CONTAINS; do
        dbg "Checking interface: $INTERFACE\n"
        # Skip ignored SSIDs (match the ESSID, not the interface name)
        if [ -n "$SSIDS_TO_IGNORE" ]; then
            INTERFACE_SSID=$(ssid_from_info "$(safe_iwinfo "info" "$INTERFACE")")
            if [ -n "$INTERFACE_SSID" ] && echo "$SSIDS_TO_IGNORE" | grep -wq "$INTERFACE_SSID"; then
                dbg "Skipping ignored SSID: $INTERFACE_SSID\n"
                continue
            fi
        fi

        ASSOC=$(safe_iwinfo "assoc" "$INTERFACE")
        if [ $? -ne 0 ]; then
            echo "Failed to get association info for $INTERFACE, skipping"
            continue
        fi
        
        dbg "Association output for $INTERFACE: $ASSOC\n"
        if [ "$ASSOC" != "No station connected" ] && [ -n "$ASSOC" ]; then
            # Stations are present - check if they should be ignored
            IGNORED_ALL=true
            
            # Try to extract MAC addresses for filtering
            MACS=$(echo "$ASSOC" | head -1 | cut -c1-17)
            dbg "Extracted MAC: $MACS\n"
            
            # If MAC extraction failed but stations are present, assume not ignored
            if [ -z "$MACS" ] || [ ${#MACS} -ne 17 ]; then
                dbg "MAC extraction failed, assuming stations present and not ignored\n"
                IGNORED_ALL=false
                STATIONS_PRESENT=true
            else
                # Check if the MAC is in the ignore list
                dbg "Checking MAC: $MACS\n"
                if ! is_mac_ignored "$MACS"; then
                    dbg "MAC $MACS is not ignored, treating station as present\n"
                    IGNORED_ALL=false
                    STATIONS_PRESENT=true
                else
                    dbg "MAC $MACS is ignored\n"
                fi
            fi

            # If not all stations are ignored, determine power level
            if [ "$IGNORED_ALL" = false ]; then
                dbg "Stations present, determining power level...\n"
                
                # Score model replaces the weak-RSSI and link-quality triggers when
                # enabled; on its own it covers the same indicators plus bandwidth.
                if is_true "$SCORE_BASED_CHECK"; then
                    # Opt-in score decision: per-station indicators decide instead
                    # of one weak RSSI value or a single bad link indicator. The
                    # bandwidth measurement is cached for power_from_bandwidth.
                    is_bandwidth_needed
                    BOOST_SCORE=$(get_boost_score "$ASSOC" "$INTERFACE" "$BANDWIDTH_NEEDED_CACHE")
                    case "$BOOST_SCORE" in
                        ''|*[!0-9]*) BOOST_SCORE=0 ;;
                    esac
                    dbg "Boost score: ${BOOST_SCORE} (threshold: ${BOOST_SCORE_THRESHOLD}, bandwidth: ${BANDWIDTH_NEEDED_CACHE})\n"
                    if [ "$BOOST_SCORE" -ge "$BOOST_SCORE_THRESHOLD" ]; then
                        dbg "Boost score reached, using boost power: ${RSSI_BOOST_POWER}\n"
                        POWER=$RSSI_BOOST_POWER
                    else
                        power_from_bandwidth
                    fi
                elif is_true "$SIGNAL_QUALITY_CHECK"; then
                    MIN_RSSI=$(get_min_rssi "$ASSOC")
                    dbg "Minimum RSSI: ${MIN_RSSI} dBm (threshold: ${RSSI_THRESHOLD} dBm)\n"
                    
                    BOOST_NEEDED=false
                    if [ "$MIN_RSSI" -lt "$RSSI_THRESHOLD" ] && [ "$MIN_RSSI" -ne 0 ]; then
                        BOOST_NEEDED=true
                    fi

                    # Opt-in: SNR and retry/failure rates can show a struggling
                    # link while the raw RSSI still looks acceptable.
                    LINK_CANDIDATE=false
                    if is_true "$LINK_QUALITY_CHECK"; then
                        if is_link_quality_candidate "$ASSOC" "$INTERFACE"; then
                            LINK_CANDIDATE=true
                            BOOST_NEEDED=true
                            dbg "Link quality below threshold (SNR<${SNR_THRESHOLD} dB, retry>=${RETRY_RATE_THRESHOLD}%, tx-fail>=${TX_FAIL_RATE_THRESHOLD}%), boost needed\n"
                        else
                            dbg "Link quality indicators within thresholds\n"
                        fi
                    fi

                    if [ "$BOOST_NEEDED" = true ]; then
                        # Boost only when a station that needs it is active; an
                        # idle station (e.g. a dormant sensor) must not hold the
                        # radio at boost power through either indicator.
                        if is_true "$WEAK_CLIENT_ACTIVITY_CHECK" && [ "$LINK_CANDIDATE" = false ] && ! is_weak_station_active "$ASSOC"; then
                            dbg "Weak signal but no active weak station within ${WEAK_CLIENT_MAX_INACTIVE_MS} ms, using bandwidth-based power\n"
                            is_bandwidth_needed
                            power_from_bandwidth
                        else
                            # Weak signal detected, use boost power
                            dbg "Weak signal detected, using boost power: ${RSSI_BOOST_POWER}\n"
                            POWER=$RSSI_BOOST_POWER
                        fi
                    else
                        # Check bandwidth for three-tier power selection
                        is_bandwidth_needed
                        power_from_bandwidth
                    fi
                else
                    # Signal quality check disabled, only check bandwidth
                    is_bandwidth_needed
                    power_from_bandwidth
                fi
            fi
        fi
    done

    # No stations on this PHY: keep it at min power
    if [ "$STATIONS_PRESENT" = false ]; then
        dbg "No stations on $phy, using min power: $MIN_POWER\n"
        POWER=$MIN_POWER
    fi

    # Check idle timeout once per PHY - override power if no stations for specified time
    if check_idle_timeout "$STATIONS_PRESENT"; then
        POWER=$IDLE_POWER
        dbg "Idle timeout active, using idle power: ${IDLE_POWER}\n"
    fi

    # Adjust power if needed and log
    dbg "Power check on $phy: current=${CURRENT_POWER}, target=${POWER}\n"
    if [ "$CURRENT_POWER" != "$POWER" ]; then
        logger -t "$TAG" -p "$PRIO" "Device: $phy set to: $POWER"
        if ! apply_power "$phy" "$POWER"; then
            if [ "$lock_acquired" = true ]; then
                release_lock "$lock_file"
            fi
            return 1
        fi
        write_state "$phy" "$POWER"
    fi

    # Record this run so the next one honours semaphore_delay (startup passes exempt)
    if [ "$SKIP_SEMAPHORE" = false ]; then
        if [ "$phy" = "phy0" ]; then
            echo "$RUN_TIMESTAMP" > "$SEMAPHORE_2G_FILE"
        elif [ "$phy" = "phy1" ]; then
            echo "$RUN_TIMESTAMP" > "$SEMAPHORE_5G_FILE"
        else
            # Dynamic PHY: create generic semaphore
            echo "$RUN_TIMESTAMP" > "/tmp/cronjob_semaphore_${phy}"
        fi
    fi
    
    # Release lock if acquired
    if [ "$lock_acquired" = true ]; then
        release_lock "$lock_file"
    fi
    
    return 0
}

# Function to safely run iwinfo with error handling
safe_iwinfo() {
    local command="$1"
    local interface="$2"
    local cache_key="${interface}_${command}"
    local output
    
    if ! command -v iwinfo >/dev/null 2>&1; then
        echo "Error: iwinfo command not found"
        return 1
    fi
    
    # Use cached result when enabled and not expired
    if output=$(get_cached_iwinfo "$cache_key"); then
        echo "$output"
        return 0
    fi
    
    output=$(iwinfo "$interface" "$command" 2>&1)
    local ret=$?
    
    if [ $ret -ne 0 ]; then
        echo "Error: iwinfo $command $interface failed: $output"
        return 1
    fi
    
    set_cached_iwinfo "$cache_key" "$output"
    
    echo "$output"
    return 0
}

# Function to check if MAC address is in ignore ipset
is_mac_ignored() {
    local mac="$1"
    if [ -n "$IPSET_MAC_IGNORE" ]; then
        if ! command -v ipset >/dev/null 2>&1; then
            echo "Warning: ipset command not found, MAC filtering disabled"
            return 1
        fi
        ipset test "$IPSET_MAC_IGNORE" "$mac" 2>/dev/null
        return $?
    fi
    return 1  # Not ignored if ipset not configured
}

# Function to get minimum RSSI from association output
get_min_rssi() {
    local assoc_output="$1"
    local min_rssi=0
    
    # Single awk pass to extract and find minimum (weakest) RSSI.
    # Station lines come in two shapes:
    #   ucode iwinfo: 3c:22:fb:11:22:33  -71 dBm / -89 dBm (SNR 18)  1234 ms ago
    #   legacy iwinfo: Signal: -71 dBm
    # On a ucode line the signal is the FIRST negative dBm value and the
    # noise floor is the second one, so only the first match is used.
    echo "$assoc_output" | awk '
    BEGIN {
        min_rssi = 0
    }
    {
        # Consider station lines only: MAC address first, or a Signal: label.
        # This also keeps a bare "Noise: -89 dBm" line from being counted.
        if ($1 !~ /^[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]$/ && $0 !~ /Signal:/) {
            next
        }
        # First "-NN dBm" on the line, never the noise value that follows it.
        if (match($0, /-[0-9][0-9]* dBm/)) {
            rssi = int(substr($0, RSTART, RLENGTH - 4))
            if (min_rssi == 0 || rssi < min_rssi) {
                min_rssi = rssi
            }
        }
    }
    END {
        print min_rssi
    }
    '
}

# Function to check whether at least one weak station is active
# Uses the "<N> ms ago" inactive time from the same association output.
# Returns 0 when a station below RSSI_THRESHOLD is active (idle time absent
# or <= WEAK_CLIENT_MAX_INACTIVE_MS), 1 when all weak stations are idle.
is_weak_station_active() {
    local assoc_output="$1"

    # awk exits 0 (active) or 1 (idle). Missing "ms ago" counts as active so
    # legacy iwinfo output keeps the old unconditional boost behaviour.
    echo "$assoc_output" | awk -v threshold="$RSSI_THRESHOLD" -v max_idle="$WEAK_CLIENT_MAX_INACTIVE_MS" '
    BEGIN {
        active = 0
    }
    {
        # Consider station lines only: MAC address first, or a Signal: label.
        if ($1 !~ /^[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]$/ && $0 !~ /Signal:/) {
            next
        }
        # First "-NN dBm" on the line is the signal, never the noise value.
        if (!match($0, /-[0-9][0-9]* dBm/)) {
            next
        }
        rssi = int(substr($0, RSTART, RLENGTH - 4))
        if (rssi >= threshold) {
            next
        }
        # No inactive time reported: treat the weak station as active.
        if (!match($0, /[0-9]+ ms ago/)) {
            active = 1
            exit
        }
        idle_ms = int(substr($0, RSTART, RLENGTH - 7))
        if (idle_ms <= max_idle) {
            active = 1
            exit
        }
    }
    END {
        if (active) {
            exit 0
        }
        exit 1
    }
    '
}

# Extract per-station SNR (dB) and idle time (ms) from iwinfo association output.
# Prints one line per station: "<mac> <snr|-> <idle_ms|->".
# A MAC of "-" marks legacy output that carries no per-station MAC or SNR.
# Missing values are printed as "-" so callers can skip that indicator.
get_station_snr_idle() {
    local assoc_output="$1"

    printf '%s\n' "$assoc_output" | awk '
    {
        # Station lines only: MAC address first, or a Signal: label (legacy).
        if ($1 ~ /^[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]$/) {
            mac = tolower($1)
        } else if ($0 ~ /Signal:/) {
            mac = "-"
        } else {
            next
        }

        snr = "-"
        if (match($0, /\(SNR [0-9]+\)/)) {
            snr = int(substr($0, RSTART + 5, RLENGTH - 6))
        }

        idle = "-"
        if (match($0, /[0-9]+ ms ago/)) {
            idle = int(substr($0, RSTART, RLENGTH - 7))
        }

        printf "%s %s %s\n", mac, snr, idle
    }
    '
}

# Read per-station retry and tx-failure percentages from
# "iw dev <iface> station dump". Prints one line per station:
# "<mac> <retry_pct|-> <fail_pct|-> <idle_ms|->".
# iw is optional; when it is missing or fails, nothing is printed and the
# caller simply skips those indicators. Rates are integers rounded to nearest.
get_station_tx_stats() {
    local interface="$1"

    command -v iw >/dev/null 2>&1 || return 0
    iw dev "$interface" station dump 2>/dev/null | awk '
    function emit() {
        if (mac == "" || packets == "") {
            return
        }
        retry_pct = "-"
        fail_pct = "-"
        if (packets + 0 > 0) {
            if (retries != "") {
                retry_pct = int(retries * 100 / packets + 0.5)
            }
            if (failed != "") {
                fail_pct = int(failed * 100 / packets + 0.5)
            }
        }
        idle = (inactive != "") ? inactive : "-"
        printf "%s %s %s %s\n", mac, retry_pct, fail_pct, idle
    }
    /^Station / {
        emit()
        mac = tolower($2)
        packets = ""
        retries = ""
        failed = ""
        inactive = ""
        next
    }
    $1 == "tx" && $2 == "packets:" { packets = $3; next }
    $1 == "tx" && $2 == "retries:" { retries = $3; next }
    $1 == "tx" && $2 == "failed:"  { failed = $3; next }
    $1 == "inactive" && $2 == "time:" { inactive = $3; next }
    END { emit() }
    '
}

# Return 0 (true) when at least one non-ignored station on <interface> looks
# like a link that would benefit from more transmit power. A station qualifies
# when ANY available indicator is bad:
#   - SNR below SNR_THRESHOLD
#   - retry rate >= RETRY_RATE_THRESHOLD percent
#   - tx-failure rate >= TX_FAIL_RATE_THRESHOLD percent
# Indicators that cannot be read (legacy iwinfo, missing iw, zero packets)
# are skipped, never treated as a failure.
# When WEAK_CLIENT_ACTIVITY_CHECK is on, the idle gate of is_weak_station_active
# applies here too: a station idle longer than WEAK_CLIENT_MAX_INACTIVE_MS is
# not a candidate through any indicator.
is_link_quality_candidate() {
    local assoc_output="$1"
    local interface="$2"
    local gate_idle=false
    local ignored=""
    local mac

    is_true "$WEAK_CLIENT_ACTIVITY_CHECK" && gate_idle=true

    # Resolve ignored MACs once. ipset is optional and slow, so this runs only
    # when an ignore list is configured and only per reported station.
    if [ -n "$IPSET_MAC_IGNORE" ] && command -v ipset >/dev/null 2>&1; then
        for mac in $(get_station_snr_idle "$assoc_output" | awk '$1 != "-" { print $1 }'); do
            if is_mac_ignored "$mac" >/dev/null 2>&1; then
                ignored="$ignored $mac"
            fi
        done
    fi

    # One awk pass over both sources: assoc records, a "---" marker, then the
    # optional iw records. Stations seen in either source are evaluated once.
    {
        get_station_snr_idle "$assoc_output"
        echo "---"
        get_station_tx_stats "$interface"
    } | awk -v snr_th="$SNR_THRESHOLD" -v retry_th="$RETRY_RATE_THRESHOLD" \
        -v fail_th="$TX_FAIL_RATE_THRESHOLD" -v gate_idle="$gate_idle" \
        -v max_idle="$WEAK_CLIENT_MAX_INACTIVE_MS" -v ignored="$ignored" '
    function is_num(value) {
        return value ~ /^-?[0-9]+$/
    }
    # True when one station has an indicator worth a boost.
    function is_candidate(st_snr, st_retry, st_fail, st_idle) {
        # Same gate as the RSSI path: idle beyond the limit does not qualify.
        if (gate_idle == "true" && is_num(st_idle) && st_idle + 0 > max_idle + 0) {
            return 0
        }
        if (is_num(st_snr) && st_snr + 0 < snr_th + 0) {
            return 1
        }
        if (is_num(st_retry) && st_retry + 0 >= retry_th + 0) {
            return 1
        }
        if (is_num(st_fail) && st_fail + 0 >= fail_th + 0) {
            return 1
        }
        return 0
    }
    $1 == "---" {
        phase = 2
        next
    }
    {
        if (phase != 2) {
            # Association record. "-" keeps legacy stations that have no MAC.
            if ($1 == "-") {
                anon_snr[++anon_count] = $2
                anon_idle[anon_count] = $3
                next
            }
            if (!($1 in seen)) {
                seen[$1] = 1
                macs[++mac_count] = $1
            }
            snr[$1] = $2
            idle[$1] = $3
            next
        }
        # iw record: adds stations iwinfo did not list and fills missing idle.
        if (!($1 in seen)) {
            seen[$1] = 1
            macs[++mac_count] = $1
        }
        retry[$1] = $2
        fail[$1] = $3
        if (idle[$1] == "-" || idle[$1] == "") {
            idle[$1] = $4
        }
    }
    END {
        split(ignored, ig, " ")
        for (i in ig) {
            if (ig[i] != "") {
                skip_mac[ig[i]] = 1
            }
        }

        for (i = 1; i <= mac_count; i++) {
            if (macs[i] in skip_mac) {
                continue
            }
            if (is_candidate(snr[macs[i]], retry[macs[i]], fail[macs[i]], idle[macs[i]])) {
                exit 0
            }
        }
        for (i = 1; i <= anon_count; i++) {
            if (is_candidate(anon_snr[i], "-", "-", anon_idle[i])) {
                exit 0
            }
        }
        exit 1
    }
    '
}

# Per-station boost score. Prints the HIGHEST station score, never the sum, so
# one genuinely bad link can still cross the threshold while several merely
# mediocre or dormant stations cannot.
# Weights come from the planned score model (1 Plan/Features to Add.md):
#   RSSI below -85 dBm: +3
#   RSSI below -75 dBm: +2  (both apply, so a very weak link gets +5)
#   SNR below SNR_THRESHOLD: +2
#   retry rate >= RETRY_RATE_THRESHOLD: +4
#   tx-failure rate >= TX_FAIL_RATE_THRESHOLD: +4
#   bandwidth high (>= MED_BANDWIDTH_THRESHOLD_KBPS): +3
# Indicators that cannot be read (legacy iwinfo, missing iw, zero packets)
# add 0 points and never fail the run. The bandwidth level is passed in by the
# caller so one cached measurement serves both the score and power_from_bandwidth.
# When WEAK_CLIENT_ACTIVITY_CHECK is on, a station idle longer than
# WEAK_CLIENT_MAX_INACTIVE_MS scores 0: a dormant device cannot trigger a boost.
get_boost_score() {
    local assoc_output="$1"
    local interface="$2"
    local bandwidth_level="${3:-}"
    local gate_idle=false
    local bw_high=false

    is_true "$WEAK_CLIENT_ACTIVITY_CHECK" && gate_idle=true
    [ "$bandwidth_level" = "high" ] && bw_high=true

    # One awk pass over both sources: assoc records, a "---" marker, then the
    # optional iw records. The same station seen twice is scored once.
    {
        printf '%s\n' "$assoc_output"
        echo "---"
        get_station_tx_stats "$interface"
    } | awk -v snr_th="$SNR_THRESHOLD" -v retry_th="$RETRY_RATE_THRESHOLD" \
        -v fail_th="$TX_FAIL_RATE_THRESHOLD" -v gate_idle="$gate_idle" \
        -v bw_high="$bw_high" -v max_idle="$WEAK_CLIENT_MAX_INACTIVE_MS" '
    function is_num(value) {
        return value ~ /^-?[0-9]+$/
    }
    # RSSI contribution: -85 dBm adds 3, -75 dBm adds 2, both may apply.
    function rssi_points(rssi,   points) {
        if (!is_num(rssi)) {
            return 0
        }
        points = 0
        if (rssi + 0 < -85) {
            points += 3
        }
        if (rssi + 0 < -75) {
            points += 2
        }
        return points
    }
    # Score one station. Missing values stay "-" or empty and add nothing.
    function station_score(rssi, snr, retry, fail, idle,   score) {
        # Idle gate: same rule as is_weak_station_active and
        # is_link_quality_candidate, so a dormant station cannot boost the PHY.
        if (gate_idle == "true" && is_num(idle) && idle + 0 > max_idle + 0) {
            return 0
        }
        score = rssi_points(rssi)
        if (is_num(snr) && snr + 0 < snr_th + 0) {
            score += 2
        }
        if (is_num(retry) && retry + 0 >= retry_th + 0) {
            score += 4
        }
        if (is_num(fail) && fail + 0 >= fail_th + 0) {
            score += 4
        }
        if (bw_high == "true") {
            score += 3
        }
        return score
    }
    {
        if ($1 == "---") {
            phase = 2
            next
        }
        if (phase != 2) {
            # Association record: MAC first (ucode iwinfo), or a legacy
            # "Signal:" line that carries no MAC. Each legacy line is its own
            # anonymous station, matching get_station_snr_idle.
            if ($1 ~ /^[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]$/) {
                key = tolower($1)
            } else if ($0 ~ /Signal:/) {
                key = "-" ++anon_count
            } else {
                next
            }
            if (!(key in seen)) {
                seen[key] = 1
                keys[++key_count] = key
            }
            # First "-NN dBm" is the signal, the noise value follows it.
            if (match($0, /-[0-9][0-9]* dBm/)) {
                rssi[key] = int(substr($0, RSTART, RLENGTH - 4))
            }
            if (match($0, /\(SNR [0-9]+\)/)) {
                snr[key] = int(substr($0, RSTART + 5, RLENGTH - 6))
            }
            if (match($0, /[0-9]+ ms ago/)) {
                idle[key] = int(substr($0, RSTART, RLENGTH - 7))
            }
            next
        }
        # iw record: adds stations iwinfo did not list and fills missing idle.
        if ($1 == "") {
            next
        }
        key = tolower($1)
        if (!(key in seen)) {
            seen[key] = 1
            keys[++key_count] = key
        }
        retry[key] = $2
        fail[key] = $3
        if (idle[key] == "" || idle[key] == "-") {
            idle[key] = $4
        }
    }
    END {
        best = 0
        for (i = 1; i <= key_count; i++) {
            score = station_score(rssi[keys[i]], snr[keys[i]], retry[keys[i]], fail[keys[i]], idle[keys[i]])
            if (score > best) {
                best = score
            }
        }
        print best + 0
    }
    '
}

# Global variable for cached bandwidth check result
BANDWIDTH_NEEDED_CACHE=""
BANDWIDTH_CACHE_TIME=0
BANDWIDTH_CACHE_TTL=30  # Cache bandwidth result for 30 seconds

# Function to get instantaneous bandwidth for specific interfaces (no sleep)
# Uses time-based delta measurement for accuracy
get_instantaneous_bandwidth() {
    local interfaces="$1"
    
    if [ -z "$interfaces" ]; then
        printf "No interfaces provided\n" >&2
        echo "0"
        return
    fi
    
    # Get initial stats (single awk pass for all interfaces)
    local initial_stats=$(awk -v interfaces="$interfaces" '
    BEGIN {
        split(interfaces, iface_array, " ")
        total_rx = 0
        total_tx = 0
    }
    {
        for (i in iface_array) {
            if ($0 ~ "^" iface_array[i] ":") {
                total_rx += $2
                total_tx += $10
            }
        }
    }
    END {
        print total_rx, total_tx
    }
    ' /proc/net/dev)
    local initial_rx=$(echo "$initial_stats" | awk '{print $1}')
    local initial_tx=$(echo "$initial_stats" | awk '{print $2}')
    
    # Wait for the configured measurement interval
    sleep "$BANDWIDTH_CHECK_INTERVAL"
    
    # Get final stats (single awk pass for all interfaces)
    local final_stats=$(awk -v interfaces="$interfaces" '
    BEGIN {
        split(interfaces, iface_array, " ")
        total_rx = 0
        total_tx = 0
    }
    {
        for (i in iface_array) {
            if ($0 ~ "^" iface_array[i] ":") {
                total_rx += $2
                total_tx += $10
            }
        }
    }
    END {
        print total_rx, total_tx
    }
    ' /proc/net/dev)
    local final_rx=$(echo "$final_stats" | awk '{print $1}')
    local final_tx=$(echo "$final_stats" | awk '{print $2}')
    
    # Calculate delta
    local delta_rx=$((final_rx - initial_rx))
    local delta_tx=$((final_tx - initial_tx))
    local total_delta=$((delta_rx + delta_tx))
    
    # Convert to KB/s (bytes over the measurement interval)
    local bandwidth_kbps=$((total_delta / BANDWIDTH_CHECK_INTERVAL / 1024))
    
    dbg "DEBUG: Delta RX=$delta_rx, TX=$delta_tx, Bandwidth=$bandwidth_kbps KB/s\n" >&2
    echo "$bandwidth_kbps"
}

# Function to check if bandwidth is needed (with caching)
is_bandwidth_needed() {
    # If threshold is 0, bandwidth check is disabled
    if [ "$BANDWIDTH_THRESHOLD_KBPS" -eq 0 ]; then
        # Treat as high demand so callers select max power
        BANDWIDTH_NEEDED_CACHE="high"
        return 0  # Bandwidth check disabled, always return true
    fi

    # Check cache
    CURRENT_TIME=$RUN_TIMESTAMP
    if [ -n "$BANDWIDTH_NEEDED_CACHE" ] && [ $((CURRENT_TIME - BANDWIDTH_CACHE_TIME)) -lt $BANDWIDTH_CACHE_TTL ]; then
        dbg "Using cached bandwidth result: ${BANDWIDTH_NEEDED_CACHE}\n"
        case "$BANDWIDTH_NEEDED_CACHE" in
            high|medium) return 0 ;;
            *) return 1 ;;
        esac
    fi

    local bandwidth_kbps=0

    # vnstat -s reports cumulative totals, not an interval sample, so it is not
    # used here: the /proc/net/dev measurement below honours BANDWIDTH_CHECK_INTERVAL.

    # Try iftop (requires short capture)
    if [ "$bandwidth_kbps" -eq 0 ] && command -v iftop >/dev/null 2>&1; then
        dbg "Using iftop for bandwidth measurement\n"
        local wifi_interfaces=$(awk '/wlan/ {sub(/:$/, "", $1); print $1}' /proc/net/dev | xargs)
        if [ -n "$wifi_interfaces" ]; then
            # Run iftop for 1 second and capture total bandwidth
            bandwidth_kbps=$(timeout 1s iftop -i "$wifi_interfaces" -t -s 1 2>/dev/null | awk '/Total:/ {print $2}' | sed 's/Kb//' || echo "0")
            if [ -n "$bandwidth_kbps" ] && [ "$bandwidth_kbps" -gt 0 ]; then
                # Convert Kb to KB
                bandwidth_kbps=$((bandwidth_kbps / 8))
                dbg "iftop bandwidth: ${bandwidth_kbps} KB/s\n"
            else
                bandwidth_kbps=0
            fi
        fi
    fi

    # nlbwmon reports cumulative counters, not an interval sample, so it is not used here
    # either: the /proc/net/dev measurement below honours BANDWIDTH_CHECK_INTERVAL.

    # Fallback to smoothed WiFi-only measurement
    if [ "$bandwidth_kbps" -eq 0 ]; then
        dbg "Using smoothed WiFi bandwidth measurement\n"
        # Get actual WiFi interface names (single awk pass)
        local wifi_interfaces=$(awk '/wlan/ {sub(/:$/, "", $1); print $1}' /proc/net/dev | xargs)
        dbg "DEBUG: WiFi interfaces found: $wifi_interfaces\n" >&2
        bandwidth_kbps=$(get_instantaneous_bandwidth "$wifi_interfaces")
    fi

    # If the WiFi measurement found no traffic, retry with all network interfaces
    if [ "$bandwidth_kbps" -eq 0 ]; then
        dbg "WiFi measurement failed, using time-based measurement\n"
        local wifi_interfaces=$(awk '/wlan/ {sub(/:$/, "", $1); print $1}' /proc/net/dev | xargs)
        [ -z "$wifi_interfaces" ] && wifi_interfaces=$(awk 'NR>2 {sub(/:$/, "", $1); print $1}' /proc/net/dev | xargs)
        bandwidth_kbps=$(get_instantaneous_bandwidth "$wifi_interfaces")
    fi

    dbg "Current bandwidth: ${bandwidth_kbps} KB/s (thresholds: idle=${BANDWIDTH_THRESHOLD_KBPS}, using=${MED_BANDWIDTH_THRESHOLD_KBPS})\n"

    # Cache the result
    BANDWIDTH_CACHE_TIME=$CURRENT_TIME
    if [ "$bandwidth_kbps" -ge "$MED_BANDWIDTH_THRESHOLD_KBPS" ]; then
        BANDWIDTH_NEEDED_CACHE="high"
        return 0
    elif [ "$bandwidth_kbps" -ge "$BANDWIDTH_THRESHOLD_KBPS" ]; then
        BANDWIDTH_NEEDED_CACHE="medium"
        return 0
    else
        BANDWIDTH_NEEDED_CACHE="low"
        return 1
    fi
}

# Check if refresh_hardware parameter is present
if [ "$REFRESH_HARDWARE" = true ]; then
    detect_and_cache_hardware true
    echo "Hardware detection refreshed"
    echo "Cache location: $HARDWARE_CACHE_FILE"
    if [ -f "$HARDWARE_CACHE_FILE" ]; then
        echo "Current cache contents:"
        cat "$HARDWARE_CACHE_FILE"
    fi
    exit 0
fi

# Determine which PHYs should be skipped based on semaphore files
SKIP_PHY0=false
SKIP_PHY1=false

if [ "$SKIP_SEMAPHORE" = false ]; then
    # Check if semaphore file for 2.4GHz exists
    if [ -f "$SEMAPHORE_2G_FILE" ]; then
        read -r LAST_RUN < "$SEMAPHORE_2G_FILE" 2>/dev/null
        case "$LAST_RUN" in
            ''|*[!0-9]*) LAST_RUN=0 ;;
        esac
        CURRENT_TIME=$RUN_TIMESTAMP
        ELAPSED_TIME=$((CURRENT_TIME - LAST_RUN))

        if [ $ELAPSED_TIME -lt $SEMAPHORE_DELAY ]; then
            dbg "Skipping 2.4GHz - already ran within the last $((SEMAPHORE_DELAY / 60)) minutes.\n"
            SKIP_PHY0=true
        else
            rm -f "$SEMAPHORE_2G_FILE"
        fi
    fi

    # Check if semaphore file for 5GHz exists (independent check)
    if [ -f "$SEMAPHORE_5G_FILE" ]; then
        read -r LAST_RUN < "$SEMAPHORE_5G_FILE" 2>/dev/null
        case "$LAST_RUN" in
            ''|*[!0-9]*) LAST_RUN=0 ;;
        esac
        CURRENT_TIME=$RUN_TIMESTAMP
        ELAPSED_TIME=$((CURRENT_TIME - LAST_RUN))

        if [ $ELAPSED_TIME -lt $SEMAPHORE_DELAY ]; then
            dbg "Skipping 5GHz - already ran within the last $((SEMAPHORE_DELAY / 60)) minutes.\n"
            SKIP_PHY1=true
        else
            rm -f "$SEMAPHORE_5G_FILE"
        fi
    fi
fi

# Parse iwinfo output to map interfaces to PHYs (dynamic detection)
if ! command -v iwinfo >/dev/null 2>&1; then
    echo "Error: iwinfo command not found"
    exit 1
fi

# Apply night mode before enumerating interfaces (a radio may be turned back on)
if [ "$SKIP_NIGHT_CHECK" != true ]; then
    apply_night_mode
fi

TMP=$(iwinfo 2>&1)
if [ $? -ne 0 ]; then
    echo "Error: iwinfo command failed: $TMP"
    exit 1
fi

printf '%s\n' "$TMP" | awk '
/ESSID:/ { iface = $1 }
/PHY name:/ {
    # iwinfo output is "Supports VAPs: yes  PHY name: phy0" - take the text after the label
    phy = $0
    sub(/^.*PHY name:[[:space:]]*/, "", phy)
    sub(/[[:space:]]*$/, "", phy)
    if (iface != "" && phy != "") {
        print "I: " iface ", P: " phy
        file = "/tmp/" phy "_contains"
        print iface >> file
        iface = ""
        phy = ""
    }
}
'

# Iterate through PHYs and adjust power settings (dynamic detection + parallel processing)
TMP=""
for PHYS in /tmp/phy*_contains; do
    [ -f "$PHYS" ] && TMP="${TMP} ${PHYS}"
done
TMP=${TMP# }
if [ -z "$TMP" ]; then
    echo "No PHYs detected, exiting"
    exit 0
fi

# Build list of PHYs to process
PHY_LIST=""
for PHYS in $TMP; do
    base=${PHYS##*/}
    PHY=${base%%_*}
    
    # Skip PHY if semaphore check indicates it should be skipped
    if [ "$PHY" = "phy0" ] && [ "$SKIP_PHY0" = true ]; then
        continue
    fi
    if [ "$PHY" = "phy1" ] && [ "$SKIP_PHY1" = true ]; then
        continue
    fi
    
    # Check for dynamic PHY semaphores
    SEMAPHORE_FILE="/tmp/cronjob_semaphore_${PHY}"
    if [ -f "$SEMAPHORE_FILE" ] && [ "$SKIP_SEMAPHORE" = false ]; then
        read -r LAST_RUN < "$SEMAPHORE_FILE" 2>/dev/null
        case "$LAST_RUN" in
            ''|*[!0-9]*) LAST_RUN=0 ;;
        esac
        CURRENT_TIME=$RUN_TIMESTAMP
        ELAPSED_TIME=$((CURRENT_TIME - LAST_RUN))

        if [ $ELAPSED_TIME -lt $SEMAPHORE_DELAY ]; then
            dbg "Skipping $PHY - already ran within the last $((SEMAPHORE_DELAY / 60)) minutes.\n"
            continue
        else
            rm -f "$SEMAPHORE_FILE"
        fi
    fi
    
    CONTAINS=""
    while IFS= read -r iface; do
        [ -n "$iface" ] && CONTAINS="${CONTAINS} ${iface}"
    done < "$PHYS"
    CONTAINS=${CONTAINS# }
    PHY_LIST="${PHY_LIST}${PHY} ${CONTAINS}
"
done

# Initial delay before adjusting power (from UCI delay)
if [ "$DELAY" -gt 0 ]; then
    printf "Waiting ${DELAY}s before adjusting power...\n"
    sleep "$DELAY"
fi

# Process PHYs (sequential for reliability). A here-doc keeps the loop in the
# current shell so process_phy's changes to globals remain visible.
if [ -n "$PHY_LIST" ]; then
    while read phy interfaces; do
        if [ -n "$phy" ] && [ -n "$interfaces" ]; then
            echo "Processing PHY: $phy with interfaces: $interfaces"
            process_phy "$phy" "$interfaces"
        fi
    done <<EOF
$PHY_LIST
EOF
else
    echo "No PHYs to process"
fi
