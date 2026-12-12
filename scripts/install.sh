#!/usr/bin/env bash
# 给已安装的 UURemote.app 装上 uu-enhance（注入 dylib + 重签），可回滚。
# 用法：bash scripts/install.sh [App 路径]（默认 /Applications/UURemote.app）
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
APP=${1:-/Applications/UURemote.app}
BAK=""
# 系统装的应用通常属于 root，普通用户改不动。改不动就退到 ~/Applications 做一份
# 打好的副本（同一个 bundle id，两份可共存，原版完全不动）。
# 副本每次都从原版全新复制，所以不需要留备份（避免应用程序文件夹里多出同名副本）。
if [ ! -w "$APP/Contents" ]; then
  ALT="$HOME/Applications/UU远程（增强）.app"
  echo "目标不可写（多半是 root 装的），改用副本：${ALT}"
  rm -rf "$ALT"
  cp -R "$APP" "$ALT"
  APP="$ALT"
  # 启动台/Finder 里显示成「UU远程（增强）」，和原版区分
  PL="$ALT/Contents/Info.plist"
  for k in CFBundleDisplayName CFBundleName; do
    /usr/libexec/PlistBuddy -c "Set :$k UU远程（增强）" "$PL" 2>/dev/null \
      || /usr/libexec/PlistBuddy -c "Add :$k string UU远程（增强）" "$PL" 2>/dev/null || true
  done
  # 本地化 InfoPlist.strings 会盖掉 Info.plist 的显示名：不改这里，应用库/Finder 里
  # 两个包会同时叫「UU远程」，根本分不出哪个是增强版。
  # 注意：这些 .strings 是 UTF-16 文本，plutil -replace 不认（会报 OpenStep 转换失败），
  # 只能按文本改。
  for f in "$ALT/Contents/Resources/en.lproj/InfoPlist.strings" \
           "$ALT/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"; do
    [ -f "$f" ] || continue
    /usr/bin/python3 - "$f" <<'PYSTR' || true
import re, sys
path = sys.argv[1]
raw = open(path, "rb").read()
text = raw.decode("utf-16")
for key in ("CFBundleDisplayName", "CFBundleName"):
    text = re.sub(r'("%s"\s*=\s*)"[^"]*";' % key, r'\1"UU远程（增强）";', text)
open(path, "wb").write(text.encode("utf-16"))
PYSTR
  done
else
  # 原位安装要备份原版；点号开头，Finder / 启动台里不显示
  BAK="$(dirname "$APP")/.$(basename "$APP").uu-enhance.orig"
fi
DYLIB="$ROOT/build/libuuenhance.dylib"
EXP="$ROOT/scripts/uuenhance.entitlements"

[ -d "$APP" ] || { echo "找不到 ${APP}"; exit 1; }
[ -f "$DYLIB" ] || { echo "先跑 bash scripts/build.sh"; exit 1; }

if [ -n "$BAK" ]; then
  if [ -d "$BAK" ]; then
    echo "已存在备份 ${BAK}（重复安装会基于备份重建）"
  else
    echo "备份原版 -> ${BAK}"
    cp -R "$APP" "$BAK"
    xattr -cr "$BAK" 2>/dev/null || true
  fi
  echo "同步原版文件 -> 工作副本"
  rsync -a --delete "$BAK/" "$APP/"
else
  echo "工作副本已从原版全新重建"
fi

echo "放入 dylib"
mkdir -p "$APP/Contents/Frameworks"
cp "$DYLIB" "$APP/Contents/Frameworks/libuuenhance.dylib"
codesign --force --sign - "$APP/Contents/Frameworks/libuuenhance.dylib"

echo "注入加载项"
python3 tools/add_dylib.py "$APP/Contents/MacOS/UURemote" @rpath/libuuenhance.dylib

# 让客户端的响应验签恒通过（服务端回包带 x-param-sign，改过的 body 否则会被丢掉）
python3 tools/patchsig.py patch "$APP/Contents/MacOS/UURemote" || true

echo "重签（ad-hoc，带关闭库校验与 JIT 权限）"
codesign --force --deep --sign - --entitlements "$EXP" "$APP"
codesign --verify --deep --verbose=2 "$APP"

echo
echo "完成。启动方式："
echo "  open \"$APP\"                      # 正常启动（默认 observe 模式，只写日志）"
echo "  UUE_MODE=patch open \"$APP\"        # 启用已定位的功能补丁"
echo "日志：/tmp/uuenhance.log    清点：UUE_DUMP=1 启动后写 /tmp/uuenhance-dump.txt"
echo "卸载：bash scripts/uninstall.sh \"$APP\""
# 改过 Info.plist / 本地化名后主动刷一次索引，Finder、应用库、启动台才会立刻改名
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
[ -x "$LSREG" ] && "$LSREG" -f "$APP" >/dev/null 2>&1 || true
mdimport -f "$APP" >/dev/null 2>&1 || true
