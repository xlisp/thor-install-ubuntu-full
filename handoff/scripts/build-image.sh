#!/bin/bash
# Assemble the flashable artifacts from the kernel build, the initramfs
# (scripts/build-initramfs.sh) and the rootfs staging tree
# (scripts/build-rootfs.sh):
#
#   output/rootfs.img         ext4 image built from rootfs-staging (mke2fs -d)
#   output/rootfs-sparse.img  the same as an Android sparse image: what fastboot
#                             flashes (a raw 12G image exceeds the phone's
#                             download buffer)
#   output/boot.img, output/vendor_boot.img
#
# Nothing here flashes the phone.
#
#   THOR_DEBUG=1     boot images that keep the console on the splash screen (default)
#   THOR_BOOT_ONLY=1 skip the rootfs (fast kernel iteration)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGING="$ROOT/rootfs-staging"
OUT="$ROOT/output"
MKE2FS="/usr/local/opt/e2fsprogs-local/sbin/mke2fs"
IMG="$OUT/rootfs.img"
SPARSE="$OUT/rootfs-sparse.img"
SIZE=12G
DEBUG="${THOR_DEBUG:-1}"
IMAGE="$ROOT/thor-build/arch/arm64/boot/Image"
DTB="$ROOT/thor-build/arch/arm64/boot/dts/qcom/sm8475-xiaomi-thor.dtb"

[ -x "$MKE2FS" ] || { echo "mke2fs missing (e2fsprogs-local)" >&2; exit 1; }
[ -s "$IMAGE" ] && [ -s "$DTB" ] || { echo "kernel Image/DTB missing; run build-kernel-macos.sh" >&2; exit 1; }
# one unsupportable regulator constraint unregisters a whole PMIC and leaves
# its consumers deferred forever (USB, UFS, ...): check before anything is built
python3 "$ROOT/scripts/verify-regulators.py" "$DTB" | tail -n 1
[ -s "$OUT/initramfs.cpio.gz" ] || { echo "initramfs missing; run build-initramfs.sh" >&2; exit 1; }

if [ "${THOR_BOOT_ONLY:-0}" != 1 ]; then
	[ -x "$STAGING/lib/systemd/systemd" ] || { echo "rootfs staging missing; run build-rootfs.sh" >&2; exit 1; }
	echo "== rootfs.img ($SIZE) =="
	rm -f "$IMG" "$SPARSE"
	# -d populates the filesystem from the directory in one shot, no root needed
	"$MKE2FS" -q -t ext4 -b 4096 -d "$STAGING" -L thor-root -E lazy_itable_init=0 \
		"$IMG" "$SIZE"

	echo "== sparse image =="
	python3 "$ROOT/scripts/raw2simg.py" convert "$IMG" "$SPARSE"
	python3 "$ROOT/scripts/raw2simg.py" verify "$SPARSE" "$IMG"
fi

echo "== boot images (debug=$DEBUG) =="
flags=()
[ "$DEBUG" = 1 ] && flags+=(--debug)
"$ROOT/thor-port/thor-mkbootimg" \
	--kernel "$IMAGE" --dtb "$DTB" --ramdisk "$OUT/initramfs.cpio.gz" \
	--out "$OUT" "${flags[@]}"

echo "== verify =="
python3 "$ROOT/scripts/verify-boot-images.py" "$OUT/boot.img" "$OUT/vendor_boot.img" \
	"$ROOT/thor-port/bootimg.conf" "${flags[@]}"

echo "== artifacts =="
ls -lh "$OUT"/boot.img "$OUT"/vendor_boot.img
ls -lh "$SPARSE" 2>/dev/null || true
