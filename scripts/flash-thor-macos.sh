#!/usr/bin/env bash
# Safe Fastboot one-click Ubuntu re-flash script for Xiaomi 12S Ultra (thor) on macOS (Slot B ONLY).
#
# Usage:
#   ./scripts/flash-thor-macos.sh                        # BootOnly + NativeDRM (preserves Ubuntu data)
#   ./scripts/flash-thor-macos.sh --display simpledrm    # BootOnly + SimpleDRM fallback
#   ./scripts/flash-thor-macos.sh --mode full            # Full re-flash including userdata (WIPES Ubuntu!)
#   ./scripts/flash-thor-macos.sh --mark-only            # Only mark Slot B successful_boot=1 via USB serial
#   ./scripts/flash-thor-macos.sh --dry-run              # Print fastboot commands without executing
#
# SAFETY GUARD:
#   NEVER flashes boot_a / vendor_boot_a or activates Slot A.
#   Booting HyperOS on Slot A will reformat userdata and wipe Ubuntu!

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${REPO_ROOT}/output"

MODE="boot"          # boot | full
DISPLAY_MODE="native" # native | simpledrm
DRY_RUN=0
MARK_SUCCESSFUL=1
MARK_ONLY=0
SERIAL_DEV="/dev/cu.usbmodemthor013"

usage() {
    cat <<'EOF'
Usage: ./scripts/flash-thor-macos.sh [OPTIONS]

Options:
  --mode <boot|full>          boot (default): only flash boot_b + vendor_boot_b + erase dtbo_b (keeps Ubuntu data)
                              full: also flash output/rootfs-sparse.img to userdata (WIPES Ubuntu data!)
  --display <native|simpledrm>
                              native (default): vendor_boot-full-drm.img (Adreno 730 + native OLED)
                              simpledrm:        vendor_boot-full-simpledrm.img (fallback display)
  --no-mark-successful        Skip waiting for USB serial to mark boot_b successful_boot=1 after reboot
  --mark-only                 Skip flashing; only mark boot_b successful_boot=1 & clear misc BCB via USB serial
  --dry-run                   Print fastboot commands without executing
  -h, --help                  Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            MODE="${2:-}"
            shift 2
            ;;
        --display)
            DISPLAY_MODE="${2:-}"
            shift 2
            ;;
        --no-mark-successful)
            MARK_SUCCESSFUL=0
            shift
            ;;
        --mark-only)
            MARK_ONLY=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ "$MODE" != "boot" && "$MODE" != "full" ]]; then
    echo "ERROR: --mode must be 'boot' or 'full' (got '$MODE')" >&2
    exit 1
fi
if [[ "$DISPLAY_MODE" != "native" && "$DISPLAY_MODE" != "simpledrm" ]]; then
    echo "ERROR: --display must be 'native' or 'simpledrm' (got '$DISPLAY_MODE')" >&2
    exit 1
fi

mark_slot_b_successful() {
    local wait_secs="${1:-45}"
    echo ""
    echo "=== Waiting up to ${wait_secs}s for Ubuntu USB serial (${SERIAL_DEV}) ==="
    local elapsed=0
    while [[ ! -e "$SERIAL_DEV" && $elapsed -lt $wait_secs ]]; do
        sleep 1
        elapsed=$((elapsed + 1))
    done
    if [[ ! -e "$SERIAL_DEV" ]]; then
        echo "WARN: ${SERIAL_DEV} did not appear within ${wait_secs}s." >&2
        echo "      Once Ubuntu boots, run: ./scripts/flash-thor-macos.sh --mark-only" >&2
        return 1
    fi
    sleep 2
    echo "=== Marking boot_b successful_boot=1 (prevents 7-boot fallback to Slot A) ==="
    python3 "${SCRIPT_DIR}/thor_serial.py" run '
python3 - << "PYEOF"
import os, struct, zlib
DEV, LBA = "/dev/sde", 4096
crc32 = lambda d: zlib.crc32(d) & 0xffffffff
def check_hdr(hdr, tbl):
    assert hdr[:8] == b"EFI PART", "bad GPT magic"
    hsize, hcrc = struct.unpack_from("<II", hdr, 12)
    pcrc = struct.unpack_from("<I", hdr, 88)[0]
    assert crc32(hdr[:16] + b"\x00"*4 + hdr[20:hsize]) == hcrc, "GPT header CRC mismatch"
    assert crc32(tbl) == pcrc, "GPT partition array CRC mismatch"
    return hsize
with open(DEV, "r+b", buffering=0) as f:
    f.seek(LBA); p_hdr = bytearray(f.read(LBA))
    p_my, p_alt = struct.unpack_from("<QQ", p_hdr, 24)
    p_plba = struct.unpack_from("<Q", p_hdr, 72)[0]
    n, esz = struct.unpack_from("<II", p_hdr, 80)
    f.seek(p_plba * LBA); p_tbl = bytearray(f.read(n * esz))
    p_hsz = check_hdr(bytes(p_hdr), bytes(p_tbl))
    f.seek(p_alt * LBA); b_hdr = bytearray(f.read(LBA))
    b_plba = struct.unpack_from("<Q", b_hdr, 72)[0]
    f.seek(b_plba * LBA); b_tbl = bytearray(f.read(n * esz))
    b_hsz = check_hdr(bytes(b_hdr), bytes(b_tbl))
    assert p_tbl == b_tbl, "Primary and backup GPT tables differ"
    found = False
    for i in range(n):
        off = i * esz
        if p_tbl[off+56:off+128].decode("utf-16le").rstrip("\x00") == "boot_b":
            old = struct.unpack_from("<Q", p_tbl, off + 48)[0]
            new = old | (1 << 54)
            struct.pack_into("<Q", p_tbl, off + 48, new)
            struct.pack_into("<Q", b_tbl, off + 48, new)
            print(f"boot_b idx={i}: 0x{old:016x} -> 0x{new:016x}")
            found = True
            break
    assert found, "boot_b not found in GPT"
    new_pcrc = crc32(bytes(p_tbl))
    for hdr, hsz in ((p_hdr, p_hsz), (b_hdr, b_hsz)):
        struct.pack_into("<I", hdr, 88, new_pcrc)
        struct.pack_into("<I", hdr, 16, 0)
        struct.pack_into("<I", hdr, 16, crc32(bytes(hdr[:hsz])))
    check_hdr(bytes(p_hdr), bytes(p_tbl)); check_hdr(bytes(b_hdr), bytes(b_tbl))
    f.seek(p_plba * LBA); f.write(p_tbl); f.seek(p_my * LBA); f.write(p_hdr)
    f.seek(b_plba * LBA); f.write(b_tbl); f.seek(p_alt * LBA); f.write(b_hdr)
    os.fsync(f.fileno())
    print("OK: Primary & backup GPT updated (successful_boot=1)")
with open("/dev/disk/by-partlabel/misc", "r+b", buffering=0) as mf:
    if mf.read(64).startswith(b"boot-recovery"):
        mf.seek(0); mf.write(b"\x00" * 64); os.fsync(mf.fileno())
        print("OK: Cleared stale boot-recovery in misc BCB")
PYEOF
'
}

