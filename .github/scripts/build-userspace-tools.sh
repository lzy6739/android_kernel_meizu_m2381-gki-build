#!/usr/bin/env bash
set -euo pipefail

rustup toolchain install nightly --profile minimal --target aarch64-linux-android

export ANDROID_NDK_HOME="$PWD/toolchain/${NDK_VER}"
NDK_TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64"
NDK_BIN="$NDK_TOOLCHAIN/bin"
NDK_CC="$NDK_BIN/aarch64-linux-android33-clang"

make -C gki-build/fastmod CC="$NDK_CC"

(
  cd BakaSU/userspace/ksud
  CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$NDK_CC" \
  CC_aarch64_linux_android="$NDK_CC" \
  CXX_aarch64_linux_android="$NDK_BIN/aarch64-linux-android26-clang++" \
  AR_aarch64_linux_android="$NDK_BIN/llvm-ar" \
  BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="--sysroot=$NDK_TOOLCHAIN/sysroot" \
  cargo +nightly build --locked --release --target aarch64-linux-android
)

(
  cd BakaSU
  # shellcheck source=/dev/null
  source .github/scripts/setup-rust-build.sh aarch64-linux-android 26
  BUILTINS="$($CLANG_PATH --print-resource-dir)/lib/linux/libclang_rt.builtins-aarch64-android.a"
  test -f "$BUILTINS"
  export RUSTFLAGS="-C target-feature=+crt-static -C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wl,--allow-multiple-definition -C link-arg=-Wno-unused-command-line-argument -C link-arg=$BUILTINS"
  cd userspace/ksuinit
  cargo +nightly build --locked --release --target aarch64-linux-android
)

install -Dm755 BakaSU/userspace/ksuinit/target/aarch64-linux-android/release/ksuinit tools-bin/ksuinit
install -Dm755 gki-build/fastmod/fastmod tools-bin/fastmod
install -Dm755 BakaSU/userspace/ksud/target/aarch64-linux-android/release/ksud tools-bin/ksud
