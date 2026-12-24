#!/usr/bin/env python3
"""Wrap a clean boot.img into a full boot_a image preserving stock AVB0/AVBf tail."""

from __future__ import annotations

import argparse
import hashlib
import sys
from pathlib import Path


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def wrap_boot_avb(boot_img: Path, stock_boot: Path, out_path: Path) -> None:
    boot = boot_img.read_bytes()
    stock = stock_boot.read_bytes()

    if boot[:8] != b"ANDROID!":
        raise AssertionError(f"{boot_img} missing ANDROID! magic")
    if stock[:8] != b"ANDROID!":
        raise AssertionError(f"{stock_boot} missing ANDROID! magic")

    avb0_off = stock.find(b"AVB0")
    avbf_off = stock.rfind(b"AVBf")
    if avb0_off <= 0:
        raise AssertionError(f"AVB0 header not found in {stock_boot}")
    if avbf_off != len(stock) - 64:
        raise AssertionError(f"AVBf footer mismatch in {stock_boot}: avbf_off={avbf_off}, len={len(stock)}")
    if len(boot) > avb0_off:
        raise AssertionError(f"boot.img ({len(boot)} B) exceeds stock AVB0 offset ({avb0_off} B)")

    wrapped = boot + (b"\x00" * (avb0_off - len(boot))) + stock[avb0_off:]

    if len(wrapped) != len(stock):
        raise AssertionError(f"wrapped size {len(wrapped)} != stock size {len(stock)}")
    if wrapped[:8] != b"ANDROID!":
        raise AssertionError("wrapped image missing ANDROID! magic")
    if wrapped.find(b"AVB0") != avb0_off:
        raise AssertionError("wrapped image AVB0 offset changed")
    if wrapped.rfind(b"AVBf") != avbf_off:
        raise AssertionError("wrapped image AVBf offset changed")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(wrapped)

    print(f"input_boot : {boot_img} ({len(boot)} B)")
    print(f"stock_boot : {stock_boot} ({len(stock)} B, AVB0@{avb0_off}, AVBf@{avbf_off})")
    print(f"output     : {out_path} ({len(wrapped)} B)")
    print(f"sha256     : {sha256_bytes(wrapped)}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Wrap boot.img with stock AVB0/AVBf tail.")
    parser.add_argument("--boot-img", type=Path, required=True)
    parser.add_argument("--stock-boot", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    wrap_boot_avb(args.boot_img, args.stock_boot, args.out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
