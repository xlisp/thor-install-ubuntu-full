#!/usr/bin/env bash
# Reproducible WSL2 (Ubuntu 24.04) kernel & vendor_boot build script for Xiaomi 12S Ultra (thor).
#
# Usage (from WSL2 Ubuntu-24.04 as root):
#   bash /mnt/d/xiaomi_install_ubuntu_copy/scripts/build-kernel-wsl.sh
#
# Inputs (from repo):
#   - linux-src.tar.gz                 (mainline 7.2.10 linux-diting tree)
#   - output/sm8475-xiaomi-thor.dts    (thor DTS with ldo1 removed, ldo9 restored)
#   - output/thor-full.config          (full built-in =y config fragment)
#   - output/panel-xiaomi-l1-38-0c-0a.c
#   - output/initramfs-rndis.cpio.gz   (Windows RNDIS+ACM initramfs)
#
# Outputs (written to output/):
#   - output/boot-full.img
#   - output/vendor_boot-full-simpledrm.img  (mdss + dispcc disabled -> stable bright simpledrm)
#   - output/vendor_boot-full-drm.img        (mdss + dispcc enabled -> experimental native GPU/OLED)

set -euo pipefail

REPO="${REPO:-/mnt/d/xiaomi_install_ubuntu_copy}"
WORK="${WORK:-/root/thor-work}"
SRC="$WORK/src/linux-diting"
BUILD="$WORK/build"
MKBOOTIMG="$WORK/downloads/mkbootimg.py"
JOBS="${JOBS:-$(nproc)}"

CMDLINE_COMMON="console=tty0 earlycon clk_ignore_unused pd_ignore_unused regulator_ignore_unused consoleblank=0 log_buf_len=4M root=PARTLABEL=userdata rw rootwait thor.autoreturn=60 fw_devlink.sync_state=strict"

echo "=== 1. Ensure build dependencies ==="
command -v aarch64-linux-gnu-gcc >/dev/null || {
    apt-get update
    apt-get install -y gcc-aarch64-linux-gnu bc bison flex libssl-dev libelf-dev \
        device-tree-compiler python3 kmod cpio gzip
}

echo "=== 2. Prepare source tree in $WORK ==="
mkdir -p "$WORK/src" "$BUILD" "$WORK/downloads"
if [ ! -d "$SRC" ]; then
    echo "Extracting $REPO/linux-src.tar.gz ..."
    tar -xzf "$REPO/linux-src.tar.gz" -C "$WORK"
fi

# Sync thor DTS, panel driver, IMX989 driver, DSI/PHY/Audio/Camera patches, and full config from repo
cp "$REPO/output/sm8475-xiaomi-thor.dts" "$SRC/arch/arm64/boot/dts/qcom/sm8475-xiaomi-thor.dts"
cp "$REPO/output/panel-xiaomi-l1-38-0c-0a.c" "$SRC/drivers/gpu/drm/panel/panel-xiaomi-l1-38-0c-0a.c"
cp "$REPO/output/imx989.c" "$SRC/drivers/media/i2c/imx989.c"
cp "$REPO/output/imx586.c" "$SRC/drivers/media/i2c/imx586.c"
cp "$REPO/output/ov32c.c" "$SRC/drivers/media/i2c/ov32c.c"
if [ -f "$REPO/output/patches/imx989-kconfig-makefile.patch" ] && ! grep -q "config VIDEO_IMX586" "$SRC/drivers/media/i2c/Kconfig"; then
    git -C "$SRC" checkout -- drivers/media/i2c/Kconfig drivers/media/i2c/Makefile 2>/dev/null || true
    patch -d "$SRC" -p1 < "$REPO/output/patches/imx989-kconfig-makefile.patch"
fi
[ -f "$REPO/output/patches/dsi_host.c" ] && cp "$REPO/output/patches/dsi_host.c" "$SRC/drivers/gpu/drm/msm/dsi/dsi_host.c"
[ -f "$REPO/output/patches/dsi_phy_7nm.c" ] && cp "$REPO/output/patches/dsi_phy_7nm.c" "$SRC/drivers/gpu/drm/msm/dsi/phy/dsi_phy_7nm.c"
if [ -f "$REPO/output/patches/sc8280xp-thor-dual-mic.patch" ] && ! grep -q '"xiaomi,thor"' "$SRC/sound/soc/qcom/sc8280xp.c"; then
    patch -d "$SRC" -p1 < "$REPO/output/patches/sc8280xp-thor-dual-mic.patch"
fi
if [ -f "$REPO/output/patches/camss-sm8450-cphy-3gsps.patch" ] && ! grep -q 'lane_regs_sm8450_cphy_6840' "$SRC/drivers/media/platform/qcom/camss/camss-csiphy-3ph-1-0.c"; then
    patch -d "$SRC" -p1 < "$REPO/output/patches/camss-sm8450-cphy-3gsps.patch"
