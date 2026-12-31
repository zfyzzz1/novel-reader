# novel-reader — 小说阅读器 iOS 模拟器 CI

用 GitHub Actions 的免费 macOS 机器 + iOS 模拟器，把自研的「小说阅读器」App（单文件 Objective-C，`NovelReader/src/main.m`）跑起来、自动走一遍主流程并截图。

- `NovelReader/` — App 源码、Info.plist、图标、预装书（Preload）与插图（Illust）
- `scripts/build_sim.sh` — 在 macOS 上用 `xcrun --sdk iphonesimulator clang` 编译 arm64-apple-ios14.0-simulator 版本并打包成 `NovelReader.app`
- `uitests/` — XCUITest 工程（xcodegen 生成），在模拟器里自动点书架、翻页、开目录、换背景、锁定、打开插图版
- `.github/workflows/ios-sim.yml` — 工作流：编译 → 建并启动模拟器 → 安装启动截图 → XCUITest 自动操作 → 上传截图/日志

每次运行结束后，在 Actions 的 `simulator-screens` artifact 里可以看到模拟器截图和日志。
