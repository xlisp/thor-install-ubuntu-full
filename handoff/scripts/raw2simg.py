#!/usr/bin/env python3
"""Raw disk image -> Android sparse image, with self-verification.

Standalone img2simg / simg2img replacement for hosts without the Android
SDK (macOS). `fastboot flash userdata` cannot take a raw image larger than
the phone's download buffer, so the rootfs has to be sparse: non-zero data
as RAW chunks, zero regions as DONT_CARE (not sent, not written).

    raw2simg.py convert RAW.img SPARSE.img [--raw-chunk-mb N]
    raw2simg.py verify  SPARSE.img RAW.img

Format (AOSP system/core/libsparse, sparse_format.h / output_file.cpp,
minor version 0 -- the only version there is), little-endian:

  file header (28 bytes)
    magic 0xed26ff3a u32 | major u16 (1) | minor u16 (0) |
    file_hdr_sz u16 (28) | chunk_hdr_sz u16 (12) | blk_sz u32 |
    total_blks u32 | total_chunks u32 | image_checksum u32 (0)
  chunk header (12 bytes)
    chunk_type u16 | reserved u16 | chunk_sz u32 | total_sz u32
    chunk_sz: in blocks of the output image
    total_sz: in BYTES of the sparse file, header and data included;
    chunks follow each other without padding:
      RAW       total_sz = 12 + chunk_sz * blk_sz   (data padded to blocks)
      FILL      total_sz = 16                       (4 bytes fill value)
      DONT_CARE total_sz = 12

History: the first version of this converter packed both headers with the
wrong field order (blk_sz=3145728, total_chunks=4096, chunk_sz=0). fastboot
and the phone both reported OKAY and nothing was written, so the first
Ubuntu boot had no root filesystem at all. `verify` decodes the sparse
image again and compares it with the raw image chunk by chunk; AOSP's own
simg_dump.py can be used as an independent structural check.
"""

import hashlib
import os
import struct
import sys

MAGIC = 0xED26FF3A
RAW = 0xCAC1
FILL = 0xCAC2
DONT_CARE = 0xCAC3
CRC32 = 0xCAC4
BLK = 4096
HDR = 12

FILE_HDR = struct.Struct("<IHHHHIIII")  # magic, major, minor, fh_sz, ch_sz, blk, tblks, tchunks, crc
CHUNK_HDR = struct.Struct("<HHII")  # type, reserved, chunk_sz (blocks), total_sz (bytes)


def file_header(total_blks, total_chunks):
    return FILE_HDR.pack(MAGIC, 1, 0, FILE_HDR.size, CHUNK_HDR.size,
                         BLK, total_blks, total_chunks, 0)


def die(msg):
    sys.exit(f"raw2simg: {msg}")


def find_data_runs(raw_path, scan):
    """(offset, length) of the non-zero runs; offsets are block aligned."""
    pieces = []
    with open(raw_path, "rb") as f:
        pos = 0
        start = None
        while True:
            data = f.read(scan)
            if not data:
                break
            if data.count(0) == len(data):
                if start is not None:
                    pieces.append((start, pos - start))
                    start = None
            elif start is None:
                start = pos
            pos += len(data)
        if start is not None:
            pieces.append((start, pos - start))
    return pieces


