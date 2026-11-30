#!/bin/bash
# Build the thor initramfs (the vendor ramdisk of vendor_boot): static
# busybox + /init (thor-port/initramfs/init) that brings up the USB gadget
# first and then mounts the Ubuntu root by label.
# Output: output/initramfs.cpio.gz
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IR="$ROOT/work/initramfs"
DEB="$ROOT/work/initramfs-deb"
OUT="$ROOT/output/initramfs.cpio.gz"
BUSYBOX="$DEB/usr/bin/busybox"

mkdir -p "$ROOT/work" "$ROOT/output"

# Ubuntu's busybox-static (main component, ~1 MiB, aarch64 static)
if [ ! -x "$BUSYBOX" ]; then
	rm -rf "$DEB"
	mkdir -p "$DEB/var/lib/dpkg"
	python3 "$ROOT/scripts/fetch-debs.py" --staging "$DEB" --seed busybox-static
fi
[ -x "$BUSYBOX" ] || { echo "busybox-static missing in $DEB" >&2; exit 1; }

rm -rf "$IR"
mkdir -p "$IR"/{bin,dev,proc,sys,etc,tmp,run,newroot}
cp "$BUSYBOX" "$IR/bin/busybox"
chmod 755 "$IR/bin/busybox"
# applets used by /init, the gadget script and the rescue shells
for a in sh cat echo mount umount switch_root ip ifconfig sleep cttyhack sed ls \
	mkdir mdev grep head dd tr cut xxd hexdump kill killall setsid chroot nc \
	telnetd uname sync ps vi chmod ln cp rm mv find hostname reboot poweroff dmesg tail; do
	ln -sf busybox "$IR/bin/$a"
done
printf 'root:x:0:0:root:/root:/bin/sh\n' > "$IR/etc/passwd"
printf 'root:x:\n' > "$IR/etc/group"
install -m 755 "$ROOT/thor-port/initramfs/init" "$IR/init"
install -m 755 "$ROOT/thor-port/rootfs-overlay/usr/local/sbin/thor-usb-gadget" \
	"$IR/thor-usb-gadget"

python3 "$ROOT/scripts/mkcpio.py" "$IR" "$OUT"
ls -la "$OUT"
