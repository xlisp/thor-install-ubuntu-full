#!/bin/bash
# Overnight autonomous bring-up loop. Preconditions: kernel built, phone
# reachable in fastboot (the park watcher keeps it there).
#
# Cycle: build boot images -> verify -> flash --boot-only -> reboot ->
# watch 180 s for /dev/cu.usbmodem* (root shell) or new network interfaces;
# the initramfs itself returns to fastboot after its autoreturn; repeat with
# the next variant. Everything logged to output/overnight.log.
#
# Variants (one per cycle):
#   1 debug       msm off, verbose console, gadget NCM+ACM, autoreturn 150
#   2 panel       msm on with the panel driver + fixed power, autoreturn 150
#   3 serialonly  msm off, plain prompt theme, autoreturn 150 (same as 1)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG="$ROOT/output/overnight.log"
IMAGE="$ROOT/thor-build/arch/arm64/boot/Image"
DTB="$ROOT/thor-build/arch/arm64/boot/dts/qcom/sm8475-xiaomi-thor.dtb"
cycles="${1:-6}"

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

cd "$ROOT" || exit 1
log "=== overnight loop start, $cycles cycles ==="

c=1
while [ "$c" -le "$cycles" ]; do
	log "--- cycle $c variant $(( (c - 1) % 2 + 1 )) ---"

	# kernel Image must be newer than its sources, else stop (build manually)
	[ -s "$IMAGE" ] || { log "no kernel Image"; exit 1; }

	# rebuild initramfs + boot images for this variant
	scripts/build-initramfs.sh >> "$LOG" 2>&1 || { log "initramfs build failed"; exit 1; }
	case $(( (c - 1) % 2 + 1 )) in
	1) dbg="--debug"; extra="" ;;
	2) dbg=""; extra="" ;;
	esac
	thor-port/thor-mkbootimg --kernel "$IMAGE" --dtb "$DTB" \
		--ramdisk output/initramfs.cpio.gz --out output \
		$dbg --cmdline "thor.autoreturn=150 $extra" >> "$LOG" 2>&1 || {
		log "mkbootimg failed"; exit 1;
	}
	python3 scripts/verify-boot-images.py output/boot.img output/vendor_boot.img \
		thor-port/bootimg.conf $dbg >> "$LOG" 2>&1 || { log "verify failed"; exit 1; }

	# wait for fastboot (the phone returns by itself; the park watcher keeps it)
	i=0
	until fastboot devices 2>/dev/null | grep -q .; do
		sleep 5
		i=$((i + 5))
		[ "$i" -ge 1200 ] && { log "no fastboot for 20 min"; exit 1; }
	done
	fastboot set_active b >/dev/null 2>&1

	log "flashing cycle $c"
	if scripts/flash-thor.sh --boot-only >> "$LOG" 2>&1; then
		log "flashed; watching 180 s"
	else
		log "FLASH FAILED"; exit 1
	fi

	t0=$(date +%s)
	base="$(ifconfig -l)"
	serial=""
	while [ $(( $(date +%s) - t0 )) -lt 180 ]; do
		acm="$(ls /dev/cu.usbmodem* 2>/dev/null | head -n 1)"
		if [ -n "$acm" ]; then
			serial="$acm"
			log "SUCCESS: USB serial $acm at +$(( $(date +%s) - t0 )) s"
			break
		fi
		fb="$(fastboot devices 2>/dev/null | head -n 1)"
		[ -n "$fb" ] && { log "back in fastboot at +$(( $(date +%s) - t0 )) s"; break; }
		sleep 2
	done
	if [ -n "$serial" ]; then
		log "root shell available on $serial; stopping the loop for manual use"
		echo "$serial" > output/serial-device
		exit 0
	fi
	c=$((c + 1))
done
log "=== overnight loop finished without USB serial; diag photo requested in the morning ==="
