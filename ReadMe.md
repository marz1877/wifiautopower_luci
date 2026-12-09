# WiFi Power Auto-Adjust - OpenWrt

Automatically adjust OpenWrt WiFi transmit power based on connected stations, bandwidth usage, and signal quality.

## Features

1. UCI configuration support
2. LuCI web interface
3. Hotplug integration
4. Station-based power adjustment
5. Bandwidth threshold checking with caching
6. Signal quality (RSSI) monitoring
7. SSID and MAC address filtering
8. Device Filtering
9. Init.d service integration with LuCI Startup page
10. Crobjob script to turn down

## Package Formats

- **OpenWrt .ipk** - Old opkg OpenWrt package format
- **Alpine .apk** - Alpine Package Keeper format (OpenWrt 25.12.4+)

## Manual Install

**Copy files to router:**
- `10-WifiAutoPower`       → hotplug script     →  `/etc/hotplug.d/dhcp/10-WifiAutoPower`
- `WifiPowerAutoAdjust.sh`	→ main script        →  `/usr/bin/WifiPowerAutoAdjust.sh`
- `WifiAutoPower.conf`		→ configuration file →	`/etc/WifiAutoPower.conf`
- `wifiautoadjust`			→ UCI config file    →  `/etc/config/wifiautoadjust`
- `wifiautoadjust`			→ init.d service     →  `/etc/init.d/wifiautoadjust`

## Other Files Installed

- `/www/luci-static/resources/view/wifiautoadjust/form.js` - LuCI JavaScript form
- `/usr/share/luci/menu.d/luci-app-wifiautoadjust.json` - LuCI menu mapping
- `/usr/share/rpcd/acl.d/luci-app-wifiautoadjust.json` - LuCI ACL permissions
- `/etc/uci-defaults/80_wifiautoadjust` - UCI defaults script

scp files/usr/bin/WifiPowerAutoAdjust.sh root@192.168.1.1:/usr/bin/
scp files/etc/WifiAutoPower.conf root@192.168.1.1:/etc/
scp files/etc/config/wifiautoadjust root@192.168.1.1:/etc/config/wifiautoadjust
scp files/etc/hotplug.d/dhcp/10-WifiAutoPower root@192.168.1.1:/etc/hotplug.d/dhcp/
scp files/etc/init.d/wifiautoadjust root@192.168.1.1:/etc/init.d/wifiautoadjust
scp files/www/luci-static/resources/view/wifiautoadjust/form.js root@192.168.1.1:/www/luci-static/resources/view/wifiautoadjust/form.js
scp files/usr/share/luci/menu.d/luci-app-wifiautoadjust.json root@192.168.1.1:/usr/share/luci/menu.d/
scp files/usr/share/rpcd/acl.d/luci-app-wifiautoadjust.json root@192.168.1.1:/usr/share/rpcd/acl.d/
scp files/etc/uci-defaults/80_wifiautoadjust root@192.168.1.1:/etc/uci-defaults/

**Set executable permissions**
ssh root@192.168.1.1 'chmod +x /usr/bin/WifiPowerAutoAdjust.sh'
ssh root@192.168.1.1 'chmod +x /etc/hotplug.d/dhcp/10-WifiAutoPower'
ssh root@192.168.1.1 'chmod +x /etc/init.d/wifiautoadjust'

**Enable and start service**
ssh root@192.168.1.1 '/etc/init.d/wifiautoadjust enable'
ssh root@192.168.1.1 '/etc/init.d/wifiautoadjust start'

**Manage via LuCI**
Navigate to: System -> Startup
# ----------------------------------------------

# Copy files manually
scp files/usr/bin/WifiPowerAutoAdjust.sh root@192.168.1.1:/usr/bin/
scp files/etc/WifiAutoPower.conf root@192.168.1.1:/etc/
scp files/etc/config/wifiautoadjust root@192.168.1.1:/etc/config/wifiautoadjust
scp files/etc/hotplug.d/dhcp/10-WifiAutoPower root@192.168.1.1:/etc/hotplug.d/dhcp/
scp files/etc/init.d/wifiautoadjust root@192.168.1.1:/etc/init.d/wifiautoadjust
scp files/www/luci-static/resources/view/wifiautoadjust/form.js root@192.168.1.1:/www/luci-static/resources/view/wifiautoadjust/form.js
scp files/usr/share/luci/menu.d/luci-app-wifiautoadjust.json root@192.168.1.1:/usr/share/luci/menu.d/
scp files/usr/share/rpcd/acl.d/luci-app-wifiautoadjust.json root@192.168.1.1:/usr/share/rpcd/acl.d/
scp files/etc/uci-defaults/80_wifiautoadjust root@192.168.1.1:/etc/uci-defaults/

