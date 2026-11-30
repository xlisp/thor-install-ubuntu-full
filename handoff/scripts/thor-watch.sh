#!/bin/bash
# Wait for the phone's USB gadget after a boot and print how to reach it.
#   thor-watch.sh [seconds]      (default 240)
#
# The initramfs brings up a configfs gadget: NCM network (172.16.42.1, plus
# link-local 169.254.42.1 for a Mac that cannot assign an address without
# sudo) and an ACM serial port with a root shell.
t="${1:-240}"
start=$(date +%s)
before="$(ifconfig -l)"
echo "waiting up to ${t}s for the phone's USB gadget ..."
acm=""
while [ $(( $(date +%s) - start )) -lt "$t" ]; do
	acm="$(ls /dev/cu.usbmodem* 2>/dev/null | head -n 1)"
	[ -n "$acm" ] && break
	sleep 2
done
echo "--- USB tree (Linux Foundation vendor 1d6b = the gadget) ---"
system_profiler SPUSBDataType 2>/dev/null | grep -B8 -A18 -i "1d6b" | head -60
echo "--- serial ---"
ls -la /dev/cu.usbmodem* /dev/tty.usbmodem* 2>/dev/null || echo "no USB serial device"
echo "--- network interfaces ---"
for i in $(ifconfig -l); do
	case " $before " in *" $i "*) continue ;; esac
	echo "new interface $i:"
	ifconfig "$i" 2>/dev/null | grep -E "ether|inet |status|media"
done
if [ -n "$acm" ]; then
	echo "reachable: screen $acm 115200   (root shell, no password)"
else
	echo "no USB serial device yet"
fi
