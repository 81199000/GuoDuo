import XCTest

/// 封面墙：捏合换档、上下滑、随便逛逛往四面拖、长按简介、点开能放、退回来还在墙上
@MainActor
final class HGWallTests: XCTestCase {
    private func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
    private func button(_ app: XCUIApplication, _ prefix: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch }
    private func tiles(_ app: XCUIApplication) -> XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "hg.wall.tile") }
    private func launch(_ category: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchArguments += ["-hg.home.style.v1", "wall", "-hg.home.style.migrated.v2", "YES", "-hg.shelf.category", category]
        app.launch()
        let ok = app.buttons["知道了"].firstMatch
        if ok.waitForExistence(timeout: 8) { ok.tap(); _ = ok.waitForNonExistence(timeout: 5) }
        XCTAssertTrue(tiles(app).firstMatch.waitForExistence(timeout: 40), "墙上没有封面")
        sleep(5)
        return app
    }
    private func drag(_ app: XCUIApplication, _ dx: CGFloat, _ dy: CGFloat) {
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.45))
        a.press(forDuration: 0.02, thenDragTo: a.withOffset(CGVector(dx: dx, dy: dy)))
    }
    /// 捏在正中那张封面上（整屏捏会按到右侧菜单和底部胶囊）
    private func pinch(_ app: XCUIApplication, _ scale: CGFloat) {
        let mid = CGPoint(x: app.frame.width * 0.45, y: app.frame.height * 0.45)
        let t = tiles(app).allElementsBoundByIndex.min { a, b in
            hypot(a.frame.midX - mid.x, a.frame.midY - mid.y) < hypot(b.frame.midX - mid.x, b.frame.midY - mid.y) }
        t?.pinch(withScale: scale, velocity: scale > 1 ? 1.5 : -1.5); sleep(4)
    }
    private func size(_ app: XCUIApplication) -> String { button(app, "封面大小").label }

    func testGrid() {
        let app = launch("hot")
        while !size(app).hasSuffix("中图") { button(app, "封面大小").tap(); sleep(1) }
        sleep(3); shot("1-mid")
        pinch(app, 1.6)
        XCTAssertTrue(size(app).hasSuffix("大图"), size(app)); shot("2-big")
        pinch(app, 0.4)
        XCTAssertFalse(size(app).hasSuffix("大图"), size(app))
        while !size(app).hasSuffix("密铺") { button(app, "封面大小").tap(); sleep(1) }
        sleep(4); shot("3-dense")
        let first = tiles(app).firstMatch.label
        for _ in 0..<6 { app.swipeUp(velocity: .fast) }
        sleep(5); shot("4-far")
        XCTAssertNotEqual(tiles(app).firstMatch.label, first, "没滑动")
        button(app, "封面大小").tap(); sleep(3)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.45)).press(forDuration: 1.2); sleep(2); shot("5-menu")
        XCTAssertTrue(app.buttons["详情"].exists, "长按没出菜单")
        app.buttons["播放"].firstMatch.tap()
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 25), "没进播放页")
    }

    func testWander() {
        let app = launch("hot")
        while !size(app).hasSuffix("中图") { button(app, "封面大小").tap(); sleep(1) }
        button(app, "随便逛逛").tap(); sleep(4); shot("6-wander")
        for (dx, dy) in [(-220, -60), (200, 160), (-60, 240), (160, -220)] as [(CGFloat, CGFloat)] {
            let old = Set(tiles(app).allElementsBoundByIndex.prefix(4).map(\.label))
            drag(app, dx, dy); sleep(2)
            XCTAssertFalse(old.isEmpty); XCTAssertGreaterThan(tiles(app).count, 4, "拖出空白了")
        }
        shot("7-wander-moved")
        pinch(app, 0.5); shot("8-wander-dense")
        XCTAssertTrue(size(app).hasSuffix("密铺"), size(app))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).tap()
        usleep(500_000); shot("9-fly")
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout: 25), "没进播放页")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "value BEGINSWITH 'playing'"), evaluatedWith: surface)], timeout: 25), .completed, "没放起来")
        shot("10-player")
    }

    /// 横封面为主的 NAS 影库（先跑过 HGVodSourceTests/test4NAS）：TEST_RUNNER_HG_WALL_CATEGORY=分类编号
    func testNAS() throws {
        guard let c = ProcessInfo.processInfo.environment["HG_WALL_CATEGORY"] else { throw XCTSkip("没给 HG_WALL_CATEGORY") }
        let app = launch(c)
        while !size(app).hasSuffix("中图") { button(app, "封面大小").tap(); sleep(1) }
        sleep(3); shot("12-nas")
        for _ in 0..<8 { app.swipeUp(velocity: .fast) }
        sleep(3); shot("13-nas-end")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["hg.player.surface"].firstMatch.waitForExistence(timeout: 25), "没进播放页")
    }

    func testSetting() {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launch()
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 20)); entry.tap()
        let b = app.buttons["封面"].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 8)); b.tap(); sleep(1); shot("11-setting")
        XCTAssertTrue(b.isSelected)
    }
}
