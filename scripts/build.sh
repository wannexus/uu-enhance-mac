#!/usr/bin/env bash
# 构建 uu-enhance-mac 的注入 dylib（universal：arm64 + x86_64）
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${OUT:-build}
VER=$(sed -n 's/^#define UUE_VERSION *"\(.*\)".*/\1/p' src/version.h 2>/dev/null || echo 0.1.0)
mkdir -p "$OUT"

CFLAGS=(-dynamiclib -O2 -fPIC -fobjc-arc -Wall -Wextra -Wno-unused-parameter
        -mmacosx-version-min=11.0 -install_name @rpath/libuuenhance.dylib
        -framework Foundation -framework AppKit -lc++ -Wl,-undefined,dynamic_lookup)
SRCS=(src/dylib.c src/features.c src/hook.c src/inventory.c src/nethook.m src/jsonhook.m src/apphook.m src/diag.m src/uipoke.m src/probe.c)

build_arch() {
  local arch=$1
  clang -arch "$arch" "${CFLAGS[@]}" "${SRCS[@]}" -o "$OUT/libuuenhance-$arch.dylib"
  echo "  编译 $arch ok"
}
build_arch arm64
build_arch x86_64

lipo -create "$OUT/libuuenhance-arm64.dylib" "$OUT/libuuenhance-x86_64.dylib" \
     -output "$OUT/libuuenhance.dylib"
codesign --force --sign - "$OUT/libuuenhance.dylib"
echo "产物：$OUT/libuuenhance.dylib"
lipo -info "$OUT/libuuenhance.dylib"
