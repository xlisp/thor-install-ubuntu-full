#!/bin/bash
# Wait for the phone to appear in fastboot, flash the boot images only (the
# Ubuntu root filesystem in userdata stays as it is), then wait for the
# phone's USB gadget. Everything is logged to output/autoflash.log.
#
#   thor-autoflash.sh [seconds-to-wait-for-fastboot]   (default 3000)
#
# A failed flash stops the run: the script never reboots the phone after an
# error, so it stays in fastboot where it can be examined.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG="$ROOT/output/autoflash.log"
wait_s="${1:-3000}"
cd "$ROOT" || exit 1
{
	echo "=== $(date '+%F %T') waiting up to ${wait_s}s for fastboot ==="
	i=0
	until fastboot devices 2>/dev/null | grep -q .; do
		sleep 2
		i=$((i + 2))
		if [ "$i" -ge "$wait_s" ]; then
			echo "timeout: the phone did not enter fastboot"
			exit 1
		fi
	done
	echo "=== $(date '+%F %T') fastboot: flashing boot_b + vendor_boot_b ==="
	scripts/flash-thor.sh --boot-only
	rc=$?
	echo "flash exit=$rc"
	[ "$rc" = 0 ] || exit "$rc"
	echo "=== $(date '+%F %T') waiting for the USB gadget ==="
	scripts/thor-watch.sh 240
} >> "$LOG" 2>&1