def convert(raw_path, out_path, raw_chunk):
    size = os.path.getsize(raw_path)
    total_blks = (size + BLK - 1) // BLK
    pieces = find_data_runs(raw_path, 8 << 20)

    out_chunks = []  # (kind, offset, length, blocks)
    next_blk = 0
    for off, ln in pieces:
        first_blk = off // BLK
        if first_blk > next_blk:
            out_chunks.append((DONT_CARE, 0, 0, first_blk - next_blk))
        o = off
        while o < off + ln:
            n = min(off + ln - o, raw_chunk)
            out_chunks.append((RAW, o, n, (n + BLK - 1) // BLK))
            o += n
        next_blk = (off + ln + BLK - 1) // BLK
    if next_blk < total_blks:
        out_chunks.append((DONT_CARE, 0, 0, total_blks - next_blk))

    sent = sum(n for kind, _, n, _ in out_chunks if kind == RAW)
    with open(raw_path, "rb") as f, open(out_path, "wb") as out:
        out.write(file_header(total_blks, len(out_chunks)))
        for kind, off, n, nblks in out_chunks:
            if kind != RAW:
                out.write(CHUNK_HDR.pack(kind, 0, nblks, HDR))
                continue
            payload = nblks * BLK
            out.write(CHUNK_HDR.pack(RAW, 0, nblks, HDR + payload))
            f.seek(off)
            left = n
            while left:
                b = f.read(min(left, 8 << 20))
                if not b:
                    die(f"short read from {raw_path} at {off}")
                out.write(b)
                left -= len(b)
            if payload > n:
                out.write(b"\0" * (payload - n))

    print(f"raw image : {size} bytes, {total_blks} blocks of {BLK}")
    print(f"sparse    : {len(out_chunks)} chunks, {os.path.getsize(out_path)} bytes "
          f"({sent} bytes of data to transfer)")


def verify(sparse_path, raw_path):
    """Decode the sparse image and compare it with the raw image."""
    names = {RAW: "RAW", FILL: "FILL", DONT_CARE: "DONT_CARE", CRC32: "CRC32"}
    stats = {}
    h_sparse = hashlib.sha256()
    h_raw = hashlib.sha256()
    with open(sparse_path, "rb") as s, open(raw_path, "rb") as r:
        magic, major, minor, fh_sz, ch_sz, blk, tblks, tchunks, _ = FILE_HDR.unpack(
            s.read(FILE_HDR.size))
        if (magic, major, minor, fh_sz, ch_sz, blk) != (MAGIC, 1, 0, 28, HDR, BLK):
            die(f"{sparse_path} is not a valid sparse image header: "
                f"magic={magic:#x} major={major} minor={minor} fh_sz={fh_sz} "
                f"ch_sz={ch_sz} blk={blk}")
        logical = 0
        count = 0
        while True:
            b = s.read(CHUNK_HDR.size)
            if len(b) < CHUNK_HDR.size:
                break
            kind, _, csz, tsz = CHUNK_HDR.unpack(b)
            stats[kind] = stats.get(kind, 0) + 1
            nbytes = csz * blk
            r.seek(logical)
            rdata = r.read(nbytes)
            if len(rdata) > nbytes:
                die(f"raw image is longer than the sparse image at offset {logical}")
            # a raw size that is not a multiple of the block size is zero padded
            rdata = rdata.ljust(nbytes, b"\0")
            if kind == RAW:
                data = s.read(tsz - HDR)
                if tsz != HDR + nbytes:
                    die(f"RAW chunk {count}: total_sz {tsz} != 12 + {nbytes}")
                if data != rdata:
                    die(f"RAW chunk {count} differs from the raw image at offset {logical}")
            elif kind == FILL:
                if tsz != HDR + 4 or nbytes % 4:
                    die(f"FILL chunk {count}: malformed")
                fill = s.read(4) * (nbytes // 4)
                if fill != rdata:
                    die(f"FILL chunk {count} differs from the raw image at offset {logical}")
            elif kind == DONT_CARE:
                if tsz != HDR:
                    die(f"DONT_CARE chunk {count}: total_sz {tsz} != 12")
                # ours stand for zero regions: must be zero in the raw image too
                if rdata.count(0) != len(rdata):
                    die(f"DONT_CARE chunk {count} hides non-zero data at offset {logical}")
            elif kind == CRC32:
                if tsz != HDR + 4:
                    die(f"CRC32 chunk {count}: malformed")
                s.read(4)
                logical += nbytes
                count += 1
                continue
            else:
                die(f"unknown chunk type {kind:#x} at chunk {count}")
            h_sparse.update(rdata)
            h_raw.update(rdata)
            logical += nbytes
            count += 1
        rest = s.read()
        if rest.count(0) != len(rest) or len(rest) >= BLK:
            die("unexpected data after the last chunk")
        if r.read(1):
            die("the raw image has data beyond the sparse image")
    if logical != tblks * blk:
        die(f"block count mismatch: chunks cover {logical // blk}, header says {tblks}")
    if count != tchunks:
        die(f"chunk count mismatch: {count} read, header says {tchunks}")
    summary = ", ".join(f"{names[k]}={v}" for k, v in sorted(stats.items()))
    print(f"chunks    : {summary or 'none'} ({count})")
    print(f"sparse sha256: {h_sparse.hexdigest()}")
    print(f"raw    sha256: {h_raw.hexdigest()}")
    if h_sparse.digest() != h_raw.digest():
        die("VERIFY FAILED: the sparse image does not reproduce the raw image")
    print(f"VERIFY OK: {sparse_path} reproduces {raw_path} ({logical} bytes)")


def main():
    if len(sys.argv) < 4 or sys.argv[1] not in ("convert", "verify"):
        print(__doc__)
        sys.exit(2)
    cmd, a, b = sys.argv[1], sys.argv[2], sys.argv[3]
    if cmd == "convert":
        raw_chunk = 64 << 20
        if "--raw-chunk-mb" in sys.argv:
            raw_chunk = int(sys.argv[sys.argv.index("--raw-chunk-mb") + 1]) << 20
        convert(a, b, raw_chunk)
    else:
        verify(a, b)


if __name__ == "__main__":
    main()
