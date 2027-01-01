#!/usr/bin/env bash
# 一键构建「小说阅读器」App → ldid 签名 → 打包成 小说阅读器.ipa
# 用法：  bash NovelReader/build.sh          （在任意目录执行都可以）
# 产物：  NovelReader/小说阅读器.ipa
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"       # .../NovelReader
SRC="$ROOT/src"
TOOLS="$ROOT/../build"                       # 复用「远程打印」项目里的工具链
SDK="$TOOLS/iPhoneOS16.5.sdk"
ZIG="$TOOLS/zigpkg/ziglang/zig"
LDID="$TOOLS/tools/ldid"

CC_OPTS=(-target aarch64-ios.14.0 -isysroot "$SDK" -I "$SDK/usr/include" -L "$SDK/usr/lib"
         -F "$SDK/System/Library/Frameworks" -fobjc-arc -O2 -w -Wl,-headerpad,0x1000
         -framework UIKit -framework Foundation -framework CoreText
         -framework CoreGraphics -framework QuartzCore -framework AVFoundation
         -framework MediaPlayer -framework CoreMedia -framework SystemConfiguration)

cd "$SRC"

echo "[1/3] compile NovelReader"
"$ZIG" cc "${CC_OPTS[@]}" -o NovelReader.unsigned main.m

echo "[2/3] ldid sign (ent.plist)"
cp NovelReader.unsigned NovelReader && "$LDID" -S"$ROOT/ent.plist" NovelReader

echo "[3/3] package ipa"
cd "$ROOT"
rm -rf Payload
mkdir -p Payload/NovelReader.app
cp src/NovelReader Info.plist AppIcon*.png Payload/NovelReader.app/
cp -R Preload Payload/NovelReader.app/Preload
cp -R Illust Payload/NovelReader.app/Illust
printf 'APPL????' > Payload/NovelReader.app/PkgInfo
chmod 755 Payload/NovelReader.app/NovelReader
rm -f 小说阅读器.ipa
zip -qr 小说阅读器.ipa Payload
ls -la 小说阅读器.ipa
echo "BUILD_OK"