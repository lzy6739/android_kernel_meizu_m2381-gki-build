#!/usr/bin/env bash
set -euo pipefail

sed -i 's|#define TRACE_INCLUDE_PATH /root/meizu20/.*|#define TRACE_INCLUDE_PATH ../../kernel/sched/walt|' \
  ack-6.18-lts/kernel/sched/walt/trace.h \
  ack-6.18-lts/kernel/sched/walt/perf_trace_counters.h

export ARCH=arm64 LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu-

make -C ack-6.18-lts O="$PWD/out-kernel" rustavailable
make -C ack-6.18-lts O="$PWD/out-kernel" gki_defconfig m2381_lts.config

# The package uses the built-in C Binder. Rust remains enabled for ashmem.
./ack-6.18-lts/scripts/config --file out-kernel/.config -m CFG80211 -d ANDROID_BINDER_IPC_RUST

DEBUG_CFGS=(
  STACKPROTECTOR STACKPROTECTOR_STRONG
  HARDENED_USERCOPY DEBUG_LIST BUG_ON_DATA_CORRUPTION
  PAGE_OWNER MEM_ALLOC_PROFILING
  KASAN KASAN_SW_TAGS KASAN_OUTLINE KASAN_VMALLOC KASAN_EXTRA_INFO
  UBSAN UBSAN_BOUNDS UBSAN_ARRAY_BOUNDS
)

DEBUG_DISABLED_CFGS=(
  KASAN_INLINE KASAN_STACK
  UBSAN_TRAP
  CFI CFI_ICALL_NORMALIZE_INTEGERS
  SHADOW_CALL_STACK
  SLAB_FREELIST_HARDENED INIT_ON_ALLOC_DEFAULT_ON
  FORTIFY_SOURCE
)

if [ "${LTS_VARIANT:-lts}" = "lts-debug" ]; then
  # SM8550 has no hardware MTE (ARM64_MTE=n), so use KASAN_SW_TAGS instead of KASAN_HW_TAGS.
  # Keep only deterministic diagnostics: KASAN_SW_TAGS + outline, non-trapping UBSAN,
  # stack protector, hardened usercopy, list/data-corruption checks, page owner and
  # mem alloc profiling. KASAN_STACK=n avoids Clang stack instrumentation inflating
  # frames/code (llvm/pr38809); KASAN_EXTRA_INFO records alloc/free CPU and timestamps.
  # Disable hardening options that differ from lts so they neither mask bugs nor
  # introduce unrelated boot crashes: CFI, shadow call stack, SLAB freelist hardening,
  # init-on-alloc, FORTIFY_SOURCE. UBSAN_LOCAL_BOUNDS is trap-only
  # (def_bool UBSAN_ARRAY_BOUNDS && UBSAN_TRAP), so it is disabled with UBSAN_TRAP.
  args=()
  for cfg in "${DEBUG_CFGS[@]}"; do
    args+=(-e "$cfg")
  done
  for cfg in "${DEBUG_DISABLED_CFGS[@]}"; do
    args+=(-d "$cfg")
  done
  ./ack-6.18-lts/scripts/config --file out-kernel/.config "${args[@]}" \
    --set-val FRAME_WARN 2048
fi

if [ "${LTS_NO_AUTOFDO:-false}" = "true" ]; then
  # ETE trace recording needs CoreSight/ETM4X/TRBE; TMC ETR comes from the
  # out-of-tree coresight-tmc.ko, so it must stay out of the in-tree build.
  ./ack-6.18-lts/scripts/config --file out-kernel/.config \
    -d AUTOFDO_CLANG \
    -m CORESIGHT -m CORESIGHT_LINKS_AND_SINKS \
    -m CORESIGHT_SOURCE_ETM4X -m CORESIGHT_TRBE
fi

if [ "${LTS_ENABLE_KSU:-false}" = "true" ]; then
  ./ack-6.18-lts/scripts/config --file out-kernel/.config -e KSU
else
  ./ack-6.18-lts/scripts/config --file out-kernel/.config -d KSU
fi

make -C ack-6.18-lts O="$PWD/out-kernel" olddefconfig

grep -Fxq 'CONFIG_RUST=y' out-kernel/.config
grep -Fxq 'CONFIG_RUST_LTO_CLANG_THIN=y' out-kernel/.config
if [ "${LTS_VARIANT:-lts}" = "lts-debug" ]; then
  for cfg in "${DEBUG_CFGS[@]}"; do
    grep -Fxq "CONFIG_${cfg}=y" out-kernel/.config
  done
  for cfg in "${DEBUG_DISABLED_CFGS[@]}"; do
    ! grep -Fxq "CONFIG_${cfg}=y" out-kernel/.config
  done
  ! grep -Fxq 'CONFIG_UBSAN_LOCAL_BOUNDS=y' out-kernel/.config
  grep -Fxq 'CONFIG_FRAME_WARN=2048' out-kernel/.config
else
  grep -Fxq 'CONFIG_FRAME_WARN=2048' out-kernel/.config
  for cfg in CFI SHADOW_CALL_STACK FORTIFY_SOURCE SLAB_FREELIST_HARDENED INIT_ON_ALLOC_DEFAULT_ON HARDENED_USERCOPY; do
    grep -Fxq "CONFIG_${cfg}=y" out-kernel/.config
  done
fi
if [ "${LTS_ENABLE_KSU:-false}" = "true" ]; then
  grep -Fxq 'CONFIG_KSU=y' out-kernel/.config
else
  ! grep -qE '^CONFIG_KSU=[ym]$' out-kernel/.config
fi
if [ "${LTS_NO_AUTOFDO:-false}" = "true" ]; then
  ! grep -Fxq 'CONFIG_AUTOFDO_CLANG=y' out-kernel/.config
  ! grep -qE '^CONFIG_CORESIGHT_LINK_AND_SINK_TMC=[my]$' out-kernel/.config
  for cfg in CORESIGHT CORESIGHT_SOURCE_ETM4X CORESIGHT_TRBE; do
    grep -Fxq "CONFIG_${cfg}=m" out-kernel/.config
  done
else
  grep -Fxq 'CONFIG_AUTOFDO_CLANG=y' out-kernel/.config
  ! grep -qE '^CONFIG_CORESIGHT=[my]$' out-kernel/.config
fi
grep -Fxq 'CONFIG_ASHMEM=y' out-kernel/.config
grep -Fxq 'CONFIG_ANDROID_BINDER_IPC=y' out-kernel/.config
grep -Fxq 'CONFIG_DEBUG_INFO_BTF=y' out-kernel/.config
grep -Fxq 'CONFIG_WERROR=y' out-kernel/.config

make -C ack-6.18-lts O="$PWD/out-kernel" -j"${BUILD_JOBS:-$(nproc)}" \
  CLANG_MLGO_INLINER_MODEL=arm64-mixed \
  'RUSTFLAGS_ashmem.o=-A unreachable_code' \
  Image modules
make -C ack-6.18-lts O="$PWD/out-kernel" \
  INSTALL_MOD_PATH="$PWD/stage-intree" INSTALL_MOD_STRIP=1 modules_install

ccache -s
