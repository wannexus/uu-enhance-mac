#!/usr/bin/env bash
# 还原被 uu-enhance 改过的 App。
set -euo pipefail
APP=${1:-/Applications/UURemote.app}
BAK="$APP.uu-enhance.orig"
[ -d "$BAK" ] || { echo "没有备份 $BAK，无需还原"; exit 0; }
rm -rf "$APP"
cp -R "$BAK" "$APP"
echo "已还原 $APP"
codesign --verify --deep --verbose=2 "$APP" 2>&1 | tail -2
