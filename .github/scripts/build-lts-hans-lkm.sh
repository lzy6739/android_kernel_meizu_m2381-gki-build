#!/usr/bin/env bash
set -euo pipefail

# Build a matching standalone oplus_hans.ko LKM for a pure no-KSU ACK 6.18-lts
# kernel build (modules_prepare only, ~2-4 min, no ack-618-lts changes).

export ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu-

for req in \
  ack-618-lts/Makefile \
  ack-618-lts/arch/arm64/configs/m2381_lts.config \
  gki-build/standalone/oplus_hans/Kbuild \
  gki-build/standalone/oplus_hans/hans.h \
  gki-build/standalone/oplus_hans/hans.c \
  gki-build/standalone/oplus_hans/hans_help.c \
  gki-build/standalone/oplus_hans/hans_netfilter.c; do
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
  ANDROID_BINDER_IPC NETFILTER CFS_BANDWIDTH CGROUP_FREEZER \
  ANDROID_VENDOR_HOOKS; do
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
echo "==> Building standalone oplus_hans.ko for LTS kernel release: $REL"

rm -rf "$PWD/oplus-hans-build"
cp -a "$PWD/gki-build/standalone/oplus_hans" "$PWD/oplus-hans-build"

make -C ack-618-lts O="$PWD/out-kernel" \
  KERNELRELEASE="$REL" \
  M="$PWD/oplus-hans-build" \
  KBUILD_MODPOST_WARN=1 \
  -j"${BUILD_JOBS:-$(nproc)}" modules

KO="$PWD/oplus-hans-build/oplus_hans.ko"
if [ ! -s "$KO" ]; then
  echo "ERROR: oplus_hans.ko was not built" >&2
  exit 1
fi

llvm-strip --strip-debug "$KO"

MODINFO="$(llvm-readelf -p .modinfo "$KO")"
printf '%s\n' "$MODINFO"

if ! printf '%s\n' "$MODINFO" | grep -qF "vermagic=${REL} "; then
  echo "ERROR: oplus_hans.ko vermagic does not match ${REL}" >&2
  exit 1
fi
if printf '%s\n' "$MODINFO" | grep 'vermagic=' | grep -q -- '-dirty'; then
  echo "ERROR: oplus_hans.ko vermagic contains -dirty" >&2
  exit 1
fi
if ! printf '%s\n' "$MODINFO" | grep -qF 'license=GPL v2'; then
  echo "ERROR: oplus_hans.ko license is not GPL v2" >&2
  exit 1
fi
DEPENDS="$(printf '%s\n' "$MODINFO" | sed -n 's/.*depends=//p')"
if [ -n "$DEPENDS" ]; then
  echo "ERROR: oplus_hans.ko has unexpected module dependencies: $DEPENDS" >&2
  exit 1
fi

rm -rf out-hans out
mkdir -p out-hans out
cp -f "$KO" out-hans/oplus_hans.ko
export LC_ALL=C
llvm-nm --undefined-only --just-symbol-name "$KO" | sort -u > out-hans/oplus_hans.imports.txt
printf '%s\n' "$REL" > out-hans/kernel.release

echo "==> Undefined symbols imported by oplus_hans.ko:"
cat out-hans/oplus_hans.imports.txt

(
  cd out-hans
  sha256sum oplus_hans.ko oplus_hans.imports.txt kernel.release > SHA256SUMS
)

OUT_ZIP="$PWD/out/meizu20-hans-lkm-lts-${REL}.zip"
rm -f "$OUT_ZIP"
(
  cd out-hans
  zip -r9 -q "$OUT_ZIP" .
)

ls -lh "$OUT_ZIP" out-hans/oplus_hans.ko
sha256sum "$OUT_ZIP"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "zip=$OUT_ZIP"
    echo "release=$REL"
  } >> "$GITHUB_OUTPUT"
fi
