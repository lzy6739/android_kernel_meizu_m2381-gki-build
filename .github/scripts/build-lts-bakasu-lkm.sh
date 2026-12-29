#!/usr/bin/env bash
set -euo pipefail

# Build a matching BakaSU LKM (kernelsu.ko) and init_boot-lkm.img sidecar for a
# pure no-KSU ACK 6.18-lts kernel build without modifying ack-618-lts/.
#
# Usage:
#   build-lts-bakasu-lkm.sh               # reuse existing out-kernel/ (after full LTS build)
#   build-lts-bakasu-lkm.sh --standalone  # configure + modules_prepare + avc.o only (~3-5 min)

STANDALONE=false
while [ "$#" -gt 0 ]; do
  case "$1" in
    --standalone) STANDALONE=true; shift ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

BAKASU_SRC="${BAKASU_SRC:-}"
if [ -z "$BAKASU_SRC" ]; then
  if [ -s "$PWD/BakaSU/kernel/Kbuild" ]; then
    BAKASU_SRC="$PWD/BakaSU"
  else
    BAKASU_SRC="$PWD/ack-618-lts/BakaSU"
  fi
fi

export ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu-

if [ "$STANDALONE" = "true" ]; then
  echo "==> [--standalone] Preparing minimal out-kernel for BakaSU LKM (src=$BAKASU_SRC)"
  for req in \
    ack-618-lts/Makefile \
    ack-618-lts/arch/arm64/configs/m2381_lts.config \
    "$BAKASU_SRC/kernel/Kbuild" \
    tools-bin/ksuinit \
    tools-bin/ksud \
    gki-build/prebuilt/init_boot-cos17-stock.img; do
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
    RUST RUST_LTO_CLANG_THIN CFI SHADOW_CALL_STACK FORTIFY_SOURCE \
    SLAB_FREELIST_HARDENED INIT_ON_ALLOC_DEFAULT_ON HARDENED_USERCOPY \
    ASHMEM ANDROID_BINDER_IPC AUTOFDO_CLANG; do
    grep -Fxq "CONFIG_${cfg}=y" out-kernel/.config
  done
  if grep -qE '^CONFIG_KSU=[ym]$' out-kernel/.config; then
    echo "ERROR: out-kernel/.config has CONFIG_KSU enabled; refusing to mix built-in KSU with LKM" >&2
    exit 1
  fi

  make -C ack-618-lts O="$PWD/out-kernel" -j"${BUILD_JOBS:-$(nproc)}" modules_prepare
  make -C ack-618-lts O="$PWD/out-kernel" -j"${BUILD_JOBS:-$(nproc)}" security/selinux/avc.o
else
  for req in \
    out-kernel/.config \
    out-kernel/System.map \
    out-kernel/include/config/kernel.release \
    tools-bin/ksuinit \
    tools-bin/ksud \
    gki-build/prebuilt/init_boot-cos17-stock.img \
    "$BAKASU_SRC/kernel/Kbuild"; do
    if [ ! -s "$req" ]; then
      echo "ERROR: required input missing or empty: $req" >&2
      exit 1
    fi
  done

  if grep -qE '^CONFIG_KSU=[ym]$' out-kernel/.config; then
    echo "ERROR: out-kernel/.config has CONFIG_KSU enabled; refusing to mix built-in KSU with LKM" >&2
    exit 1
  fi
fi

REL="$(cat out-kernel/include/config/kernel.release)"
echo "==> Building BakaSU LKM for LTS kernel release: $REL (standalone=$STANDALONE)"

rm -rf "$PWD/bakasu-lkm"
cp -a "$BAKASU_SRC" "$PWD/bakasu-lkm"

KSU_INIT="$PWD/bakasu-lkm/kernel/core/init.c"
GKI_NS='MODULE_IMPORT_NS("ANDROID_GKI_VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver");'
if ! grep -qF "$GKI_NS" "$KSU_INIT"; then
  sed -i '/MODULE_IMPORT_NS("VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver");/a\'"$GKI_NS" "$KSU_INIT"
fi
grep -qF "$GKI_NS" "$KSU_INIT"

make -C ack-618-lts O="$PWD/out-kernel" \
  KERNELRELEASE="$REL" \
  M="$PWD/bakasu-lkm/kernel" \
  CONFIG_KSU=m \
  CONFIG_KSU_TRACEPOINT_HOOK=y \
  CONFIG_KSU_MULTI_MANAGER_SUPPORT=y \
  CONFIG_KSU_DEBUG=n \
  CONFIG_KSU_TOOLKIT_SUPPORT=n \
  KBUILD_MODPOST_WARN=1 \
  -j"${BUILD_JOBS:-$(nproc)}" modules

