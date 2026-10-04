#!/bin/sh
# hda: terminal entry for the hda CLI (hda-cli-aarch64).
#
#   hda install <hap|url> [options]      sign, then install on this PC with bm
#   hda self-install [hap|url] [options]
#   hda install <hap> --target <ip:port> install through hdc instead (remote devices)
#
# bm only works when started straight from the terminal's shell; started by the self-signed CLI
# binary it fails ("failed to execute your command"). So the binary only signs (--keep-signed)
# and this script runs `bm install -p`. bm hands the path to the system bundle service, which
# cannot see the terminal sandbox: the signed HAP is staged in a user directory.
#
# Env: HDA_CLI (path of hda-cli-aarch64; default: next to this script), HDA_HDC_TARGET
set -u

BIN="${HDA_CLI:-$(dirname "$0")/hda-cli-aarch64}"
[ -x "$BIN" ] || { printf 'hda: 找不到 CLI: %s\n' "$BIN" >&2; exit 1; }

command_name="${1:-}"
via_hdc=0
[ -n "${HDA_HDC_TARGET:-}" ] && via_hdc=1
for arg in "$@"; do
  case "$arg" in
    --target | --keep-signed) via_hdc=1 ;;  # hdc install, or the caller wants the signed file
  esac
done

case "$command_name" in
  install | self-install) ;;
  *) exec "$BIN" "$@" ;;
esac
[ "$via_hdc" = 1 ] && exec "$BIN" "$@"

stage_dir="$HOME/Download/hda-cli"
staged="$stage_dir/signed-$$.hap"
mkdir -p "$stage_dir" || { printf 'hda: 无法创建 %s\n' "$stage_dir" >&2; exit 1; }
trap 'rm -f "$staged"; rmdir "$stage_dir" 2>/dev/null' EXIT INT TERM

"$BIN" "$@" --keep-signed "$staged" || exit $?
echo "==> bm install"
out=$(bm install -p "$staged" 2>&1)
printf '%s\n' "$out"
case "$out" in
  *successfully*) exit 0 ;;
esac
printf 'hda: bm 安装失败。如果本机还没登记到开发者账号，请先运行一次: hda install <hap> --target <本机调试端口>\n' >&2
exit 1
