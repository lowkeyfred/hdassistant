#!/bin/sh
# Builds static OpenSSL for aarch64 OpenHarmony (libcrypto.a, libssl.a and headers) into
# Native/third_party/openssl/{include,lib}. Run once before building the HAP or the CLI.
#
#   scripts/build-openssl.sh
#
# Env: OHOS_NDK_HOME (default: deveco_tools musl-native NDK), OPENSSL_TARBALL (use a local
#      openssl-3.5.0.tar.gz instead of downloading), JOBS
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
NDK="${OHOS_NDK_HOME:-$HOME/.local/opt/deveco_tools/sdk/default/openharmony/native}"
VERSION=3.5.0
URL="https://github.com/openssl/openssl/releases/download/openssl-$VERSION/openssl-$VERSION.tar.gz"
SHA256=344d0a79f1a9b08029b0744e2cc401a43f9c90acd1044d09a530b4885a8e9fc0
WORK="$ROOT/build/openssl"
OUT="$ROOT/Native/third_party/openssl"
LLVM="$NDK/llvm/bin"

die() {
  printf 'build-openssl: %s\n' "$*" >&2
  exit 1
}

[ -x "$LLVM/aarch64-unknown-linux-ohos-clang" ] || die "找不到 NDK 编译器：$LLVM（设置 OHOS_NDK_HOME）"
command -v perl >/dev/null 2>&1 || die "需要 perl"
command -v make >/dev/null 2>&1 || die "需要 make"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    openssl dgst -sha256 -r "$1" | cut -d' ' -f1
  fi
}

mkdir -p "$WORK"
TARBALL="${OPENSSL_TARBALL:-$WORK/openssl-$VERSION.tar.gz}"
if [ ! -f "$TARBALL" ]; then
  echo "==> 下载 openssl-$VERSION"
  if command -v curl >/dev/null 2>&1; then
    curl -fL -o "$TARBALL.part" "$URL"
  else
    wget -O "$TARBALL.part" "$URL"
  fi
  mv -f "$TARBALL.part" "$TARBALL"
fi
[ "$(sha256_of "$TARBALL")" = "$SHA256" ] || die "sha256 不匹配：$TARBALL"

SRC="$WORK/openssl-$VERSION"
rm -rf "$SRC"
tar -xzf "$TARBALL" -C "$WORK"

echo "==> 编译 libcrypto.a / libssl.a"
cd "$SRC"
./Configure linux-aarch64 no-shared no-tests no-docs no-apps -D__OHOS__ \
  CC="$LLVM/aarch64-unknown-linux-ohos-clang" AR="$LLVM/llvm-ar" RANLIB="$LLVM/llvm-ranlib" >/dev/null
make -j"${JOBS:-4}" build_libs >/dev/null

rm -rf "$OUT/include" "$OUT/lib"
mkdir -p "$OUT/include" "$OUT/lib"
cp -R include/openssl "$OUT/include/"
cp -f libcrypto.a libssl.a "$OUT/lib/"
echo "==> 已生成 $OUT/{include,lib}"
