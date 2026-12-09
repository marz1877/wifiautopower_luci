#!/usr/bin/env pwsh
# Alpine Package Build Script for Windows with MSYS2
# Usage: .\build-alpine.ps1

param(
    [string]$PackageName = "",
    [string]$Version = "",
    [string]$Release = "",
    [string]$Architecture = "",
    [string]$OutputDir = "",
    [string]$StripDebug = ""
)

# Function to parse INI file
function Get-IniValue {
    param(
        [string]$FilePath,
        [string]$Section,
        [string]$Key
    )
    
    if (-not (Test-Path -LiteralPath $FilePath)) {
        return $null
    }
    
    $inSection = $false
    foreach ($line in Get-Content -LiteralPath $FilePath) {
        $line = $line.Trim()
        if ($line -match "^\[$Section\]") {
            $inSection = $true
        } elseif ($line -match "^\[") {
            $inSection = $false
        } elseif ($inSection -and $line -match "^$Key\s*=\s*(.+)$") {
            return $matches[1].Trim()
        }
    }
    return $null
}

# Load shared config file
$configFile = Join-Path $PSScriptRoot "build-config.ini"
if (Test-Path -LiteralPath $configFile) {
    Write-Host "Loading shared config from build-config.ini" -ForegroundColor Cyan
    $configPackageName = Get-IniValue -FilePath $configFile -Section "package" -Key "name"
    $configVersion = Get-IniValue -FilePath $configFile -Section "package" -Key "version"
    $configRelease = Get-IniValue -FilePath $configFile -Section "package" -Key "release"
    $configArchitecture = Get-IniValue -FilePath $configFile -Section "package" -Key "architecture"
    $configOutputDir = Get-IniValue -FilePath $configFile -Section "package" -Key "output_dir"
    $configMsys2Path = Get-IniValue -FilePath $configFile -Section "paths" -Key "msys2_path"
    $configMinifyScripts = Get-IniValue -FilePath $configFile -Section "build_options" -Key "minify_scripts"
    $configStripDebug = Get-IniValue -FilePath $configFile -Section "build_options" -Key "strip_debug"
    $configProjectRoot = Get-IniValue -FilePath $configFile -Section "paths" -Key "project_root"
}

# Set defaults if not provided (use shared config first)
if ([string]::IsNullOrEmpty($PackageName)) { $PackageName = if ($configPackageName) { $configPackageName } else { "wifiautoadjust" } }
if ([string]::IsNullOrEmpty($Version)) { $Version = if ($configVersion) { $configVersion } else { "1" } }
if ([string]::IsNullOrEmpty($Release)) { $Release = if ($configRelease) { $configRelease } else { "1" } }
if ([string]::IsNullOrEmpty($Architecture)) { $Architecture = if ($configArchitecture) { $configArchitecture } else { "x86_64" } }
if ([string]::IsNullOrEmpty($OutputDir)) { 
    $OutputDir = if ($configOutputDir) { 
        # Resolve relative path from project root
        if ($configOutputDir -match "^\.\.") {
            Join-Path $PSScriptRoot $configOutputDir
        } else {
            $configOutputDir
        }
    } else { ".\output" } 
}

# Set MSYS2 path from shared config or default
$msys2Path = if ($configMsys2Path) { $configMsys2Path } else { "C:\msys64" }

# Set project root
$projectRoot = if ($configProjectRoot) { 
    Join-Path $PSScriptRoot $configProjectRoot 
} else { 
    Join-Path $PSScriptRoot ".." 
}

# Set files overlay directory
$configFilesDir = Get-IniValue -FilePath $configFile -Section "files" -Key "files_dir"
$filesDir = if ($configFilesDir) { 
    Join-Path $PSScriptRoot $configFilesDir 
} else { 
    Join-Path $projectRoot "files" 
}

# Set minify option
$MINIFY_SCRIPTS = if ($configMinifyScripts) { $configMinifyScripts } else { "false" }

