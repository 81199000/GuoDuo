import XCTest

/// 问题反馈：设置 → 问题反馈，机型 / 系统自动填好；带视频（>10MB 自动压缩）；提交后进「我的反馈」
final class HGFeedbackTests: XCTestCase {
    func testFeedbackFlow() throws {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        if let v = ProcessInfo.processInfo.environment["HG_FEEDBACK_VIDEO"] ?? Optional("/tmp/hg-fb-h264.mov") {
            app.launchEnvironment["HG_FEEDBACK_VIDEO"] = v
        }
        app.launchEnvironment["HG_FEEDBACK_TEXT"] = "推荐页划到第三部剧时画面卡住，声音还在继续播放，退出重进才好。"
        app.launch()

        let s = app.buttons["hg.mine.settings"]
        XCTAssertTrue(s.waitForExistence(timeout: 20))
        s.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        let entry = app.buttons["hg.settings.feedback"]
        for _ in 0..<6 where !entry.isHittable { app.swipeUp() }
        shot(app, "1-设置入口")
        entry.tap()
        XCTAssertTrue(app.navigationBars["问题反馈"].waitForExistence(timeout: 5))

        let device = app.textFields["hg.feedback.device"]
        XCTAssertTrue(device.waitForExistence(timeout: 5))
        print("FB device=\(device.value ?? "")")

        // 压缩中
        let status = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "正在压缩")).firstMatch
        if status.waitForExistence(timeout: 8) { shot(app, "2-压缩中") }
        let done = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已压缩")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 90), "视频没压完")
        print("FB video=\(done.label)")
        shot(app, "3-压缩完成")
        app.swipeUp()
        let sys = app.textFields["hg.feedback.system"]
        if sys.waitForExistence(timeout: 3) { print("FB system=\(sys.value ?? "")") }
        shot(app, "4-下半屏")

        let submit = app.buttons["hg.feedback.submit"]
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        let id = app.staticTexts["hg.feedback.doneID"]
        XCTAssertTrue(id.waitForExistence(timeout: 5))
        shot(app, "5-提交成功")
        app.buttons["hg.feedback.openMine"].tap()
        XCTAssertTrue(app.navigationBars["我的反馈"].waitForExistence(timeout: 5))
        shot(app, "6-我的反馈")
        app.cells.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["反馈详情"].waitForExistence(timeout: 5))
        shot(app, "7-反馈详情")
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }
}
