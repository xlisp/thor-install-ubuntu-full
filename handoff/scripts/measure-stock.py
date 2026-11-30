#!/usr/bin/env python3
"""Compare the phone's stock boot images with thor-port/bootimg.conf.

    measure-stock.py CONF STOCK_DIR

STOCK_DIR holds boot_a.img / vendor_boot_a.img read from the phone
(`fastboot fetch`, read-only; flash-thor.sh keeps them in backup/stock-a/).
Checks that what our images copy from the stock layout really is the same:
header version, page size and the kernel / ramdisk / tags load addresses.
The DTB load address and the OS version are reported only (informational
for header v4, ABL picks the addresses itself).

Exits 1 on a mismatch. Exits 0 with a notice when there is nothing to
measure (no stock images: `fastboot fetch` not supported).
"""

import importlib.util
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PARSER = os.path.join(ROOT, "src", "diting-ubuntu", "ubuntu-diting", "scripts", "bootimg_info.py")


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    conf_path, stock = sys.argv[1], sys.argv[2]
    conf = {}
    for line in open(conf_path):
        line = line.strip()
        if line and not line.startswith("#"):
            key, _, val = line.partition("=")
            conf[key.strip()] = val.strip().strip("\"'")
    boot_path = os.path.join(stock, "boot_a.img")
    vboot_path = os.path.join(stock, "vendor_boot_a.img")
    if not (os.path.getsize(boot_path) if os.path.exists(boot_path) else 0) or \
            not (os.path.getsize(vboot_path) if os.path.exists(vboot_path) else 0):
        print("measure-stock: no stock images to measure; the layout rests on "
              "the sources listed in bootimg.conf")
        return

    spec = importlib.util.spec_from_file_location("bootimg_info", PARSER)
    bp = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(bp)
    b = bp.boot(open(boot_path, "rb").read())
    v = bp.vendor_boot(open(vboot_path, "rb").read())
    print(f"stock boot_a      : {b}")
    print(f"stock vendor_boot_a: {v}")

    base = int(conf["VENDOR_BOOT_BASE"], 0)
    want = {
        "header_version": int(conf["BOOT_HEADER_VERSION"]),
        "page_size": int(conf["BOOT_PAGESIZE"]),
        "kernel_addr": base + int(conf["VENDOR_BOOT_KERNEL_OFFSET"], 0),
        "ramdisk_addr": base + int(conf["VENDOR_BOOT_RAMDISK_OFFSET"], 0),
        "tags_addr": base + int(conf["VENDOR_BOOT_TAGS_OFFSET"], 0),
    }
    bad = []
    for key, value in want.items():
        got = v[key]
        ok = int(got, 16) == value if isinstance(got, str) else got == value
        print(f"{'same' if ok else 'DIFF'}: {key}: stock {got}, ours {value:#x}" if isinstance(got, str)
              else f"{'same' if ok else 'DIFF'}: {key}: stock {got}, ours {value}")
        if not ok:
            bad.append(key)
    if b["header_version"] != int(conf["BOOT_HEADER_VERSION"]):
        bad.append("boot header_version")
    print(f"info: stock os_version {b['os_version']} / patch {b['os_patch_level']} "
          f"(ours {conf['BOOT_OS_VERSION']} / {conf['BOOT_OS_PATCH_LEVEL']}); "
          f"stock dtb_addr {v['dtb_addr']} (ours {base + int(conf['VENDOR_BOOT_DTB_OFFSET'], 0):#x})")
    if bad:
        print(f"measure-stock: MISMATCH in {bad}: fix thor-port/bootimg.conf and rebuild")
        sys.exit(1)
    print("measure-stock: the stock layout matches the generated images")


if __name__ == "__main__":
    main()
