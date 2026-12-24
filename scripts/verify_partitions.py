#!/usr/bin/env python3
"""Offline 5-gate verifier for standard Meizu 20 (M2381) Linux 6.18 partition ZIPs."""

from __future__ import annotations

import argparse
import ctypes
import gzip
import hashlib
import io
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path

REQUIRED_TIER_B_Y = [
    "CONFIG_CFI",
    "CONFIG_SHADOW_CALL_STACK",
    "CONFIG_STACKPROTECTOR",
    "CONFIG_STACKPROTECTOR_STRONG",
    "CONFIG_ARM64_PTR_AUTH_KERNEL",
    "CONFIG_FORTIFY_SOURCE",
    "CONFIG_HARDENED_USERCOPY",
    "CONFIG_HARDENED_USERCOPY_DEFAULT_ON",
    "CONFIG_RANDOMIZE_KSTACK_OFFSET",
    "CONFIG_SLAB_FREELIST_HARDENED",
    "CONFIG_SLAB_FREELIST_RANDOM",
    "CONFIG_INIT_ON_ALLOC_DEFAULT_ON",
    "CONFIG_SHUFFLE_PAGE_ALLOCATOR",
    "CONFIG_KFENCE",
    "CONFIG_UBSAN",
    "CONFIG_UBSAN_BOUNDS",
    "CONFIG_MITIGATE_SPECTRE_BRANCH_HISTORY",
    "CONFIG_ARM64_ERRATUM_2054223",
    "CONFIG_ARM64_ERRATUM_2966298",
    "CONFIG_ARM64_ERRATUM_3117295",
]

REQUIRED_CORE_Y = [
    "CONFIG_EROFS_FS",
    "CONFIG_F2FS_FS",
    "CONFIG_OVERLAY_FS",
    "CONFIG_CGROUP_FREEZER",
    "CONFIG_FUSE_FS",
    "CONFIG_ZRAM",
    "CONFIG_ASHMEM",
    "CONFIG_INIT_STACK_ALL_ZERO",
    "CONFIG_SLAB_BUCKETS",
    "CONFIG_USERFAULTFD",
]

MUST_NOT_BE_Y = [
    "CONFIG_KASAN",
    "CONFIG_VIRTUALIZATION",
    "CONFIG_UNMAP_KERNEL_AT_EL0",
]

FORBIDDEN_DLKM_ENTRIES = {
    "fastmod",
    "loader.sh",
    "ksud",
    "modules.blocklist",
    "system_dlkm.modules.blocklist",
}

MY_PARTITIONS = [
    "my_product",
    "my_engineering",
    "my_company",
    "my_carrier",
    "my_region",
    "my_heytap",
    "my_stock",
    "my_preload",
    "my_bigball",
    "my_manifest",
]


def parse_ikconfig(kernel_bytes: bytes) -> dict[str, str]:
    start_marker = b"IKCFG_ST"
    end_marker = b"IKCFG_ED"
    start = kernel_bytes.find(start_marker)
    if start == -1:
        raise AssertionError("IKCFG_ST marker not found in boot.img kernel Image")
    end = kernel_bytes.find(end_marker, start + len(start_marker))
    if end == -1:
        raise AssertionError("IKCFG_ED marker not found in boot.img kernel Image")
    raw_gz = kernel_bytes[start + len(start_marker):end]
    cfg_text = gzip.decompress(raw_gz).decode("utf-8", errors="replace")
    cfg: dict[str, str] = {}
    for line in cfg_text.splitlines():
        line = line.strip()
        if not line:
            continue
        if line.startswith("# CONFIG_") and line.endswith(" is not set"):
            cfg[line[2:-len(" is not set")]] = "n"
        elif line.startswith("CONFIG_") and "=" in line:
            key, val = line.split("=", 1)
            cfg[key] = val
    return cfg


