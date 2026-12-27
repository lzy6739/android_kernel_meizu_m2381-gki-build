#!/usr/bin/env bash
set -euo pipefail

# Build a matching standalone oplus_bsp_game_opt.ko LKM for a pure no-KSU ACK 6.18-lts
# kernel build (modules_prepare only, ~2-4 min, no ack-618-lts changes).

export ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu-

for req in \
  ack-618-lts/Makefile \
  ack-618-lts/arch/arm64/configs/m2381_lts.config \
  gki-build/standalone/oplus_gameopt/Kbuild \
  gki-build/standalone/oplus_gameopt/game_ctrl.c \
  gki-build/standalone/oplus_gameopt/game_ctrl.h; do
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
echo "==> Building standalone oplus_bsp_game_opt.ko for LTS kernel release: $REL"

rm -rf "$PWD/oplus-gameopt-build"
cp -a "$PWD/gki-build/standalone/oplus_gameopt" "$PWD/oplus-gameopt-build"

make -C ack-618-lts O="$PWD/out-kernel" \
  KERNELRELEASE="$REL" \
  M="$PWD/oplus-gameopt-build" \
  KBUILD_MODPOST_WARN=1 \
  -j"${BUILD_JOBS:-$(nproc)}" modules

KO="$PWD/oplus-gameopt-build/oplus_bsp_game_opt.ko"
if [ ! -s "$KO" ]; then
  echo "ERROR: oplus_bsp_game_opt.ko was not built" >&2
  exit 1
fi

llvm-strip --strip-debug "$KO"

MODINFO="$(llvm-readelf -p .modinfo "$KO")"
printf '%s\n' "$MODINFO"

if ! printf '%s\n' "$MODINFO" | grep -qF "vermagic=${REL} "; then
  echo "ERROR: oplus_bsp_game_opt.ko vermagic does not match ${REL}" >&2
  exit 1
fi
if printf '%s\n' "$MODINFO" | grep 'vermagic=' | grep -q -- '-dirty'; then
  echo "ERROR: oplus_bsp_game_opt.ko vermagic contains -dirty" >&2
  exit 1
fi
if ! printf '%s\n' "$MODINFO" | grep -qF 'license=GPL v2'; then
  echo "ERROR: oplus_bsp_game_opt.ko license is not GPL v2" >&2
  exit 1
fi
DEPENDS="$(printf '%s\n' "$MODINFO" | sed -n 's/.*depends=//p')"
if [ -n "$DEPENDS" ]; then
  echo "ERROR: oplus_bsp_game_opt.ko has unexpected module dependencies: $DEPENDS" >&2
  exit 1
fi

rm -rf out-gameopt out
mkdir -p out-gameopt out
cp -f "$KO" out-gameopt/oplus_bsp_game_opt.ko
export LC_ALL=C
llvm-nm --undefined-only --just-symbol-name "$KO" | sort -u > out-gameopt/oplus_bsp_game_opt.imports.txt
printf '%s\n' "$REL" > out-gameopt/kernel.release

echo "==> Undefined symbols imported by oplus_bsp_game_opt.ko:"
cat out-gameopt/oplus_bsp_game_opt.imports.txt

(
  cd out-gameopt
  sha256sum oplus_bsp_game_opt.ko oplus_bsp_game_opt.imports.txt kernel.release > SHA256SUMS
)

OUT_ZIP="$PWD/out/meizu20-gameopt-lkm-lts-${REL}.zip"
rm -f "$OUT_ZIP"
(
  cd out-gameopt
  zip -r9 -q "$OUT_ZIP" .
)

ls -lh "$OUT_ZIP" out-gameopt/oplus_bsp_game_opt.ko
sha256sum "$OUT_ZIP"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "zip=$OUT_ZIP"
    echo "release=$REL"
  } >> "$GITHUB_OUTPUT"
fi
