#!/usr/bin/env bash
# 还原被 uu-enhance 改过的 App，并清掉安装过程中产生的副本与备份。
set -euo pipefail
APP=${1:-/Applications/UURemote.app}
HID="$(dirname "$APP")/.$(basename "$APP").orig"
ALT="$HOME/Applications/UURemote-enhanced.app"

# 清理历史遗留：可见备份、旧版本的可见备份名
for junk in "$APP.uu-enhance.orig" "$HID" "$ALT.uu-enhance.orig"; do
  [ -e "$junk" ] && { echo "删除备份 $junk"; rm -rf "$junk"; }
done

if [ -d "$HID" ]; then
  rm -rf "$APP"; cp -R "$HID" "$APP"; echo "已还原 $APP"
  codesign --verify --deep --verbose=2 "$APP" 2>&1 | tail -2
elif [ "$APP" = "/Applications/UURemote.app" ]; then
  echo "原版没有被改动，无需还原（增强版是 ~/Applications 下的独立副本）"
fi

if [ -d "$ALT" ]; then
  echo "删除增强副本 $ALT"
  rm -rf "$ALT"
fi
echo "清理完成"