def decompress_lz4(raw: bytes) -> bytes:
    if shutil.which("lz4"):
        res = subprocess.run(["lz4", "-d", "-c"], input=raw, capture_output=True, check=True)
        return res.stdout
    if raw[:4] != b"\x02\x21\x4c\x18":
        raise AssertionError(f"unexpected lz4 legacy magic: {raw[:4].hex()}")
    lib = ctypes.CDLL("liblz4.so.1")
    lib.LZ4_decompress_safe.argtypes = [
        ctypes.c_char_p,
        ctypes.c_char_p,
        ctypes.c_int,
        ctypes.c_int,
    ]
    lib.LZ4_decompress_safe.restype = ctypes.c_int
    pos = 4
    out = bytearray()
    dst = ctypes.create_string_buffer(8 * 1024 * 1024)
    while pos + 4 <= len(raw):
        block_size, = struct.unpack_from("<I", raw, pos)
        pos += 4
        if block_size == 0x184C2102:
            continue
        chunk = raw[pos:pos + block_size]
        pos += block_size
        dec = lib.LZ4_decompress_safe(chunk, dst, len(chunk), len(dst))
        if dec < 0:
            raise AssertionError(f"LZ4_decompress_safe failed with code {dec}")
        out.extend(dst.raw[:dec])
    return bytes(out)


def read_cpio_entries(cpio: bytes) -> dict[str, bytes]:
    entries: dict[str, bytes] = {}
    pos = 0
    while pos + 110 <= len(cpio):
        if cpio[pos:pos + 6] != b"070701":
            raise AssertionError(f"unexpected cpio magic at offset {pos}: {cpio[pos:pos+6]!r}")
        namesize = int(cpio[pos + 94:pos + 102], 16)
        filesize = int(cpio[pos + 54:pos + 62], 16)
        name = cpio[pos + 110:pos + 110 + namesize - 1].decode("utf-8", errors="replace")
        data_start = (pos + 110 + namesize + 3) & ~3
        data_end = data_start + filesize
        if name == "TRAILER!!!":
            break
        entries[name.removeprefix("./")] = cpio[data_start:data_end]
        pos = (data_end + 3) & ~3
    return entries


def extract_elf_modinfo(ko_bytes: bytes) -> bytes:
    if ko_bytes[:4] != b"\x7fELF" or ko_bytes[4] != 2 or ko_bytes[5] != 1:
        raise AssertionError("invalid ELF64 LE module")
    e_shoff, = struct.unpack_from("<Q", ko_bytes, 40)
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", ko_bytes, 58)
    shstr_hdr = e_shoff + e_shstrndx * e_shentsize
    shstr_off, shstr_sz = struct.unpack_from("<QQ", ko_bytes, shstr_hdr + 24)
    shstrtab = ko_bytes[shstr_off:shstr_off + shstr_sz]
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        sh_name, = struct.unpack_from("<I", ko_bytes, off)
        end = shstrtab.find(b"\x00", sh_name)
        name = shstrtab[sh_name:end]
        if name == b".modinfo":
            sec_off, sec_sz = struct.unpack_from("<QQ", ko_bytes, off + 24)
            return ko_bytes[sec_off:sec_off + sec_sz]
    raise AssertionError(".modinfo section missing from kernel module")


def check_vermagic(ko_name: str, ko_bytes: bytes, expected_rel: str, gate: str) -> None:
    modinfo = extract_elf_modinfo(ko_bytes)
    needle = f"vermagic={expected_rel} ".encode("utf-8")
    if needle not in modinfo:
        m = re.search(rb"vermagic=([^\x00]+)", modinfo)
        got = m.group(1).decode("utf-8", "replace") if m else "<missing>"
        raise AssertionError(f"{gate} FAIL: {ko_name} vermagic={got!r}, expected prefix {expected_rel!r}")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_bool(value: str) -> bool:
    low = value.strip().lower()
    if low in ("true", "1", "yes"):
        return True
    if low in ("false", "0", "no"):
        return False
    raise argparse.ArgumentTypeError(f"invalid boolean: {value!r}")


