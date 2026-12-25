#!/usr/bin/env bash
set -euo pipefail

# Build a matching standalone susfs_guard_lkm.ko LKM for a pure no-KSU ACK 6.18-lts
# kernel build (modules_prepare only, ~2-4 min, no ack-618-lts repo changes).

export ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu-

for req in \
  ack-618-lts/Makefile \
  ack-618-lts/arch/arm64/configs/m2381_lts.config \
  susfs-lkm/kernel/Makefile \
  susfs-lkm/kernel/susfs_main.c \
  susfs-lkm/tools/cfi_sites.py; do
  if [ ! -s "$req" ]; then
    echo "ERROR: required input missing or empty: $req" >&2
    exit 1
  fi
done

# Match build-lts-kernel.sh trace include rewrite (only in CI checkout)
sed -i 's|#define TRACE_INCLUDE_PATH /root/meizu20/.*|#define TRACE_INCLUDE_PATH ../../kernel/sched/walt|' \
  ack-618-lts/kernel/sched/walt/trace.h \
  ack-618-lts/kernel/sched/walt/perf_trace_counters.h

rm -rf "$PWD/out-kernel"
make -C ack-618-lts O="$PWD/out-kernel" rustavailable
make -C ack-618-lts O="$PWD/out-kernel" gki_defconfig m2381_lts.config
./ack-618-lts/scripts/config --file out-kernel/.config -m CFG80211 -d ANDROID_BINDER_IPC_RUST -d KSU
make -C ack-618-lts O="$PWD/out-kernel" olddefconfig

for cfg in \
  CFI SHADOW_CALL_STACK FORTIFY_SOURCE UBSAN_BOUNDS \
  KALLSYMS_ALL KPROBES TRACEPOINTS SECURITY_SELINUX; do
  grep -Fxq "CONFIG_${cfg}=y" out-kernel/.config
done

for cfg in KSU MODVERSIONS ANDROID_BINDER_IPC_RUST; do
  if grep -qE "^CONFIG_${cfg}=[ym]$" out-kernel/.config; then
    echo "ERROR: out-kernel/.config unexpectedly enables CONFIG_${cfg}" >&2
    exit 1
  fi
done

make -C ack-618-lts O="$PWD/out-kernel" -j"${BUILD_JOBS:-$(nproc)}" modules_prepare

REL="$(cat out-kernel/include/config/kernel.release)"
echo "==> Building standalone susfs_guard_lkm.ko for LTS kernel release: $REL"

rm -rf "$PWD/susfs-lkm-build"
cp -a "$PWD/susfs-lkm" "$PWD/susfs-lkm-build"

SUSFS_MAIN="$PWD/susfs-lkm-build/kernel/susfs_main.c"
GKI_NS='MODULE_IMPORT_NS("ANDROID_GKI_VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver");'
if ! grep -qF "$GKI_NS" "$SUSFS_MAIN"; then
  sed -i '/MODULE_IMPORT_NS("VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver");/a\'"$GKI_NS" "$SUSFS_MAIN"
fi
grep -qF "$GKI_NS" "$SUSFS_MAIN"

make -C ack-618-lts O="$PWD/out-kernel" \
  KERNELRELEASE="$REL" \
  M="$PWD/susfs-lkm-build/kernel" \
  KBUILD_MODPOST_WARN=1 \
  -j"${BUILD_JOBS:-$(nproc)}" modules

KO="$PWD/susfs-lkm-build/kernel/susfs_guard_lkm.ko"
if [ ! -s "$KO" ]; then
  echo "ERROR: susfs_guard_lkm.ko was not built" >&2
  exit 1
fi

ALLOW="init_module,susfs_layers_down,susfs_tw_func,susfs_watch_freeing,hk_own_run,hk_write_run,hk_exec_clear_stopped,hk_nx_clear_page,hk_nx_neighbours"
echo "==> Running kCFI call-site gate (pre-strip)"
python3 -B "$PWD/susfs-lkm-build/tools/cfi_sites.py" --allow "$ALLOW" "$KO"

