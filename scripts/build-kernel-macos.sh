#!/usr/bin/env bash
# Reproducible macOS incremental kernel + DTB + boot/vendor_boot build script for thor.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
MACBASE="${MACBASE:-/Users/xlisp/PyPro/xiaomi_install_ubuntu}"
SRC="$MACBASE/src/linux-diting"
BUILD="$MACBASE/thor-build"
NDKBIN="$MACBASE/downloads/android-ndk-r30/toolchains/llvm/prebuilt/darwin-x86_64/bin"
NDKINC="$MACBASE/downloads/hostinc"
MKBOOTIMG="$MACBASE/downloads/mkbootimg.py"
JOBS="${JOBS:-$(( $(sysctl -n hw.ncpu) + 1 ))}"

export PATH="$MACBASE/downloads/hostbin:$NDKBIN:/usr/local/opt/make/libexec/gnubin:/usr/local/bin:$PATH"
export LC_ALL=C

CMDLINE_SIMPLEDRM="console=tty0 earlycon clk_ignore_unused pd_ignore_unused regulator_ignore_unused consoleblank=0 log_buf_len=4M root=PARTLABEL=userdata rw rootwait thor.autoreturn=60 fw_devlink.sync_state=strict"
CMDLINE_DRM="console=tty0 earlycon log_buf_len=4M root=PARTLABEL=userdata rw rootwait thor.autoreturn=60 fw_devlink.sync_state=timeout"

echo "=== 1. Sync thor DTS, drivers, and patches into $SRC ==="
cp "$REPO/output/sm8475-xiaomi-thor.dts" "$SRC/arch/arm64/boot/dts/qcom/sm8475-xiaomi-thor.dts"
cp "$REPO/output/panel-xiaomi-l1-38-0c-0a.c" "$SRC/drivers/gpu/drm/panel/panel-xiaomi-l1-38-0c-0a.c"
cp "$REPO/output/imx989.c" "$SRC/drivers/media/i2c/imx989.c"
cp "$REPO/output/imx586.c" "$SRC/drivers/media/i2c/imx586.c"
cp "$REPO/output/ov32c.c" "$SRC/drivers/media/i2c/ov32c.c"
cp "$REPO/output/aw8697.c" "$SRC/drivers/input/misc/aw8697.c"
[ -f "$REPO/output/patches/dsi_host.c" ] && cp "$REPO/output/patches/dsi_host.c" "$SRC/drivers/gpu/drm/msm/dsi/dsi_host.c"
[ -f "$REPO/output/patches/dsi_phy_7nm.c" ] && cp "$REPO/output/patches/dsi_phy_7nm.c" "$SRC/drivers/gpu/drm/msm/dsi/phy/dsi_phy_7nm.c"

if ! grep -q '"xiaomi,thor"' "$SRC/sound/soc/qcom/sc8280xp.c"; then
    patch -d "$SRC" -p1 < "$REPO/output/patches/sc8280xp-thor-dual-mic.patch"
fi
if ! grep -q "config VIDEO_IMX586" "$SRC/drivers/media/i2c/Kconfig"; then
    git -C "$SRC" checkout -- drivers/media/i2c/Kconfig drivers/media/i2c/Makefile 2>/dev/null || true
    patch -d "$SRC" -p1 < "$REPO/output/patches/imx989-kconfig-makefile.patch"
fi
if ! grep -q 'lane_regs_sm8450_cphy_6840' "$SRC/drivers/media/platform/qcom/camss/camss-csiphy-3ph-1-0.c"; then
    patch -d "$SRC" -p1 < "$REPO/output/patches/camss-sm8450-cphy-3gsps.patch"
fi
if ! grep -q 'if (!client->irq)' "$SRC/drivers/mfd/qcom-pm8008.c"; then
    patch -d "$SRC" -p1 < "$REPO/output/patches/pm8008-noirq-and-dropout.patch"
fi
if ! grep -q 'asahi-kasei,ak7316' "$SRC/drivers/media/i2c/ak7375.c"; then
    patch -d "$SRC" -p1 < "$REPO/output/patches/ak7375-add-ak7316.patch"
fi
if ! grep -q '"xiaomi,thor"' "$SRC/drivers/power/supply/qcom_battmgr.c"; then
    patch -d "$SRC" -p1 < "$REPO/output/patches/qcom-battmgr-thor.patch"
