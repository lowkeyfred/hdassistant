#!/bin/sh
# 鸿蒙调试助手（HDA）一键安装：
#
#   wget -O - https://raw.gitcode.com/autoend/hdassistant/raw/dist/install.sh | sh
#   sh install.sh [--no-browser] [-v] [local.hap]
#
# Downloads the self-signed hda CLI, which logs in to the DevEco account and signs the HDA HAP
# with a one-off debug certificate (deleted afterwards, cloud + local); this script then installs
# it with bm. bm must be started by the shell: started by the self-signed CLI it fails. The signed
# HAP is staged in ~/Download/hda-cli because the system bundle service cannot see the terminal
# sandbox. With --target <port> the CLI installs through hdc instead. The CLI binary is removed
# afterwards.
#
# install.sh, the CLI and the unsigned HAP are published on the `dist` branch and fetched through
# raw.gitcode.com (the system toybox wget handles it).
#
# Everything this script and the CLI create is temporary and lives in one folder:
# $HDA_TMPDIR (default /data/storage/el2/base/cache/hda, cleaned by the system).
#
# Env: HDA_DIST_BASE, HDA_TMPDIR
set -eu

BASE="${HDA_DIST_BASE:-https://raw.gitcode.com/autoend/hdassistant/raw/dist}"
CLI_BASE="$BASE"

die() {
  printf 'hda-install: %s\n' "$*" >&2
  exit 1
}

fetch() {
  if command -v wget >/dev/null 2>&1; then
    wget -O "$2" "$1"
  elif command -v curl >/dev/null 2>&1; then
    curl -fL -o "$2" "$1"
  else
    die "需要 wget 或 curl"
  fi
}

[ "$(uname -m)" = "aarch64" ] || die "仅支持 aarch64 设备"

if [ -z "${HDA_TMPDIR:-}" ]; then
  if [ -d /data/storage/el2/base/cache ]; then
    # Cleaned by the system even if we are killed before our own cleanup runs.
    HDA_TMPDIR=/data/storage/el2/base/cache/hda
  else
    HDA_TMPDIR="$HOME/.cache/hda"
  fi
fi
export HDA_TMPDIR
mkdir -p "$HDA_TMPDIR" || die "无法创建 $HDA_TMPDIR"
BIN="$HDA_TMPDIR/hda-bootstrap.$$"
STAGE_DIR="$HOME/Download/hda-cli"
STAGED="$STAGE_DIR/hda-$$.hap"
trap 'rm -f "$BIN" "$BIN.part" "$STAGED"; rmdir "$STAGE_DIR" 2>/dev/null' EXIT INT TERM

echo "==> 下载 hda CLI"
fetch "$CLI_BASE/hda-cli-aarch64" "$BIN.part" || die "下载失败: $CLI_BASE/hda-cli-aarch64"
mv -f "$BIN.part" "$BIN"
chmod 700 "$BIN"

VIA_HDC=0
[ -n "${HDA_HDC_TARGET:-}" ] && VIA_HDC=1
for arg in "$@"; do
  [ "$arg" = "--target" ] && VIA_HDC=1
done
set -- self-install --release-base "$BASE" "$@"
if [ "$VIA_HDC" = 0 ]; then
  mkdir -p "$STAGE_DIR" || die "无法创建 $STAGE_DIR"
  set -- "$@" --keep-signed "$STAGED"
fi

# With `... | sh` our stdin is this script; hand the terminal to the CLI so the user can
# paste a tempToken manually if the browser callback cannot reach it.
status=0
if (exec </dev/tty) 2>/dev/null; then
  "$BIN" "$@" </dev/tty || status=$?
else
  "$BIN" "$@" </dev/null || status=$?
fi
[ "$status" = 0 ] || exit "$status"
[ "$VIA_HDC" = 1 ] && exit 0

echo "==> bm install"
out=$(bm install -p "$STAGED" 2>&1) || true
printf '%s\n' "$out"
case "$out" in
  *successfully*) exit 0 ;;
esac
die "bm 安装失败。如果本机还没登记到开发者账号，请先运行: sh install.sh --target <本机调试端口>"
