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

cd "$SRC"
# HarmonyOS PC 上 OpenSSL 会判定 CPU 支持 SVE（musl 下走 SIGILL 探测，探测指令能执行；AT_HWCAP 也是
# 0xffffffff），但 SVE 汇编实际执行时 SIGILL（ChaCha20_ctr32_sve）。去掉两条路径里的 SVE / SVE2 检测，
# 其余硬件加速（NEON、AES、SHA）照常。
sed -e 's/OPENSSL_armcap_P |= ARMV8_SVE;/(void)0; \/\* HDA: SVE disabled \*\//' \
    -e 's/OPENSSL_armcap_P |= ARMV8_SVE2;/(void)0; \/\* HDA: SVE2 disabled \*\//' \
    -e 's/OPENSSL_armcap_P |= arm_probe_for(_armv8_sve_probe, ARMV8_SVE);/(void)0; \/\* HDA: SVE disabled \*\//' \
    -e 's/OPENSSL_armcap_P |= arm_probe_for(_armv8_sve2_probe, ARMV8_SVE2);/(void)0; \/\* HDA: SVE2 disabled \*\//' \
    crypto/armcap.c > crypto/armcap.c.hda && mv -f crypto/armcap.c.hda crypto/armcap.c
[ "$(grep -c "HDA: SVE" crypto/armcap.c)" = 4 ] || die "未能修改 crypto/armcap.c"

echo "==> 编译 libcrypto.a / libssl.a"
./Configure linux-aarch64 no-shared no-tests no-docs no-apps -D__OHOS__ \
  CC="$LLVM/aarch64-unknown-linux-ohos-clang" AR="$LLVM/llvm-ar" RANLIB="$LLVM/llvm-ranlib" >/dev/null
make -j"${JOBS:-4}" build_libs >/dev/null

rm -rf "$OUT/include" "$OUT/lib"
mkdir -p "$OUT/include" "$OUT/lib"
cp -R include/openssl "$OUT/include/"
cp -f libcrypto.a libssl.a "$OUT/lib/"
echo "==> 已生成 $OUT/{include,lib}"
