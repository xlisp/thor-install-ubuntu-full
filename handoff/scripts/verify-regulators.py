#!/usr/bin/env python3
"""Check every RPMH regulator constraint of a DTB against the kernel's tables.

    verify-regulators.py DTB [KERNEL_TREE]

The regulator core refuses to register a regulator when no selectable
voltage lies inside [regulator-min-microvolt, regulator-max-microvolt]
("unsupportable voltage constraints"). For qcom-rpmh-regulators that failure
aborts the probe of the whole PMIC regulator device, so every other rail of
that PMIC disappears as well and their consumers defer forever (-EPROBE_DEFER):
that is how one fixed 3.3 V constraint on pm8350c ldo9 kept USB and UFS down.

Selectable voltages come from drivers/regulator/qcom-rpmh-regulator.c of the
kernel tree that built the DTB (linear ranges per hardware type, per-PMIC
tables). Exits 1 when a regulator of the DTB has no selectable voltage.
"""

import os
import re
import subprocess
import sys

TABLES = {
    "qcom,pm8350-rpmh-regulators": "pm8350_vreg_data",
    "qcom,pm8350c-rpmh-regulators": "pm8350c_vreg_data",
    "qcom,pm8450-rpmh-regulators": "pm8450_vreg_data",
    "qcom,pmr735a-rpmh-regulators": "pmr735a_vreg_data",
}


def parse_driver(path):
    src = open(path).read()
    hw = {}
    for m in re.finditer(r"struct rpmh_vreg_hw_data (\w+) = \{(.*?)\n\};", src, re.S):
        name, body = m.group(1), m.group(2)
        ranges = [(int(a), int(b), int(c), int(d)) for a, b, c, d in
                  re.findall(r"REGULATOR_LINEAR_RANGE\((\d+),\s*(\d+),\s*(\d+),\s*(\d+)\)", body)]
        if ranges:
            hw[name] = ranges
    tables = {}
    for m in re.finditer(r"struct rpmh_vreg_init_data (\w+)\[\] = \{(.*?)\n\};", src, re.S):
        entries = re.findall(r'RPMH_VREG\("(\w+)",\s*\w+,\s*\d+,\s*&(\w+)', m.group(2))
        if entries:
            tables[m.group(1)] = entries
    if not hw or not tables:
        raise SystemExit("verify-regulators: could not parse the rpmh regulator driver")
    return hw, tables


def voltages(hw, hw_name):
    out = []
    for vmin, smin, smax, step in hw[hw_name]:
        out.extend(vmin + step * (s - smin) for s in range(smin, smax + 1))
    return out


def fdt(dtb, fmt, node, prop):
    args = ["fdtget", "-l", dtb, node] if prop is None else \
        ["fdtget", "-t", fmt, dtb, node, prop]
    r = subprocess.run(args, capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    here = os.path.dirname(os.path.abspath(__file__))
    dtb = sys.argv[1]
    tree = sys.argv[2] if len(sys.argv) > 2 else os.path.join(here, "..", "src", "linux-diting")
    hw, tables = parse_driver(os.path.join(tree, "drivers/regulator/qcom-rpmh-regulator.c"))

    total = bad = 0
    for rsc in (fdt(dtb, None, "/soc@0", None) or "").split():
        if not rsc.startswith("rsc@"):
            continue
        for reg in (fdt(dtb, None, f"/soc@0/{rsc}", None) or "").split():
            node = f"/soc@0/{rsc}/{reg}"
            compat = fdt(dtb, "s", node, "compatible") or ""
            if compat not in TABLES or TABLES[compat] not in tables:
                continue
            entries = dict(tables[TABLES[compat]])
            for child in (fdt(dtb, None, node, None) or "").split():
                cpath = f"{node}/{child}"
                name = fdt(dtb, "s", cpath, "regulator-name")
                lo_s, hi_s = fdt(dtb, "i", cpath, "regulator-min-microvolt"), fdt(dtb, "i", cpath, "regulator-max-microvolt")
                if not name or lo_s is None or hi_s is None:
                    if name:
                        print(f"INFO: {name}: no voltage constraints (switch type), not checked")
                    continue
                total += 1
                lo, hi = int(lo_s), int(hi_s)
                if child not in entries:
                    print(f"FAIL: {name}: {child} is not a regulator of {compat}")
                    bad += 1
                    continue
                inside = [v for v in voltages(hw, entries[child]) if lo <= v <= hi]
                ok = bool(inside)
                info = inside[0] if len(inside) == 1 else (f"{inside[0]}..{inside[-1]} ({len(inside)})" if inside else "NONE")
                print(f"{'PASS' if ok else 'FAIL'}: {name:16s} {'fixed ' if lo == hi else 'range'} [{lo}, {hi}] "
                      f"{entries[child] + ':':20s} selectable: {info}")
                bad += not ok
    print(f"---\n{total} RPMH regulators checked, {bad} unsupportable")
    sys.exit(1 if bad or not total else 0)


if __name__ == "__main__":
    main()