KSU_KO="$PWD/bakasu-lkm/kernel/kernelsu.ko"
if [ ! -s "$KSU_KO" ]; then
  echo "ERROR: kernelsu.ko was not built" >&2
  exit 1
fi

llvm-strip --strip-debug "$KSU_KO"

MODINFO="$(llvm-readelf -p .modinfo "$KSU_KO")"
if ! printf '%s\n' "$MODINFO" | grep -qF "vermagic=${REL} "; then
  echo "ERROR: kernelsu.ko vermagic does not match ${REL}" >&2
  printf '%s\n' "$MODINFO" | grep 'vermagic=' >&2 || true
  exit 1
fi
if printf '%s\n' "$MODINFO" | grep 'vermagic=' | grep -q -- '-dirty'; then
  echo "ERROR: kernelsu.ko vermagic contains -dirty" >&2
  printf '%s\n' "$MODINFO" | grep 'vermagic=' >&2 || true
  exit 1
fi
if ! printf '%s\n' "$MODINFO" | grep -qF 'import_ns=ANDROID_GKI_VFS_internal_I_am_really_a_filesystem_and_am_NOT_a_driver'; then
  echo "ERROR: kernelsu.ko missing ANDROID_GKI VFS namespace import" >&2
  printf '%s\n' "$MODINFO" | grep 'import_ns=' >&2 || true
  exit 1
fi

if [ -s out-kernel/System.map ]; then
  # ksuinit resolves LKM relocations from /proc/kallsyms, including unexported symbols.
  export LC_ALL=C
  llvm-nm --undefined-only --just-symbol-name "$KSU_KO" | sort -u > ksu-lts-imports.txt
  awk 'NF >= 3 {print $3}' out-kernel/System.map | sort -u > lts-symbols.txt
  comm -23 ksu-lts-imports.txt lts-symbols.txt > unresolved-ksu-lts.txt
  if [ -s unresolved-ksu-lts.txt ]; then
    cat unresolved-ksu-lts.txt
    echo "::error::BakaSU LKM imports missing from LTS System.map"
    exit 1
  fi
  echo "==> Verified all kernelsu.ko imports exist in out-kernel/System.map"
else
  echo "==> Skipping System.map import check (standalone mode; no vmlinux/System.map built)"
fi

rm -rf out-lkm
mkdir -p out-lkm out
bash gki-build/scripts/pack-init-boot.sh \
  gki-build/prebuilt/init_boot-cos17-stock.img \
  tools-bin/ksuinit \
  "$KSU_KO" \
  out-lkm/init_boot-lkm.img

BAKASU_SHA="$(git -C "$BAKASU_SRC" rev-parse HEAD 2>/dev/null || true)"
if [ -z "$BAKASU_SHA" ] && [ -s "$BAKASU_SRC/upstream.mk" ]; then
  BAKASU_SHA="$(awk -F ':=' '$1 ~ /^KSU_UPSTREAM_COMMIT[[:space:]]*$/ { gsub(/[[:space:]]/, "", $2); print $2 }' "$BAKASU_SRC/upstream.mk" || true)"
fi
BAKASU_SHA="${BAKASU_SHA:-unknown}"
BAKASU_REF_VAL="${BAKASU_REF:-$(git -C "$BAKASU_SRC" describe --tags --exact-match 2>/dev/null || echo snapshot)}"

cp -f "$KSU_KO" out-lkm/kernelsu.ko
install -m 0755 tools-bin/ksud out-lkm/ksud
install -m 0755 tools-bin/ksuinit out-lkm/ksuinit
printf '%s\n' "$REL" > out-lkm/kernel.release
printf '%s %s\n' "$BAKASU_REF_VAL" "$BAKASU_SHA" > out-lkm/bakasu.version

(
  cd out-lkm
  sha256sum init_boot-lkm.img kernelsu.ko ksud ksuinit kernel.release bakasu.version > SHA256SUMS
)

OUT_ZIP="$PWD/out/meizu20-bakasu-lkm-lts-${REL}.zip"
rm -f "$OUT_ZIP"
(
  cd out-lkm
  zip -r9 -q "$OUT_ZIP" .
)

ls -lh "$OUT_ZIP" out-lkm/init_boot-lkm.img out-lkm/kernelsu.ko
sha256sum "$OUT_ZIP"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "zip=$OUT_ZIP"
    echo "release=$REL"
    echo "out_dir=$PWD/out-lkm"
  } >> "$GITHUB_OUTPUT"
fi
