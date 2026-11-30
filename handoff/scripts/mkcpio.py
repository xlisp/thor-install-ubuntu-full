#!/usr/bin/env python3
"""Create a gzip'ed newc cpio archive (initramfs) from a directory.

Every entry is stored as uid 0 / gid 0 with a fixed mode, so the archive
does not depend on who builds it (the macOS build host cannot chown to
root). /dev/console and /dev/null are always added: device nodes cannot be
created on the build host.

    mkcpio.py DIR OUT.cpio.gz
"""

import gzip
import os
import stat
import sys


def pad(n):
    return b"\0" * ((-n) % 4)


def entry(ino, name, mode, data=b"", rmaj=0, rmin=0):
    name_b = name.encode() + b"\0"
    # c_ino, c_mode, c_uid, c_gid, c_nlink, c_mtime, c_filesize,
    # c_devmajor, c_devminor, c_rdevmajor, c_rdevminor, c_namesize, c_check
    fields = (ino, mode, 0, 0, 1, 0, len(data), 0, 0, rmaj, rmin, len(name_b), 0)
    out = b"070701" + "".join("%08x" % f for f in fields).encode("ascii") + name_b
    out += pad(len(out))
    return out + data + pad(len(data))


def add(path, arcname, out, state):
    st = os.lstat(path)
    if stat.S_ISLNK(st.st_mode):
        mode, data = 0o120777, os.readlink(path).encode()
    elif stat.S_ISDIR(st.st_mode):
        mode, data = 0o40755, b""
    elif stat.S_ISREG(st.st_mode):
        mode = 0o100755 if st.st_mode & 0o111 else 0o100644
        with open(path, "rb") as f:
            data = f.read()
    else:
        raise SystemExit(f"mkcpio: unsupported file type: {path}")
    state["ino"] += 1
    out.append(entry(state["ino"], arcname, mode, data))
    if stat.S_ISDIR(st.st_mode):
        for n in sorted(os.listdir(path)):
            add(os.path.join(path, n), arcname + "/" + n, out, state)


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    root, dest = sys.argv[1], sys.argv[2]
    if not os.path.isdir(os.path.join(root, "dev")):
        raise SystemExit("mkcpio: the initramfs needs a dev/ directory")
    out = []
    state = {"ino": 100}
    for n in sorted(os.listdir(root)):
        add(os.path.join(root, n), n, out, state)
    state["ino"] += 1
    out.append(entry(state["ino"], "dev/console", 0o020600, rmaj=5, rmin=1))
    state["ino"] += 1
    out.append(entry(state["ino"], "dev/null", 0o020666, rmaj=1, rmin=3))
    state["ino"] += 1
    out.append(entry(state["ino"], "TRAILER!!!", 0))
    with open(dest, "wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", compresslevel=9, mtime=0) as gz:
            for e in out:
                gz.write(e)
    print(f"mkcpio: {state['ino'] - 100} entries -> {dest} "
          f"({os.path.getsize(dest)} bytes)")


if __name__ == "__main__":
    main()
