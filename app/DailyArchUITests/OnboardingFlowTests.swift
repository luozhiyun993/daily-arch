import XCTest

/// 对着真实服务端，把用户第一次打开 App 会走的路点一遍。
///
/// 需要服务端已经启动并推过当天的示例内容（server/scripts/seed-sample.sh）。运行：
///
///   TEST_RUNNER_DA_REG_CODE=<注册口令> xcodebuild test -project DailyArch.xcodeproj \
///     -scheme DailyArch -destination 'platform=iOS Simulator,name=iPhone 17'
///
/// 没设 DA_REG_CODE 时跳过。设了 DA_SHOT_DIR 会把每一步的截图存到那个目录。
final class OnboardingFlowTests: XCTestCase {
    private var app: XCUIApplication!

    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["DA_SHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    func testCreateReadAndSignOut() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty else {
            throw XCTSkip("DA_REG_CODE is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        app.launch()

        // 引导页：口令输错有提示，输对了进入恢复码页
        let codeField = app.textFields["注册口令"]
        XCTAssertTrue(codeField.waitForExistence(timeout: 15), "should start on the onboarding screen")
        XCTAssertFalse(app.buttons["开始"].isEnabled, "the button stays disabled until a code is entered")
        codeField.tap()
        codeField.typeText("definitely-wrong")
        app.buttons["开始"].tap()
        XCTAssertTrue(element(containing: "注册口令不对").waitForExistence(timeout: 10))
        shot("ui-1-wrong-code")

        codeField.tap()
        codeField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
        codeField.typeText(code)
        app.buttons["开始"].tap()

        // 恢复码只显示这一次
        XCTAssertTrue(app.staticTexts["保存你的恢复码"].waitForExistence(timeout: 10))
        XCTAssertTrue(element(containing: "da-rec-").exists)
        shot("ui-2-recovery-code")
        app.buttons["我已保存，继续"].tap()

        // 每日：能看到广播的一卒和日读
        XCTAssertTrue(app.staticTexts["每日"].waitForExistence(timeout: 10))
        XCTAssertTrue(element(containing: "A pawn moves one square").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["后一天"].isEnabled, "cannot go past today")

        // 阅读页：打开文章，显示译文
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "URL shortener")).firstMatch.tap()
        XCTAssertTrue(element(containing: "An idempotent write").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["每日"].exists, "the bottom nav hides while reading")
        XCTAssertFalse(element(containing: "幂等的写入是指").exists)
        app.buttons["显示译文"].tap()
        XCTAssertTrue(element(containing: "幂等的写入是指").waitForExistence(timeout: 5))
        shot("ui-3-reader-translation")
        app.buttons["隐藏译文"].tap()

