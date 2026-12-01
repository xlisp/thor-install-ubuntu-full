#!/usr/bin/env python3
"""Reliable command runner and file transfer over /dev/cu.usbmodemthor013."""
import base64
import os
import re
import select
import sys
import termios
import time

DEV = "/dev/cu.usbmodemthor013"
OSC_RE = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
CSI_RE = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]")

def open_serial():
    fd = os.open(DEV, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    attrs = termios.tcgetattr(fd)
    attrs[0] = 0
    attrs[1] = 0
    attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[3] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    return fd

def write_chunked(fd, data: bytes, chunk=120, delay=0.01):
    for i in range(0, len(data), chunk):
        os.write(fd, data[i:i+chunk])
        time.sleep(delay)

def drain(fd, wait=0.15):
    while select.select([fd], [], [], wait)[0]:
        os.read(fd, 8192)

def run_cmd(cmd: str, timeout=30.0):
    fd = open_serial()
    try:
        os.write(fd, b"stty -echo\n")
        drain(fd, 0.2)
        b64 = base64.b64encode(cmd.encode()).decode()
        uid = int(time.time()*1000) % 1000000
        start_tag = f"__START_{uid}__"
        end_tag = f"__END_{uid}__"
        line = f"printf '\\n%s\\n' {start_tag}; echo {b64} | base64 -d | bash 2>&1; printf '\\n%s:%s\\n' {end_tag} $?\n"
        write_chunked(fd, line.encode())
        buf = b""
        t0 = time.time()
        marker = (end_tag + ":").encode()
        while time.time() - t0 < timeout:
            if select.select([fd], [], [], 0.2)[0]:
                chunk = os.read(fd, 32768)
                buf += chunk
                if marker in buf:
                    idx = buf.find(marker)
                    if b"\n" in buf[idx:]:
                        break
        text = buf.decode("utf-8", errors="replace")
        text = OSC_RE.sub("", text)
        text = CSI_RE.sub("", text)
        text = text.replace("\r\n", "\n").replace("\r", "\n")
        lines = text.splitlines()
        out = []
        started = False
        rc = 0
        for l in lines:
            if not started:
                if l.strip() == start_tag:
                    started = True
                continue
            if l.startswith(end_tag + ":"):
                try:
                    rc = int(l.split(":", 1)[1].strip())
                except ValueError:
                    pass
                break
            out.append(l)
        return rc, "\n".join(out)
    finally:
        os.close(fd)

def push_file(local_path: str, remote_path: str, mode: str = ""):
    data = open(local_path, "rb").read()
    b64 = base64.b64encode(data).decode()
    parent = os.path.dirname(remote_path)
    rc, out = run_cmd(f"mkdir -p '{parent}' && : > '{remote_path}.b64'")
    if rc != 0:
        raise RuntimeError(f"mkdir failed: {out}")
    step = 2000
    for i in range(0, len(b64), step):
        part = b64[i:i+step]
        rc, out = run_cmd(f"printf '%s' '{part}' >> '{remote_path}.b64'", timeout=15)
        if rc != 0:
            raise RuntimeError(f"push chunk failed: {out}")
    cmd = f"base64 -d '{remote_path}.b64' > '{remote_path}' && rm -f '{remote_path}.b64'"
    if mode:
        cmd += f" && chmod {mode} '{remote_path}'"
    rc, out = run_cmd(cmd, timeout=15)
    if rc != 0:
        raise RuntimeError(f"decode failed: {out}")
    return rc

if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: thor_serial.py run [--timeout=N] <cmd> | push <local> <remote> [mode]")
        sys.exit(1)
    if sys.argv[1] == "run":
        timeout = 30.0
        args = sys.argv[2:]
        if args and args[0].startswith("--timeout="):
            timeout = float(args.pop(0).split("=", 1)[1])
        cmd = " ".join(args)
        rc, out = run_cmd(cmd, timeout=timeout)
        print(out)
        sys.exit(rc)
    elif sys.argv[1] == "push":
        push_file(sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) > 4 else "")
        print(f"Pushed {sys.argv[2]} -> {sys.argv[3]}")