# Set permissions
ssh root@192.168.1.1 'chmod +x /usr/bin/WifiPowerAutoAdjust.sh'
ssh root@192.168.1.1 'chmod +x /etc/hotplug.d/dhcp/10-WifiAutoPower'
ssh root@192.168.1.1 'chmod +x /etc/init.d/wifiautoadjust'
ssh root@192.168.1.1 'chmod +x /etc/uci-defaults/80_wifiautoadjust'

# Run UCI defaults to create config
ssh root@192.168.1.1 '/etc/uci-defaults/80_wifiautoadjust'

# Enable and start service
ssh root@192.168.1.1 '/etc/init.d/wifiautoadjust enable'
ssh root@192.168.1.1 '/etc/init.d/wifiautoadjust start'

# Manage via LuCI
Navigate to: System -> Startup
# ----------------------------------------------

## Build Package

All build scripts are located in the `build-scripts/` directory and read configuration from `build-scripts/build-config.ini`.

### Windows

#### Prerequisites
- MSYS2 (optional, for OpenWrt .ipk builds)
- Python 3.x (for Alpine .apk builds)

#### Configuration
Edit `build-scripts/build-config.ini`:

```ini
[package]
name=wifiautoadjust
version=1
release=1
architecture=noarch
output_dir=../output

[paths]
msys2_path=D:\path\to\msys2
apk_tools_path=D:\path\to\apk-tools
project_root=..

[build_options]
minify_scripts=false
```

Set `strip_debug=true` in `[build_options]` to export a package with debug code removed from
the shipped script: the `dbg()` definition, the `DEBUG` default, every `dbg()` call, comments
and blank lines. Functional `logger` state-change messages stay. CLI overrides:
`-StripDebug true` for the PowerShell builders, `--strip-debug` for `build-opkg.py`,
`STRIP_DEBUG=1 make ...` for the OpenWrt build, and `STRIP_DEBUG=1` in the environment for
APKBUILD-based builds. Default is `false`.

`minify_scripts=true` is kept for comment/blank-line-only minification and is ignored when
`strip_debug` is enabled.

#### Build .ipk (OpenWrt)

```powershell
# Using PowerShell script
.\build-scripts\build-opkg.ps1

# Or using Python script
python build-scripts\build-opkg.py
```

#### Build .apk (Alpine/OpenWrt 25.12.4+)

```powershell
# Using PowerShell with local apk-tools
.\build-scripts\build-alpine.ps1

# Using PowerShell with mkpkg
.\build-scripts\build-alpine-mkpkg.ps1
```

### Linux/Docker

#### Build .apk using Docker

```bash
cd build-scripts
./build-alpine-docker.sh
```

#### Build .apk using WSL (Alpine Linux)

```bash
cd build-scripts
./build-alpine-wsl.sh
```

### Manual Build (without SDK)
 
```bash
# Create package directory structure
mkdir -p wifiautoadjust/files
cd wifiautoadjust
 
# Copy the Makefile and files
```cp Makefile .
cp -r files .```
 
# Build using OpenWrt SDK
`/path/to/openwrt-sdk/scripts/package-ipkg.sh wifiautoadjust`

### Linux Build

Prerequisites:
- OpenWrt SDK or build system
- Linux development environment

#### Build Instructions

1. **Copy package to OpenWrt feeds:**
   ```bash
   # Copy this directory to your OpenWrt package feeds
   cp -r wifiautoadjust /path/to/openwrt/package/utils/
   ```

2. **Update feeds:**
   ```bash
   cd /path/to/openwrt
   ./scripts/feeds update packages
   ./scripts/feeds install -a
   ```

3. **Configure and build:**
   ```bash
   make menuconfig
   # Navigate to: Utilities -> wifiautoadjust
   # Select it with 'M' (module) or 'Y' (built-in)
   
   make package/utils/wifiautoadjust/compile
   ```

4. **Find the package:**
   ```bash
   # The .ipk file will be in:
   bin/packages/<arch>/base/wifiautoadjust_1-1_<arch>.ipk
   ```

## Installation

### OpenWrt Old (.ipk)

1. **Upload package to router:**`scp wifiautoadjust_1-1_<arch>.ipk root@192.168.1.1:/tmp/`
2. **Install package:**`opkg install /tmp/wifiautoadjust_1-1_<arch>.ipk`

### OpenWrt 25.12.4+ (Alpine .apk)

1. **Upload package to router:**`scp wifiautoadjust-1-r1.apk root@192.168.1.1:/tmp/`
2. **Install package:**`apk add --allow-untrusted /tmp/wifiautoadjust-1-r1.apk`

3. **Configure:**

```bash
# Via config file
vi /etc/WifiAutoPower.conf
   
