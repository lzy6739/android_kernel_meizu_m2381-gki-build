#!/usr/bin/env bash
set -euo pipefail

# Build a matching official tiann/KernelSU LKM (kernelsu.ko) and init_boot-ksu-lkm.img
# for a pure no-KSU ACK 6.18-lts kernel without modifying ack-618-lts/.

export ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu-
KSU_REF="${KSU_REF:-v3.3.2}"

echo "==> Preparing minimal out-kernel for official KernelSU LKM ($KSU_REF)"
for req in \
  ack-618-lts/Makefile \
  ack-618-lts/arch/arm64/configs/m2381_lts.config \
  KernelSU/kernel/Kbuild \
  ksu-tools/ksuinit \
  ksu-tools/ksud \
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
make -C ack-618-lts O="$PWD/out-kernel" -j"${BUILD_JOBS:-$(nproc)}" headers_install
make -C ack-618-lts O="$PWD/out-kernel" -j"${BUILD_JOBS:-$(nproc)}" security/selinux/avc.o

if [ ! -s out-kernel/usr/include/linux/unistd.h ]; then
  echo "ERROR: out-kernel/usr/include/linux/unistd.h missing after headers_install" >&2
  exit 1
fi

REL="$(cat out-kernel/include/config/kernel.release)"
KSU_SHA="$(git -C KernelSU rev-parse HEAD)"
echo "==> Building official KernelSU ($KSU_REF @ $KSU_SHA) LKM for LTS kernel release: $REL"

make -C ack-618-lts O="$PWD/out-kernel" \
  KERNELRELEASE="$REL" \
  M="$PWD/KernelSU/kernel" \
  CONFIG_KSU=m \
  CONFIG_KSU_DEBUG=n \
  KBUILD_MODPOST_WARN=1 \
  -j"${BUILD_JOBS:-$(nproc)}" modules

KSU_KO="$PWD/KernelSU/kernel/kernelsu.ko"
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
if ! printf '%s\n' "$MODINFO" | grep -qF 'author=weishu'; then
  echo "ERROR: kernelsu.ko missing author=weishu" >&2
  printf '%s\n' "$MODINFO" | grep 'author=' >&2 || true
  exit 1
fi

rm -rf out-ksu-lkm
mkdir -p out-ksu-lkm out
bash gki-build/scripts/pack-init-boot.sh \
  gki-build/prebuilt/init_boot-cos17-stock.img \
  ksu-tools/ksuinit \
  "$KSU_KO" \
  out-ksu-lkm/init_boot-ksu-lkm.img

cp -f "$KSU_KO" out-ksu-lkm/kernelsu.ko
install -m 0755 ksu-tools/ksud out-ksu-lkm/ksud
install -m 0755 ksu-tools/ksuinit out-ksu-lkm/ksuinit
printf '%s\n' "$REL" > out-ksu-lkm/kernel.release
printf '%s %s\n' "$KSU_REF" "$KSU_SHA" > out-ksu-lkm/ksu.version

(
  cd out-ksu-lkm
  sha256sum init_boot-ksu-lkm.img kernelsu.ko ksud ksuinit kernel.release ksu.version > SHA256SUMS
)

OUT_ZIP="$PWD/out/meizu20-kernelsu-lkm-lts-${REL}-${KSU_REF}.zip"
rm -f "$OUT_ZIP"
(
  cd out-ksu-lkm
  zip -r9 -q "$OUT_ZIP" .
)

ls -lh "$OUT_ZIP" out-ksu-lkm/init_boot-ksu-lkm.img out-ksu-lkm/kernelsu.ko
sha256sum "$OUT_ZIP"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "zip=$OUT_ZIP"
    echo "release=$REL"
  } >> "$GITHUB_OUTPUT"
fi
