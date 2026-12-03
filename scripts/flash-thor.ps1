<#
.SYNOPSIS
    Safe Fastboot re-flash script for Xiaomi 12S Ultra (thor) Native Ubuntu 26.04 (Slot B ONLY).

.DESCRIPTION
    Flashes mainline Linux 7.2.10 + Ubuntu 26.04 images strictly to Slot B:
      - boot_b         <- output\boot-full.img
      - vendor_boot_b  <- output\vendor_boot-full-simpledrm.img (default, verified display)
                          or output\vendor_boot-full-drm.img (experimental native GPU/OLED)
      - dtbo_b         <- erased (vendor DTBO must NOT overlay mainline DTB)
      - userdata       <- output\rootfs-sparse.img (ONLY when -Mode Full is explicitly passed)

    SAFETY GUARD:
      NEVER flashes boot_a / vendor_boot_a or activates slot a.
      Booting HyperOS on slot a will reformat userdata and wipe Ubuntu!

.PARAMETER Mode
    BootOnly (default) : Only flashes boot_b + vendor_boot_b + erase dtbo_b + set_active b.
                         Preserves all Ubuntu rootfs data on userdata (/dev/sda36).
    Full               : Also flashes output\rootfs-sparse.img to userdata (WIPES Ubuntu data!).

.PARAMETER Display
    SimpleDRM (default): Uses vendor_boot-full-simpledrm.img (verified bright XFCE desktop).
    NativeDRM          : Uses vendor_boot-full-drm.img (experimental Adreno 730 + native panel).

.PARAMETER DryRun
    Print fastboot commands without executing them.

.EXAMPLE
    .\scripts\flash-thor.ps1
    .\scripts\flash-thor.ps1 -Mode Full
    .\scripts\flash-thor.ps1 -Display NativeDRM -DryRun
#>
[CmdletBinding()]
param(
    [ValidateSet("BootOnly", "Full")]
    [string]$Mode = "BootOnly",

    [ValidateSet("NativeDRM", "SimpleDRM")]
    [string]$Display = "NativeDRM",

    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
$OutDir   = Join-Path $RepoRoot "output"

$BootImg = Join-Path $OutDir "boot-full.img"
$VendorBootImg = if ($Display -eq "SimpleDRM") {
    Join-Path $OutDir "vendor_boot-full-simpledrm.img"
} else {
    Join-Path $OutDir "vendor_boot-full-drm.img"
}
$RootfsImg = Join-Path $OutDir "rootfs-sparse.img"

function Invoke-Fastboot {
    param([string[]]$FastbootArgs)
    $cmdText = "fastboot " + ($FastbootArgs -join " ")
    Write-Host ">>> $cmdText" -ForegroundColor Cyan
    if (-not $DryRun) {
        & fastboot @FastbootArgs
        if ($LASTEXITCODE -ne 0) {
            throw "Command failed with exit code $LASTEXITCODE : $cmdText"
        }
    }
}

Write-Host "==========================================================" -ForegroundColor Yellow
Write-Host " Xiaomi 12S Ultra (thor) Ubuntu Re-Flash Tool (SLOT B ONLY)" -ForegroundColor Yellow
Write-Host " Mode: $Mode | Display: $Display | DryRun: $DryRun" -ForegroundColor Yellow
Write-Host "==========================================================" -ForegroundColor Yellow

# 1. Verify required files exist
$Required = @($BootImg, $VendorBootImg)
if ($Mode -eq "Full") { $Required += $RootfsImg }

foreach ($f in $Required) {
    if (-not (Test-Path $f)) {
        throw "Missing required image file: $f"
    }
    $item = Get-Item $f
    $hash = (Get-FileHash $f -Algorithm SHA256).Hash.ToLower()
    Write-Host ("  OK: {0} ({1:N0} bytes, sha256={2}...)" -f $item.Name, $item.Length, $hash.Substring(0, 16)) -ForegroundColor Green
}

# 2. Check fastboot device presence
if (-not $DryRun) {
    $fb = Get-Command fastboot -ErrorAction SilentlyContinue
    if (-not $fb) {
        throw "fastboot not found in PATH. Install Android Platform-Tools first."
    }
    $devs = (& fastboot devices) | Where-Object { $_ -match '\S' }
    if (-not $devs) {
        throw "No fastboot device detected. Put phone in Fastboot mode (Power + VolDown or 'adb reboot bootloader')."
    }
    Write-Host "Detected fastboot device: $devs" -ForegroundColor Green

    $prodLine = (& fastboot getvar product 2>&1) | Select-String "product:" | Select-Object -First 1
    if ($prodLine -and ($prodLine -notmatch "thor")) {
        throw "Safety abort: connected device product is NOT thor ($prodLine)!"
    }
}

# 3. Extra confirmation for Full mode (wipes userdata)
if ($Mode -eq "Full" -and -not $DryRun) {
    Write-Host ""
    Write-Host "WARNING: -Mode Full will OVERWRITE userdata (all existing Ubuntu files will be erased)!" -ForegroundColor Red
    $confirm = Read-Host "Type 'FLASH-THOR-FULL' to continue"
    if ($confirm -ne "FLASH-THOR-FULL") {
        Write-Host "Aborted by user." -ForegroundColor Yellow
        exit 1
    }
}

# 4. Flash strictly to Slot B
Invoke-Fastboot @("flash", "boot_b", $BootImg)
Invoke-Fastboot @("flash", "vendor_boot_b", $VendorBootImg)
Invoke-Fastboot @("erase", "dtbo_b")

if ($Mode -eq "Full") {
    Invoke-Fastboot @("flash", "userdata", $RootfsImg)
}

Invoke-Fastboot @("set_active", "b")
Invoke-Fastboot @("reboot")

Write-Host ""
Write-Host "Done! Phone is rebooting into Slot B (Ubuntu 26.04)." -ForegroundColor Green
Write-Host "After ~20s, connect via USB SSH: ssh root@169.254.42.1" -ForegroundColor Green
Write-Host "IMPORTANT: 'fastboot set_active b' resets slot-successful:b to 0 (7-boot limit)." -ForegroundColor Yellow
Write-Host "           After booting Ubuntu, re-mark boot_b successful_boot=1 (see docs/01-boot-architecture.md Section 8)." -ForegroundColor Yellow
