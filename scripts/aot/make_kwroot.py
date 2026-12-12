#!/usr/bin/env python3
"""
Build reproducible ext4 `kwroot` (distro rootfs) and `kwdata` (persistent overlay
upperdir) disk images for Pure MoonBit `moon-linux` (`unkernel-up.wasm`).

Usage:
  python3 scripts/aot/make_kwroot.py <initrd.bin> <out_dir> [--root-mb 4] [--data-mb 4]

Produces:
  - <out_dir>/disk.img  (ext4, LABEL=kwroot: ARM64 busybox + /sbin/init + moon-{info,crc32,echo,rle})
  - <out_dir>/data.img  (ext4, LABEL=kwdata: persistent /data & overlayfs upperdir)
"""

import argparse
import gzip
import os
import shutil
import subprocess
import tempfile


def extract_busybox(initrd_path: str) -> bytes:
    with open(initrd_path, "rb") as f:
        raw = f.read()
    if raw[:2] == b"\x1f\x8b":
        raw = gzip.decompress(raw)
    pos = 0
    while pos + 110 <= len(raw):
        if raw[pos : pos + 6] not in (b"070701", b"070702"):
            break
        ns = int(raw[pos + 94 : pos + 102], 16)
        fs = int(raw[pos + 54 : pos + 62], 16)
        name = raw[pos + 110 : pos + 110 + ns - 1].decode(errors="replace")
        ds = (pos + 110 + ns + 3) & ~3
        if name in ("bin/busybox", "./bin/busybox"):
            return raw[ds : ds + fs]
        pos = (ds + fs + 3) & ~3
    raise RuntimeError("bin/busybox not found inside initrd")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("initrd", help="Path to unkernel initrd.bin")
    ap.add_argument("out_dir", help="Output directory for disk.img and data.img")
    ap.add_argument("--root-mb", type=int, default=4)
    ap.add_argument("--data-mb", type=int, default=4)
    args = ap.parse_args()

    os.makedirs(args.out_dir, exist_ok=True)
    busybox = extract_busybox(args.initrd)

    root = tempfile.mkdtemp(prefix="kwroot_")
    try:
        for d in [
            "bin", "sbin", "usr/bin", "usr/local/bin", "usr/lib",
            "etc", "dev", "proc", "sys", "run", "tmp", "root", "mnt", "data",
        ]:
            os.makedirs(os.path.join(root, d), exist_ok=True)

        bb = os.path.join(root, "bin/busybox")
        with open(bb, "wb") as f:
            f.write(busybox)
        os.chmod(bb, 0o755)

        applets = [
            "sh", "ash", "ls", "cat", "echo", "uname", "mount", "umount",
            "df", "free", "ps", "id", "dd", "head", "tail", "printf",
            "hostname", "pwd", "mkdir", "rm", "cp", "mv", "grep", "sed",
            "awk", "sync", "touch", "chmod", "stat", "sha256sum", "wc",
        ]
        for app in applets:
            os.symlink("busybox", os.path.join(root, "bin", app))

        with open(os.path.join(root, "usr/lib/kw-distro"), "w", encoding="utf-8") as f:
            f.write("moonlinux\n")
        with open(os.path.join(root, "usr/lib/kw-image"), "w", encoding="utf-8") as f:
            f.write("moonlinux-aot-0.2\n")
        with open(os.path.join(root, "etc/os-release"), "w", encoding="utf-8") as f:
            f.write(
                'NAME="MoonLinux AOT"\n'
                "ID=moonlinux\n"
                'VERSION_ID="0.2"\n'
                'PRETTY_NAME="MoonLinux AOT (Pure MoonBit wasm2moon)"\n'
            )
        with open(os.path.join(root, "etc/hostname"), "w", encoding="utf-8") as f:
            f.write("moon-linux\n")

        init_path = os.path.join(root, "sbin/init")
        with open(init_path, "w", encoding="utf-8") as f:
            f.write(
                "#!/bin/sh\n"
                "export PATH=/usr/local/bin:/usr/bin:/bin:/sbin\n"
                "hostname moon-linux\n"
                'echo "=== Booted MoonLinux AOT distro (LABEL=kwroot, pivot_root + overlayfs) ==="\n'
                "exec /bin/sh\n"
            )
        os.chmod(init_path, 0o755)

        for name, port, extra in [
            ("moon-info", 1002, "< /dev/null"),
            ("moon-crc32", 1001, ""),
            ("moon-echo", 1000, ""),
            ("moon-rle", 1003, ""),
        ]:
            p = os.path.join(root, "usr/local/bin", name)
            with open(p, "w", encoding="utf-8") as f:
                f.write(f"#!/bin/sh\nexec /usr/bin/kwbox vsock connect {port} 2 {extra}\n")
            os.chmod(p, 0o755)

        disk_img = os.path.join(args.out_dir, "disk.img")
        with open(disk_img, "wb") as f:
            f.truncate(args.root_mb * 1024 * 1024)
        subprocess.run(
            ["mke2fs", "-q", "-t", "ext4", "-L", "kwroot", "-d", root, disk_img],
            check=True,
        )
        print(f"[make_kwroot] Built {disk_img} ({args.root_mb} MiB, LABEL=kwroot)")
    finally:
        shutil.rmtree(root, ignore_errors=True)

    data_img = os.path.join(args.out_dir, "data.img")
    with open(data_img, "wb") as f:
        f.truncate(args.data_mb * 1024 * 1024)
    subprocess.run(
        ["mke2fs", "-q", "-t", "ext4", "-L", "kwdata", data_img],
        check=True,
    )
    print(f"[make_kwroot] Built {data_img} ({args.data_mb} MiB, LABEL=kwdata)")


if __name__ == "__main__":
    main()
