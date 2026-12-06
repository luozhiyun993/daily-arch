# Daily Arch App（iOS + macOS）

一套 SwiftUI 代码，同时跑在 iPhone 和 Mac 上，同一个用户在两边的数据互通。界面按设计文档 3.9 节的方案 E。

- **每日**：一卒和日读，按日期翻看。正文里点词出浮窗（音标、发音、释义、加入复盘），长按选整句，可以朗读。
- **实战**：按栏目列出学习项目，每个项目分几节，每节由内容块组成（词汇、句型、对话、问答、短文、提纲、对比、图、代码、数字、说明、自查，共 12 种），带简单的遮挡练习。
- **复盘**：记忆本（单词 / 句子 / 段落，可搜索、可手动添加）和按记忆曲线的复习。
- **我的**：足迹（月历）、设备（关联新设备、重置恢复码）、Agent 接入（令牌、配额、推送记录）、设置（等级、朗读口音和语速、通知）。
- **iOS 桌面小组件**：今天的一卒。

## 跑起来

先把服务端跑起来，导入词典并放一点示例内容，见 [server/README.md](../server/README.md)。

```bash
open app/DailyArch.xcodeproj
```

在 Xcode 顶部选运行目标：

- **My Mac**：直接运行，不需要开发者账号。
- **iPhone 模拟器**：直接运行。
- **真机**：在 `DailyArch` 和 `DailyArchWidget` 两个 target 的 Signing & Capabilities 里都选你的个人团队。免费账号签的 App 7 天后过期，需要重新安装，数据不会丢。真机要连电脑上的服务端，把 `server/.env` 里的 `DA_BIND` 改成 `0.0.0.0`，App 里填电脑的局域网地址。
  - 小组件和 App 之间靠共用的钥匙串分组传数据（`WidgetShare.swift`），同一个开发团队签名的就能用，不需要在开发者账号里注册 App Group，免费账号也能签。如果 Xcode 说 Bundle ID 不能用，把 `project.yml`、`Config/*.entitlements`、`WidgetShare.swift` 里的 `dev.dailyarch` 换成你自己的前缀，重新运行 `xcodegen`。

第一次打开是引导页：

- **新建**：填服务器地址（本机是 `http://127.0.0.1:8080`）和注册口令（`server/.env` 里的 `DA_REGISTRATION_CODE`）。之后会显示一次恢复码，请存好。
- **关联已有数据**：在第一台设备的「我的 → 设备」里生成关联码（10 分钟有效），在第二台设备上填进去，两台就是同一个用户了。也可以填恢复码。

## 装到自己的 Mac 和 iPhone 上

不想每次都从 Xcode 运行的话，可以构建正式版装上。下面的 `<TEAM>` 是你的开发团队 ID（Xcode → Settings → Accounts 里能看到）。

```bash
cd app

# Mac：构建后拷进「应用程序」
xcodebuild -project DailyArch.xcodeproj -scheme DailyArch -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build \
  CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM=<TEAM> CODE_SIGN_STYLE=Manual build
ditto build/Build/Products/Release/DailyArch.app /Applications/DailyArch.app

# iPhone：手机用线连上电脑并解锁。<设备 ID> 用 xcrun devicectl list devices 查
xcodebuild -project DailyArch.xcodeproj -scheme DailyArch -configuration Release \
  -destination 'id=<设备 ID>' -derivedDataPath build-ios \
  -allowProvisioningUpdates DEVELOPMENT_TEAM=<TEAM> build
xcrun devicectl device install app --device <设备 ID> build-ios/Build/Products/Release-iphoneos/DailyArch.app
```

- iPhone 那一步要求 Xcode 里登录了你的 Apple ID（Settings → Accounts），否则会报 `No Accounts`。
- 第一次在手机上打开前，要在手机的「设置 → 通用 → VPN 与设备管理」里信任你的开发者证书；系统要求的话还要打开「设置 → 隐私与安全性 → 开发者模式」。
- 免费账号签的 iPhone App 7 天后过期，过期后重新执行 iPhone 那两条命令，数据不会丢。
- Mac 的正式版把登录凭证存在钥匙串里；钥匙串写不进去时退回 App 沙盒里的文件。

## 换服务器

服务端连同数据搬到新地址后，不用退出重新关联：「我的 → 服务器」里把地址改成新的。App 会先用这台设备的凭证去新地址试一下，新服务器认得才保存。公网地址必须是 https；本机、局域网和 Tailscale 地址可以用 http。

## 朗读音色

朗读用系统的语音合成，会自动选这个口音下设备上装着的最好的音色（优质 > 增强 > 默认），「我的」页能看到现在用的是哪个。默认音色比较生硬，更好的要自己下载：iPhone 在「设置 → 辅助功能 → 朗读内容 → 声音 → 英语」，Mac 在「系统设置 → 辅助功能 → 朗读内容 → 系统语音 → 管理语音」。

## 结构

```
project.yml            Xcode 工程的定义。工程文件由 XcodeGen 生成：cd app && xcodegen
DailyArch/             App 的界面代码
  DailyArchApp.swift     入口、登录状态、后台刷新
  Services.swift         学习数据在界面层的入口（LearningModel）、朗读（Speaker）
  Notifier.swift         本机通知、给小组件传数据
  Theme.swift            颜色、字体、按钮和卡片样式
  Views/Face.swift       会浮动的笑脸、来源色块、流动的渐变底色、「内容到达」的三个点
  Views/EnglishText.swift  可以点词的英文正文和浮窗
  Views/BlockViews.swift   实战的 12 种内容块
  Views/…                引导页、每日、阅读页、实战、复盘、我的、主框架
  DebugSnapshot.swift    开发用：不显示窗口，直接把 Mac 的界面渲染成图
  Fonts/                 打包的字体，见里面的 README
DailyArchWidget/       iOS 桌面小组件
DailyArchKit/          不依赖界面的共享代码（Swift 包）：数据模型、接口调用、凭证存储、离线缓存、
                       分词、记忆算法、学习数据的本地存储和同步
DailyArchUITests/      界面自动化测试
Config/                Info.plist（由 XcodeGen 生成）和各 target 的权限文件
Tools/MakeIcon.swift   生成 App 图标
```