if [[ "$MARK_ONLY" -eq 1 ]]; then
    mark_slot_b_successful 5
    exit 0
fi

BOOT_IMG="${OUT_DIR}/boot-full.img"
if [[ "$DISPLAY_MODE" == "simpledrm" ]]; then
    VENDOR_BOOT_IMG="${OUT_DIR}/vendor_boot-full-simpledrm.img"
else
    VENDOR_BOOT_IMG="${OUT_DIR}/vendor_boot-full-drm.img"
fi
ROOTFS_IMG="${OUT_DIR}/rootfs-sparse.img"

echo "=========================================================="
echo " Xiaomi 12S Ultra (thor) Ubuntu Flash Tool for macOS"
echo " Slot: B ONLY | Mode: ${MODE} | Display: ${DISPLAY_MODE} | DryRun: ${DRY_RUN}"
echo "=========================================================="

# 1. Verify required image files
REQUIRED=("$BOOT_IMG" "$VENDOR_BOOT_IMG")
if [[ "$MODE" == "full" ]]; then
    REQUIRED+=("$ROOTFS_IMG")
fi

for f in "${REQUIRED[@]}"; do
    if [[ ! -f "$f" ]]; then
        echo "ERROR: Missing required image file: $f" >&2
        exit 1
    fi
    size_bytes=$(stat -f%z "$f")
    sha16=$(shasum -a 256 "$f" | awk '{print substr($1,1,16)}')
    printf "  OK: %-34s (%12s bytes, sha256=%s...)\n" "$(basename "$f")" "$size_bytes" "$sha16"
done

run_fb() {
    echo ">>> fastboot $*"
    if [[ "$DRY_RUN" -eq 0 ]]; then
        fastboot "$@"
    fi
}

# 2. Check fastboot & verify device is thor
if [[ "$DRY_RUN" -eq 0 ]]; then
    if ! command -v fastboot >/dev/null 2>&1; then
        echo "ERROR: fastboot not found. Install with: brew install android-platform-tools" >&2
        exit 1
    fi
    DEVS=$(fastboot devices | awk 'NF')
    if [[ -z "$DEVS" ]]; then
        echo "ERROR: No fastboot device detected. Enter Fastboot (Power + VolDown) and reconnect USB." >&2
        exit 1
    fi
    echo "Detected fastboot device: ${DEVS}"

    PROD=$(fastboot getvar product 2>&1 | awk -F': *' '/^product:/ {print $2; exit}')
    if [[ -n "$PROD" && "$PROD" != "thor" ]]; then
        echo "SAFETY ABORT: Connected device product is '${PROD}', NOT 'thor'!" >&2
        exit 1
    fi
fi

# 3. Extra confirmation for Full mode (wipes userdata)
if [[ "$MODE" == "full" && "$DRY_RUN" -eq 0 ]]; then
    echo ""
    echo "WARNING: --mode full will OVERWRITE userdata (all existing Ubuntu files will be erased)!"
    read -r -p "Type 'FLASH-THOR-FULL' to continue: " CONFIRM
    if [[ "$CONFIRM" != "FLASH-THOR-FULL" ]]; then
        echo "Aborted."
        exit 1
    fi
fi

# 4. Flash strictly to Slot B
run_fb flash boot_b "$BOOT_IMG"
run_fb flash vendor_boot_b "$VENDOR_BOOT_IMG"
run_fb erase dtbo_b

if [[ "$MODE" == "full" ]]; then
    run_fb flash userdata "$ROOTFS_IMG"
fi

run_fb set_active b
run_fb reboot

echo ""
echo "Done! Phone is rebooting into Slot B (Ubuntu 26.04)."

if [[ "$DRY_RUN" -eq 0 && "$MARK_SUCCESSFUL" -eq 1 ]]; then
    mark_slot_b_successful 45 || true
elif [[ "$DRY_RUN" -eq 0 ]]; then
    echo "NOTE: Run './scripts/flash-thor-macos.sh --mark-only' once Ubuntu boots to set successful_boot=1."
fi

echo "Connect via USB SSH: ssh root@169.254.42.1  (or serial: python3 scripts/thor_serial.py run '<cmd>')"
