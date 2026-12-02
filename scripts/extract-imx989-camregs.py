#!/usr/bin/env python3
"""Extract Xiaomi 12S Ultra (thor) IMX989 register tables from Android vendor CamX
sensormodule binary into a CAMREGS1/2 firmware file for the mainline imx989 driver.

Usage:
  extract-imx989-camregs.py com.qti.sensormodule.thor_semco_imx989_wide.bin imx989-wide.camregs
"""
import struct
import sys


class ChromatixModule:
    def __init__(self, path):
        with open(path, 'rb') as f:
            self.d = f.read()
        tbl_off, tbl_size, _, self.data_off, _ = struct.unpack_from('<5I', self.d, 0xac)
        self.list = []
        for k in range(tbl_size // 56):
            o = tbl_off + 56 * k
            nid, = struct.unpack_from('<I', self.d, o)
            name = self.d[o + 4:o + 36].split(b'\0')[0].decode(errors='replace')
            kind = struct.unpack_from('<3i', self.d, o + 36)
            off, size = struct.unpack_from('<2I', self.d, o + 48)
            self.list.append((nid, name, kind, off, size))
        self.by_id = {n[0]: n for n in self.list}

    def values(self, nid, count):
        _, _, _, off, size = self.by_id[nid]
        n = min(count, size // 4)
        return list(struct.unpack_from(f'<{n}I', self.d, self.data_off + off))

    def decode(self, off, size):
        regs = []
        for e in range(size // 40):
            w = struct.unpack_from('<10I', self.d, self.data_off + off + 40 * e)
            n_slave, slave_node, addr, n_data, data_node, at, dt, op, n_delay, delay_node = w
            sv = self.values(slave_node, 1) if n_slave else []
            data = self.values(data_node, n_data) if n_data else []
            dv = self.values(delay_node, 1) if n_delay else []
            regs.append((sv[0] if sv else None, addr, data, at, dt, op, dv[0] if dv else 0))
        return regs


def append_regs(m, nid, entries):
    _, _, _, off, size = m.by_id[nid]
    for slave, addr, data, at, dt, op, delay in m.decode(off, size):
        if op not in (0, 2) or at != 2 or dt not in (1, 2) or slave is not None:
            raise ValueError(f'unsupported write at 0x{addr:04x} (op={op} at={at} dt={dt})')
        if len(data) > 1:
            raw = b''.join(v.to_bytes(dt, 'big') for v in data)
            entries.append((addr, raw, 0, delay))
        else:
            entries.append((addr, data[0], dt, delay))


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    m = ChromatixModule(sys.argv[1])
    tables = []

    # Find initSettings node (contains 2 silicon version entries: 0x0 and 0x10)
    init_nids = [nid for nid, name, _, _, size in m.list if name == 'initSettings' and size]
    if not init_nids:
        sys.exit('initSettings not found')
    _, _, _, ioff, isize = m.by_id[init_nids[0]]
    iraw = m.d[m.data_off + ioff : m.data_off + ioff + isize]
    for idx in range(isize // 28):
        _, cnt, reg_nid = struct.unpack_from('<3I', iraw, idx * 28)
        if cnt:
            entries = []
            append_regs(m, reg_nid, entries)
            tables.append((f'init{idx}', entries))

    # Find resolutionData node
    res_nids = [nid for nid, name, _, _, size in m.list if name == 'resolutionData' and size]
    if not res_nids:
        sys.exit('resolutionData not found')
    _, _, _, roff, rsize = m.by_id[res_nids[0]]
    rraw = m.d[m.data_off + roff : m.data_off + roff + rsize]
    stride = 268
    for idx in range(rsize // stride):
        vals = struct.unpack_from('<67I', rraw, idx * stride)
        reg_nid = vals[29]
        add_cnt, add_nid = vals[30], vals[31]
        entries = []
        append_regs(m, reg_nid, entries)
        if add_cnt and add_nid in m.by_id:
            _, aname, _, aoff, asize = m.by_id[add_nid]
            if aname == 'additionalSettings' and asize >= 8:
                acnt, arid = struct.unpack_from('<2I', m.d, m.data_off + aoff)
                if acnt and arid in m.by_id:
                    append_regs(m, arid, entries)
        tables.append((f'mode{idx}', entries))

    bursts = any(w == 0 for _, entries in tables for _, _, w, _ in entries)
    blob = bytearray((b'CAMREGS2' if bursts else b'CAMREGS1') + struct.pack('<I', len(tables)))
    for label, entries in tables:
        blob += label.encode().ljust(16, b'\0') + struct.pack('<I', len(entries))
        for addr, value, width, delay in entries:
            if width == 0:
                blob += struct.pack('<HHBBH', addr, len(value), 0, 0, delay)
                blob += value + b'\0' * (-len(value) % 4)
            else:
                blob += struct.pack('<HHBBH', addr, value, width, 0, delay)

    with open(sys.argv[2], 'wb') as f:
        f.write(blob)
    print(f'Wrote {sys.argv[2]} ({len(blob)} bytes, {len(tables)} tables)')


if __name__ == '__main__':
    main()