        // 点词：第一段的第一个词是 A，往右一点是 URL。点它出浮窗，查到释义，加入复盘。
        let paragraph = element(containing: "A URL shortener maps a long address")
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.08)).tap()
        XCTAssertTrue(app.buttons["加入复盘"].waitForExistence(timeout: 10), "tapping a word opens the popover")
        XCTAssertTrue(app.buttons["整句"].exists)
        shot("ui-3b-word-popover")
        app.buttons["加入复盘"].tap()
        XCTAssertTrue(app.buttons["已加入"].waitForExistence(timeout: 5))
        shot("ui-3c-word-added")
        // 整句
        app.buttons["整句"].tap()
        XCTAssertTrue(app.buttons["复制"].waitForExistence(timeout: 5))
        shot("ui-3d-sentence-popover")
        // 点正文空白处收起
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "约 1 分钟")).firstMatch.tap()
        XCTAssertFalse(app.buttons["复制"].waitForExistence(timeout: 2))

        // 浮窗要跟着点的词走：点靠后的一段里的词，浮窗应该出现在它旁边，而不是停在页面顶上
        let later = element(containing: "The first needs no shared state")
        scroll(to: later)
        app.swipeUp() // 让它离开底部的按钮栏
        // 第一行靠左的位置落在 first 这个词上
        let spot = later.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.12))
        spot.tap()
        let addButton = app.buttons["加入复盘"]
        XCTAssertTrue(addButton.waitForExistence(timeout: 10))
        shot("ui-3g-popover-follows-word")
        XCTAssertLessThan(abs(addButton.frame.midY - spot.screenPoint.y), 190, "the popover sits next to the tapped word")
        XCTAssertFalse(addButton.frame.intersects(CGRect(x: 0, y: spot.screenPoint.y - 6, width: 2000, height: 12)), "the popover does not cover the tapped word")
        spot.tap() // 再点一次同一个词是收起
        XCTAssertFalse(app.buttons["整句"].waitForExistence(timeout: 2))

        // 朗读和读完了
        app.buttons["朗读全文"].tap()
        XCTAssertTrue(app.buttons["停止朗读"].waitForExistence(timeout: 5))
        sleep(6) // 模型在模拟器上合成第一句要两三秒，等它读起来，截图里能看到正在读的词
        shot("ui-3e-speaking")
        app.buttons["停止朗读"].tap()
        XCTAssertTrue(app.buttons["朗读全文"].waitForExistence(timeout: 5))
        app.buttons["读完了"].tap()
        XCTAssertTrue(app.buttons["已读完"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(containing: "已读").waitForExistence(timeout: 5), "the card shows the article as read")
        shot("ui-3f-daily-read")

        // 翻到前一天，再回到今天
        XCTAssertTrue(app.buttons["前一天"].waitForExistence(timeout: 5))
        app.buttons["前一天"].tap()
        XCTAssertTrue(app.buttons["今天"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["后一天"].isEnabled)
        shot("ui-4-previous-day")
        app.buttons["今天"].tap()
        XCTAssertTrue(element(containing: "A pawn moves one square").waitForExistence(timeout: 10))

        // 我的：退出后回到引导页
        app.buttons["我的"].tap()
        app.swipeUp()
        shot("ui-5-me")
        app.buttons["退出这台设备"].tap()
        app.buttons["退出并清除本机数据"].tap()
        XCTAssertTrue(app.textFields["注册口令"].waitForExistence(timeout: 10))

        // 重启后仍然在引导页：本机凭证确实清掉了
        app.terminate()
        app.launchEnvironment["DA_RESET"] = nil
        app.launch()
        XCTAssertTrue(app.textFields["注册口令"].waitForExistence(timeout: 15))
    }

    /// 实战、复盘、我的：学一节、复习、手动添加、足迹、设备、Agent 接入。
    func testScenesReviewAndMe() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty else {
            throw XCTSkip("DA_REG_CODE is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launch()
        XCTAssertTrue(element(containing: "A pawn moves one square").waitForExistence(timeout: 20))

        // 一卒整句加入复盘
        app.buttons["加入复盘"].firstMatch.tap()
        XCTAssertTrue(app.buttons["已加入"].waitForExistence(timeout: 5))
        shot("ui-5-brief-saved")

        // 实战：项目列表 → 项目 → 一节
        app.buttons["实战"].tap()
        XCTAssertTrue(element(containing: "Boarding at the Airport").waitForExistence(timeout: 10))
        shot("ui-6-scenes")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Design a URL Shortener")).firstMatch.tap()
        XCTAssertTrue(element(containing: "High-Level Design").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["实战"].exists, "the bottom nav hides inside a project")
        shot("ui-7-scene")

        open(section: "核心词汇")
        XCTAssertTrue(app.buttons["遮住释义"].waitForExistence(timeout: 10))
        shot("ui-8-section-vocab")
        app.buttons["遮住释义"].tap()
        XCTAssertTrue(element(containing: "点一下显示").waitForExistence(timeout: 5))
        shot("ui-8b-vocab-hidden")
        app.buttons["遮住释义"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "把 ")).firstMatch.tap()
        XCTAssertTrue(element(containing: "已在记忆本里").waitForExistence(timeout: 5))
        scroll(to: app.buttons["这一节学完了"])
        shot("ui-8c-section-bottom")
        app.buttons["这一节学完了"].tap()
        XCTAssertTrue(element(containing: "学完了：核心词汇").waitForExistence(timeout: 5))
        sleep(1)
        shot("ui-9-section-done")
        app.buttons["继续"].tap()
        XCTAssertTrue(element(containing: "1 / 5 节").waitForExistence(timeout: 5))

        // 其余几节各看一眼，覆盖全部内容块
        for (index, title) in ["Clarify Requirements", "High-Level Design", "Deep Dive", "Mock Interview"].enumerated() {
            open(section: title)
            XCTAssertTrue(app.buttons["这一节学完了"].waitForExistence(timeout: 10) || element(containing: "这一节学完了").exists)
            shot("ui-10-\(index)-top")
            app.swipeUp()
            shot("ui-10-\(index)-mid")
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(element(containing: "1 / 5 节").waitForExistence(timeout: 5))
        }
        app.navigationBars.buttons.firstMatch.tap()

        // 另一个项目里有对话
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Boarding at the Airport")).firstMatch.tap()
        open(section: "值机柜台")
        XCTAssertTrue(app.buttons["遮住我的台词"].waitForExistence(timeout: 10))
        app.buttons["遮住我的台词"].tap()
        XCTAssertTrue(element(containing: "提示：").waitForExistence(timeout: 5))
        shot("ui-11-dialogue-practice")
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(containing: "学了 1 / 5 节").waitForExistence(timeout: 5), "progress shows on the project card")

        // 复盘：新加的两条先过一遍
        app.buttons["复盘"].tap()
        let early = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "先过一遍新加的 2 条")).firstMatch
        XCTAssertTrue(early.waitForExistence(timeout: 10))
        shot("ui-12-review-home")
        early.tap()
        XCTAssertTrue(app.buttons["显示答案"].waitForExistence(timeout: 5))
        shot("ui-13-review-question")
        app.buttons["显示答案"].tap()
        XCTAssertTrue(app.buttons["记得"].waitForExistence(timeout: 5))
        shot("ui-13b-review-answer")
        app.buttons["忘了"].tap()
        app.buttons["显示答案"].tap()
        app.buttons["记得"].tap()
        // 忘了的那条在最后再出现一次
        XCTAssertTrue(app.buttons["显示答案"].waitForExistence(timeout: 5))
        app.buttons["显示答案"].tap()
        app.buttons["模糊"].tap()
        XCTAssertTrue(app.staticTexts["这一轮复盘完成了"].waitForExistence(timeout: 5))
        sleep(1)
        shot("ui-14-review-done")
        app.buttons["完成"].tap()

        // 手动添加一个词，词典自动带出释义
        app.buttons["手动添加"].tap()
        let field = app.textFields["英文"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("resilient")
        app.buttons["查词典"].tap()
        XCTAssertTrue(element(containing: "已带出").waitForExistence(timeout: 10))
        shot("ui-15-add-manual")
        scroll(to: app.buttons["保存"])
        app.buttons["保存"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "resilient")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        shot("ui-16-notebook")
        row.tap()
        XCTAssertTrue(element(containing: "已复习 0 次").waitForExistence(timeout: 5))
        shot("ui-17-item-detail")
        app.buttons["关闭"].tap()

        // 我的：足迹、设备、Agent 接入
        app.buttons["我的"].tap()
        XCTAssertTrue(app.buttons["足迹"].waitForExistence(timeout: 5))
        shot("ui-18-me")
        app.buttons["足迹"].tap()
        XCTAssertTrue(element(containing: "学完一节").waitForExistence(timeout: 5))
        shot("ui-19-footprints")
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons["设备"].tap()
        XCTAssertTrue(element(containing: "（这台）").waitForExistence(timeout: 10))
        app.buttons["生成关联码"].tap()
        XCTAssertTrue(element(containing: "da-link-").waitForExistence(timeout: 10))
        shot("ui-20-devices")
        // DA_KEEP=1：不退出，把关联码留给下一步（在另一台设备上关联同一个用户）用
        let keep = env["DA_KEEP"] == "1"
        if keep, let dir = env["DA_SHOT_DIR"] {
            let code = app.staticTexts["关联码"].label
            try code.write(toFile: dir + "/link-code.txt", atomically: true, encoding: .utf8)
        }
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons["Agent 接入"].tap()
        XCTAssertTrue(app.buttons["新建"].waitForExistence(timeout: 10))
        shot("ui-21-agent")
        app.buttons["新建"].tap()
        XCTAssertTrue(element(containing: "令牌只显示这一次").waitForExistence(timeout: 10))
        XCTAssertTrue(element(containing: "my agent").exists)
        app.navigationBars.buttons.firstMatch.tap()

        if keep { return }

        // 退出
        app.swipeUp()
        shot("ui-22-before-signout")
        app.buttons["退出这台设备"].tap()
        sleep(1)
        shot("ui-23-signout-dialog")
        app.buttons["退出并清除本机数据"].tap()
        XCTAssertTrue(app.textFields["注册口令"].waitForExistence(timeout: 10))
    }

    /// 新内容通知和桌面小组件。需要外面配合：看到 DA_SHOT_DIR 里出现 ready.txt 之后，
    /// 用管理员令牌推一条正文含 "Small steps" 的一卒（scratch 里的 notify-test.sh 做这件事）。没设 DA_NOTIFY_TEST=1 时跳过。
    func testNotificationAndWidget() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty, env["DA_NOTIFY_TEST"] == "1", let dir = env["DA_SHOT_DIR"] else {
            throw XCTSkip("DA_NOTIFY_TEST is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launchEnvironment["DA_NOTIFY_ALWAYS"] = "1"
        app.launchEnvironment["DA_CHECK_SECONDS"] = "3"
        app.launch()
        XCTAssertTrue(element(containing: "A pawn moves one square").waitForExistence(timeout: 20))

        // 打开新内容通知，系统会问一次权限
        app.buttons["我的"].tap()
        let toggle = app.switches["新内容通知"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        // 这个开关是按设备记的，上一次测试可能已经打开了
        if toggle.value as? String != "1" {
            toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // 系统的权限弹窗跟着系统语言走
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "Allow"])).firstMatch
        if allow.waitForExistence(timeout: 8) { allow.tap() }
        sleep(1)
        XCTAssertEqual(toggle.value as? String, "1", "the toggle stays on once permission is granted")
        shot("ui-30-notify-on")

        app.buttons["每日"].tap()
        sleep(4) // 让 App 先记下「看到哪儿了」
        try "ready".write(toFile: dir + "/ready.txt", atomically: true, encoding: .utf8)

        // 新内容到达：先是三个跳动的点，然后卡片出现，同时有一条通知
        let dots = element(containing: "有新内容到了")
        if dots.waitForExistence(timeout: 90) { shot("ui-31-arrival-dots") }
        XCTAssertTrue(element(containing: "Small steps").waitForExistence(timeout: 30), "the pushed brief shows up without a manual refresh")
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "新的一卒")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "a notification is posted for the new brief")
        shot("ui-32-notification")
    }

    /// 桌面小组件：把「一卒」加到模拟器的桌面上，看它显示今天的一卒。没设 DA_WIDGET_TEST=1 时跳过
    /// （它要操作系统桌面，步骤跟系统版本和语言有关，不适合每次都跑）。
    func testWidgetOnHomeScreen() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty, env["DA_WIDGET_TEST"] == "1" else {
            throw XCTSkip("DA_WIDGET_TEST is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launch()
        // App 拿到今天的内容时，会把一卒写给小组件
        XCTAssertTrue(element(containing: "A pawn moves one square").waitForExistence(timeout: 20))
        sleep(2)

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func button(_ names: [String]) -> XCUIElement {
            springboard.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
        }
        XCUIDevice.shared.press(.home)
        sleep(1)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).press(forDuration: 1.6)
        let edit = button(["Edit", "编辑"])
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "home screen enters edit mode")
        edit.tap()
        let add = button(["Add Widget", "添加小组件"])
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let search = springboard.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("日拱")
        sleep(2)
        shot("ui-33-widget-search")
        let result = springboard.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "日拱")).allElementsBoundByIndex.last { $0.isHittable }
        XCTAssertNotNil(result, "the app is listed in the widget gallery")
        result?.tap()
        sleep(2)
        shot("ui-34-widget-gallery")
        let addButton = springboard.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "Add Widget", "添加小组件")).firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 5))
        addButton.tap()
        sleep(2)
        let done = button(["Done", "完成"])
        if done.exists { done.tap() }
        sleep(2)
        shot("ui-35-widget-home")
        XCTAssertTrue(
            springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "A pawn moves one square")).firstMatch.waitForExistence(timeout: 10),
            "the widget shows today's brief")
    }

    /// 看一个指定的实战项目：DA_SCENE_TITLE 是项目标题里的一段，DA_SCENE_SECTIONS 是用 | 隔开的各节标题。
    /// 每一节从上到下截几张图。用来检查刚推上去的内容显示得对不对。没设 DA_SCENE_TITLE 时跳过。
    func testLookAtScene() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty, let title = env["DA_SCENE_TITLE"], !title.isEmpty else {
            throw XCTSkip("DA_SCENE_TITLE is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launchEnvironment["DA_SECTION"] = "scenes"
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "scene \(title)")
        shot("scene-0-list")
        scroll(to: card)
        card.tap()
        sleep(1)
        shot("scene-1-overview")
        let sections = (env["DA_SCENE_SECTIONS"] ?? "").split(separator: "|").map(String.init)
        let pages = Int(env["DA_SCENE_PAGES"] ?? "") ?? 3
        for (index, section) in sections.enumerated() {
            open(section: section)
            XCTAssertTrue(app.buttons["这一节学完了"].waitForExistence(timeout: 10) || element(containing: "这一节学完了").exists)
            for page in 0..<pages {
                shot("scene-2-\(index)-\(page)")
                app.swipeUp()
            }
            app.navigationBars.buttons.firstMatch.tap()
            sleep(1)
        }
    }

    /// 「我的」页滑到底之后，最下面的「退出这台设备」要完整地停在底部导航的上方，不能弹回去被挡住。
    func testMeScrollsToBottom() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty else { throw XCTSkip("DA_REG_CODE is not set") }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launchEnvironment["DA_SECTION"] = "me"
        app.launch()
        let nav = app.buttons["我的"]
        XCTAssertTrue(nav.waitForExistence(timeout: 20))
        for _ in 0..<4 { app.swipeUp() }
        sleep(2) // 等回弹结束
        shot("me-bottom")
        let signOut = app.buttons["退出这台设备"]
        XCTAssertTrue(signOut.exists)
        XCTAssertLessThanOrEqual(signOut.frame.maxY, nav.frame.minY, "the sign-out button rests above the bottom nav")
    }

    /// 在设置里换朗读音色：先试听（等它自己读完），再选一个英音的，设置页上要跟着变。
    func testChooseVoice() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty else { throw XCTSkip("DA_REG_CODE is not set") }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launchEnvironment["DA_SECTION"] = "me"
        app.launch()
        XCTAssertTrue(app.buttons["我的"].waitForExistence(timeout: 20))
        let row = app.buttons["朗读音色"]
        scroll(to: row)
        // 上一次跑测试可能已经把音色换掉了：这次换成另一个
        let target = row.label.contains("Emma")
            ? (id: "voice-af_heart", label: "Heart · 美音女声") : (id: "voice-bf_emma", label: "Emma · 英音女声")
        row.tap()

        let preview = app.buttons["preview-af_bella"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.label, "试听 Bella")
        preview.tap()
        let playing = NSPredicate(format: "label == %@", "停止试听")
        expectation(for: playing, evaluatedWith: preview)
        waitForExpectations(timeout: 5)
        shot("voice-sheet")
        // 没人去点停止：一句话读完，按钮自己变回来。说明声音确实合成出来并且播完了。
        let idle = NSPredicate(format: "label == %@", "试听 Bella")
        expectation(for: idle, evaluatedWith: preview)
        waitForExpectations(timeout: 30)

        let choice = app.buttons[target.id]
        scroll(to: choice)
        choice.tap()
        app.buttons["关闭"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains(target.label), row.label)
        shot("voice-chosen")
    }

    /// 更换服务器地址。DA_ALT_URL 是同一个服务端的另一个地址（比如这台电脑的局域网地址），换过去应该成功；
    /// DA_OTHER_URL 是另一个不认识这台设备的服务端，应该被拒绝并保持原样。没设 DA_ALT_URL 时跳过。
    func testChangeServer() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty, let alt = env["DA_ALT_URL"], !alt.isEmpty else {
            throw XCTSkip("DA_ALT_URL is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launchEnvironment["DA_SECTION"] = "me"
        app.launch()
        XCTAssertTrue(app.buttons["我的"].waitForExistence(timeout: 20))
        let row = app.buttons["服务器"]
        scroll(to: row)
        row.tap()
        let field = app.textFields["新的服务器地址"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))

        func enter(_ text: String) {
            field.tap()
            let current = (field.value as? String) ?? ""
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
            field.typeText(text)
            app.buttons["保存"].tap()
        }

        // 公网地址不接受明文
        enter("http://203.0.113.5:8080")
        sleep(1)
        shot("server-0-insecure")
        XCTAssertTrue(element(containing: "要用 https").waitForExistence(timeout: 5))

        // 另一个服务端不认识这台设备：拒绝，什么都不改
        if let other = env["DA_OTHER_URL"], !other.isEmpty {
            enter(other)
            XCTAssertTrue(element(containing: "不认识这台设备").waitForExistence(timeout: 20))
            shot("server-1-rejected")
        }

        // 同一个服务端的另一个地址：成功，回到「我的」并显示新地址
        enter(alt)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", alt)).firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(field.exists)
        shot("server-2-changed")
        // 换过去之后内容还在
        app.buttons["每日"].tap()
        XCTAssertTrue(element(containing: "A pawn moves one square").waitForExistence(timeout: 20))
    }

    private func open(section title: String) {
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "section card \(title)")
        scroll(to: card)
        card.tap()
    }

    /// 往上滑，直到元素能点到。
    private func scroll(to element: XCUIElement) {
        var tries = 0
        while !(element.exists && element.isHittable) && tries < 12 {
            app.swipeUp(velocity: .slow)
            tries += 1
        }
    }
}
