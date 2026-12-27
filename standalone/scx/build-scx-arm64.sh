#!/usr/bin/env bash
set -euo pipefail

SCX_REF="${SCX_REF:-v1.1.5}"
SCX_SCHEDS="${SCX_SCHEDS:-scx_lavd scx_cosmos scx_flash}"
OUT_DIR="${OUT_DIR:-$PWD/out-scx}"
WORK_DIR="${WORK_DIR:-/tmp/d7-scx-build}"
MUSL_DEPS="${MUSL_DEPS:-/tmp/musl-deps}"

echo "=== D7 scx ARM64 static build ==="
echo "SCX_REF=$SCX_REF"
echo "SCX_SCHEDS=$SCX_SCHEDS"
echo "OUT_DIR=$OUT_DIR"

mkdir -p "$OUT_DIR" "$WORK_DIR" "$MUSL_DEPS"

echo "=== Extracting ARM64 musl static libs (libelf/zlib/zstd/argp/obstack) ==="
docker run --rm -e OUT_UID="$(id -u)" -e OUT_GID="$(id -g)" -v "$MUSL_DEPS:/out" alpine:3.20 sh -c '
  set -eu
  apk add --no-cache \
    musl-dev \
    elfutils-dev \
    zlib-dev zlib-static \
    zstd-dev zstd-static \
    argp-standalone \
    musl-obstack-dev \
    linux-headers \
    pkgconf
  apk add --no-cache libelf-static || true
  mkdir -p /out/lib /out/elf-inc /out/uapi-inc /out/lib/pkgconfig
  cp -a /usr/lib/libelf*.a /usr/lib/libz.a /lib/libz.a /usr/lib/libzstd.a /usr/lib/libargp.a /usr/lib/libobstack.a /out/lib/ 2>/dev/null || true
  cp -a /usr/include/elf.h /usr/include/gelf.h /usr/include/libelf.h /usr/include/nlist.h \
        /usr/include/elfutils /usr/include/zlib.h /usr/include/zconf.h /usr/include/zstd*.h \
        /out/elf-inc/ 2>/dev/null || true
  cp -a /usr/include/asm /usr/include/asm-generic /usr/include/linux \
        /out/uapi-inc/ 2>/dev/null || true
  cp -a /usr/lib/pkgconfig/libelf.pc /usr/lib/pkgconfig/zlib.pc /usr/lib/pkgconfig/libzstd.pc /out/lib/pkgconfig/ 2>/dev/null || true
  ls -la /out/lib /out/lib/pkgconfig
  test -f /out/lib/libelf.a
  test -f /out/lib/libz.a
  test -f /out/lib/libzstd.a
  test -f /out/elf-inc/elf.h
  test -f /out/elf-inc/gelf.h
  test -f /out/uapi-inc/asm/unistd.h
  test -f /out/uapi-inc/asm/types.h
  if ! grep -q "Elf64_Relr" /out/elf-inc/elf.h; then
    printf "\n#ifndef Elf64_Relr\ntypedef Elf64_Xword Elf64_Relr;\ntypedef Elf32_Word Elf32_Relr;\n#endif\n" >> /out/elf-inc/elf.h
  fi
  chown -R "$OUT_UID:$OUT_GID" /out
'

