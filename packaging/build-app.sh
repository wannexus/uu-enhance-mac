#!/usr/bin/env bash
# 打「UU增强助手.app」+ dmg。产物在 dist/。
#   bash packaging/build-app.sh
# 依赖：仓库已 build（build/libuuenhance.dylib 存在）、证书已生成（certs/）。
#
# 关键点：桌面/文档若开了 iCloud「桌面与文档」同步（FileProvider 托管），
# 系统会往 app 根目录塞 com.apple.FinderInfo，codesign 会报
# "resource fork, Finder information, or similar detritus not allowed" 并拒绝签名。
# 所以整条流水线在 /tmp 里完成，签好再 ditto 拷回 dist/。
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
VERSION=$(sed -n 's/#define UUE_VERSION "\(.*\)"/\1/p' src/version.h)
NAME="UU增强助手"
WORK=$(mktemp -d /tmp/uubuild.XXXXXX)
APP="$WORK/$NAME.app"
STAGE="$WORK/stage"
DMG="$WORK/UU增强助手-${VERSION}.dmg"
OUT="$ROOT/dist"

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

[ -f "$ROOT/build/libuuenhance.dylib" ] || { echo "先跑 bash scripts/build.sh"; exit 1; }
[ -n "$VERSION" ] || { echo "读不到版本号（src/version.h）"; exit 1; }

echo "1/5 编译 AppleScript 外壳"
osacompile -o "$APP" "$ROOT/packaging/assistant.applescript"

echo "2/5 塞入运行期资源"
RES="$APP/Contents/Resources"
mkdir -p "$RES/tools" "$RES/scripts" "$RES/build" "$RES/certs"
cp -R "$ROOT/tools/mitm" "$ROOT/tools/pyvendor" "$ROOT"/tools/*.py "$RES/tools/"
cp "$ROOT"/scripts/*.sh "$ROOT/scripts/uuenhance.entitlements" "$RES/scripts/"
cp "$ROOT/packaging/Resources/scripts/assistant-run.sh" "$RES/scripts/"
cp "$ROOT/build/libuuenhance.dylib" "$RES/build/"
[ -f "$ROOT/certs/ca.pem" ] && cp "$ROOT/certs/ca.pem" "$ROOT/certs/leaf.pem" "$ROOT/certs/leaf.key" "$RES/certs/" || true
chmod +x "$RES/scripts/"*.sh

echo "3/5 图标与元信息"
cp "$ROOT/packaging/uu-enhance.icns" "$RES/applet.icns"
PL="$APP/Contents/Info.plist"
setkey() { # key type value
  plutil -replace "$1" -"$2" "$3" "$PL" 2>/dev/null || plutil -insert "$1" -"$2" "$3" "$PL"
}
setkey CFBundleName string "$NAME"
setkey CFBundleDisplayName string "$NAME"
setkey CFBundleIdentifier string com.uuenhance.assistant
setkey CFBundleShortVersionString string "$VERSION"
setkey CFBundleVersion string "$VERSION"
setkey LSMinimumSystemVersion string "12.0"
plutil -lint "$PL" >/dev/null

echo "4/5 ad-hoc 重签"
xattr -cr "$APP" 2>/dev/null || true
dot_clean "$APP" >/dev/null 2>&1 || true
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP" && echo "    签名校验通过"

echo "5/5 打 dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$NAME.app"
cp "$ROOT/packaging/使用说明.txt" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "UU远程 增强助手" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null

mkdir -p "$OUT"
rm -rf "$OUT/UU增强助手-${VERSION}.dmg"
mv "$DMG" "$OUT/"

# 默认不在桌面留 .app：桌面被 Spotlight 索引，会多出一个同名图标（macOS 26+ 的
# 「应用库」就是这么冒重复项的）。需要时加 --keep-app。
if [ "${1:-}" = "--keep-app" ]; then
  rm -rf "$OUT/$NAME.app"
  ditto "$APP" "$OUT/$NAME.app"
fi

echo
echo "产物："
echo "  $OUT/UU增强助手-${VERSION}.dmg"
[ -d "$OUT/$NAME.app" ] && echo "  $OUT/$NAME.app（--keep-app）"
du -sh "$OUT"/UU增强助手-* | sed 's/^/  /'

# 顺手刷新 ~/Applications 里的副本（不在 iCloud 托管目录，xattr 不会回来，签名严格校验能过）
if [ -d "$HOME/Applications" ]; then
  rm -rf "$HOME/Applications/$NAME.app"
  ditto "$APP" "$HOME/Applications/$NAME.app"
  echo
  echo "已刷新：$HOME/Applications/$NAME.app"
  codesign --verify --deep --strict "$HOME/Applications/$NAME.app" && echo "  严格校验通过"
fi
