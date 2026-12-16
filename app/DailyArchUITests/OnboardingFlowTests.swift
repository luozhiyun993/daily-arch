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
        passSilentClock()
        // 引导页上的服务器地址默认是 8080；指定了 DA_URL 就预先填成它
        if let url = env["DA_URL"] { app.launchArguments += ["-lastServerURL", url] }
        app.launch()

        // 引导页：这个构建没有默认服务器，地址自己填。口令没填、输错都有提示，输对了进入恢复码页
        let codeField = app.textFields["注册口令"]
        XCTAssertTrue(codeField.waitForExistence(timeout: 15), "should start on the onboarding screen")
        XCTAssertTrue(app.textFields["服务器地址"].exists, "without a default server the address is typed in")
        XCTAssertFalse(app.buttons["换成自己的服务器"].exists)
        app.buttons["开始"].tap() // 口令可以不填（服务器可能开放注册）；这台要口令，会说出来
        XCTAssertTrue(element(containing: "这台服务器要填注册口令").waitForExistence(timeout: 10))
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
        // 长按也是选整句
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.08)).press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["复制"].waitForExistence(timeout: 5), "a long press selects the sentence")
        XCTAssertFalse(app.buttons["整句"].exists)
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "约 1 分钟")).firstMatch.tap()
        XCTAssertFalse(app.buttons["复制"].waitForExistence(timeout: 2))

        // 浮窗要跟着点的词走：点靠后的一段里的词，浮窗应该出现在它旁边，而不是停在页面顶上
        let later = element(containing: "The first needs no shared state")
        scroll(to: later)
        app.swipeUp() // 让它离开底部的按钮栏
        // 第一行靠左的位置落在 first 这个词上
        let spot = later.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.12))
        // 手指落在正文上的滑动必须能带动页面
        XCTAssertLessThan(spot.screenPoint.y, app.buttons["朗读全文"].frame.minY, "the page scrolls when swiped on the text")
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

    /// 默认服务器和免费账户：打开就是默认服务器，不用填地址和口令；说明里写着免费账户的限制和「可以换成自己的」；
    /// 进去之后提问和翻译说明是付费功能，「我的 › 账户」里有等级、限制和用户 ID；退出后回到默认服务器。
    ///
    /// 服务端要这样配：DA_OPEN_REGISTRATION=true、DA_DEFAULT_TIER=free，并且配了 AI（假上游就行，免费账户问不到它）。
    /// 没设 DA_TIER_TEST=1 时跳过。
    func testDefaultServerAndFreeAccount() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["DA_TIER_TEST"] == "1" else {
            throw XCTSkip("DA_TIER_TEST is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1"
        passSilentClock()
        // 开发构建的默认服务器只认这个环境变量（正式构建才用打包时写进去的那个）
        app.launchEnvironment["DA_DEFAULT_SERVER"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        // 上一轮测试可能留下了别的地址，这里要的是第一次打开的样子
        app.launchArguments += ["-lastServerURL", ""]
        app.launch()

        // 第一次打开：默认服务器，没有地址栏，也不用口令
        let start = app.buttons["开始"]
        XCTAssertTrue(element(containing: "默认服务器").waitForExistence(timeout: 15))
        XCTAssertTrue(element(containing: "每天最多推送 20 条内容").waitForExistence(timeout: 15), "the guide lists the limits")
        XCTAssertTrue(element(containing: "不能用 AI：提问、改写和选中翻译").exists)
        XCTAssertTrue(element(containing: "免费账户").exists)
        XCTAssertTrue(element(containing: "服务器也可以换成你自己的").exists)
        XCTAssertFalse(app.textFields["服务器地址"].exists)
        XCTAssertFalse(app.textFields["注册口令"].exists)
        XCTAssertTrue(start.isEnabled)
        shot("tier-1-default-server")

        // 换成自己的：出现地址栏和口令栏；再换回来
        app.buttons["换成自己的服务器"].tap()
        XCTAssertTrue(app.textFields["服务器地址"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["注册口令"].exists)
        XCTAssertFalse(start.isEnabled, "an address is needed first")
        XCTAssertTrue(element(containing: "由你的服务器决定").exists)
        shot("tier-2-own-server")
        app.buttons["用回默认服务器"].tap()
        XCTAssertTrue(element(containing: "每天最多推送 20 条内容").waitForExistence(timeout: 10))

        // 关联已有数据：只要一个码
        app.buttons["关联已有数据"].tap()
        XCTAssertTrue(app.textFields["关联码或恢复码"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["关联这台设备"].isEnabled)
        shot("tier-3-link")
        app.buttons["新建"].tap()

        // 点一下就进去
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(app.staticTexts["保存你的恢复码"].waitForExistence(timeout: 10))
        app.buttons["我已保存，继续"].tap()
        XCTAssertTrue(app.staticTexts["每日"].waitForExistence(timeout: 10))

        // 提问是付费账户的功能：卡片里直接说，不给输入框
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "URL shortener")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        card.tap()
        let paragraph = element(containing: "A URL shortener maps a long address")
        XCTAssertTrue(paragraph.waitForExistence(timeout: 10))
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.08)).tap()
        let ask = app.buttons["提问"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10))
        ask.tap()
        let locked = app.descendants(matching: .any)["ask-locked"]
        XCTAssertTrue(locked.waitForExistence(timeout: 5), "free accounts see why they cannot ask")
        XCTAssertTrue(locked.label.contains("付费账户的功能"), locked.label)
        XCTAssertFalse(app.buttons["它在这里是什么意思？"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["ask-mode"].exists)
        shot("tier-4-ask-locked")
        app.buttons["不问了"].tap()

        // 选一句：没有译文，有一行说明
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.08)).press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["复制"].waitForExistence(timeout: 10), "long press selects the sentence")
        XCTAssertTrue(app.descendants(matching: .any)["popover-translation-locked"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["popover-translation"].exists)
        shot("tier-5-translation-locked")
        element(containing: "keeps its keys unique").tap()
        app.navigationBars.buttons.firstMatch.tap()

        // 我的 › 账户
        app.buttons["我的"].tap()
        let row = app.buttons["账户"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.label.contains("免费账户"), row.label)
        shot("tier-6-me")
        row.tap()
        XCTAssertTrue(app.staticTexts["账户等级"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["账户等级"].label, "免费账户")
        XCTAssertTrue(element(containing: "每天最多推送 20 条内容").exists)
        XCTAssertTrue(element(containing: "把下面的用户 ID 发给运营者").exists)
        let userID = app.staticTexts["用户 ID"]
        XCTAssertTrue(userID.exists)
        XCTAssertEqual(userID.label.count, 36, "a user id is a UUID: \(userID.label)")
        XCTAssertTrue(app.buttons["复制用户 ID"].exists)
        shot("tier-7-account")
        app.navigationBars.buttons.firstMatch.tap()

        // Agent 接入：配额里多一行「今天一共」
        app.buttons["Agent 接入"].tap()
        XCTAssertTrue(element(containing: "今天一共（免费账户）").waitForExistence(timeout: 10))
        XCTAssertTrue(element(containing: "0 / 20").exists)
        shot("tier-8-quota")
        app.navigationBars.buttons.firstMatch.tap()

        // 退出后回到默认服务器，而不是让人填地址
        app.swipeUp()
        app.buttons["退出这台设备"].tap()
        app.buttons["退出并清除本机数据"].tap()
        XCTAssertTrue(element(containing: "每天最多推送 20 条内容").waitForExistence(timeout: 15))
        XCTAssertFalse(app.textFields["服务器地址"].exists)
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
        passSilentClock()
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
        app.buttons["添加到记忆本"].tap()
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
        passSilentClock()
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
        passSilentClock()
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
        passSilentClock()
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
        passSilentClock()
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

    /// 设置里的「清除缓存」：看过内容之后缓存不是空的，点一下就清掉，内容照样能重新加载出来，登录和设置不受影响。
    func testClearCache() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty else { throw XCTSkip("DA_REG_CODE is not set") }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        passSilentClock()
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launch()
        // 每日加载出来：内容进了缓存，一卒的朗读也在后台合成
        XCTAssertTrue(element(containing: "A pawn moves one square").waitForExistence(timeout: 20))
        sleep(8)

        /// 「12.3 MB」「640 KB」这样的字换算成 KB
        func kilobytes(_ label: String) -> Double? {
            let parts = label.replacingOccurrences(of: "已清除 · ", with: "").split(separator: " ")
            guard parts.count == 2, let value = Double(parts[0].replacingOccurrences(of: ",", with: "")) else { return nil }
            switch parts[1] {
            case "KB": return value
            case "MB": return value * 1000
            case "GB": return value * 1_000_000
            default: return nil
            }
        }

        app.buttons["我的"].tap()
        let clear = app.buttons["清除缓存"]
        scroll(to: clear)
        let size = app.staticTexts["缓存大小"]
        XCTAssertTrue(size.waitForExistence(timeout: 5))
        let ready = NSPredicate(format: "label CONTAINS %@", "B")
        expectation(for: ready, evaluatedWith: size)
        waitForExpectations(timeout: 10)
        let before = try XCTUnwrap(kilobytes(size.label), size.label)
        XCTAssertGreaterThan(before, 0, "content has been downloaded, so the cache is not empty")
        shot("cache-1-before")

        clear.tap()
        let done = NSPredicate(format: "label BEGINSWITH %@", "已清除")
        expectation(for: done, evaluatedWith: size)
        waitForExpectations(timeout: 10)
        let after = try XCTUnwrap(kilobytes(size.label), size.label)
        XCTAssertLessThan(after, before, "\(size.label), was \(before) KB")
        XCTAssertLessThan(after, 200, "what is left is next to nothing: \(size.label)")
        shot("cache-2-cleared")

        // 没有退出登录，内容重新下载得回来
        app.swipeDown()
        app.buttons["每日"].tap()
        XCTAssertTrue(element(containing: "A pawn moves one square").waitForExistence(timeout: 20))
        shot("cache-3-daily-again")
        // 再回到「我的」：重新数过，不再写着「已清除」
        app.buttons["我的"].tap()
        scroll(to: clear)
        let fresh = NSPredicate(format: "NOT (label BEGINSWITH %@) AND label CONTAINS %@", "已清除", "B")
        expectation(for: fresh, evaluatedWith: size)
        waitForExpectations(timeout: 10)
    }

    /// 在设置里换朗读音色：先试听（等它自己读完），再选一个英音的，设置页上要跟着变。
    func testChooseVoice() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty else { throw XCTSkip("DA_REG_CODE is not set") }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1" // 朗读照常跑，只是不出声
        passSilentClock()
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
        passSilentClock()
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

    /// 划词提问：点词 → 提问 → 选一个常问的问题 → 回答一段一段出来 → 追问 → 收起和展开 → 按住拖选一段短语再问 →
    /// 上游出错时的提示 → 重启后还在 → 删除。
    /// 服务端要配好 AI；这条测试对着假的上游写的（server/scripts/fake-ai-upstream.py，回答是固定的）。没设 DA_ASK_TEST=1 时跳过。
    func testAskAboutSelection() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty, env["DA_ASK_TEST"] == "1" else {
            throw XCTSkip("DA_ASK_TEST is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1"
        passSilentClock()
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "URL shortener")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        card.tap()
        let paragraph = element(containing: "A URL shortener maps a long address")
        XCTAssertTrue(paragraph.waitForExistence(timeout: 10))

        func input(_ label: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ AND (elementType == %d OR elementType == %d)", label,
                XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)).firstMatch
        }

        // 点一个词，浮窗里有「提问」
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.08)).tap()
        let ask = app.buttons["提问"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10), "the popover offers to ask about the word")
        shot("ask-1-popover")
        ask.tap()

        // 提问卡片出现在这一段下面：常问的问题 + 输入框
        let suggestion = app.buttons["它在这里是什么意思？"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["整句"].exists, "the popover closes once the question card opens")
        XCTAssertTrue(input("问点什么…").exists)
        shot("ask-2-draft")
        suggestion.tap()

        // 回答一段一段到：先看到开头，说完之后出现「接着问」
        XCTAssertTrue(element(containing: "非限制性定语从句").waitForExistence(timeout: 20), "the answer shows up")
        let followUp = input("接着问…")
        XCTAssertTrue(followUp.waitForExistence(timeout: 20), "the follow-up field appears once the answer is complete")
        XCTAssertTrue(element(containing: "正因为如此").exists, "the whole answer arrived")
        shot("ask-3-answer")

        // 追问
        followUp.tap()
        followUp.typeText("Can you rephrase it?")
        shot("ask-4-typing")
        app.buttons["ask-send"].firstMatch.tap()
        XCTAssertTrue(element(containing: "That is why").waitForExistence(timeout: 20))
        XCTAssertTrue(input("接着问…").waitForExistence(timeout: 20))
        if app.keyboards.buttons["Return"].exists || app.keyboards.firstMatch.exists {
            paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap() // 点正文空白处收起键盘
        }
        shot("ask-5-follow-up")

        // 收起成一行，再点开
        scroll(to: app.buttons["收起"])
        app.buttons["收起"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label == %@", "提问：它在这里是什么意思？")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(element(containing: "非限制性定语从句").exists)
        XCTAssertTrue(element(containing: "2 问").exists)
        shot("ask-6-collapsed")

        // 按住再拖：选中一段短语，浮窗里是这段话。从第一行拖到第二行，页面不能跟着滚。
        let second = element(containing: "An idempotent write means")
        XCTAssertTrue(second.isHittable)
        let before = second.frame
        let from = second.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.08))
        let to = second.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.3))
        from.press(forDuration: 0.7, thenDragTo: to)
        XCTAssertTrue(app.buttons["复制"].waitForExistence(timeout: 5), "dragging after a long press selects a phrase")
        XCTAssertFalse(app.buttons["整句"].exists)
        XCTAssertEqual(second.frame.minY, before.minY, accuracy: 1, "the page stays put while selecting")
        XCTAssertTrue(element(containing: "idempotent write means that sending the same request").exists, "the popover shows the selected phrase")
        shot("ask-7-phrase-popover")
        app.buttons["提问"].tap()
        XCTAssertTrue(app.buttons["这句话的结构是怎样的？"].waitForExistence(timeout: 5), "a phrase gets sentence-style suggestions")

        // 上游出错：卡片里说清原因，可以重新回答
        let draft = input("问点什么…")
        draft.tap()
        draft.typeText("FAIL")
        app.buttons["ask-send"].firstMatch.tap()
        XCTAssertTrue(element(containing: "余额用完了").waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["重新回答"].exists)
        shot("ask-8-error")

        // 回答到一半点停止：已经到的留下，标明没说完
        let more = input("接着问…")
        reveal(more) // 键盘收起之后它在底部按钮栏的后面
        more.tap()
        more.typeText("SLOW please")
        app.buttons["ask-send"].firstMatch.tap()
        XCTAssertTrue(app.buttons["停止"].waitForExistence(timeout: 10))
        XCTAssertTrue(element(containing: "这里的").waitForExistence(timeout: 20), "the first words of the answer arrive")
        shot("ask-8a-streaming")
        app.buttons["停止"].tap()
        XCTAssertTrue(element(containing: "回答没有说完").waitForExistence(timeout: 10))
        XCTAssertFalse(element(containing: "正因为如此").exists, "the rest of the answer never arrived")
        shot("ask-8b-stopped")

        // 重启后提问还在（存在本机，也同步到了服务端）
        sleep(3) // 等同步
        app.terminate()
        app.launchEnvironment["DA_RESET"] = nil
        app.launchEnvironment["DA_AUTOSETUP_URL"] = nil
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = nil
        app.launch()
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        card.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "questions survive a restart")
        shot("ask-9-after-restart")

        // 点开，删除
        row.tap()
        XCTAssertTrue(element(containing: "非限制性定语从句").waitForExistence(timeout: 5))
        app.buttons["更多"].firstMatch.tap()
        app.buttons["删除这条提问"].tap()
        shot("ask-10-confirm-delete")
        app.buttons["删除"].tap()
        XCTAssertFalse(element(containing: "非限制性定语从句").waitForExistence(timeout: 3))
        XCTAssertFalse(row.exists)
        shot("ask-11-deleted")
    }

    /// 「改我的回答」和提问预设，以及每日、日读、实战里的「添加到记忆本」。
    /// 和 testAskAboutSelection 一样要对着假的上游跑：最后一问里有「我用英文写了下面这段话」时，
    /// 假上游回一行以「> 」开头的改写（We can generate keys from a counter…），后面跟几条说明。
    func testReviseMyAnswerAndAddToNotebook() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty, env["DA_ASK_TEST"] == "1" else {
            throw XCTSkip("DA_ASK_TEST is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1"
        passSilentClock()
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launch()

        func input(_ label: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ AND (elementType == %d OR elementType == %d)", label,
                XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)).firstMatch
        }
        func button(containing text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }

        // 每日顶栏的加号：不带来源，默认记单词
        let card = button(containing: "URL shortener")
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        app.buttons["添加到记忆本"].tap()
        XCTAssertTrue(input("英文").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["查词典"].exists, "from the daily page the form starts on a word")
        XCTAssertFalse(app.buttons["不记来源"].exists)
        shot("rev-1-add-from-daily")
        app.buttons["关闭"].tap()

        // 日读导航栏的加号：带着这篇文章作为来源，默认记句子
        card.tap()
        let paragraph = element(containing: "A URL shortener maps a long address")
        XCTAssertTrue(paragraph.waitForExistence(timeout: 10))
        app.buttons["添加到记忆本"].tap()
        let english = input("英文")
        XCTAssertTrue(english.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["查词典"].exists, "inside an article the form starts on a sentence")
        XCTAssertTrue(app.buttons["不记来源"].exists)
        XCTAssertTrue(element(containing: "How a URL shortener keeps its keys unique").exists)
        english.tap()
        english.typeText("Collisions never happen.")
        shot("rev-2-add-from-article")
        scroll(to: app.buttons["保存"])
        app.buttons["保存"].tap()
        XCTAssertTrue(paragraph.waitForExistence(timeout: 5))

        // 点词 → 提问 → 切到「改我的回答」
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.08)).tap()
        XCTAssertTrue(app.buttons["提问"].waitForExistence(timeout: 10))
        app.buttons["提问"].tap()
        XCTAssertTrue(app.buttons["它在这里是什么意思？"].waitForExistence(timeout: 5))
        app.buttons["改我的回答"].tap()
        let mine = input("用英文写下你的回答…")
        XCTAssertTrue(mine.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["它在这里是什么意思？"].exists, "suggested questions belong to the asking mode")
        XCTAssertEqual(app.buttons["更地道"].value as? String, "已选")
        XCTAssertEqual(app.buttons["纠正语法"].value as? String, "已选")
        XCTAssertEqual(app.buttons["讲讲为什么"].value as? String, "未选")
        XCTAssertTrue(app.buttons["用更简单的词"].exists)
        mine.tap()
        mine.typeText("We can use a counter to make keys.")
        // 一条都不选时发不出去
        app.buttons["更地道"].tap()
        app.buttons["纠正语法"].tap()
        XCTAssertTrue(element(containing: "至少选一条").waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["ask-send"].firstMatch.isEnabled)
        app.buttons["更地道"].tap()
        app.buttons["讲讲为什么"].tap()
        XCTAssertFalse(element(containing: "至少选一条").exists)
        shot("rev-3-composer")
        app.buttons["ask-send"].firstMatch.tap()

        // 回答：改好的句子单独成块，说完之后可以加入复盘
        XCTAssertTrue(element(containing: "We can generate keys from a counter").waitForExistence(timeout: 20))
        XCTAssertTrue(element(containing: "要求：更地道、讲讲为什么").exists, "my answer is shown with what I asked for")
        let save = app.buttons["加入复盘"]
        XCTAssertTrue(save.waitForExistence(timeout: 20), "the sentence can be saved once the answer is complete")
        XCTAssertTrue(element(containing: "技术语境里说").exists, "the explanation follows")
        if app.keyboards.firstMatch.exists {
            paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        }
        scroll(to: save)
        shot("rev-4-answer")
        save.tap()
        XCTAssertTrue(app.buttons["已加入"].waitForExistence(timeout: 5))
        XCTAssertTrue(input("用英文写下你的回答…").exists, "the follow-up stays in the mode I last used")
        shot("rev-5-saved")

        // 实战：首页和一节的导航栏都有加号，一节里带着来源
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["实战"].tap()
        XCTAssertTrue(element(containing: "Boarding at the Airport").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["添加到记忆本"].exists)
        shot("rev-6-scenes")
        button(containing: "Design a URL Shortener").tap()
        open(section: "Deep Dive")
        XCTAssertTrue(app.buttons["添加到记忆本"].waitForExistence(timeout: 5))
        app.buttons["添加到记忆本"].tap()
        XCTAssertTrue(app.buttons["不记来源"].waitForExistence(timeout: 5))
        XCTAssertTrue(element(containing: "Design a URL Shortener · Deep Dive").exists)
        shot("rev-7-add-from-section")
        app.buttons["不记来源"].tap()
        XCTAssertFalse(app.buttons["不记来源"].exists)
        app.buttons["关闭"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()

        // 记忆本里有刚才的两句，改好的那句记着我原来写的和来源
        app.buttons["复盘"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "句子")).firstMatch.tap()
        let saved = button(containing: "We can generate keys from a counter")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(button(containing: "Collisions never happen").exists)
        saved.tap()
        XCTAssertTrue(element(containing: "How a URL shortener keeps its keys unique").waitForExistence(timeout: 5))
        XCTAssertEqual(input("笔记").value as? String, "我原来写的：We can use a counter to make keys.")
        shot("rev-8-item")
        app.buttons["关闭"].tap()

        // 我的 → 提问预设：加一条、改一条、删一条
        app.buttons["我的"].tap()
        scroll(to: app.buttons["提问预设"])
        app.buttons["提问预设"].tap()
        XCTAssertTrue(app.buttons["preset-更地道"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["恢复默认"].isEnabled, "nothing to restore yet")
        shot("rev-9-presets")
        app.buttons["加一条"].tap()
        let name = input("名字（显示在提问卡片上）")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["保存"].isEnabled)
        name.tap()
        name.typeText("Formal")
        let say = input("对 AI 说的话")
        say.tap()
        say.typeText("Rewrite it for a formal email.")
        shot("rev-10-new-preset")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.buttons["preset-Formal"].waitForExistence(timeout: 5))
        app.buttons["preset-讲讲为什么"].tap()
        let rename = input("名字（显示在提问卡片上）")
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        rename.tap()
        rename.typeText("2")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.buttons["preset-讲讲为什么2"].waitForExistence(timeout: 5))
        app.buttons["preset-用更简单的词"].tap()
        XCTAssertTrue(app.buttons["删除这一条"].waitForExistence(timeout: 5))
        app.buttons["删除这一条"].tap()
        app.buttons["删除"].tap()
        XCTAssertFalse(app.buttons["preset-用更简单的词"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["恢复默认"].isEnabled)
        shot("rev-11-presets-edited")
        app.navigationBars.buttons.firstMatch.tap()

        // 回到那条提问：可选的要求跟着变了，改过名字的那条还勾着；已经问过的那一条不变
        app.buttons["每日"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "提问：We can use a counter")).firstMatch
        if row.waitForExistence(timeout: 3) { row.tap() }
        scroll(to: app.buttons["Formal"])
        XCTAssertTrue(app.buttons["Formal"].exists)
        XCTAssertEqual(app.buttons["讲讲为什么2"].value as? String, "已选")
        XCTAssertFalse(app.buttons["用更简单的词"].exists)
        XCTAssertTrue(element(containing: "要求：更地道、讲讲为什么").exists)
        shot("rev-12-new-chips")
    }

    /// 改写有好几段时，每一段都是能收进记忆本的句子；问和答里的英文和正文一样可以点词、选句，浮窗里有释义和译文。
    /// 和 testAskAboutSelection 一样要对着假的上游跑：用户写的话里有 PARAGRAPHS 时，它回两段改写，只有第一段带「> 」。
    func testSelectInsideAnAnswer() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty, env["DA_ASK_TEST"] == "1" else {
            throw XCTSkip("DA_ASK_TEST is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1"
        passSilentClock()
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launch()

        func labelled(beginning text: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
        }
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "URL shortener")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        card.tap()
        let paragraph = element(containing: "A URL shortener maps a long address")
        XCTAssertTrue(paragraph.waitForExistence(timeout: 10))
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.08)).tap()
        XCTAssertTrue(app.buttons["提问"].waitForExistence(timeout: 10))
        app.buttons["提问"].tap()
        XCTAssertTrue(app.buttons["改我的回答"].waitForExistence(timeout: 5))
        app.buttons["改我的回答"].tap()
        let input = app.descendants(matching: .any)["ask-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("The stone is very crazy, and sometimes I remember a news. PARAGRAPHS")
        app.buttons["ask-send"].firstMatch.tap()

        // 两段改写各成一块，各有一个「加入复盘」
        let second = labelled(beginning: "Storms can be terrifying, and I remember a news story.")
        XCTAssertTrue(second.waitForExistence(timeout: 20), "the paragraph without a quote mark is still a sentence card")
        let saves = app.buttons.matching(NSPredicate(format: "label == %@", "加入复盘"))
        let both = expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: saves)
        wait(for: [both], timeout: 20)
        if app.keyboards.firstMatch.exists {
            paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        }
        let translation = app.descendants(matching: .any)["popover-translation"]
        let mine = labelled(beginning: "我写的：The stone is very crazy")
        XCTAssertTrue(mine.exists)
        /// 点卡片里的空白处，收起浮窗。
        func dismiss() {
            mine.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
            XCTAssertFalse(app.buttons["整句"].waitForExistence(timeout: 1), "a tap on the card's blank space closes the popover")
            XCTAssertFalse(translation.exists)
        }

        // 我自己写的那一条：点一个词出释义，「整句」只到句号为止，有译文；不能再就它提问
        scroll(to: mine)
        shot("inside-1-answer")
        mine.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(app.buttons["整句"].waitForExistence(timeout: 10), "a word in my own text opens the word popover")
        XCTAssertFalse(app.buttons["提问"].exists, "no asking about text inside an ask card")
        shot("inside-2-word-in-mine")
        app.buttons["整句"].tap()
        XCTAssertTrue(translation.waitForExistence(timeout: 20))
        XCTAssertEqual(translation.label, "【译】The stone is very crazy, and sometimes I remember a news.")
        shot("inside-3-sentence-in-mine")
        dismiss()

        // 回答里的第二段：点词、整句、译文，加入复盘
        reveal(second)
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.15)).tap()
        XCTAssertTrue(app.buttons["整句"].waitForExistence(timeout: 10), "a word in the answer opens the word popover")
        XCTAssertFalse(app.buttons["提问"].exists)
        shot("inside-4-word-in-answer")
        app.buttons["整句"].tap()
        XCTAssertTrue(translation.waitForExistence(timeout: 20))
        XCTAssertEqual(translation.label, "【译】Storms can be terrifying, and I remember a news story.")
        shot("inside-5-sentence-in-answer")
        dismiss()

        // 说明那几行：长按「原来的片段 → 改后的片段：中文」里的英文，只选中箭头前的那一段
        let note = labelled(beginning: "The stone is very crazy →")
        reveal(note)
        // 横向 0.15 落在 stone 上（0.1 正好是 The 和 stone 之间的空隙，点在空隙上不算点到词）
        note.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.15)).press(forDuration: 0.8)
        XCTAssertTrue(translation.waitForExistence(timeout: 20), "long press selects the English fragment")
        XCTAssertEqual(translation.label, "【译】The stone is very crazy")
        shot("inside-6-fragment-in-note")
        dismiss()

        // 第二段照样能收进记忆本
        reveal(saves.element(boundBy: 1))
        saves.element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["已加入"].waitForExistence(timeout: 5))
        shot("inside-7-saved")

        // 浮窗开着的时候把卡片收起：里面的文字没了，浮窗跟着收起
        note.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.15)).tap()
        XCTAssertTrue(app.buttons["整句"].waitForExistence(timeout: 10))
        app.buttons["收起"].firstMatch.tap()
        XCTAssertFalse(app.buttons["整句"].waitForExistence(timeout: 2), "collapsing the card closes a popover that points into it")
        XCTAssertFalse(note.exists)
        shot("inside-8-collapsed")
    }

    /// 选中一句话：内容里没有现成的中文，浮窗里出现 AI 给的译文；再选一次是直接显示，不再问。
    /// 和 testAskAboutSelection 一样要对着假的上游跑（它把要翻译的内容原样带回来，前面加「【译】」）。
    func testTranslatesSelection() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty, env["DA_ASK_TEST"] == "1" else {
            throw XCTSkip("DA_ASK_TEST is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        app.launchEnvironment["DA_MUTE"] = "1"
        passSilentClock()
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "URL shortener")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        card.tap()
        let paragraph = element(containing: "A URL shortener maps a long address")
        XCTAssertTrue(paragraph.waitForExistence(timeout: 10))
        let translation = app.descendants(matching: .any)["popover-translation"]

        // 长按选中第一句
        let spot = paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.08))
        spot.press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["复制"].waitForExistence(timeout: 10), "long press selects the sentence")
        XCTAssertTrue(translation.waitForExistence(timeout: 20), "the popover shows a translation")
        XCTAssertTrue(translation.label.hasPrefix("【译】A URL shortener maps a long address"), translation.label)
        XCTAssertFalse(translation.label.contains("The hard part"), "only the selected sentence is translated: \(translation.label)")
        XCTAssertTrue(app.buttons["朗读"].exists, "the popover can read the selection aloud")
        shot("translate-1-sentence")

        // 加入复盘：译文作为释义记下来
        app.buttons["加入复盘"].tap()
        XCTAssertTrue(app.buttons["已加入"].waitForExistence(timeout: 5))

        // 点一下标题把浮窗收起，再回来选这一句：译文立刻就在（本机记着，不再问服务端）
        element(containing: "keeps its keys unique").tap()
        sleep(1)
        XCTAssertFalse(translation.exists, "the sentence popover is gone")
        spot.press(forDuration: 0.8)
        XCTAssertTrue(translation.waitForExistence(timeout: 3), "a repeated selection shows the remembered translation")
        XCTAssertTrue(translation.label.hasPrefix("【译】A URL shortener"), translation.label)
    }

    private func open(section title: String) {
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "section card \(title)")
        scroll(to: card)
        card.tap()
    }

    /// 往上滑，直到元素能点到。
    /// 朗读全文时的进度条、上一句 / 下一句、点进度条跳转。
    /// 默认用 DA_SILENT_CLOCK：照常合成，不开声音设备（Mac 锁着屏时模拟器里一出声就崩），检查的是进度和跳转。
    func testReadAloudControls() throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["DA_REG_CODE"], !code.isEmpty else {
            throw XCTSkip("DA_REG_CODE is not set")
        }
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["DA_RESET"] = "1"
        // 默认不开声音设备，Mac 锁着屏也能跑；加 TEST_RUNNER_DA_REAL_AUDIO=1 就走真的播放器（静音）
        if env["DA_REAL_AUDIO"] == "1" {
            app.launchEnvironment["DA_MUTE"] = "1"
        } else {
            app.launchEnvironment["DA_SILENT_CLOCK"] = "1"
        }
        // 平时两条路都会走到：第一次跑是现合成，之后模拟器里有存好的声音。
        // 加 TEST_RUNNER_DA_SPEECH_CACHE=off 可以强制每次都现合成
        if env["DA_SPEECH_CACHE"] == "off" {
            app.launchEnvironment["DA_SPEECH_CACHE"] = "off"
        }
        app.launchEnvironment["DA_AUTOSETUP_URL"] = env["DA_URL"] ?? "http://127.0.0.1:8080"
        app.launchEnvironment["DA_AUTOSETUP_CODE"] = code
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "URL shortener")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        card.tap()
        XCTAssertTrue(app.buttons["朗读全文"].waitForExistence(timeout: 10))
        let bar = app.descendants(matching: .any)["speak-progress"]
        XCTAssertFalse(bar.exists, "no progress bar until reading starts")

        func percent() -> Int { Int((bar.value as? String ?? "").replacingOccurrences(of: "%", with: "")) ?? -1 }
        func wait(_ what: String, timeout: TimeInterval = 20, until condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition(), Date() < deadline { usleep(200_000) }
            XCTAssertTrue(condition(), what)
        }

        // 文章的声音是打开了才合成的：底部有一行小字说合成到哪了，合成完变成「已合成」
        let preparation = app.descendants(matching: .any)["speech-preparation"]
        if env["DA_SPEECH_CACHE"] == "off" {
            // 不用缓存时没有什么可以提前合成的，这一行不出现
            sleep(2)
            XCTAssertFalse(preparation.exists)
        } else {
            XCTAssertTrue(preparation.waitForExistence(timeout: 10), "the reader says how much of the speech is ready")
            shot("speak-0-preparing")
            wait("the article's speech gets synthesised while it is open", timeout: 180) {
                preparation.value as? String == "已合成"
            }
            shot("speak-0-prepared")
        }

        app.buttons["朗读全文"].tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertFalse(preparation.exists, "while reading, the playback bar takes the place of the preparation line")
        // 声音已经提前合成好的话是立刻开始读的，读到这个数的时候可能已经走了一两个词
        XCTAssertLessThanOrEqual(percent(), 3)
        // 读起来之后进度自己往前走
        wait("progress advances while reading") { percent() > 0 }
        shot("speak-1-progress")

        // 暂停：进度停住，按钮变成「继续」；继续之后从停下的地方接着走
        let pause = app.buttons["speak-pause"]
        XCTAssertEqual(pause.label, "暂停朗读")
        pause.tap()
        XCTAssertEqual(pause.label, "继续朗读")
        let held = percent()
        sleep(3)
        XCTAssertEqual(percent(), held, "nothing moves while paused")
        XCTAssertTrue(app.buttons["停止朗读"].exists, "pausing is not stopping")
        shot("speak-1b-paused")
        pause.tap()
        XCTAssertEqual(pause.label, "暂停朗读")
        wait("reading goes on from where it paused") { percent() > held }
        XCTAssertLessThan(percent(), held + 8, "resuming does not jump ahead")
        // 暂停着去读一个词（浮窗里的朗读）：这一篇还在，进度条不收起、停在原地；词读完之后仍然暂停着，继续时接着读
        pause.tap()
        let parked = percent()
        let firstParagraph = element(containing: "A URL shortener maps a long address")
        let meta = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "约 1 分钟")).firstMatch
        // 页面还在开头时这一行的位置。后面跳句会带着页面滚，要在那之前记
        let metaTop = meta.frame.minY
        let speakWord = app.buttons["朗读"]
        firstParagraph.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.08)).tap()
        XCTAssertTrue(speakWord.waitForExistence(timeout: 10), "the word popover has a speak button")
        speakWord.tap()
        XCTAssertTrue(bar.exists, "reading a word while paused keeps the article's progress bar")
        XCTAssertEqual(pause.label, "继续朗读")
        shot("speak-1c-word-while-paused")
        sleep(4) // 等这个词读完
        XCTAssertTrue(speakWord.exists, "the word has been read")
        XCTAssertTrue(bar.exists, "the progress bar is still there after the word")
        XCTAssertEqual(percent(), parked, "the article stays where it was paused")
        XCTAssertEqual(pause.label, "继续朗读", "the article is still paused after the word")
        XCTAssertEqual(app.buttons.matching(identifier: "停止朗读").count, 1, "the article can still be stopped")
        meta.tap() // 收起浮窗
        pause.tap()
        XCTAssertEqual(pause.label, "暂停朗读")
        wait("reading goes on from where it paused, after the word") { percent() > parked }
        XCTAssertLessThan(percent(), parked + 8, "resuming after the word does not jump ahead")
        // 正读着的时候读一个词：这一篇停下来等着，不会被丢掉；这时点下一句管的还是这一篇
        firstParagraph.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.08)).tap()
        XCTAssertTrue(speakWord.waitForExistence(timeout: 10))
        speakWord.tap()
        XCTAssertTrue(bar.exists, "reading a word while the article plays keeps the progress bar")
        XCTAssertEqual(pause.label, "继续朗读", "the article waits while the word is read")
        let waiting = percent()
        app.buttons["下一句"].tap()
        XCTAssertEqual(pause.label, "暂停朗读", "skipping takes the article up again")
        wait("reading goes on after skipping away from the word") { percent() > waiting }
        meta.tap()

        // 暂停着的时候点下一句：跳过去，并且接着读
        pause.tap()
        let heldAgain = percent()
        app.buttons["下一句"].tap()
        XCTAssertEqual(pause.label, "暂停朗读", "skipping while paused starts reading again")
        wait("reading goes on after skipping while paused") { percent() > heldAgain }

        // 下一句：连点三下，往前跳了一截
        let beforeSkip = percent()
        for _ in 0..<3 { app.buttons["下一句"].tap() }
        let third = percent()
        XCTAssertGreaterThan(third, beforeSkip + 5)
        // 上一句：这一句才刚开始响，连点两下，退到了前面的句子
        //（点第一下时这一句可能已经响了一会儿，那一下是回句首；紧接着的第二下一定是往前一句）
        app.buttons["上一句"].tap()
        app.buttons["上一句"].tap()
        let second = percent()
        XCTAssertLessThan(second, third)
        // 读了一会儿之后再点上一句：回到正在读的这一句的开头，不会退到比刚才更前面
        wait("reading resumes after a skip") { percent() > second }
        sleep(2)
        let mid = percent()
        XCTAssertGreaterThan(mid, second)
        app.buttons["上一句"].tap()
        let back = percent()
        XCTAssertLessThanOrEqual(back, mid, "going back never moves forward")
        XCTAssertGreaterThanOrEqual(back, second, "going back mid-sentence restarts the sentence instead of leaving it")
        // 跳过去之后接着读（进度接着走说明在读）
        wait("reading resumes after going back") { percent() > back }

        // 点进度条靠后的位置：跳到那附近的一句开头，页面跟着滚到那一段
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        let sought = percent()
        XCTAssertGreaterThan(sought, 55)
        XCTAssertLessThanOrEqual(sought, 80)
        wait("the page scrolls to the paragraph being read", timeout: 5) { meta.frame.minY < metaTop - 50 }
        shot("speak-2-sought")
        // 拖回开头
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            .press(forDuration: 0.2, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)))
        XCTAssertLessThanOrEqual(percent(), 3)
        wait("the page scrolls back to the beginning", timeout: 5) { abs(meta.frame.minY - metaTop) < 20 }

        // 一直点下一句：过了最后一句就是读完，进度条收起
        var taps = 0
        while app.buttons["下一句"].exists, taps < 40 {
            app.buttons["下一句"].tap()
            taps += 1
        }
        XCTAssertGreaterThan(taps, 5)
        XCTAssertTrue(app.buttons["朗读全文"].waitForExistence(timeout: 5))
        XCTAssertFalse(bar.exists)

        // 不去动它：自己读到最后也会收起（跳到最后一句等它读完）
        app.buttons["朗读全文"].tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        wait("the bar goes away when the last sentence has been read", timeout: 40) { !bar.exists }
        XCTAssertTrue(app.buttons["朗读全文"].exists)
    }

    /// Mac 锁着屏时系统不给声音输出，模拟器里一开始朗读 App 就卡死。
    /// 这时给测试加 TEST_RUNNER_DA_SILENT_CLOCK=1：照常合成，不开声音设备，朗读之外的步骤照样能验证。
    private func passSilentClock() {
        let env = ProcessInfo.processInfo.environment
        if env["DA_SILENT_CLOCK"] == "1" { app.launchEnvironment["DA_SILENT_CLOCK"] = "1" }
        // 排查用：不提前合成朗读的声音（它在后台占着处理器）
        if env["DA_NO_PREPARE"] == "1" { app.launchEnvironment["DA_NO_PREPARE"] = "1" }
    }

    /// 往上滑到这个元素整个在底部按钮栏的上面。阅读页底部的按钮栏盖在内容上：
    /// 被它挡着的元素 `isHittable` 也是真的，点下去却落在按钮上，所以 `scroll(to:)` 不够用。
    private func reveal(_ element: XCUIElement) {
        var tries = 0
        while !(element.exists && element.frame.minY > 120 && element.frame.maxY < app.frame.height * 0.7) && tries < 12 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.6))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.4)))
            tries += 1
        }
    }

    private func scroll(to element: XCUIElement) {
        var tries = 0
        while !(element.exists && element.isHittable) && tries < 12 {
            app.swipeUp(velocity: .slow)
            tries += 1
        }
    }
}