# Strip debug code from the shipped script when requested (CLI overrides ini)
$STRIP_DEBUG = if ($StripDebug -ne "") { $StripDebug } else { if ($configStripDebug) { $configStripDebug } else { "false" } }

# Error handling
$ErrorActionPreference = "Stop"

Write-Host "Building Alpine Package: $PackageName" -ForegroundColor Green
Write-Host "Version: $Version-r$Release" -ForegroundColor Green
Write-Host "Architecture: $Architecture" -ForegroundColor Green

# Check if MSYS2 is available
$msys2Paths = @(
    "$msys2Path\usr\bin\tar.exe",
    "$msys2Path\usr\bin\gzip.exe",
    "$msys2Path\usr\bin\abuild-keygen.exe"
)

$msys2Found = $true
foreach ($path in $msys2Paths) {
    if (-not (Test-Path $path)) {
        Write-Host "WARNING: MSYS2 tool not found at $path" -ForegroundColor Yellow
        $msys2Found = $false
    }
}

if (-not $msys2Found) {
    Write-Host "Some MSYS2 tools missing. Install abuild-tools in MSYS2." -ForegroundColor Yellow
}

# Set paths to MSYS2 tools (no longer needed, keeping for reference)
# $tar = Join-Path $msys2Path "usr\bin\tar.exe"

# Create output directory
Write-Host "Output directory: $OutputDir" -ForegroundColor Cyan
if (Test-Path -LiteralPath $OutputDir) {
    Remove-Item -LiteralPath $OutputDir -Recurse -Force
}
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
Write-Host "Output directory created successfully" -ForegroundColor Green

# Create temporary build directory
# Priority: OS temp -> local build-temp-alpine
$tempBase = $env:TEMP

# Fallback to local directory if OS temp is unavailable
if (-not $tempBase -or -not (Test-Path $tempBase)) {
    $tempBase = Join-Path $PSScriptRoot "..\build-temp-alpine"
    Write-Host "Using local temp directory: $tempBase" -ForegroundColor Yellow
} else {
    Write-Host "Using OS temp directory: $tempBase" -ForegroundColor Gray
}

$buildDir = Join-Path $tempBase "wifipower-build"
Write-Host "Build directory path: $buildDir" -ForegroundColor Gray

if (Test-Path $buildDir) {
    Write-Host "Removing existing build directory" -ForegroundColor Gray
    try {
        Remove-Item -Path $buildDir -Recurse -Force -ErrorAction Stop
    } catch {
        Write-Host "WARNING: Failed to remove existing build directory: $_" -ForegroundColor Yellow
    }
}

Write-Host "Creating build directory..." -ForegroundColor Gray
try {
    [System.IO.Directory]::CreateDirectory($buildDir) | Out-Null
    Write-Host "Directory created using .NET method" -ForegroundColor Green
} catch {
    Write-Host "ERROR: Failed to create build directory: $_" -ForegroundColor Red
    exit 1
}

# Verify directory exists using multiple methods
$exists1 = Test-Path $buildDir
$exists2 = [System.IO.Directory]::Exists($buildDir)
Write-Host "Test-Path result: $exists1" -ForegroundColor Gray
Write-Host "Directory.Exists result: $exists2" -ForegroundColor Gray

if (-not $exists1 -and -not $exists2) {
    Write-Host "ERROR: Build directory verification failed" -ForegroundColor Red
    exit 1
}

Write-Host "Build directory created successfully" -ForegroundColor Green

Write-Host "Creating Alpine package structure..." -ForegroundColor Cyan

# Create package directory structure
$pkgDir = "$buildDir\$PackageName-$Version"
New-Item -ItemType Directory -Path $pkgDir -Force | Out-Null

# Copy APKBUILD
Copy-Item -LiteralPath "$projectRoot\APKBUILD" "$pkgDir\APKBUILD"

