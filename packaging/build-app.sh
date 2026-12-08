#!/usr/bin/env bash
# 打「UU增强助手.app」+ dmg。产物在 dist/。
#   bash packaging/build-app.sh
# 依赖：仓库已 build（build/libuuenhance.dylib 存在）、证书已生成（certs/）。
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
VERSION=$(sed -n 's/#define UUE_VERSION "\(.*\)"/\1/p' src/version.h)
NAME="UU增强助手"
APP="$ROOT/dist/$NAME.app"
STAGE="$ROOT/dist/stage"
DMG="$ROOT/dist/UU增强助手-${VERSION}.dmg"

[ -f "$ROOT/build/libuuenhance.dylib" ] || { echo "先跑 bash scripts/build.sh"; exit 1; }

rm -rf "$APP" "$STAGE" "$DMG"
mkdir -p "$ROOT/dist"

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
cp "$ROOT/packaging/uu-enhance.icns" "$APP/Contents/Resources/applet.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $NAME" "$APP/Contents/Info.plist" 2>/dev/null || true
for kv in "CFBundleIdentifier:string:com.uuenhance.assistant" \
          "CFBundleShortVersionString:string:$VERSION" \
          "CFBundleVersion:string:$VERSION" \
          "LSMinimumSystemVersion:string:12.0"; do
  k=${kv%%:*}; rest=${kv#*:}; t=${rest%%:*}; v=${rest#*:}
  /usr/libexec/PlistBuddy -c "Set :$k $v" "$APP/Contents/Info.plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :$k $t $v" "$APP/Contents/Info.plist"
done
xattr -cr "$APP"; dot_clean "$APP" >/dev/null 2>&1 || true

echo "4/5 ad-hoc 重签"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1
codesign --verify --deep "$APP" && echo "    签名校验通过"

echo "5/5 打 dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
cp "$ROOT/packaging/使用说明.txt" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "UU远程 增强助手" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo
echo "产物："
echo "  $APP"
echo "  $DMG"
du -sh "$APP" "$DMG" | sed 's/^/  /'
