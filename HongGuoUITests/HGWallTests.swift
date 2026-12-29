import XCTest

/// 旋转片塔：上下滑只动当前分类、左右滑只换分类、记住每列位置、点旁边只选中、点正中看详情、点播放才放
@MainActor
final class HGWallTests: XCTestCase {
    private func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
    private func launch(_ category: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "discover"
        app.launchEnvironment["HG_GESTURE_GUIDE"] = "0"
        app.launchArguments += ["-hg.home.style.v1", "wall", "-hg.home.style.migrated.v2", "YES", "-hg.offline.mode", "NO"]
        // 启动参数会盖住之后选的分类，所以只在给了的时候传
        if !category.isEmpty { app.launchArguments += ["-hg.shelf.category", category] }
        app.launch()
        let ok = app.buttons["知道了"].firstMatch
        if ok.waitForExistence(timeout: 8) { ok.tap(); _ = ok.waitForNonExistence(timeout: 5) }
        XCTAssertTrue(app.buttons[category.isEmpty ? "hg.tower.category" : "hg.tower.play"].firstMatch.waitForExistence(timeout: 40), "塔上没有片")
        sleep(4)
        return app
    }
    private func category(_ app: XCUIApplication) -> String { app.buttons["hg.tower.category"].firstMatch.label }
    private func focused(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "hg.tower.tile").matching(NSPredicate(format: "selected == true")).firstMatch
    }
    private func drag(_ app: XCUIApplication, _ dx: CGFloat, _ dy: CGFloat) {
        let f = focused(app).frame
        let a = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX - app.frame.minX, dy: f.midY - app.frame.minY))
        a.press(forDuration: 0.02, thenDragTo: a.withOffset(CGVector(dx: dx, dy: dy))); sleep(3)
    }
    private func pick(_ app: XCUIApplication, _ id: String) {
        app.buttons["hg.tower.category"].firstMatch.tap(); sleep(1)
        // 上次停在别的片源：先切回短剧那一组
        let g = app.buttons.matching(identifier: "hg.shelf.group").matching(NSPredicate(format: "label == '短剧'")).firstMatch
        if g.exists { g.tap(); sleep(1) }
        app.buttons["hg.shelf.pick.\(id)"].firstMatch.tap(); sleep(4)
    }

    func testTower() {
        let app = launch("")
        pick(app, "hot"); shot("1-tower")
        XCTAssertEqual(category(app), "今日热播")
        let first = focused(app).label
        drag(app, 12, -230); shot("2-down")
        let second = focused(app).label
        XCTAssertNotEqual(second, first, "上下滑没换片"); XCTAssertEqual(category(app), "今日热播", "上下滑换了分类")
        drag(app, -190, 14); shot("3-turn")
        XCTAssertEqual(category(app), "为你推荐", "左滑没换到下一个分类")
        drag(app, 190, -14)
        XCTAssertEqual(category(app), "今日热播"); XCTAssertEqual(focused(app).label, second, "转回来没停在原位")
        for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        sleep(4); shot("4-fling")
        app.buttons["hg.tower.category"].firstMatch.tap(); sleep(1); shot("5-pick")
        app.buttons["hg.shelf.pick.comic"].firstMatch.tap(); sleep(5); shot("6-picked")
        XCTAssertEqual(category(app), "漫剧推荐")
        // 点下面那张：只转到正中，不进播放
        let mid = focused(app), was = mid.label, f = mid.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.maxY + 55)).tap(); sleep(3)
        let surface = app.descendants(matching: .any)["hg.player.surface"].firstMatch
        XCTAssertFalse(surface.exists, "点旁边的就播了"); XCTAssertNotEqual(focused(app).label, was, "点旁边的没转到正中")
        app.buttons["hg.tower.play"].firstMatch.tap()
        XCTAssertTrue(surface.waitForExistence(timeout: 25), "没进播放页")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "value BEGINSWITH 'playing'"), evaluatedWith: surface)], timeout: 25), .completed, "没放起来")
    }

    func testDetail() {
        let app = launch("hot")
        focused(app).tap(); sleep(4); shot("7-detail")
        XCTAssertFalse(app.descendants(matching: .any)["hg.player.surface"].firstMatch.exists, "点正中的就播了")
        XCTAssertFalse(app.buttons["hg.tower.play"].firstMatch.isHittable, "没进详情")
    }

    /// 各种屏幕横竖各一张
    func testLayouts() {
        let app = launch("hot")
        shot("8-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(4); shot("9-landscape")
        XCTAssertTrue(app.buttons["hg.tower.play"].firstMatch.isHittable, "横屏点不到播放")
        XCTAssertTrue(focused(app).isHittable)
        XCUIDevice.shared.orientation = .portrait; sleep(3)
        XCTAssertTrue(app.buttons["hg.tower.play"].firstMatch.isHittable, "转回来点不到播放")
    }

    /// 横封面为主的 NAS 影库（先跑过 HGVodSourceTests/test4NAS）：TEST_RUNNER_HG_WALL_CATEGORY=分类编号
    func testNAS() throws {
        guard let c = ProcessInfo.processInfo.environment["HG_WALL_CATEGORY"] else { throw XCTSkip("没给 HG_WALL_CATEGORY") }
        let app = launch(c)
        shot("12-nas")
        focused(app).tap(); sleep(3); shot("13-nas-info")
        app.buttons["播放"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hg.player.surface"].firstMatch.waitForExistence(timeout: 25), "没进播放页")
    }

    func testSetting() {
        let app = XCUIApplication()
        app.launchEnvironment["HG_START_TAB"] = "mine"
        app.launch()
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设置")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 20)); entry.tap()
        let b = app.buttons["片塔"].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 8)); b.tap(); sleep(1); shot("11-setting")
        XCTAssertTrue(b.isSelected)
    }
}
