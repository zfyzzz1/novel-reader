import XCTest

/// 在 iOS 模拟器里驱动「小说阅读器」（com.doubao.novelreader）走一遍主流程并截图。
/// 截图以 XCTAttachment 保存到 xcresult，工作流里用 xcresulttool 导出成 png。
final class MainFlowTests: XCTestCase {

    private let targetBundleID = "com.doubao.novelreader"
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication(bundleIdentifier: targetBundleID)
    }

    private func step(_ text: String) {
        print("STEP >>> \(text)")
        fflush(stdout)
    }

    private func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let att = XCTAttachment(screenshot: shot)
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    private func dumpTree(_ tag: String) {
        step("界面元素树 [\(tag)] >>>\n\(app.debugDescription)")
    }

    func testMainFlow() throws {
        // ---------- 1. 启动 → 书架 ----------
        step("启动 App")
        app.launch()
        sleep(6)
        snap("01_书架")

        let navBar = app.navigationBars["小说阅读器"]
        if navBar.waitForExistence(timeout: 15) {
            step("书架已显示（导航栏「小说阅读器」）")
        } else {
            step("!! 没找到标题为「小说阅读器」的导航栏")
            dumpTree("launch")
        }
        snap("02_书架_稳定")

        let bookA = app.staticTexts["蛊真人"].firstMatch
        let bookB = app.staticTexts["蛊真人（插图版）"].firstMatch
        step("书架上《蛊真人》exists=\(bookA.exists)，《蛊真人（插图版）》exists=\(bookB.exists)")

        // ---------- 2. 打开第一本书 ----------
        if bookA.waitForExistence(timeout: 10) {
            bookA.tap()
        } else {
            step("!! 书架没找到《蛊真人》，改点第一个 cell")
            let cell = app.tables.cells.element(boundBy: 0)
            if cell.exists { cell.tap() }
        }
        sleep(5)
        snap("03_正文_打开")

        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.55))
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.55))

        // ---------- 3. 右点翻页 ×3 ----------
        for i in 1...3 {
            right.tap()
            sleep(2)
            snap("04_下一页_\(i)")
        }

        // ---------- 4. 左点回退一页 ----------
        left.tap()
        sleep(2)
        snap("05_上一页")

        // ---------- 5. 目录 ----------
        let catalog = app.buttons["目录"]
        if catalog.waitForExistence(timeout: 5) {
            catalog.tap()
            sleep(3)
            snap("06_目录")
            let cells = app.tables.cells
            step("目录页 cell 数量=\(cells.count)")
            if cells.count > 3 {
                cells.element(boundBy: 3).tap()
                sleep(3)
                snap("07_目录跳转后")
            } else {
                step("!! 目录 cell 太少")
                dumpTree("catalog")
            }
        } else {
            step("!! 没找到「目录」按钮")
            dumpTree("reader")
        }

        // ---------- 6. 换背景 ----------
        let themeBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '背景'")).firstMatch
        if themeBtn.exists {
            themeBtn.tap()
            sleep(2)
            snap("08_换个背景")
        } else {
            step("!! 没找到「背景·…」按钮")
        }

        // ---------- 7. 锁定后点屏幕中间也能翻页 ----------
        let lockBtn = app.buttons["锁定"]
        if lockBtn.exists {
            lockBtn.tap()
            sleep(1)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()
            sleep(2)
            snap("09_锁定后点中间翻页")
            let lockedBtn = app.buttons["已锁定"]
            if lockedBtn.exists {
                lockedBtn.tap()
                sleep(1)
            }
        } else {
            step("!! 没找到「锁定」按钮")
        }

        // ---------- 8. 返回书架 ----------
        let back = app.buttons["‹ 返回"]
        if back.exists {
            back.tap()
            sleep(3)
            snap("10_返回书架")
        } else {
            step("!! 没找到「‹ 返回」按钮")
        }

        // ---------- 9. 打开插图版 ----------
        if bookB.exists {
            bookB.tap()
            sleep(6)
            snap("11_插图版_打开")
            right.tap()
            sleep(2)
            snap("12_插图版_下一页1")
            right.tap()
            sleep(2)
            snap("13_插图版_下一页2")
        } else {
            step("!! 没找到《蛊真人（插图版）》")
            dumpTree("bookshelf_again")
        }

        step("主流程结束")
    }
}