def verify_partitions(zip_path: Path, expected_sha256: str | None, expect_ksu: bool) -> None:
    if not zip_path.is_file() or zip_path.stat().st_size == 0:
        raise AssertionError(f"missing or empty partitions zip: {zip_path}")

    # Gate 1: Artifact SHA-256, ZIP CRC, and top-level SHA256SUMS
    actual_sha = sha256_file(zip_path)
    if expected_sha256:
        exp = expected_sha256.removeprefix("sha256:").strip().lower()
        if actual_sha != exp:
            raise AssertionError(f"Gate 1 FAIL: SHA-256 mismatch: actual={actual_sha}, expected={exp}")

    with zipfile.ZipFile(zip_path) as zf:
        bad = zf.testzip()
        if bad is not None:
            raise AssertionError(f"Gate 1 FAIL: ZIP CRC failed for {bad}")

        expected_top = {
            "images/boot.img",
            "images/vendor_boot.img",
            "images/dtbo.img",
            "images/init_boot.img",
            "modules-dlkm.tar",
            "kernel.release",
            "SHA256SUMS",
        }
        names = set(zf.namelist())
        missing_top = expected_top - names
        if missing_top:
            raise AssertionError(f"Gate 1 FAIL: missing entries in ZIP: {sorted(missing_top)}")

        manifest_lines = zf.read("SHA256SUMS").decode("utf-8").splitlines()
        hashed_names: set[str] = set()
        for row in manifest_lines:
            digest, name = row.split("  ", 1)
            got = hashlib.sha256(zf.read(name)).hexdigest()
            if got != digest:
                raise AssertionError(f"Gate 1 FAIL: SHA256SUMS mismatch for {name}: got={got}, exp={digest}")
            hashed_names.add(name)
        if hashed_names != (expected_top - {"SHA256SUMS"}):
            raise AssertionError(f"Gate 1 FAIL: SHA256SUMS file set mismatch: {sorted(hashed_names)}")
        print(f"[Gate 1 PASS] ZIP CRC + SHA256SUMS verified ({len(hashed_names)} files), sha256={actual_sha}")

        # Gate 2: images/boot.img
        boot = zf.read("images/boot.img")
        if boot[:8] != b"ANDROID!":
            raise AssertionError("Gate 2 FAIL: boot.img missing ANDROID! magic")
        kernel_size, ramdisk_size = struct.unpack_from("<II", boot, 8)
        header_version, = struct.unpack_from("<I", boot, 40)
        if header_version != 4 or ramdisk_size != 0:
            raise AssertionError(
                f"Gate 2 FAIL: boot.img header_version={header_version}, ramdisk_size={ramdisk_size}"
            )
        kernel = boot[4096:4096 + kernel_size]
        banner_match = re.search(rb"Linux version (6\.18\.70-[^\s]+)", kernel)
        if not banner_match:
            any_ver = re.search(rb"Linux version ([^\s]+)", kernel)
            found = any_ver.group(1).decode("utf-8", "replace") if any_ver else "<none>"
            raise AssertionError(f"Gate 2 FAIL: expected 6.18.70-* banner, found {found}")
        banner_rel = banner_match.group(1).decode("utf-8")

        cfg = parse_ikconfig(kernel)
        missing_tier_b = [k for k in REQUIRED_TIER_B_Y if cfg.get(k) != "y"]
        if missing_tier_b:
            raise AssertionError(
                "Gate 2 FAIL: Tier-B configs not =y: "
                + ", ".join(f"{k}={cfg.get(k, '<unset>')}" for k in missing_tier_b)
            )
        missing_core = [k for k in REQUIRED_CORE_Y if cfg.get(k) != "y"]
        if missing_core:
            raise AssertionError(
                "Gate 2 FAIL: Core configs not =y: "
                + ", ".join(f"{k}={cfg.get(k, '<unset>')}" for k in missing_core)
            )
        unexpected_y = [k for k in MUST_NOT_BE_Y if cfg.get(k) == "y"]
        if unexpected_y:
            raise AssertionError(f"Gate 2 FAIL: options unexpectedly =y: {unexpected_y}")

        ksu_val = cfg.get("CONFIG_KSU", "<unset>")
        if expect_ksu:
            if ksu_val != "y":
                raise AssertionError(f"Gate 2 FAIL: expected CONFIG_KSU=y, got {ksu_val}")
        else:
            if ksu_val in ("y", "m"):
                raise AssertionError(f"Gate 2 FAIL: expected CONFIG_KSU disabled, got {ksu_val}")

        for perm in (b"nlmsg_readpriv\x00", b"nlmsg_getneigh\x00"):
            if perm not in kernel:
                raise AssertionError(f"Gate 2 FAIL: missing SELinux netlink perm {perm!r} in kernel Image")

        cmdline_str = boot[44:1580].split(b"\x00", 1)[0].decode("utf-8")
        tokens = cmdline_str.split()
        if "mitigations=off" in tokens:
            raise AssertionError("Gate 2 FAIL: mitigations=off found in boot.img cmdline")
        if any(t.startswith("androidboot.m2381_payload=") for t in tokens):
            raise AssertionError(f"Gate 2 FAIL: unexpected androidboot.m2381_payload= in cmdline: {cmdline_str}")
        if "androidboot.m2381_kernel=lts" not in tokens:
            raise AssertionError("Gate 2 FAIL: androidboot.m2381_kernel=lts missing from boot.img cmdline")
        print(
            f"[Gate 2 PASS] boot.img v4 banner={banner_rel}, CONFIG_KSU={ksu_val}, "
            f"Tier-B={len(REQUIRED_TIER_B_Y)}/20 =y, Core={len(REQUIRED_CORE_Y)}/{len(REQUIRED_CORE_Y)} =y, "
            f"nlmsg_readpriv/getneigh present, clean cmdline"
        )

        # Gate 3: images/vendor_boot.img
        vb_ko_names: set[str] = set()
        with tempfile.TemporaryDirectory() as td:
            vb_path = Path(td) / "vendor_boot.img"
            vb_out = Path(td) / "vb_out"
            vb_path.write_bytes(zf.read("images/vendor_boot.img"))
            res = subprocess.run(
                ["unpack_bootimg", "--boot_img", str(vb_path), "--out", str(vb_out)],
                check=True,
                capture_output=True,
                text=True,
            )
            vb_cmdline_line = ""
            for line in res.stdout.splitlines():
                if line.startswith("vendor command line args:"):
                    vb_cmdline_line = line
                    break
            if "androidboot.init_rc=" in vb_cmdline_line:
                raise AssertionError(f"Gate 3 FAIL: forbidden androidboot.init_rc= in {vb_cmdline_line!r}")

            rd_files = sorted(p for p in vb_out.iterdir() if "ramdisk" in p.name and p.is_file())
            if not rd_files:
                raise AssertionError("Gate 3 FAIL: no vendor ramdisk file unpacked")
            entries = read_cpio_entries(decompress_lz4(rd_files[0].read_bytes()))
            if "first_stage_ramdisk/fstab.qcom" not in entries:
                raise AssertionError("Gate 3 FAIL: missing first_stage_ramdisk/fstab.qcom")
            fstab_lines = entries["first_stage_ramdisk/fstab.qcom"].decode("utf-8").splitlines()
            missing_my = [
                part for part in MY_PARTITIONS
                if not any(l.startswith(part + " ") and "first_stage_mount" in l for l in fstab_lines)
            ]
            if missing_my:
                raise AssertionError(f"Gate 3 FAIL: missing my_* mounts in fstab.qcom: {missing_my}")
            ov_lines = [l for l in fstab_lines if l.startswith("overlay-overlay ")]
            if len(ov_lines) != 9:
                raise AssertionError(f"Gate 3 FAIL: expected 9 overlay-overlay mounts, found {len(ov_lines)}")

            for path_name, data in sorted(entries.items()):
                if path_name.startswith("lib/modules/") and path_name.endswith(".ko"):
                    ko_base = path_name.split("/")[-1]
                    check_vermagic(ko_base, data, banner_rel, "Gate 3")
                    vb_ko_names.add(ko_base)
            if not vb_ko_names:
                raise AssertionError("Gate 3 FAIL: no .ko modules found in vendor_boot ramdisk")
        print(
            f"[Gate 3 PASS] vendor_boot.img clean cmdline (no androidboot.init_rc=), "
            f"10/10 my_* + 9/9 overlay mounts, {len(vb_ko_names)} .ko vermagic match {banner_rel}"
        )

        # Gate 4: modules-dlkm.tar
        raw_tar = zf.read("modules-dlkm.tar")
        files: dict[str, bytes] = {}
        with tarfile.open(fileobj=io.BytesIO(raw_tar)) as tf:
            for member in tf.getmembers():
                name = member.name.removeprefix("./")
                if not member.isfile() or "/" in name or name in files:
                    raise AssertionError(f"Gate 4 FAIL: unexpected tar member {member.name}")
                if name in FORBIDDEN_DLKM_ENTRIES:
                    raise AssertionError(f"Gate 4 FAIL: forbidden legacy entry {name!r} in modules-dlkm.tar")
                files[name] = tf.extractfile(member).read()
        if "SHA256SUMS" not in files or "kernel.release" not in files or "modules.load" not in files:
            raise AssertionError("Gate 4 FAIL: modules-dlkm.tar missing SHA256SUMS/kernel.release/modules.load")

        checked = 0
        for row in files["SHA256SUMS"].decode("utf-8").splitlines():
            digest, name = row.split("  ", 1)
            if name not in files:
                raise AssertionError(f"Gate 4 FAIL: file listed in SHA256SUMS missing: {name}")
            got = hashlib.sha256(files[name]).hexdigest()
            if got != digest:
                raise AssertionError(f"Gate 4 FAIL: hash mismatch for {name}: got={got}, exp={digest}")
            checked += 1

        top_krel = zf.read("kernel.release").decode("utf-8").strip()
        krel = files["kernel.release"].decode("utf-8").strip()
        if krel != banner_rel or top_krel != banner_rel:
            raise AssertionError(
                f"Gate 4 FAIL: release mismatch top={top_krel!r} tar={krel!r} banner={banner_rel!r}"
            )

        load_list = [
            l.strip() for l in files["modules.load"].decode("utf-8").splitlines()
            if l.strip() and not l.strip().startswith("#")
        ]
        if not load_list:
            raise AssertionError("Gate 4 FAIL: modules.load is empty")
        dlkm_ko_names = {n for n in files if n.endswith(".ko")}
        missing_load = [m for m in load_list if m not in dlkm_ko_names]
        if missing_load:
            raise AssertionError(f"Gate 4 FAIL: modules.load entries missing .ko: {missing_load}")
        for ko_name in sorted(dlkm_ko_names):
            check_vermagic(ko_name, files[ko_name], banner_rel, "Gate 4")
        overlap = sorted(vb_ko_names & dlkm_ko_names)
        if overlap:
            raise AssertionError(f"Gate 4 FAIL: overlap between vendor_boot and vendor_dlkm modules: {overlap}")
        print(
            f"[Gate 4 PASS] modules-dlkm.tar clean ({len(dlkm_ko_names)} .ko, modules.load={len(load_list)}, "
            f"{checked} hashed, 0 overlap with vendor_boot, vermagic={banner_rel})"
        )

        # Gate 5: images/init_boot.img
        with tempfile.TemporaryDirectory() as td:
            ib_path = Path(td) / "init_boot.img"
            ib_out = Path(td) / "ib_out"
            ib_path.write_bytes(zf.read("images/init_boot.img"))
            subprocess.run(
                ["unpack_bootimg", "--boot_img", str(ib_path), "--out", str(ib_out)],
                check=True,
                capture_output=True,
                text=True,
            )
            ib_rd = ib_out / "ramdisk"
            if not ib_rd.is_file():
                raise AssertionError("Gate 5 FAIL: init_boot.img ramdisk missing")
            ib_entries = read_cpio_entries(decompress_lz4(ib_rd.read_bytes()))
            if "init" not in ib_entries:
                raise AssertionError("Gate 5 FAIL: init missing from init_boot.img ramdisk")
            for forbidden in ("force_debuggable", "userdebug_plat_sepolicy.cil", "kernelsu.ko"):
                if forbidden in ib_entries:
                    raise AssertionError(f"Gate 5 FAIL: forbidden entry {forbidden!r} in init_boot.img")
        print(
            "[Gate 5 PASS] init_boot.img clean (init present, no force_debuggable / "
            "userdebug_plat_sepolicy.cil / kernelsu.ko)"
        )

    print("ALL 5 OFFLINE GATES PASSED")


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify M2381 6.18 standard partitions ZIP offline.")
    parser.add_argument("zip_path", type=Path)
    parser.add_argument("--expected-sha256", default=None)
    parser.add_argument("--expect-ksu", type=parse_bool, default=False)
    args = parser.parse_args()
    verify_partitions(args.zip_path, args.expected_sha256, args.expect_ksu)
    return 0


if __name__ == "__main__":
    sys.exit(main())