# Create .PKGINFO file with Alpine v2 format
$pkginfoContent = @"
# Generated by build-alpine.ps1
pkgname = $PackageName
pkgver = $Version-r$Release
pkgdesc = Automatically adjust WiFi transmit power based on connected stations, bandwidth usage, and signal quality
url = https://github.com/marz/openwrt_APWifiSmartPowerAdjust
arch = $Architecture
license = SouceAvaibleAllRIghtsReserved
depend = iwinfo ipset
builddate = [int](Get-Date -UFormat %s)
packager = Build Script
"@

$pkginfoContent | Out-File -FilePath "$buildDir\.PKGINFO" -Encoding UTF8

# Create control directory
$controlDir = "$buildDir\control"
New-Item -ItemType Directory -Path $controlDir -Force | Out-Null
if (-not (Test-Path $controlDir)) {
    Write-Host "ERROR: Failed to create control directory" -ForegroundColor Red
    exit 1
}

# Copy .PKGINFO to control
Copy-Item "$buildDir\.PKGINFO" "$controlDir\.PKGINFO"

# Create .control file (Alpine format)
$controlContent = @"
Package: $PackageName
Version: $Version-r$Release
Architecture: $Architecture
Maintainer: marz1877
Installed-Size: 0
Section: utils
Priority: optional
Homepage: https://github.com/yourusername/wifipower-autoadjust
License: SouceAvaibleAllRIghtsReserved
Description: WiFi Power Auto-Adjust
Depends: iwinfo, ipset
"@

$controlContent | Out-File -FilePath "$controlDir\.control" -Encoding UTF8

# Create data directory
$dataDir = "$buildDir\data"
New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
if (-not (Test-Path $dataDir)) {
    Write-Host "ERROR: Failed to create data directory" -ForegroundColor Red
    exit 1
}

# Copy the files/ overlay tree into the package root
Write-Host "Copying files to package..." -ForegroundColor Cyan

if (-not (Test-Path -LiteralPath $filesDir)) {
    Write-Host "ERROR: Source tree not found: $filesDir" -ForegroundColor Red
    exit 1
}

Get-ChildItem -LiteralPath $filesDir -Force | Where-Object { $_.Name -ne "ReadMe.md" } | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination $dataDir -Recurse -Force
    Write-Host "  Copied: $($_.Name)" -ForegroundColor Gray
}

# Strip debug code (full strip wins over plain minify)
$scriptPath = "$dataDir\usr\bin\WifiPowerAutoAdjust.sh"
$stripTool = Join-Path $PSScriptRoot "strip_debug.py"
if ($STRIP_DEBUG -match '^(1|true|yes|on)$') {
    Write-Host "Stripping debug code from WifiPowerAutoAdjust.sh..." -ForegroundColor Gray
    python $stripTool $scriptPath
} elseif ($MINIFY_SCRIPTS -eq "true") {
    Write-Host "Minifying WifiPowerAutoAdjust.sh..." -ForegroundColor Gray
    python $stripTool --comments-only $scriptPath
}

# Create scripts
# post-install
$postinstContent = @"
#!/bin/sh
echo "Enabling WiFi Auto Power Adjust service..."
chmod 755 /usr/bin/WifiPowerAutoAdjust.sh /etc/init.d/wifiautoadjust /etc/hotplug.d/dhcp/10-WifiAutoPower /etc/uci-defaults/80_wifiautoadjust
/etc/init.d/wifiautoadjust enable
/etc/init.d/wifiautoadjust start
echo "WiFi Auto Power Adjust installed successfully"
echo "Configure via: /etc/WifiAutoPower.conf or LuCI web interface"
echo "Manage service via LuCI: System -> Startup"
"@

$postinstContent | Out-File -FilePath "$controlDir\post-install" -Encoding UTF8

# pre-upgrade
$preupgradeContent = @"
#!/bin/sh
# Stop service before upgrade
/etc/init.d/wifiautoadjust stop 2>/dev/null || true
"@