llvm-strip --strip-debug "$KO"

echo "==> Running kCFI call-site gate (post-strip)"
python3 -B "$PWD/susfs-lkm-build/tools/cfi_sites.py" --allow "$ALLOW" "$KO"

MODINFO="$(llvm-readelf -p .modinfo "$KO")"
printf '%s\n' "$MODINFO"

if ! printf '%s\n' "$MODINFO" | grep -qF "vermagic=${REL} "; then
  echo "ERROR: susfs_guard_lkm.ko vermagic does not match ${REL}" >&2
  exit 1
fi
if printf '%s\n' "$MODINFO" | grep 'vermagic=' | grep -q -- '-dirty'; then
  echo "ERROR: susfs_guard_lkm.ko vermagic contains -dirty" >&2
  exit 1
fi
if ! printf '%s\n' "$MODINFO" | grep -qE 'license=GPL( v2)?'; then
  echo "ERROR: susfs_guard_lkm.ko license is not GPL" >&2
  exit 1
fi
if ! printf '%s\n' "$MODINFO" | grep -qF 'import_ns=ANDROID_GKI_VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver'; then
  echo "ERROR: susfs_guard_lkm.ko missing ANDROID_GKI VFS namespace import" >&2
  exit 1
fi
DEPENDS="$(printf '%s\n' "$MODINFO" | sed -n 's/.*depends=//p')"
if [ -n "$DEPENDS" ]; then
  echo "ERROR: susfs_guard_lkm.ko has unexpected module dependencies: $DEPENDS" >&2
  exit 1
fi

export LC_ALL=C
IMPORTS_FILE="$PWD/susfs-guard-imports.txt"
llvm-nm --undefined-only --just-symbol-name "$KO" | sort -u > "$IMPORTS_FILE"
IMPORT_COUNT="$(wc -l < "$IMPORTS_FILE")"
echo "==> Undefined symbols count: $IMPORT_COUNT"
if [ "$IMPORT_COUNT" -eq 0 ]; then
  echo "ERROR: llvm-nm reported 0 undefined symbols for susfs_guard_lkm.ko" >&2
  exit 1
fi
FORBIDDEN_RE='^(kallsyms_lookup_name|kallsyms_lookup|kallsyms_lookup_size_offset|kallsyms_on_each_symbol|kallsyms_on_each_match_symbol|__stack_chk_guard)$'
if grep -E "$FORBIDDEN_RE" "$IMPORTS_FILE"; then
  echo "ERROR: susfs_guard_lkm.ko contains forbidden undefined symbol(s) above" >&2
  exit 1
fi

SUSFS_SHA="$(git -C "$PWD/susfs-lkm" rev-parse HEAD 2>/dev/null || echo unknown)"

rm -rf out-susfs out
mkdir -p out-susfs out
cp -f "$KO" out-susfs/susfs_guard_lkm.ko
cp -f "$IMPORTS_FILE" out-susfs/susfs_guard_lkm.imports.txt
printf '%s\n' "$REL" > out-susfs/kernel.release
printf 'ref=%s\nsha=%s\n' "${SUSFS_LKM_REF:-unknown}" "$SUSFS_SHA" > out-susfs/susfs-lkm.rev

echo "==> Undefined symbols imported by susfs_guard_lkm.ko:"
cat out-susfs/susfs_guard_lkm.imports.txt

(
  cd out-susfs
  sha256sum susfs_guard_lkm.ko susfs_guard_lkm.imports.txt kernel.release susfs-lkm.rev > SHA256SUMS
)

OUT_ZIP="$PWD/out/meizu20-susfs-lkm-lts-${REL}.zip"
rm -f "$OUT_ZIP"
(
  cd out-susfs
  zip -r9 -q "$OUT_ZIP" .
)

ls -lh "$OUT_ZIP" out-susfs/susfs_guard_lkm.ko
sha256sum "$OUT_ZIP"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "zip=$OUT_ZIP"
    echo "release=$REL"
  } >> "$GITHUB_OUTPUT"
fi
