# novel-reader — 小说阅读器（iOS App + 源码）

自研的「小说阅读器」iPhone App：单文件 Objective-C（`NovelReader/src/main.m`），TrollStore 自签安装，最低 iOS 14。
功能：书架、TXT 导入、分页阅读、目录跳章、换背景/调字号、锁定翻页、长按解锁、朗读、插图版；预装《蛊真人》《蛊真人（插图版）》两本书和 175 张插图。

## 目录

| 路径 | 说明 |
| --- | --- |
| `dist/小说阅读器.ipa` | 打包好的 App（**v1.9.1 / build 19**，真机 arm64，未签名，用 TrollStore 安装） |
| `NovelReader/src/main.m` | App 源码 |
| `NovelReader/Info.plist`、`ent.plist`、`AppIcon*.png` | 配置、签名权限与图标 |
| `NovelReader/Preload/` | 预装的两本书 TXT（《蛊真人》《蛊真人（插图版）》） |
| `NovelReader/Illust/` | 插图版 175 张插图 |
| `NovelReader/build.sh`、`gen_icon.py` | 真机版一键构建脚本（zig cc → ldid 签名 → ipa）与图标生成脚本 |
| `scripts/build_sim.sh` | 模拟器版构建脚本（macOS `xcrun --sdk iphonesimulator clang`，arm64-apple-ios14.0-simulator） |
| `uitests/` | XCUITest 自动化测试工程（xcodegen 生成） |
| `.github/workflows/ios-sim.yml` | GitHub Actions 模拟器 CI：编译 → 建模拟器 → 安装启动 → XCUITest 走主流程 → 上传截图/日志 |

## 模拟器 CI

用 GitHub Actions 的免费 macOS 机器 + iOS 模拟器，自动走一遍主流程并截图（书架 → 翻页 → 菜单 → 目录跳章 → 换背景/字号 → 锁定 → 插图版）。
每次运行结束后，在 Actions 的 `simulator-screens` artifact 里能看到截图和日志。

## 重新构建真机 IPA

`NovelReader/build.sh` 依赖 `../build`（「远程打印」项目目录，见仓库 `remote-print`）里的工具链，这些文件体积大、未入库：

- `build/iPhoneOS16.5.sdk/` — iPhoneOS 16.5 SDK
- `build/zigpkg/ziglang/zig` — zig cc 交叉编译工具链
- `build/tools/ldid` — 签名工具

放好后执行 `bash NovelReader/build.sh`，产物为 `NovelReader/小说阅读器.ipa`。
