#!/bin/bash
# Flash Ubuntu for the Xiaomi 12S Ultra (thor) over fastboot.
#
#   scripts/flash-thor.sh              boot_b + vendor_boot_b + userdata, then boot slot b
#   scripts/flash-thor.sh --boot-only  boot_b + vendor_boot_b only (kernel iteration)
#   scripts/flash-thor.sh --no-reboot  leave the phone in fastboot
#
# Slot a is never written: it stays the Android escape hatch
# (`fastboot set_active a`). userdata is REPLACED, and Android on either slot
# reformats it on its next boot: after booting Android, flash the rootfs
# again before the next Linux boot.
#
# Before writing anything the stock boot images of slot a are read out
# (read-only, kept in backup/stock-a/) and compared with the layout our
# images are built with; a mismatch stops the script. Stops at the first
# failed fastboot command and never reboots after a failure.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/output"
STOCK="$ROOT/backup/stock-a"
boot_only=0
do_reboot=1
for a in "$@"; do
	case "$a" in
	--boot-only) boot_only=1 ;;
	--no-reboot) do_reboot=0 ;;
	*) echo "flash-thor: unknown option $a" >&2; exit 2 ;;
	esac
done

need() { [ -s "$1" ] || { echo "flash-thor: missing $1 (run the build scripts first)" >&2; exit 1; }; }
need "$OUT/boot.img"
need "$OUT/vendor_boot.img"
[ "$boot_only" = 1 ] || need "$OUT/rootfs-sparse.img"

fbvar() { fastboot getvar "$1" 2>&1 | awk -v k="$1:" '$1 == k { print $2; exit }'; }

fastboot devices | grep -q . || { echo "flash-thor: no device in fastboot mode" >&2; exit 1; }
product="$(fbvar product)"
[ "$product" = thor ] || { echo "flash-thor: the device reports product '$product', not thor" >&2; exit 1; }
[ "$(fbvar unlocked)" = yes ] || { echo "flash-thor: the bootloader is locked" >&2; exit 1; }
echo "device: thor, active slot $(fbvar current-slot), unlocked, max download $(fbvar max-download-size)"

# --- measure, don't assume: stock boot images of slot a (read-only) ---------
if [ "$boot_only" = 0 ]; then
	fetch_ok=1
	for p in boot_a vendor_boot_a dtbo_a vbmeta_a; do
		f="$STOCK/$p.img"
		[ -s "$f" ] && continue
		[ "$fetch_ok" = 1 ] || break
		mkdir -p "$STOCK"
		# perl alarm: a watchdog, macOS has no timeout(1)
		if perl -e 'alarm 60; exec @ARGV' fastboot fetch "$p" "$f" >/dev/null 2>&1 && [ -s "$f" ]; then
			echo "saved stock $p ($(stat -f %z "$f") bytes) -> $f"
		else
			rm -f "$f"
			fetch_ok=0
			echo "fastboot fetch is not supported here: stock layout not measured"
		fi
	done
	python3 "$ROOT/scripts/measure-stock.py" "$ROOT/thor-port/bootimg.conf" "$STOCK"
fi

echo "== flashing boot_b + vendor_boot_b =="
fastboot flash boot_b "$OUT/boot.img"
fastboot flash vendor_boot_b "$OUT/vendor_boot.img"
# the vendor dtbo must not be applied to the mainline DTB
fastboot erase dtbo_b
if [ "$boot_only" = 0 ]; then
	echo "== flashing userdata (Ubuntu rootfs) =="
	fastboot flash userdata "$OUT/rootfs-sparse.img"
fi
fastboot set_active b

if [ "$do_reboot" = 1 ]; then
	fastboot reboot
	echo "booting slot b. On the Mac: /dev/cu.usbmodem* (root shell), usb network"
	echo "172.16.42.1 (ssh root@172.16.42.1, telnet 172.16.42.1 2323)."
else
	echo "flashed; left in fastboot on request (--no-reboot)."
fi