fi
if ! grep -q "config INPUT_AW8697" "$SRC/drivers/input/misc/Kconfig"; then
    git -C "$SRC" checkout -- drivers/input/misc/Kconfig drivers/input/misc/Makefile 2>/dev/null || true
    patch -d "$SRC" -p1 < "$REPO/output/patches/aw8697-kconfig-makefile.patch"
fi
grep -q "sm8475-xiaomi-thor.dtb" "$SRC/arch/arm64/boot/dts/qcom/Makefile" || \
    echo 'dtb-$(CONFIG_ARCH_QCOM) += sm8475-xiaomi-thor.dtb' >> "$SRC/arch/arm64/boot/dts/qcom/Makefile"

KMAKE="make -C $SRC O=$BUILD ARCH=arm64 LLVM=1 LLVM_IAS=1 HOSTCC=/usr/bin/clang HOSTCXX=/usr/bin/clang++ HOSTCFLAGS=-I$NDKINC -j$JOBS"

echo "=== 2. Configure kernel (defconfig + thor-full.config) ==="
$KMAKE defconfig
cat "$REPO/output/thor-full.config" >> "$BUILD/.config"
$KMAKE olddefconfig

echo "=== 3. Verify critical camera/system configs ==="
for sym in CONFIG_MFD_QCOM_PM8008=y CONFIG_REGULATOR_QCOM_PM8008=y CONFIG_I2C_QCOM_CCI=y \
           CONFIG_VIDEO_QCOM_CAMSS=y CONFIG_VIDEO_IMX989=y CONFIG_VIDEO_AK7375=y \
           CONFIG_EEPROM_AT24=y CONFIG_UDMABUF=y CONFIG_DMABUF_HEAPS_SYSTEM=y \
           CONFIG_DRM_MSM=y CONFIG_QCOM_IPA=y CONFIG_SND_SOC_SC8280XP=y \
           CONFIG_INPUT_FF_MEMLESS=y CONFIG_INPUT_AW8697=y \
           CONFIG_RTC_DRV_PM8XXX=y CONFIG_QCOM_STATS=y CONFIG_CRYPTO_DEV_QCE=y; do
    if ! grep -qxF "$sym" "$BUILD/.config"; then
        echo "ERROR: $sym was LOST after olddefconfig!"
        grep "${sym%%=*}" "$BUILD/.config" || true
        exit 1
    fi
done
echo "All critical configs verified =y!"

echo "=== 4. Compile Image and sm8475-xiaomi-thor.dtb (-j$JOBS) ==="
$KMAKE Image qcom/sm8475-xiaomi-thor.dtb

IMG="$BUILD/arch/arm64/boot/Image"
RAW_DTB="$BUILD/arch/arm64/boot/dts/qcom/sm8475-xiaomi-thor.dtb"
DRM_DTB="/tmp/thor-drm.dtb"
SIMPLEDRM_DTB="/tmp/thor-simpledrm.dtb"

echo "=== 5. Inject ABL metadata (qcom,msm-id / qcom,board-id / splash_region) ==="
cp "$RAW_DTB" "$DRM_DTB"
fdtput -t u "$DRM_DTB" / qcom,msm-id 531 65536 540 65536 530 65536
fdtput -t u "$DRM_DTB" / qcom,board-id 65544 0
if fdtget "$DRM_DTB" /reserved-memory/memory@b8000000 reg >/dev/null 2>&1; then
    fdtput -c "$DRM_DTB" /reserved-memory/splash_region
    fdtput -t u "$DRM_DTB" /reserved-memory/splash_region reg 0x0 0xb8000000 0x0 0x2b00000
    fdtput -t s "$DRM_DTB" /reserved-memory/splash_region label cont_splash_region
    fdtput -t x "$DRM_DTB" /reserved-memory/splash_region no-map 0
    fdtput -r "$DRM_DTB" /reserved-memory/memory@b8000000
fi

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
    local cmdline="$3"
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
        --vendor_cmdline "$cmdline" \
        --vendor_boot "$out"
}

pack_vendor_boot "$SIMPLEDRM_DTB" "$REPO/output/vendor_boot-full-simpledrm.img" "$CMDLINE_SIMPLEDRM"
pack_vendor_boot "$DRM_DTB"       "$REPO/output/vendor_boot-full-drm.img"       "$CMDLINE_DRM"

echo "=== Build complete ==="
shasum -a 256 "$REPO/output/boot-full.img" \
              "$REPO/output/vendor_boot-full-simpledrm.img" \
              "$REPO/output/vendor_boot-full-drm.img"
