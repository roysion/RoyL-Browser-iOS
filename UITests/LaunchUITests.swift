import XCTest

/// 冒烟测试：启动 App → 点第一个环境 → 确认浏览器界面出现且没有闪退。
final class LaunchUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testOpenEnvironmentDoesNotCrash() {
        let app = XCUIApplication()
        app.launch()

        let cell = app.buttons["envCell"].firstMatch
        let fallback = app.cells.firstMatch
        if cell.waitForExistence(timeout: 20) {
            cell.tap()
        } else {
            XCTAssertTrue(fallback.waitForExistence(timeout: 10), "环境列表没有出现")
            fallback.tap()
        }

        let addressField = app.textFields["addressField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 30), "浏览器界面没有出现（打开环境时崩溃？）")
        XCTAssertEqual(app.state, .runningForeground, "打开环境后 App 不在前台")

        // 给 WKWebView 和注入脚本一点时间
        Thread.sleep(forTimeInterval: 5)

        XCTAssertEqual(app.state, .runningForeground, "App 不在前台，打开环境后闪退")
    }

    func testNewTabAndClose() {
        let app = XCUIApplication()
        app.launch()

        let cell = app.buttons["envCell"].firstMatch
        if cell.waitForExistence(timeout: 20) {
            cell.tap()
        } else {
            app.cells.firstMatch.tap()
        }

        let addressField = app.textFields["addressField"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 20), "浏览器界面没有出现")

        let addTab = app.buttons["addTab"]
        if addTab.waitForExistence(timeout: 5) {
            addTab.tap()
            Thread.sleep(forTimeInterval: 2)
            XCTAssertEqual(app.state, .runningForeground, "新建标签页后闪退")
        }

        let closeBrowser = app.buttons["closeBrowser"]
        if closeBrowser.exists {
            closeBrowser.tap()
            Thread.sleep(forTimeInterval: 1)
            XCTAssertEqual(app.state, .runningForeground, "关闭浏览器后闪退")
        }
    }
}
