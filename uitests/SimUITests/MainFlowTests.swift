import XCTest

/// 在 iOS 模拟器里驱动「小说阅读器」（com.doubao.novelreader）走一遍主流程并截图。
/// 阅读器里工具栏默认隐藏：点屏幕中间呼出菜单；右 1/3 点下一页；左 1/3 点上一页；长按呼出菜单（锁定时长按=解锁+菜单）。
final class MainFlowTests: XCTestCase {

    private let targetBundleID = "com.doubao.novelreader"
    private var app: XCUIApplication!

    private var center: XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }
    private var right: XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.55)) }
    private var left: XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.55)) }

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

    private func menuVisible() -> Bool {
        return app.buttons["目录"].exists
    }

    /// 菜单不可见时点中间把它叫出来（仅未锁定时用）
    private func ensureMenuShown(_ tag: String) {
        if !menuVisible() {
            center.tap()
            sleep(1)
        }
        if menuVisible() {
            step("[\(tag)] 菜单已显示")
        } else {
            step("!! [\(tag)] 菜单没显示出来")
            dumpTree(tag)
        }
    }

    private func ensureMenuHidden(_ tag: String) {
        if menuVisible() {
            center.tap()
            sleep(1)
        }
        step("[\(tag)] 菜单隐藏后 menuVisible=\(menuVisible())")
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

        // ---------- 5. 点中间呼出菜单 ----------
        center.tap()
        sleep(1)
        snap("06_菜单栏")
        let expectedButtons = ["目录", "朗读", "语音", "‹ 返回", "字号−", "字号＋", "上一章", "下一章", "锁定"]
        for b in expectedButtons {
            step("菜单按钮「\(b)」exists=\(app.buttons[b].exists)")
        }
        let themeBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '背景'")).firstMatch
        step("菜单按钮「背景·…」exists=\(themeBtn.exists) label=\(themeBtn.exists ? themeBtn.label : "-")")

        // ---------- 6. 打开目录并跳到第 6 章 ----------
        let catalog = app.buttons["目录"]
        if catalog.waitForExistence(timeout: 5) {
            catalog.tap()
            sleep(3)
            snap("07_目录")
            let cells = app.tables.cells
            step("目录页 cell 数量=\(cells.count)")
            if cells.count > 5 {
                let target = cells.element(boundBy: 5)
                step("点目录第 6 个 cell：\(target.staticTexts.firstMatch.label)")
                target.tap()
                sleep(3)
                snap("08_目录跳转后")
            } else {
                step("!! 目录 cell 太少")
                dumpTree("catalog")
            }
        } else {
            step("!! 没找到「目录」按钮")
            dumpTree("reader")
        }

        // ---------- 7. 换背景 ×2 和 字号＋ ----------
        ensureMenuShown("theme")
        if themeBtn.exists {
            step("当前背景按钮：\(themeBtn.label)")
            themeBtn.tap()
            sleep(2)
            snap("09_换背景_1")
            let t2 = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '背景'")).firstMatch
            step("换一次后背景按钮：\(t2.exists ? t2.label : "-")")
            if t2.exists {
                t2.tap()
                sleep(2)
                snap("10_换背景_2")
            }
        }
        let fontPlus = app.buttons["字号＋"]
        if fontPlus.exists {
            fontPlus.tap()
            sleep(1)
            fontPlus.tap()
            sleep(1)
            snap("11_字号加大")
        }

        // ---------- 8. 锁定后点中间也能翻页，再长按解锁 ----------
        ensureMenuShown("lock")
        let lockBtn = app.buttons["锁定"]
        if lockBtn.exists {
            lockBtn.tap()
            sleep(1)
            snap("12_锁定后（菜单自动收起）")
            center.tap()   // 锁定状态：点哪里都是下一页
            sleep(2)
            snap("13_锁定后点中间翻页")
            step("锁定后 _已锁定_ 按钮 exists=\(app.buttons["已锁定"].exists)，_锁定_ exists=\(app.buttons["锁定"].exists)")
            // 长按 = 解锁并呼出菜单
            center.press(forDuration: 1.2)
            sleep(1)
            snap("14_长按解锁并呼出菜单")
            let unlockedBtn = app.buttons["锁定"]
            step("长按后「锁定」按钮 exists=\(unlockedBtn.exists)")
        } else {
            step("!! 没找到「锁定」按钮")
        }

        // ---------- 9. 返回书架 ----------
        ensureMenuShown("back")
        let back = app.buttons["‹ 返回"]
        if back.exists {
            back.tap()
            sleep(3)
            snap("15_返回书架")
            step("返回后书架标题 exists=\(app.navigationBars["小说阅读器"].exists)")
        } else {
            step("!! 没找到「‹ 返回」按钮")
            dumpTree("before_back")
        }

        // ---------- 10. 打开插图版 ----------
        if bookB.exists {
            bookB.tap()
            sleep(5)
            snap("16_插图版_打开")
            for i in 1...3 {
                right.tap()
                sleep(2)
                snap("17_插图版_下一页_\(i)")
            }
            center.tap()
            sleep(1)
            snap("18_插图版_菜单")
            // 插图版里打开目录看看
            let cat2 = app.buttons["目录"]
            if cat2.exists {
                cat2.tap()
                sleep(2)
                snap("19_插图版_目录")
                let cells2 = app.tables.cells
                if cells2.count > 2 {
                    cells2.element(boundBy: 2).tap()
                    sleep(2)
                    snap("20_插图版_目录跳转")
                }
            }
        } else {
            step("!! 没找到《蛊真人（插图版）》")
            dumpTree("bookshelf_again")
        }

        step("主流程结束")
    }
}
