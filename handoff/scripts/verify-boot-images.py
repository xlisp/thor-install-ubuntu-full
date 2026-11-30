#!/usr/bin/env python3
"""Read-only check of the generated boot.img / vendor_boot.img.

    verify-boot-images.py BOOT.img VENDOR_BOOT.img CONF [--debug]

Prints the header fields (parsed with the Diting port's bootimg_info.py),
extracts the DTB from vendor_boot.img and checks what ABL and the kernel
need from it. Exits 1 when a check fails.
"""

import importlib.util
import os
import struct
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PARSER = os.path.join(ROOT, "src", "diting-ubuntu", "ubuntu-diting", "scripts", "bootimg_info.py")
FDT_MAGIC = b"\xd0\x0d\xfe\xed"

failures = []


def check(name, got, want):
    ok = got == want
    print(f"{'PASS' if ok else 'FAIL'}: {name}" + ("" if ok else f"  (got {got!r}, want {want!r})"))
    if not ok:
        failures.append(name)


def load_parser():
    spec = importlib.util.spec_from_file_location("bootimg_info", PARSER)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def conf_values(path):
    out = {}
    for line in open(path):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        key, _, val = line.partition("=")
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
            val = val[1:-1]
        out[key.strip()] = val
    return out


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    debug = "--debug" in sys.argv
    if len(args) != 3:
        print(__doc__)
        sys.exit(2)
    boot_path, vboot_path, conf_path = args
    conf = conf_values(conf_path)
    bp = load_parser()

    boot = open(boot_path, "rb").read()
    vboot = open(vboot_path, "rb").read()
    binfo = bp.boot(boot)
    vinfo = bp.vendor_boot(vboot)
    print("# boot.img")
    for k, v in binfo.items():
        print(f"  {k} = {v}")
    print("# vendor_boot.img")
    for k, v in vinfo.items():
        print(f"  {k} = {v}")

    page = vinfo["page_size"]
    check("boot.img magic", boot[:8], b"ANDROID!")
    check("boot.img fits the boot partition", os.path.getsize(boot_path) <= int(conf["BOOT_PARTITION_SIZE"]), True)
    check("vendor_boot.img fits the vendor_boot partition",
          os.path.getsize(vboot_path) <= int(conf["VENDOR_BOOT_PARTITION_SIZE"]), True)
    check("boot header version", binfo["header_version"], int(conf["BOOT_HEADER_VERSION"]))
    check("vendor_boot header version", vinfo["header_version"], int(conf["BOOT_HEADER_VERSION"]))
    check("vendor_boot page size", page, int(conf["BOOT_PAGESIZE"]))
    check("kernel is an uncompressed arm64 Image", binfo["kernel_magic_arm64"], True)
    check("vendor ramdisk present (initramfs)", vinfo["vendor_ramdisk_size"] > 0, True)
    check("exactly one DTB in vendor_boot", vinfo["dtb_count"], 1)

    cmdline = vinfo["vendor_cmdline"]
    for arg in ("console=tty0", "clk_ignore_unused", "pd_ignore_unused", "root=PARTLABEL=userdata"):
        check(f"cmdline has {arg}", arg in cmdline.split(), True)
    check("debug logging in cmdline", "ignore_loglevel" in cmdline.split(), debug)

    align = lambda n: (n + page - 1) // page * page
    off = align(vinfo["header_size"]) + align(vinfo["vendor_ramdisk_size"])
    dtb = vboot[off:off + vinfo["dtb_size"]]
    check("DTB magic", dtb[:4], FDT_MAGIC)
    check("DTB size", struct.unpack(">I", dtb[4:8])[0], vinfo["dtb_size"])

    with tempfile.NamedTemporaryFile(suffix=".dtb", delete=False) as f:
        f.write(dtb)
        name = f.name
    try:
        def get(fmt, node, prop):
            r = subprocess.run(["fdtget", "-t", fmt, name, node, prop], capture_output=True, text=True)
            return r.stdout.strip() if r.returncode == 0 else None

        def nodes(node):
            r = subprocess.run(["fdtget", "-l", name, node], capture_output=True, text=True)
            return r.stdout.split() if r.returncode == 0 else []

        check("DT model", get("s", "/", "model"), "Xiaomi 12S Ultra")
        check("qcom,msm-id (ABL selects the DTB by it)", get("i", "/", "qcom,msm-id"), conf["ABL_MSM_ID"])
        check("qcom,board-id", get("i", "/", "qcom,board-id"), conf["ABL_BOARD_ID"])
        check("splash node renamed for ABL", "splash_region" in nodes("/reserved-memory"), True)
        check("old splash node removed", "memory@b8000000" in nodes("/reserved-memory"), False)
        check("splash label", get("s", "/reserved-memory/splash_region", "label"), "cont_splash_region")
        check("splash region", get("x", "/reserved-memory/splash_region", "reg"), "0 b8000000 0 2b00000")
        check("simple-framebuffer width", get("i", "/chosen/framebuffer@b8000000", "width"), "1440")
        check("simple-framebuffer height", get("i", "/chosen/framebuffer@b8000000", "height"), "3200")
        want = "disabled" if debug else "okay"
        check("msm DRM status (debug image keeps simpledrm)",
              get("s", "/soc@0/display-subsystem@ae00000", "status"), want)
        bt_node = "/soc@0/geniqup@8c0000/serial@894000/bluetooth"
        bt = get("bx", bt_node, "local-bd-address")
        check("bluetooth local-bd-address injected (6 bytes, little-endian)",
              bt is not None and len(bt.split()) == 6, True)
        if bt:
            print(f"      local-bd-address = {bt}")
        check("bluetooth node not disabled", get("s", bt_node, "status") or "okay", "okay")
        for node, what in (("/soc@0/ufshc@1d84000", "UFS host"),
                           ("/soc@0/usb@a600000", "USB controller (dwc3)"),
                           ("/soc@0/geniqup@9c0000/spi@990000", "touchscreen SPI"),
                           ("/soc@0/geniqup@9c0000/spi@990000/touchscreen@0", "touchscreen"),
                           ("/soc@0/geniqup@9c0000/i2c@994000", "eUSB2 repeater I2C"),
                           ("/soc@0/geniqup@8c0000/serial@894000", "Bluetooth UART")):
            check(f"{what} enabled", get("s", node, "status") or "okay", "okay")
        check("USB is a peripheral (gadget)", get("s", "/soc@0/usb@a600000", "dr_mode"), "peripheral")
    finally:
        os.unlink(name)

    print(f"---\n{len(failures)} failed" if failures else "---\nall checks passed")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
