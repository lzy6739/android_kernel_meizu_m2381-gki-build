#!/usr/bin/env bash
set -euo pipefail

export PATH="$CCACHE_BIN:$GKI_CLANG_BIN:$GKI_RUST_BIN:$PATH"
export LIBCLANG_PATH="$GKI_CLANG_BIN/../lib"
export LD_LIBRARY_PATH="$GKI_RUST_BIN/../lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu-

REL="$(sed -n 's/^kernel_release=//p' prebuilt-gki/gki-info.txt)"
kbuild=(make -C google-ack O="$PWD/out-google-bakasu" HOSTCC=gcc KERNELRELEASE="$REL" -j"$(nproc)")

"${kbuild[@]}" olddefconfig
grep -Fxq 'CONFIG_RUST=y' out-google-bakasu/.config
grep -Fxq 'CONFIG_CFI_ICALL_NORMALIZE_INTEGERS=y' out-google-bakasu/.config
"${kbuild[@]}" modules_prepare
cp prebuilt-gki/vmlinux.symvers out-google-bakasu/Module.symvers
python3 gki-build/scripts/check-gki-module-abi.py --protected-module-list \
  google-ack/bazel/modules_private.bzl > out-google-bakasu/protected_module_names_list

# Android 17 6.18 GKI exports VFS symbols under the ANDROID_GKI_*
# namespace. BakaSU 44011d7b only imports the non-ANDROID namespace,
# so backport the upstream one-liner (BakaSU 61cda860) instead of
# disabling modpost's namespace check.
KSU_INIT=BakaSU/kernel/core/init.c
GKI_NS='MODULE_IMPORT_NS("ANDROID_GKI_VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver");'
if ! grep -qF "$GKI_NS" "$KSU_INIT"; then
  sed -i '/MODULE_IMPORT_NS("VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver");/a\'"$GKI_NS" "$KSU_INIT"
fi
grep -qF "$GKI_NS" "$KSU_INIT"

# modules_prepare doesn't generate the SELinux headers used by BakaSU.
"${kbuild[@]}" security/selinux/avc.o

# LKM is loaded by ksuinit, which relocates unresolved symbols from
# /proc/kallsyms (see docs/KSU_BAKASU_NOTES.md section 12). Limit the
# warning override to this module build; the in-tree and vendor
# modules built in the other steps keep strict modpost checks.
"${kbuild[@]}" \
  M="$PWD/BakaSU/kernel" \
  CONFIG_KSU=m CONFIG_KSU_TRACEPOINT_HOOK=y \
  CONFIG_KSU_MULTI_MANAGER_SUPPORT=y CONFIG_KSU_DEBUG=n \
  CONFIG_KSU_TOOLKIT_SUPPORT=n KBUILD_MODPOST_WARN=1 modules

# init_boot has a fixed 8 MiB partition; DDK/debug-info builds of
# kernelsu.ko do not fit. Strip debug info and verify the namespace
# imports and vermagic survive before packaging.
python3 gki-build/scripts/check-gki-module-abi.py --task-layout \
  prebuilt-gki/vmlinux BakaSU/kernel/kernelsu.ko
llvm-strip --strip-debug BakaSU/kernel/kernelsu.ko
llvm-readelf -p .modinfo BakaSU/kernel/kernelsu.ko | grep -qF 'import_ns=ANDROID_GKI_VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver'
llvm-readelf -p .modinfo BakaSU/kernel/kernelsu.ko | grep -q 'vermagic='

# ksuinit resolves LKM relocations from kallsyms, including unexported names.
export LC_ALL=C
llvm-nm --undefined-only --just-symbol-name BakaSU/kernel/kernelsu.ko | sort -u > ksu-imports.txt
awk 'NF >= 3 {print $3}' prebuilt-gki/System.map | sort -u > gki-symbols.txt
comm -23 ksu-imports.txt gki-symbols.txt > unresolved-ksu.txt
if [ -s unresolved-ksu.txt ]; then
  cat unresolved-ksu.txt
  echo "::error::BakaSU LKM imports missing from the official GKI System.map"
  exit 1
fi
ls -l BakaSU/kernel/kernelsu.ko
