#!/usr/bin/env bash
# 在 macOS 机器（GitHub Actions 的 macos-15 arm64 runner）上
# 把 NovelReader 编译成 iOS 模拟器版 NovelReader.app（arm64 apple-ios-simulator，无需真机签名）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/NovelReader/src/main.m"
OUT="$ROOT/build_sim"
APP="$OUT/NovelReader.app"
SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"

echo "SDK=$SDK"
rm -rf "$OUT"
mkdir -p "$APP"

echo "[1/4] clang 编译（target arm64-apple-ios14.0-simulator）"
xcrun --sdk iphonesimulator clang \
  -target arm64-apple-ios14.0-simulator \
  -isysroot "$SDK" \
  -fobjc-arc -O2 -w \
  -framework UIKit -framework Foundation -framework CoreText -framework CoreGraphics \
  -framework QuartzCore -framework AVFoundation -framework MediaPlayer -framework CoreMedia \
  -framework SystemConfiguration \
  -o "$APP/NovelReader" "$SRC"

echo "[2/4] Info.plist（改成模拟器平台）"
cp "$ROOT/NovelReader/Info.plist" "$APP/Info.plist"
plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$APP/Info.plist" || true
plutil -replace DTPlatformName -string "iphonesimulator" "$APP/Info.plist" || true
plutil -remove DTPlatformVersion "$APP/Info.plist" || true
plutil -remove DTSDKName "$APP/Info.plist" || true
plutil -remove DTXcode "$APP/Info.plist" || true
plutil -remove DTXcodeBuild "$APP/Info.plist" || true
plutil -remove DTCompiler "$APP/Info.plist" || true

echo "[3/4] 拷贝资源（图标 / Preload / Illust）"
cp "$ROOT"/NovelReader/AppIcon*.png "$APP/"
cp -R "$ROOT/NovelReader/Preload" "$APP/Preload"
cp -R "$ROOT/NovelReader/Illust" "$APP/Illust"
printf 'APPL????' > "$APP/PkgInfo"
chmod 755 "$APP/NovelReader"

echo "[4/4] ad-hoc 签名（模拟器只要求 ad-hoc，不校验真机证书）"
codesign --force --sign - "$APP"

echo "== 产物 =="
file "$APP/NovelReader"
du -sh "$APP"
echo "BUILD_SIM_OK"
