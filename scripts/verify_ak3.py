#!/usr/bin/env python3
"""Offline 6-gate verifier for Meizu 20 (M2381) ACK 6.18 LTS AK3 packages."""

import argparse
import ctypes
import gzip
import hashlib
import io
import re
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
    "CONFIG_KSU",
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
            key = line[2:-len(" is not set")]
            cfg[key] = "n"
        elif line.startswith("CONFIG_") and "=" in line:
            key, val = line.split("=", 1)
            cfg[key] = val
    return cfg


def decompress_lz4_legacy(raw: bytes) -> bytes:
    if raw[:4] != b"\x02\x21\x4c\x18":
        raise AssertionError(f"unexpected vendor ramdisk magic: {raw[:4].hex()}")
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
        block_size = struct.unpack_from("<I", raw, pos)[0]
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


def list_cpio_entries(cpio: bytes) -> set[str]:
    names: set[str] = set()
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
        names.add(name.removeprefix("./"))
        pos = (data_end + 3) & ~3
    return names


def read_cpio_file(cpio: bytes, target_name: str) -> bytes:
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
        if name == target_name:
            return cpio[data_start:data_end]
        pos = (data_end + 3) & ~3
    raise AssertionError(f"{target_name} not found in vendor_boot ramdisk cpio")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_ak3(zip_path: Path, expected_sha256: str | None) -> None:
    if not zip_path.is_file() or zip_path.stat().st_size == 0:
        raise AssertionError(f"missing or empty AK3 zip: {zip_path}")

    # Gate 1: Artifact SHA-256 and ZIP CRC
    actual_sha = sha256_file(zip_path)
    if expected_sha256:
        exp = expected_sha256.removeprefix("sha256:").strip().lower()
        if actual_sha != exp:
            raise AssertionError(f"Gate 1 FAIL: SHA-256 mismatch: actual={actual_sha}, expected={exp}")
        print(f"[Gate 1 PASS] SHA-256 matches artifact digest: {actual_sha}")
    else:
        print(f"[Gate 1 PASS] SHA-256 computed (no expected digest given): {actual_sha}")

    with zipfile.ZipFile(zip_path) as zf:
        bad = zf.testzip()
        if bad is not None:
            raise AssertionError(f"Gate 1 FAIL: ZIP CRC failed for {bad}")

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

        opt_rkso_def = cfg.get("CONFIG_RANDOMIZE_KSTACK_OFFSET_DEFAULT", "<absent>")
        for perm in (b"nlmsg_readpriv\x00", b"nlmsg_getneigh\x00"):
            if perm not in kernel:
                raise AssertionError(f"Gate 2 FAIL: missing SELinux netlink perm {perm!r} in kernel Image")

        cmdline_str = boot[44:1580].split(b"\x00", 1)[0].decode("utf-8")
        tokens = cmdline_str.split()
        if "mitigations=off" in tokens:
            raise AssertionError("Gate 2 FAIL: mitigations=off found in boot.img cmdline")
        if "androidboot.m2381_kernel=lts" not in tokens:
            raise AssertionError("Gate 2 FAIL: androidboot.m2381_kernel=lts missing from boot.img cmdline")
        payload_tokens = [t for t in tokens if t.startswith("androidboot.m2381_payload=")]
        if len(payload_tokens) != 1:
            raise AssertionError(f"Gate 2 FAIL: expected single androidboot.m2381_payload=, got {payload_tokens}")
        cmdline_payload_id = payload_tokens[0].split("=", 1)[1]
        print(
            f"[Gate 2 PASS] boot.img v4 banner={banner_rel}, "
            f"Tier-B={len(REQUIRED_TIER_B_Y)}/20 =y "
            f"(RANDOMIZE_KSTACK_OFFSET_DEFAULT={opt_rkso_def}, GKI default=n), "
            f"Core={len(REQUIRED_CORE_Y)}/{len(REQUIRED_CORE_Y)} =y, "
            f"nlmsg_readpriv/getneigh present, no mitigations=off"
        )

        # Gate 3: images/vendor_boot.img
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
            expected_init_rc = "androidboot.init_rc=/metadata/m2381-gki61832/init.m2381-gki.rc"
            if expected_init_rc not in vb_cmdline_line:
                raise AssertionError(f"Gate 3 FAIL: missing {expected_init_rc} in {vb_cmdline_line!r}")
            rd_files = sorted(p for p in vb_out.iterdir() if "ramdisk" in p.name and p.is_file())
            if not rd_files:
                raise AssertionError("Gate 3 FAIL: no vendor ramdisk file unpacked")
            cpio = decompress_lz4_legacy(rd_files[0].read_bytes())
            fstab_text = read_cpio_file(cpio, "first_stage_ramdisk/fstab.qcom").decode("utf-8")
            fstab_lines = fstab_text.splitlines()
            missing_my = [
                part for part in MY_PARTITIONS
                if not any(l.startswith(part + " ") and "first_stage_mount" in l for l in fstab_lines)
            ]
            if missing_my:
                raise AssertionError(f"Gate 3 FAIL: missing my_* mounts in fstab.qcom: {missing_my}")
            ov_lines = [l for l in fstab_lines if l.startswith("overlay-overlay ")]
            if len(ov_lines) != 9:
                raise AssertionError(f"Gate 3 FAIL: expected 9 overlay-overlay mounts, found {len(ov_lines)}")
        print(
            f"[Gate 3 PASS] vendor_boot.img fstab.qcom has 10/10 my_* + 9/9 overlay mounts, "
            f"vendor_cmdline contains init_rc override"
        )

        # Gate 4: payload/init.m2381-gki.rc
        rc_text = zf.read("payload/init.m2381-gki.rc").decode("utf-8")
        in_block = False
        block_cmds: list[str] = []
        for line in rc_text.splitlines():
            stripped = line.strip()
            if line.startswith("on load-bpf-programs"):
                in_block = True
                continue
            if in_block:
                if line and not line[0].isspace():
                    break
                if stripped and not stripped.startswith("#"):
                    block_cmds.append(stripped)
        if (
            "exec_start m2381.runtime_loader" not in block_cmds
            or "exec_start port.vibfix" not in block_cmds
            or "start m2381.pmic_selinux" not in block_cmds
        ):
            raise AssertionError(f"Gate 4 FAIL: unexpected on load-bpf-programs cmds: {block_cmds}")
        idx_loader = block_cmds.index("exec_start m2381.runtime_loader")
        idx_vib = block_cmds.index("exec_start port.vibfix")
        idx_pmic = block_cmds.index("start m2381.pmic_selinux")
        if not (idx_loader < idx_vib < idx_pmic):
            raise AssertionError(f"Gate 4 FAIL: bad command ordering in on load-bpf-programs: {block_cmds}")
        print(f"[Gate 4 PASS] init.m2381-gki.rc on load-bpf-programs: {block_cmds}")

        # Gate 5: anykernel.sh
        ak_text = zf.read("anykernel.sh").decode("utf-8")
        with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=True) as tf:
            tf.write(ak_text)
            tf.flush()
            subprocess.run(["sh", "-n", tf.name], check=True)
        for token in ("do.devicecheck=0", "381QYGE5223UQ", "1d84000.ufshc"):
            if token not in ak_text:
                raise AssertionError(f"Gate 5 FAIL: anykernel.sh missing {token!r}")
        print("[Gate 5 PASS] anykernel.sh sh -n OK, do.devicecheck=0, serial + bootdevice guards present")

        # Gate 5b: payload/m2381-618-loader.sh syntax + pmic_glink SELinux persistence
        loader_text = zf.read("payload/m2381-618-loader.sh").decode("utf-8")
        with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=True) as tf:
            tf.write(loader_text)
            tf.flush()
            subprocess.run(["sh", "-n", tf.name], check=True)
        for token in (
            "fix_pmic_glink_charger",
            "fix_pmic_glink_ucsi",
            "--fix-pmic-glink",
            "vendor_sysfs_battery_supply",
        ):
            if token not in loader_text:
                raise AssertionError(f"Gate 5b FAIL: m2381-618-loader.sh missing {token!r}")
        print("[Gate 5b PASS] m2381-618-loader.sh sh -n OK, charger sync + async ucsi labeling present")

        # Gate 6: payload/data-modules.tar
        raw_tar = zf.read("payload/data-modules.tar")
        files: dict[str, bytes] = {}
        with tarfile.open(fileobj=io.BytesIO(raw_tar)) as tf:
            for member in tf.getmembers():
                name = member.name.removeprefix("./")
                if not member.isfile() or "/" in name or name in files:
                    raise AssertionError(f"Gate 6 FAIL: unexpected tar member {member.name}")
                files[name] = tf.extractfile(member).read()
        manifest_bytes = files["SHA256SUMS"]
        manifest_id = hashlib.sha256(manifest_bytes).hexdigest()
        if manifest_id != cmdline_payload_id:
            raise AssertionError(
                f"Gate 6 FAIL: payload ID mismatch: tar={manifest_id}, cmdline={cmdline_payload_id}"
            )
        checked = 0
        for row in manifest_bytes.decode("utf-8").splitlines():
            digest, name = row.split("  ", 1)
            if name not in files:
                raise AssertionError(f"Gate 6 FAIL: file listed in SHA256SUMS missing: {name}")
            got = hashlib.sha256(files[name]).hexdigest()
            if got != digest:
                raise AssertionError(f"Gate 6 FAIL: hash mismatch for {name}: got={got}, expected={digest}")
            checked += 1
        ko_count = sum(1 for n in files if n.endswith(".ko"))
        krel = files["kernel.release"].decode("utf-8").strip()
        if krel != banner_rel:
            raise AssertionError(f"Gate 6 FAIL: kernel.release={krel!r} != boot banner={banner_rel!r}")
        print(
            f"[Gate 6 PASS] data-modules.tar verified: release={krel}, "
            f"{ko_count} .ko ({checked} files hashed), payload_id={manifest_id}"
        )

        # Gate 7: images/init_boot.img cleanliness (no Flyme userdebug policy / force_debuggable / KSU LKM)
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
                raise AssertionError("Gate 7 FAIL: init_boot.img ramdisk missing")
            ib_entries = list_cpio_entries(decompress_lz4_legacy(ib_rd.read_bytes()))
            if "init" not in ib_entries:
                raise AssertionError("Gate 7 FAIL: init missing from init_boot.img ramdisk")
            for forbidden in ("force_debuggable", "userdebug_plat_sepolicy.cil", "kernelsu.ko"):
                if forbidden in ib_entries:
                    raise AssertionError(f"Gate 7 FAIL: forbidden entry {forbidden!r} in init_boot.img")
        print(
            "[Gate 7 PASS] init_boot.img clean (init present, no force_debuggable / "
            "userdebug_plat_sepolicy.cil / kernelsu.ko)"
        )

    print("ALL 7 OFFLINE GATES PASSED")


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify M2381 6.18 LTS AK3 ZIP offline.")
    parser.add_argument("zip_path", type=Path)
    parser.add_argument("--expected-sha256", default=None)
    args = parser.parse_args()
    verify_ak3(args.zip_path, args.expected_sha256)
    return 0


if __name__ == "__main__":
    sys.exit(main())