增删源文件或改了 `project.yml` 之后，重新运行一次 `xcodegen`（`brew install xcodegen`）。

## 测试

```bash
# 共享代码的单元测试，不需要服务端
cd app/DailyArchKit && swift test

# 加上对着真实服务端的用例（词典、同步、实战、设备、令牌）
DA_LIVE_URL=http://127.0.0.1:8080 DA_LIVE_REG_CODE=<注册口令> swift test

# 界面测试：在模拟器里把主要流程点一遍
cd app && TEST_RUNNER_DA_REG_CODE=<注册口令> xcodebuild test -project DailyArch.xcodeproj \
  -scheme DailyArch -destination 'platform=iOS Simulator,name=iPhone 17'
```

界面测试有四条，需要服务端里有 `seed-sample.sh` 推的示例内容和导入好的词典：

- `testCreateReadAndSignOut`：输错口令 → 输对 → 恢复码 → 每日 → 阅读、译文 → 点词、加入复盘、整句 → 朗读 → 读完了 → 翻日期 → 退出 → 重启仍在引导页。
- `testScenesReviewAndMe`：一卒加入复盘 → 实战项目、学完一节、各种内容块、对话练习 → 复习一轮 → 手动添加（词典自动带出）→ 条目详情 → 足迹 → 设备（生成关联码）→ Agent 接入（建令牌）→ 退出。
- `testNotificationAndWidget`（要加 `TEST_RUNNER_DA_NOTIFY_TEST=1`）：打开通知，等外面推一条新的一卒，看「内容到达」和通知横幅。需要另一个进程在测试写出 `ready.txt` 之后推内容，平时不跑。
- `testWidgetOnHomeScreen`（要加 `TEST_RUNNER_DA_WIDGET_TEST=1`）：把小组件加到模拟器桌面。它操作的是系统桌面，步骤跟系统版本和语言有关，平时不跑。

这些测试会在服务端留下测试用户，只对着本地的开发服务端跑。每条都要新建用户，服务端默认每小时只让注册 5 次，见 server/README 里 `DA_REGISTER_PER_HOUR` 的说明。

## 几个需要知道的做法

- **字体**：英文学习内容用 JetBrains Mono（不带连字的 NL 版），标题用 Newsreader，都随 App 打包，见 `DailyArch/Fonts/README.md`。
- **明文 HTTP**：App 只允许对本机和局域网地址走 HTTP，公网地址必须是 HTTPS。
- **凭证存在哪**：iOS 和正式构建存在系统钥匙串里。Mac 的开发构建存在 App 沙盒里的一个文件中，因为没有开发者账号签名的 Mac App 每次重新编译后读钥匙串都会弹密码框。
- **学习数据存在哪**：记忆本、复习记录、进度、足迹存在 App 沙盒里的一个 JSON 文件中，改动后自动同步到服务端。退出设备时本机这份会清掉，服务端的还在。
- **离线**：看过的内容和查过的词按原样缓存在磁盘上，没网时能读、能复习，并提示「离线中」。离线时的改动等有网了再同步。
- **朗读**：用系统自带的语音合成，不联网。想要更自然的声音，可以在系统设置的「辅助功能 → 朗读内容 → 声音」里下载英语的增强音质。
- **通知**：没有付费开发者账号用不了苹果的远程推送，所以是 App 自己去问服务端：开着时每 15 分钟一次，iOS 在后台时由系统不定期叫醒（时机由系统决定，可能晚几十分钟到几小时）。两种通知默认都关着，在「我的」里打开。
- **小组件只有 iOS 版**，Mac 上没有做。小组件自己不联网，显示的是 App 上一次拿到的当天的一卒。
- **只有浅色**：目前强制浅色外观，深色模式还没设计。
- **开发用的启动变量**（只在 Debug 构建生效）：
  - `DA_AUTOSETUP_URL` + `DA_AUTOSETUP_CODE`：跳过引导页自动注册；换成 `DA_AUTOLINK_CODE` 则是用关联码或恢复码关联已有用户。
  - `DA_RESET=1`：启动时清掉本机凭证。`DA_SECTION=scenes|review|me`：启动后停在某个栏目。`DA_OPEN_FIRST_ARTICLE=1`：自动打开第一篇。
  - `DA_CHECK_SECONDS=3`：把「每 15 分钟问一次有没有新内容」调短。`DA_NOTIFY_ALWAYS=1`：App 在前台时也发通知。`DA_DUMP_PENDING=1`：把排好的复盘提醒打印出来。
  - `DA_SNAPSHOT=1`（只有 Mac）：不显示窗口，把四个栏目各渲染成一张图存到 App 沙盒的临时目录（`~/Library/Containers/dev.dailyarch.app/Data/tmp/`），然后退出。

## 还没做的

- 真机上只验证到「用免费账号签名、装到 iPhone 上」这一步。装上之后的实际使用（小组件能不能读到内容、iOS 后台刷新多久被叫醒一次）还没有验证。
- 拖选任意范围作为短语加入；记忆本按来源筛选。
- 一天有多条一卒时横滑（现在是上下排列）。
- Mac 的小组件；深色模式。
- 通知按来源和类型分别开关。
