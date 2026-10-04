#!/bin/sh
# Builds the hda CLI (aarch64 OpenHarmony ELF), self-signs it and stages release assets.
#
#   scripts/build-hda-cli.sh            -> build/hda-cli/dist/hda-cli-aarch64
#   HDA_HAP=<unsigned.hap> scripts/build-hda-cli.sh
#                                        -> also stages hda-unsigned.hap(.sha256)
#
# Env: OHOS_NDK_HOME (default: deveco_tools musl-native NDK), ELF_SELF_SIGN, JOBS
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
NDK="${OHOS_NDK_HOME:-$HOME/.local/opt/deveco_tools/sdk/default/openharmony/native}"
BUILD_DIR="${BUILD_DIR:-$ROOT/build/hda-cli}"
DIST_DIR="$BUILD_DIR/dist"
ELF_SELF_SIGN="${ELF_SELF_SIGN:-$HOME/.local/opt/command-line-tools/tools/elf-self-sign.ts}"
CMAKE="$NDK/build-tools/cmake/bin/cmake"
NINJA="$NDK/build-tools/cmake/bin/ninja"

[ -x "$CMAKE" ] || { echo "cmake not found: $CMAKE (set OHOS_NDK_HOME)" >&2; exit 1; }

"$CMAKE" -S "$ROOT/Native/hda_cli" -B "$BUILD_DIR" -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$NINJA" \
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/ohos.toolchain.cmake" \
  -DOHOS_ARCH=arm64-v8a \
  -DOHOS_STL=c++_static \
  -DCMAKE_BUILD_TYPE=Release
"$CMAKE" --build "$BUILD_DIR" -j"${JOBS:-4}"

# 随 HAP 分发的 hnp 里用的副本：只裁剪，不自签名（HAP 签名时统一做代码签名）
"$NDK/llvm/bin/llvm-strip" --strip-unneeded -o "$BUILD_DIR/hda-cli-hnp" "$BUILD_DIR/hda"

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"
OUT="$DIST_DIR/hda-cli-aarch64"
cp -f "$BUILD_DIR/hda" "$OUT"
"$NDK/llvm/bin/llvm-strip" --strip-unneeded "$OUT"
# The OHOS lld reserves a 20 KiB non-alloc .codesign placeholder; elf-self-sign expects to
# add its own 4 KiB section, so drop the placeholder first.
"$NDK/llvm/bin/llvm-objcopy" --remove-section=.codesign "$OUT"
node "$ELF_SELF_SIGN" sign "$OUT"
node "$ELF_SELF_SIGN" verify "$OUT"
chmod 755 "$OUT"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    openssl dgst -sha256 -r "$1" | cut -d' ' -f1
  fi
}

sha256_of "$OUT" > "$OUT.sha256"
if [ -n "${HDA_HAP:-}" ]; then
  cp -f "$HDA_HAP" "$DIST_DIR/hda-unsigned.hap"
  sha256_of "$DIST_DIR/hda-unsigned.hap" > "$DIST_DIR/hda-unsigned.hap.sha256"
fi
cp -f "$ROOT/scripts/install.sh" "$DIST_DIR/install.sh"
cp -f "$ROOT/scripts/hda" "$DIST_DIR/hda"
chmod 755 "$DIST_DIR/hda"

echo "release assets in $DIST_DIR:"
ls -l "$DIST_DIR"