$preupgradeContent | Out-File -FilePath "$controlDir\pre-upgrade" -Encoding UTF8

# post-upgrade
$postupgradeContent = @"
#!/bin/sh
# Restart service after upgrade
/etc/init.d/wifiautoadjust start 2>/dev/null || true
"@

$postupgradeContent | Out-File -FilePath "$controlDir\post-upgrade" -Encoding UTF8

# pre-deinstall
$prermContent = @"
#!/bin/sh
echo "Disabling WiFi Auto Power Adjust service..."
/etc/init.d/wifiautoadjust stop 2>/dev/null || true
/etc/init.d/wifiautoadjust disable 2>/dev/null || true
echo "WiFi Power Auto-Adjust removed"
"@

$prermContent | Out-File -FilePath "$controlDir\pre-deinstall" -Encoding UTF8

Write-Host "Creating tar archives..." -ForegroundColor Cyan

# Check if build directory still exists before resolving
Write-Host "Checking if build directory exists: $buildDir" -ForegroundColor Gray
if (-not (Test-Path $buildDir)) {
    Write-Host "ERROR: Build directory disappeared before resolution: $buildDir" -ForegroundColor Red
    exit 1
}

# Get absolute paths and verify directories exist
try {
    $buildDirAbs = Resolve-Path $buildDir -ErrorAction Stop
} catch {
    Write-Host "ERROR: Failed to resolve build directory: $_" -ForegroundColor Red
    exit 1
}

$controlDirAbs = Resolve-Path $controlDir
$dataDirAbs = Resolve-Path $dataDir

if (-not $buildDirAbs -or -not (Test-Path $buildDirAbs)) {
    Write-Host "ERROR: Build directory does not exist: $buildDirAbs" -ForegroundColor Red
    exit 1
}

if (-not $controlDirAbs -or -not (Test-Path $controlDirAbs)) {
    Write-Host "ERROR: Control directory does not exist: $controlDirAbs" -ForegroundColor Red
    exit 1
}

if (-not $dataDirAbs -or -not (Test-Path $dataDirAbs)) {
    Write-Host "ERROR: Data directory does not exist: $dataDirAbs" -ForegroundColor Red
    exit 1
}

Write-Host "Build dir: $buildDirAbs" -ForegroundColor Gray
Write-Host "Control dir: $controlDirAbs" -ForegroundColor Gray
Write-Host "Data dir: $dataDirAbs" -ForegroundColor Gray

Write-Host "Creating .apk package..." -ForegroundColor Cyan

# Alpine .apk format is just tar.gz with specific structure
$apkFileName = "${PackageName}-${Version}-r${Release}.apk"
$apkPath = Join-Path $OutputDir $apkFileName

# Create the .apk file following Alpine v2 format (compatible with v3 package manager)
Write-Host "Creating .apk using Python (Alpine v2 format, v3 compatible)" -ForegroundColor Gray
$pythonScript = @"
import tarfile
import os
import sys
import hashlib
import tempfile

control_dir = r'$controlDirAbs'
data_dir = r'$dataDirAbs'
output_file = r'$apkPath'

# Alpine v2 format: concatenated gzip streams of control.tar.gz + data.tar.gz
# This format is compatible with v3 package manager due to backward compatibility

EXECUTABLES = {
    'usr/bin/WifiPowerAutoAdjust.sh',
    'etc/hotplug.d/dhcp/10-WifiAutoPower',
    'etc/init.d/wifiautoadjust',
    'etc/uci-defaults/80_wifiautoadjust',
    'post-install',
    'pre-upgrade',
    'post-upgrade',
    'pre-deinstall',
}

def mode_filter(tarinfo):
    name = tarinfo.name.replace(chr(92), '/').lstrip('./')
    tarinfo.uid = tarinfo.gid = 0
    tarinfo.uname = tarinfo.gname = 'root'
    tarinfo.mode = 0o755 if (tarinfo.isdir() or name in EXECUTABLES) else 0o644
    return tarinfo