for pc in "$MUSL_DEPS"/lib/pkgconfig/*.pc; do
  [ -f "$pc" ] || continue
  sed -i \
    -e "s|^prefix=.*|prefix=$MUSL_DEPS|g" \
    -e "s|^exec_prefix=.*|exec_prefix=$MUSL_DEPS|g" \
    -e "s|^libdir=.*|libdir=$MUSL_DEPS/lib|g" \
    -e "s|^includedir=.*|includedir=$MUSL_DEPS/elf-inc|g" \
    -e "s|/usr/lib|$MUSL_DEPS/lib|g" \
    -e "s|/usr/include|$MUSL_DEPS/elf-inc|g" \
    "$pc"
done

echo "=== libelf.pc ==="
cat "$MUSL_DEPS/lib/pkgconfig/libelf.pc" || true
echo "=== pkg-config static check ==="
PKG_CONFIG_LIBDIR="$MUSL_DEPS/lib/pkgconfig" pkg-config --static --libs libelf zlib libzstd || true

echo "=== Cloning sched-ext/scx ($SCX_REF) ==="
SCX_SRC="$WORK_DIR/scx"
rm -rf "$SCX_SRC"
git clone --depth 1 --branch "$SCX_REF" https://github.com/sched-ext/scx.git "$SCX_SRC"
SCX_SHA="$(git -C "$SCX_SRC" rev-parse HEAD)"
echo "SCX_SHA=$SCX_SHA"

LIBGCC_DIR="$(dirname "$(musl-gcc -print-libgcc-file-name)")"
cat > "$MUSL_DEPS/musl-ld-wrap.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
exec musl-gcc -fno-lto -fno-use-linker-plugin -L$MUSL_DEPS/lib -L$LIBGCC_DIR "\$@" -Wl,--start-group -lelf -lz -lzstd -lobstack -largp -lc -lgcc -Wl,--end-group
EOF
chmod +x "$MUSL_DEPS/musl-ld-wrap.sh"

export BPF_CLANG="${BPF_CLANG:-clang-22}"
export CC_aarch64_unknown_linux_musl="${CC_aarch64_unknown_linux_musl:-musl-gcc}"
export AR_aarch64_unknown_linux_musl="${AR_aarch64_unknown_linux_musl:-llvm-ar-22}"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER="$MUSL_DEPS/musl-ld-wrap.sh"
export PKG_CONFIG_ALLOW_CROSS=1
export PKG_CONFIG_ALL_STATIC=1
export PKG_CONFIG_SYSROOT_DIR=/
export PKG_CONFIG_LIBDIR="$MUSL_DEPS/lib/pkgconfig"
export LIBBPF_SYS_EXTRA_CFLAGS="-I$MUSL_DEPS/elf-inc -idirafter $MUSL_DEPS/uapi-inc"
export CFLAGS_aarch64_unknown_linux_musl="-I$MUSL_DEPS/elf-inc -idirafter $MUSL_DEPS/uapi-inc"
unset RUSTFLAGS || true
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS="-C target-feature=+crt-static -L native=$MUSL_DEPS/lib"

echo "=== Toolchain versions ==="
"$BPF_CLANG" --version
rustc --version
cargo --version
"$CC_aarch64_unknown_linux_musl" --version

PKG_ARGS=()
for s in $SCX_SCHEDS; do
  PKG_ARGS+=(-p "$s")
done

echo "=== Building: ${PKG_ARGS[*]} ==="
cd "$SCX_SRC"
cargo build --release --locked --target aarch64-unknown-linux-musl "${PKG_ARGS[@]}"

echo "=== Packaging & offline gates ==="
BUILD_INFO="$OUT_DIR/build-info.txt"
{
  echo "scx_ref=$SCX_REF"
  echo "scx_sha=$SCX_SHA"
  echo "arch=aarch64-unknown-linux-musl"
  echo "bpf_clang=$($BPF_CLANG --version | head -n1)"
  echo "rustc=$(rustc --version)"
  echo "cargo=$(cargo --version)"
  echo "build_time_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "scheds=$SCX_SCHEDS"
} > "$BUILD_INFO"

for s in $SCX_SCHEDS; do
  SRC_BIN="$SCX_SRC/target/aarch64-unknown-linux-musl/release/$s"
  DST_BIN="$OUT_DIR/$s"
  test -f "$SRC_BIN"
  cp "$SRC_BIN" "$DST_BIN"
  llvm-strip-22 --strip-debug "$DST_BIN"
  chmod 0755 "$DST_BIN"

  FILE_OUT="$(file "$DST_BIN")"
  echo "--- Gate: $s ---"
  echo "$FILE_OUT"
  echo "$FILE_OUT" | grep -q "ARM aarch64"
  echo "$FILE_OUT" | grep -qE "statically linked|static-pie linked"

  if readelf -d "$DST_BIN" 2>/dev/null | grep -q "(NEEDED)"; then
    echo "ERROR: $s has dynamic NEEDED entries:" >&2
    readelf -d "$DST_BIN" | grep "(NEEDED)" >&2
    exit 1
  fi
  if readelf -l "$DST_BIN" 2>/dev/null | grep -q "INTERP"; then
    echo "ERROR: $s has PT_INTERP:" >&2
    readelf -l "$DST_BIN" | grep "INTERP" >&2
    exit 1
  fi

  VER_OUT="$("$DST_BIN" --version 2>&1)"
  echo "version: $VER_OUT"
  test -n "$VER_OUT"
  HELP_OUT="$("$DST_BIN" --help 2>&1 || true)"
  echo "$HELP_OUT" | grep -qi "usage:"
  echo "$s size=$(stat -c%s "$DST_BIN") sha256=$(sha256sum "$DST_BIN" | awk '{print $1}')" >> "$BUILD_INFO"
done

(
  cd "$OUT_DIR"
  sha256sum $SCX_SCHEDS > SHA256SUMS
  echo "=== SHA256SUMS ==="
  cat SHA256SUMS
  echo "=== build-info.txt ==="
  cat build-info.txt
)