fi
if [ -f "$REPO/output/patches/pm8008-noirq-and-dropout.patch" ] && ! grep -q 'if (!client->irq)' "$SRC/drivers/mfd/qcom-pm8008.c"; then
    patch -d "$SRC" -p1 < "$REPO/output/patches/pm8008-noirq-and-dropout.patch"
fi
if [ -f "$REPO/output/patches/ak7375-add-ak7316.patch" ] && ! grep -q 'asahi-kasei,ak7316' "$SRC/drivers/media/i2c/ak7375.c"; then
    patch -d "$SRC" -p1 < "$REPO/output/patches/ak7375-add-ak7316.patch"
fi
grep -q "sm8475-xiaomi-thor.dtb" "$SRC/arch/arm64/boot/dts/qcom/Makefile" || \
    echo 'dtb-$(CONFIG_ARCH_QCOM) += sm8475-xiaomi-thor.dtb' >> "$SRC/arch/arm64/boot/dts/qcom/Makefile"

echo "=== 3. Configure kernel (defconfig + thor-full.config) ==="
make -C "$SRC" O="$BUILD" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- defconfig
cat "$REPO/output/thor-full.config" >> "$BUILD/.config"
make -C "$SRC" O="$BUILD" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

echo "=== 4. Compile Image and sm8475-xiaomi-thor.dtb (-j$JOBS) ==="
make -C "$SRC" O="$BUILD" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j"$JOBS" \
    Image qcom/sm8475-xiaomi-thor.dtb

IMG="$BUILD/arch/arm64/boot/Image"
RAW_DTB="$BUILD/arch/arm64/boot/dts/qcom/sm8475-xiaomi-thor.dtb"
DRM_DTB="/tmp/thor-drm.dtb"
SIMPLEDRM_DTB="/tmp/thor-simpledrm.dtb"

echo "=== 5. Inject ABL metadata (qcom,msm-id / qcom,board-id / splash_region) ==="
cp "$RAW_DTB" "$DRM_DTB"
fdtput -t u "$DRM_DTB" / qcom,msm-id 531 65536 540 65536 530 65536
fdtput -t u "$DRM_DTB" / qcom,board-id 65544 0
# Rename memory@b8000000 -> splash_region with cont_splash_region label if needed
if fdtget "$DRM_DTB" /reserved-memory/memory@b8000000 reg >/dev/null 2>&1; then
    fdtput -c "$DRM_DTB" /reserved-memory/splash_region
    fdtput -t u "$DRM_DTB" /reserved-memory/splash_region reg 0x0 0xb8000000 0x0 0x2b00000
    fdtput -t s "$DRM_DTB" /reserved-memory/splash_region label cont_splash_region
    fdtput -t x "$DRM_DTB" /reserved-memory/splash_region no-map 0
    fdtput -r "$DRM_DTB" /reserved-memory/memory@b8000000
fi

# SimpleDRM variant: disable both MDSS and DISPCC so ABL continuous splash stays bright
cp "$DRM_DTB" "$SIMPLEDRM_DTB"
fdtput -t s "$SIMPLEDRM_DTB" /soc@0/display-subsystem@ae00000 status disabled
fdtput -t s "$SIMPLEDRM_DTB" /soc@0/clock-controller@af00000 status disabled

echo "=== 6. Pack boot-full.img and vendor_boot images ==="
python3 "$MKBOOTIMG" \
    --header_version 4 \
    --os_version 12.0.0 \
    --os_patch_level 2025-09 \
    --kernel "$IMG" \
    --output "$REPO/output/boot-full.img"

pack_vendor_boot() {
    local dtb="$1"
    local out="$2"
    python3 "$MKBOOTIMG" \
        --header_version 4 \
        --pagesize 4096 \
        --base 0x00000000 \
        --kernel_offset 0x00008000 \
        --ramdisk_offset 0x01000000 \
        --tags_offset 0x00000100 \
        --dtb_offset 0x01f00000 \
        --dtb "$dtb" \
        --vendor_ramdisk "$REPO/output/initramfs-rndis.cpio.gz" \
        --vendor_cmdline "$CMDLINE_COMMON" \
        --vendor_boot "$out"
}

pack_vendor_boot "$SIMPLEDRM_DTB" "$REPO/output/vendor_boot-full-simpledrm.img"
pack_vendor_boot "$DRM_DTB"       "$REPO/output/vendor_boot-full-drm.img"

echo "=== Build complete ==="
sha256sum "$REPO/output/boot-full.img" \
          "$REPO/output/vendor_boot-full-simpledrm.img" \
          "$REPO/output/vendor_boot-full-drm.img"