# Create control.tar.gz (standard tar.gz with dot-prefixed files)
with tempfile.NamedTemporaryFile(suffix='.tar.gz', delete=False) as control_temp:
    control_tar_gz = control_temp.name

with tarfile.open(control_tar_gz, 'w:gz') as tar:
    for item in os.listdir(control_dir):
        item_path = os.path.join(control_dir, item)
        # Files must be prefixed with dot for Alpine format
        arcname = item if item.startswith('.') else '.' + item
        tar.add(item_path, arcname=arcname, filter=mode_filter)

# Create data.tar.gz (standard tar.gz with PAX headers for file integrity)
with tempfile.NamedTemporaryFile(suffix='.tar.gz', delete=False) as data_temp:
    data_tar_gz = data_temp.name

def add_files_to_tar(tar, directory, arcname=''):
    for item in os.listdir(directory):
        item_path = os.path.join(directory, item)
        if os.path.isfile(item_path):
            # Calculate SHA1 hash for PAX header (Alpine requirement)
            with open(item_path, 'rb') as f:
                file_hash = hashlib.sha1(f.read()).hexdigest()
                f.seek(0)
                # Add file with PAX header containing SHA1 hash
                info = mode_filter(tar.gettarinfo(item_path, arcname=os.path.join(arcname, item)))
                info.pax_headers = {'APK-TOOLS.checksum.SHA1': file_hash}
                tar.addfile(info, f)
        elif os.path.isdir(item_path):
            tar.add(item_path, arcname=os.path.join(arcname, item), filter=mode_filter, recursive=False)
            add_files_to_tar(tar, item_path, os.path.join(arcname, item))

with tarfile.open(data_tar_gz, 'w:gz') as tar:
    add_files_to_tar(tar, data_dir)

# Concatenate control.tar.gz + data.tar.gz (Alpine v2 format)
with open(control_tar_gz, 'rb') as control_file, open(data_tar_gz, 'rb') as data_file, open(output_file, 'wb') as output:
    control_data = control_file.read()
    data_data = data_file.read()
    output.write(control_data)
    output.write(data_data)
    print(f"Control segment: {len(control_data)} bytes")
    print(f"Data segment: {len(data_data)} bytes")
    print(f"Total package: {len(control_data) + len(data_data)} bytes")

# Clean up temp files
os.remove(control_tar_gz)
os.remove(data_tar_gz)

print(f"Created {output_file} (Alpine v2 format, compatible with v3 package manager)")
"@
python -c $pythonScript
if (-not (Test-Path -LiteralPath $apkPath)) {
    Write-Host "ERROR: Failed to create .apk file" -ForegroundColor Red
    exit 1
}

# Verify the package was created
$apkSize = (Get-Item -LiteralPath $apkPath).Length
Write-Host "Final .apk size: $apkSize bytes" -ForegroundColor Gray

# Cleanup
Write-Host "Cleaning up..." -ForegroundColor Cyan
Remove-Item -Path $buildDir -Recurse -Force

# Verify the file was created
if (Test-Path -LiteralPath $apkPath) {
    $fileSize = (Get-Item -LiteralPath $apkPath).Length
    Write-Host "Alpine package built successfully!" -ForegroundColor Green
    Write-Host "Output: $apkPath" -ForegroundColor Green
    Write-Host "Size: $fileSize bytes" -ForegroundColor Green
    Write-Host ""
    Write-Host "To install on Alpine:" -ForegroundColor Yellow
    Write-Host "  scp $apkPath root@192.168.1.1:/tmp/" -ForegroundColor White
    Write-Host "  ssh root@192.168.1.1 'apk add --allow-untrusted /tmp/$apkFileName'" -ForegroundColor White
} else {
    Write-Host "ERROR: Package file was not created at $apkPath" -ForegroundColor Red
    exit 1
}
