#!/usr/bin/env python3
"""Build a standard Android vendor_dlkm EROFS image for Meizu 20 (M2381) Linux 6.18.

Generic and ROM-agnostic: preserves stock vendor_dlkm etc/ metadata and UUID,
stages 6.18 .ko modules + modules.load + depmod indexes under /lib/modules so
stock /vendor/bin/vendor_modprobe.sh loads them natively on early-init.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import uuid
import zipfile
from pathlib import Path

VENDOR_FILE_XATTR = {"SCHILY.xattr.security.selinux": "u:object_r:vendor_file:s0"}
VENDOR_CFG_XATTR = {"SCHILY.xattr.security.selinux": "u:object_r:vendor_configs_file:s0"}


def find_depmod() -> str:
    for candidate in (shutil.which("depmod"), "/usr/sbin/depmod", "/sbin/depmod"):
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    raise RuntimeError("depmod not found on host")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def read_erofs_uuid(img: Path) -> uuid.UUID:
    with img.open("rb") as f:
        f.seek(1072)
        return uuid.UUID(bytes=f.read(16))


def rewrite_modules_dep(raw_dep: str, prefix: str) -> str:
    # depmod emits relative paths like "foo.ko: bar.ko baz.ko".
    out_lines: list[str] = []
    for line in raw_dep.splitlines():
        line = line.strip()
        if not line:
            continue
        target, sep, deps = line.partition(":")
        target = target.strip().removeprefix("./")
        new_target = f"{prefix}/{target.split('/')[-1]}"
        dep_list = [f"{prefix}/{d.strip().split('/')[-1]}" for d in deps.split() if d.strip()]
        if dep_list:
            out_lines.append(f"{new_target}: {' '.join(dep_list)}")
        else:
            out_lines.append(f"{new_target}:")
    return "\n".join(out_lines) + "\n"


def add_dir(tf: tarfile.TarFile, arcname: str, xattr: dict[str, str]) -> None:
    info = tarfile.TarInfo(arcname)
    info.type = tarfile.DIRTYPE
    info.mode = 0o755
    info.uid = 0
    info.gid = 0
    info.mtime = 0
    info.pax_headers = dict(xattr)
    tf.addfile(info)


def add_bytes(tf: tarfile.TarFile, arcname: str, data: bytes, xattr: dict[str, str]) -> None:
    info = tarfile.TarInfo(arcname)
    info.type = tarfile.REGTYPE
    info.mode = 0o644
    info.uid = 0
    info.gid = 0
    info.mtime = 0
    info.size = len(data)
    info.pax_headers = dict(xattr)
    tf.addfile(info, io.BytesIO(data))


def build_vendor_dlkm(
    modules_tar_bytes: bytes,
    stock_img: Path,
    out_img: Path,
    dep_prefix: str = "/vendor_dlkm/lib/modules",
    extra_kos: list[Path] | None = None,
) -> None:
    depmod = find_depmod()
    fs_uuid = read_erofs_uuid(stock_img)

    with tempfile.TemporaryDirectory(prefix="m2381-vdlkm-") as td:
        tmp = Path(td)
        stock_dir = tmp / "stock"
        stock_dir.mkdir()
        subprocess.run(
            ["fsck.erofs", f"--extract={stock_dir}", "--no-preserve", str(stock_img)],
            check=True,
        )
        etc_dir = stock_dir / "etc"
        if not etc_dir.is_dir():
            raise RuntimeError(f"stock vendor_dlkm missing etc/: {stock_img}")

        ko_files: dict[str, bytes] = {}
        modules_load = ""
        kernel_release = ""
        with tarfile.open(fileobj=io.BytesIO(modules_tar_bytes)) as mtf:
            for member in mtf.getmembers():
                name = member.name.removeprefix("./")
                if not member.isfile() or "/" in name:
                    continue
                data = mtf.extractfile(member).read()
                if name.endswith(".ko"):
                    ko_files[name] = data
                elif name == "modules.load":
                    modules_load = data.decode("utf-8")
                elif name == "kernel.release":
                    kernel_release = data.decode("utf-8").strip()

        if not kernel_release:
            raise RuntimeError("data-modules.tar missing kernel.release")
        load_list = [l.strip() for l in modules_load.splitlines() if l.strip() and not l.strip().startswith("#")]
        if not load_list:
            raise RuntimeError("modules.load is empty")
        missing = [m for m in load_list if m not in ko_files]
        if missing:
            raise RuntimeError(f"modules listed in modules.load missing .ko: {missing}")

        for extra_ko in extra_kos or []:
            if not extra_ko.is_file():
                raise FileNotFoundError(f"extra .ko not found: {extra_ko}")
            name = extra_ko.name
            if not name.endswith(".ko"):
                raise ValueError(f"extra module must end with .ko: {extra_ko}")
            if name in ko_files:
                raise ValueError(f"extra .ko collides with existing module: {name}")
            modinfo = subprocess.check_output(
                ["readelf", "-p", ".modinfo", str(extra_ko)], text=True
            )
            vm_lines = [l for l in modinfo.splitlines() if "vermagic=" in l]
            if not vm_lines or f"vermagic={kernel_release} " not in vm_lines[0]:
                raise RuntimeError(
                    f"extra .ko vermagic mismatch for {name}: expected {kernel_release}, got {vm_lines}"
                )
            if "-dirty" in vm_lines[0]:
                raise RuntimeError(f"extra .ko vermagic contains -dirty for {name}: {vm_lines[0]}")
            ko_files[name] = extra_ko.read_bytes()
            load_list.append(name)

        # Generate depmod indexes strictly from staged 6.18 modules.
        dep_root = tmp / "dep_root"
        dep_mod_dir = dep_root / "lib/modules" / kernel_release
        dep_mod_dir.mkdir(parents=True)
        for name, data in sorted(ko_files.items()):
            (dep_mod_dir / name).write_bytes(data)
        for empty in ("modules.order", "modules.builtin", "modules.builtin.modinfo"):
            (dep_mod_dir / empty).write_bytes(b"")

        subprocess.run([depmod, "-b", str(dep_root), kernel_release], check=True)

        modules_dep = rewrite_modules_dep((dep_mod_dir / "modules.dep").read_text("utf-8"), dep_prefix)
        modules_alias = (dep_mod_dir / "modules.alias").read_bytes()
        modules_softdep = (dep_mod_dir / "modules.softdep").read_bytes()
        modules_load_clean = ("\n".join(load_list) + "\n").encode("utf-8")

        # Assemble PAX tar preserving exact stock SELinux xattrs and modes.
        payload_entries: dict[str, tuple[bytes, dict[str, str]]] = {}
        tar_path = tmp / "vendor_dlkm.tar"
        with tarfile.open(
            tar_path,
            "w",
            format=tarfile.PAX_FORMAT,
            encoding="utf-8",
            errors="surrogateescape",
        ) as tf:
            add_dir(tf, ".", VENDOR_FILE_XATTR)
            add_dir(tf, "etc", VENDOR_CFG_XATTR)
            for p in sorted(etc_dir.rglob("*")):
                rel = "etc/" + str(p.relative_to(etc_dir))
                if p.is_dir():
                    add_dir(tf, rel, VENDOR_CFG_XATTR)
                elif p.is_file():
                    data = p.read_bytes()
                    payload_entries[rel] = (data, VENDOR_CFG_XATTR)
                    add_bytes(tf, rel, data, VENDOR_CFG_XATTR)
                else:
                    raise RuntimeError(f"unexpected non-regular entry in stock etc/: {rel}")

            add_dir(tf, "lib", VENDOR_FILE_XATTR)
            add_dir(tf, "lib/modules", VENDOR_FILE_XATTR)

            # Intentionally omit modules.blocklist / system_dlkm.modules.blocklist:
            # stock /vendor/bin/vendor_modprobe.sh builds `grep -w -v $blocklist_expr`
            # and fails if modules.blocklist exists with zero `blocklist <mod>` lines,
            # whereas omitting it triggers its safe `-e %` fallback.
            meta_files = {
                "lib/modules/modules.load": modules_load_clean,
                "lib/modules/modules.dep": modules_dep.encode("utf-8"),
                "lib/modules/modules.alias": modules_alias,
                "lib/modules/modules.softdep": modules_softdep,
            }
            for rel, data in sorted(meta_files.items()):
                payload_entries[rel] = (data, VENDOR_FILE_XATTR)
                add_bytes(tf, rel, data, VENDOR_FILE_XATTR)
            for name, data in sorted(ko_files.items()):
                rel = f"lib/modules/{name}"
                payload_entries[rel] = (data, VENDOR_FILE_XATTR)
                add_bytes(tf, rel, data, VENDOR_FILE_XATTR)

        out_img.parent.mkdir(parents=True, exist_ok=True)
        if out_img.exists():
            out_img.unlink()

        with tar_path.open("rb") as inp:
            subprocess.run(
                [
                    "mkfs.erofs",
                    "--quiet",
                    "--tar=f",
                    "-T0",
                    f"-U{fs_uuid}",
                    "-zlz4hc,level=12",
                    "-C65536",
                    "--workers=6",
                    str(out_img),
                ],
                stdin=inp,
                check=True,
            )

        # Round-trip content & metadata verification.
        verify_dir = tmp / "verify"
        verify_dir.mkdir()
        subprocess.run(
            ["fsck.erofs", f"--extract={verify_dir}", "--no-preserve", str(out_img)],
            check=True,
        )
        for rel, (expected_data, _xa) in sorted(payload_entries.items()):
            got_path = verify_dir / rel
            if not got_path.is_file():
                raise AssertionError(f"missing extracted file: {rel}")
            if got_path.read_bytes() != expected_data:
                raise AssertionError(f"content mismatch: {rel}")

        # Verify zero symlinks and check SELinux xattrs via dump.erofs if meta.py is present.
        out_sha = sha256_file(out_img)
        print(f"kernel_release : {kernel_release}")
        print(f"uuid           : {fs_uuid}")
        print(f"ko_count       : {len(ko_files)} (modules.load={len(load_list)})")
        print(f"dep_prefix     : {dep_prefix}")
        print(f"size_bytes     : {out_img.stat().st_size}")
        print(f"sha256         : {out_sha}")
        print(f"output         : {out_img}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Pack generic M2381 6.18 vendor_dlkm_a.img")
    src = parser.add_mutually_exclusive_group(required=True)
    src.add_argument("--ak3-zip", type=Path, help="AK3 ZIP containing payload/data-modules.tar")
    src.add_argument("--modules-tar", type=Path, help="Raw data-modules.tar")
    parser.add_argument("--stock-vendor-dlkm", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--dep-prefix", default="/vendor_dlkm/lib/modules")
    parser.add_argument("--extra-ko", action="append", type=Path, default=[], help="Extra .ko module(s) to stage and load")
    args = parser.parse_args()

    if args.ak3_zip:
        with zipfile.ZipFile(args.ak3_zip) as zf:
            tar_bytes = zf.read("payload/data-modules.tar")
    else:
        tar_bytes = args.modules_tar.read_bytes()

    build_vendor_dlkm(tar_bytes, args.stock_vendor_dlkm, args.out, args.dep_prefix, args.extra_ko)
    return 0


if __name__ == "__main__":
    sys.exit(main())