# Or via UCI
uci set wifiautoadjust.@settings[0].option=value
uci commit wifiautoadjust
   
# Or via LuCI web interface
# Navigate to: Services -> WiFi Auto Power Adjust

# Manage service via LuCI Startup page
# Navigate to: System -> Startup
# Find "wifiautoadjust" in the list to start/stop/enable/disable
```

## Configuration

### Configuration File (WifiAutoPower.conf)

```bash
# Power Settings
MIN_POWER_PHY0=1000  # 10 dBm
MAX_POWER_PHY0=2000  # 20 dBm

# Bandwidth Threshold
BANDWIDTH_THRESHOLD_KBPS=100

# Signal Quality
SIGNAL_QUALITY_CHECK=true
RSSI_THRESHOLD=-70
```

### UCI Configuration

```bash
uci set wifiautoadjust.@settings[0].min_power_phy0=1200
uci set wifiautoadjust.@settings[0].bandwidth_threshold_kbps=100
uci set wifiautoadjust.@settings[0].signal_quality_check=1
uci commit wifiautoadjust
```

The distance-fix options are opt-in and also available in LuCI → General:
`signal_quality_check`, `rssi_threshold`, `rssi_boost_power`; `weak_client_activity_check` with
`weak_client_max_inactive_ms` (ignore dormant weak clients); `link_quality_check` with
`snr_threshold`, `retry_rate_threshold`, `tx_fail_rate_threshold` (SNR and retry indicators);
and `score_based_check` with `boost_score_threshold` (weighted per-station score). All enable
flags default to `0`; the threshold defaults are -70 dBm, 1800 (18 dBm), 60000 ms, 15 dB,
30%, 10% and 6 respectively. `score_based_check` works on its own and replaces the simpler
weak-RSSI/link-quality triggers when enabled.

## Usage

The script runs automatically via cron every 5 minutes. It can also be triggered by DHCP hotplug events.

At startup the init.d service schedules two delayed steps: after 2 minutes each radio is set to its configured Max Power (when `boot_max_power` is enabled, default), and after 5 minutes the night window is checked. Plain cron runs are held until those steps finish, so normal adjustment cannot undo them; the regular cron cycle then resumes.

At that 5-minute boot step, if the clock is inside the configured night window, the selected radio (5GHz / `radio1` by default) is turned down. Just before 5GHz goes down, 2.4GHz is set to the user-configured `max_power_phy0`. Stopping the service cancels delayed steps that have not fired yet.

DHCP hotplug events are logged with `logread -e "DHCP hotplug"`, including the raw environment and why an event did not trigger the script.

### Manual Execution

```bash
# Normal run (respects semaphore)
/usr/bin/WifiPowerAutoAdjust.sh

# Hotplug mode (skips the enabled check and boot hold, but still respects semaphore_delay)
/usr/bin/WifiPowerAutoAdjust.sh bypass

# Boot steps used by init.d
/usr/bin/WifiPowerAutoAdjust.sh boot-max     # max power only
/usr/bin/WifiPowerAutoAdjust.sh night-only   # night window check only
/usr/bin/WifiPowerAutoAdjust.sh clear-cache  # remove the legacy iwinfo cache file (also a LuCI button)
```

## OpenWrt Dependencies

- iwinfo
- ipset
- cron (for scheduled execution)

## Uninstallation

- .ipk: `opkg remove wifiautoadjust`
- .apk: `apk del wifiautoadjust`

# Other

$custom_script "$mac_address" "$ssid" "bypass"

## Developer Documentation

For detailed information about the build system internals, architecture, and technical implementation, see [developerdoc.md](developerdoc.md).

## License

All Rights Reserved

## Support

For issues and updates, visit: https://github.com/marz1877/wifiautopower_luci
