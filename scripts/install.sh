#!/bin/sh
# 鸿蒙调试助手（HDA）一键安装：
#
#   wget -O - "https://api.gitcode.com/api/v5/repos/autoend/hdassistant/raw/install.sh?ref=dist" | sh
#   sh install.sh [--no-browser] [-v] [local.hap]
#
# Downloads the hda CLI (hda-cli-aarch64 + the `hda` entry script) into a temp folder and runs
# `hda self-install`: log in to the DevEco account, sign the HDA HAP with a one-off debug
# certificate (deleted afterwards, cloud + local) and install it with bm. When this PC is not yet
# registered to the account, `hda` asks for the wireless-debugging port. The CLI is removed
# afterwards.
#
# Release files live on the `dist` branch; raw.gitcode.com refuses binaries, so they are fetched
# through the GitCode API (the system toybox wget handles it).
#
# Env: HDA_DIST_BASE ({file} is replaced by the file name), HDA_TMPDIR
set -eu

# 默认值单独放：写在 ${…:-…} 里，{file} 的右括号会提前结束参数展开
DEFAULT_BASE='https://api.gitcode.com/api/v5/repos/autoend/hdassistant/raw/{file}?ref=dist'
BASE="${HDA_DIST_BASE:-$DEFAULT_BASE}"

die() {
  printf 'hda-install: %s\n' "$*" >&2
  exit 1
}

dist_url() {
  case "$BASE" in
    *'{file}'*) printf '%s' "$BASE" | sed "s#{file}#$1#" ;;
    *) printf '%s/%s' "${BASE%/}" "$1" ;;
  esac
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
WORK="$HDA_TMPDIR/bootstrap.$$"
mkdir -p "$WORK" || die "无法创建 $WORK"
trap 'rm -rf "$WORK"' EXIT INT TERM

echo "==> 下载 hda 命令行工具"
for file in hda-cli-aarch64 hda; do
  fetch "$(dist_url "$file")" "$WORK/$file.part" || die "下载失败: $(dist_url "$file")"
  mv -f "$WORK/$file.part" "$WORK/$file"
done
chmod 700 "$WORK/hda-cli-aarch64" "$WORK/hda"
export HDA_CLI="$WORK/hda-cli-aarch64"

# With `... | sh` our stdin is this script; hand the terminal to the CLI so the user can paste a
# tempToken manually if the browser callback cannot reach it (hda asks for the port via /dev/tty).
if (exec </dev/tty) 2>/dev/null; then
  sh "$WORK/hda" self-install "$@" </dev/tty
else
  sh "$WORK/hda" self-install "$@" </dev/null
fi
