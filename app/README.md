# Daily Arch App（iOS + macOS）

一套 SwiftUI 代码，同时跑在 iPhone 和 Mac 上，同一个用户在两边的数据互通。界面按设计文档 3.9 节的方案 E。

- **每日**：一卒和日读，按日期翻看。正文里点词出浮窗（音标、发音、释义、加入复盘），长按选整句，按住再拖选一段短语；选中的句子和短语在浮窗里有中文翻译（内容没带时由 AI 翻）和朗读按钮。日读可以朗读全文，带进度条、暂停 / 继续和上一句 / 下一句（Mac 上的快捷键是空格、←、→）；文章的声音在打开它的时候合成，底部有一行字说合成到哪了。
- **划词提问**：选中的词、句、短语可以直接问 AI，问答像批注一样排在那一段下面，可以追问，两端同步。提问卡片有两档：「问它」，和「改我的回答」（用英文写下自己的回答，勾选要求让 AI 改；回答里改好的句子可以直接加入复盘，改写有几段就有几块）。问和答里的英文和正文一样可以点词、长按选句、拖选短语，浮窗里有释义、翻译、朗读和加入复盘，只是不能再就它提问。输入框写长了在框里滚动，Mac 上右边有滚动条。
- **实战**：按栏目列出学习项目，每个项目分几节，每节由内容块组成（词汇、句型、对话、问答、短文、提纲、对比、图、代码、数字、说明、自查，共 12 种），带简单的遮挡练习。
- **复盘**：记忆本（单词 / 句子 / 段落，可搜索、可手动添加）和按记忆曲线的复习。
- **我的**：足迹（月历）、设备（关联新设备、重置恢复码）、Agent 接入（令牌、配额、推送记录）、设置（等级、朗读音色和语速、通知）。
- **iOS 桌面小组件**：今天的一卒。

## 跑起来

先把服务端跑起来，导入词典并放一点示例内容，见 [server/README.md](../server/README.md)。

朗读用的模型和运行库有三百多 MB，不在 git 里。第一次先下载（之后不用再跑，没有它们工程编译不过）：

```bash
cd app && scripts/fetch-kokoro.sh
# 访问不了 huggingface.co 时：HF_ENDPOINT=https://hf-mirror.com scripts/fetch-kokoro.sh
```

然后打开工程：

```bash
open app/DailyArch.xcodeproj
```

在 Xcode 顶部选运行目标：

- **My Mac**：直接运行，不需要开发者账号。
- **iPhone 模拟器**：直接运行。
- **真机**：在 `DailyArch` 和 `DailyArchWidget` 两个 target 的 Signing & Capabilities 里都选你的个人团队。免费账号签的 App 7 天后过期，需要重新安装，数据不会丢。真机要连电脑上的服务端，把 `server/.env` 里的 `DA_BIND` 改成 `0.0.0.0`，App 里填电脑的局域网地址。
  - 小组件和 App 之间靠共用的钥匙串分组传数据（`WidgetShare.swift`），同一个开发团队签名的就能用，不需要在开发者账号里注册 App Group，免费账号也能签。如果 Xcode 说 Bundle ID 不能用，把 `project.yml`、`Config/*.entitlements`、`WidgetShare.swift` 里的 `dev.dailyarch` 换成你自己的前缀，重新运行 `xcodegen`。

第一次打开是引导页：

- **新建**：填服务器地址（本机是 `http://127.0.0.1:8080`）和注册口令（`server/.env` 里的 `DA_REGISTRATION_CODE`；服务器开放注册时不用填）。之后会显示一次恢复码，请存好。
- **关联已有数据**：在第一台设备的「我的 → 设备」里生成关联码（10 分钟有效），在第二台设备上填进去，两台就是同一个用户了。也可以填恢复码。

## 装到自己的 Mac 和 iPhone 上

不想每次都从 Xcode 运行的话，可以构建正式版装上。下面的 `<TEAM>` 是你的开发团队 ID（Xcode → Settings → Accounts 里能看到）。

```bash
cd app

# Mac：构建后拷进「应用程序」
xcodebuild -project DailyArch.xcodeproj -scheme DailyArch -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build \
  CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM=<TEAM> CODE_SIGN_STYLE=Manual build
osascript -e 'tell application id "dev.dailyarch.app" to quit'   # 正开着的话先退出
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

### 打一个可以发给别人的 Mac 包

```bash
cd app && scripts/package-mac.sh        # 得到 .build/package/DailyArch-<版本>.zip 和它的 sha256
```

版本号取 `project.yml` 里的 `MARKETING_VERSION`。包是临时签名的（不带开发者证书，证书名里有 Apple ID），也去掉了调试符号（里面有本机的源码路径）；脚本会检查这两点，不满足就不出包。没有公证，别人第一次打开前要运行 `xattr -dr com.apple.quarantine /Applications/DailyArch.app`。每次更新后第一次打开，系统可能会问一次钥匙串密码（临时签名的 App 每个版本在系统眼里都是不同的程序）。

## 默认服务器

打包的人可以把自己的服务器写进包里，新装的 App 打开就连它：引导页不用填地址，服务器开放注册的话点「开始」就进去了。引导页上会写明在默认服务器上新建的账户有什么限制（App 问服务器的 `GET /v1/server` 得到的，比如免费账户每天最多推 20 条、不能用 AI），并且说明服务器可以换成自己的：点「换成自己的」填地址。进去之后，「我的 › 账户」里有账户等级、限制和用户 ID（开通付费账户时发给服务器的运营者）。服务器不分级时没有这一行。

- 地址不在仓库里：`cp Config/Local.xcconfig.example Config/Local.xcconfig`，把里面的 `DA_DEFAULT_SERVER` 改成你的主机名（不写 `https://`），重新构建。`Local.xcconfig` 不进 git。没有这个文件就是没有默认服务器，引导页让用户自己填地址。
- **只有正式构建（Release）用包里写的地址。** 开发构建（Debug）只认环境变量 `DA_DEFAULT_SERVER`：界面测试是从引导页开始新建用户的，不能一不小心建到线上去。
- 免费账户在 App 里：提问卡片里不给输入框，写着这是付费账户的功能；选中句子时译文的位置是一行「翻译是付费账户的功能」；「Agent 接入」的配额里多一行「今天一共」。运营者改了等级之后，App 回到前台或进「账户」页时就知道了。

## 换服务器

服务端连同数据搬到新地址后，不用退出重新关联：「我的 → 服务器」里把地址改成新的。App 会先用这台设备的凭证去新地址试一下，新服务器认得才保存。公网地址必须是 https；本机、局域网和 Tailscale 地址可以用 http。

## 朗读

声音由打进 App 的 [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) 模型在设备上合成，不联网，也不经过服务端。「我的 → 朗读音色」里有 28 个英语音色（美音、英音，女声、男声），每个都能先试听；口音跟着音色走。语速仍然是慢、正常、快三档。

一句话是这样变成声音的（代码在 `KokoroKit/`）：

1. **英文 → 音素**（`EnglishG2P.swift`、`Lexicon.swift`）。照着 Kokoro 配套的发音库 misaki 写的 Swift 版：查它的两本发音词典（每种口音约 18 万词），处理数字、金额、年份、缩写、复数和时态变形。和原版对比的测试见下面「测试」。
2. **音素 → 声音**（`KokoroEngine.swift`）。用 ONNX Runtime 跑 8 位量化的模型（92 MB）。一段话按句子切开，一小段一小段地合成、边合成边播，所以点下去一两秒就出声。
3. **高亮**。模型除了声音还给出每个音素的时长，据此算出每个词的起止时间，播到哪个词就高亮哪个词（`Speaker.swift`）。
4. **缓存和提前合成**（`DailyArchKit` 的 `SpeechCache`，`Speaker.prepare`）。一段文字合成出的声音连同每个词的时间存成一个文件，放在系统的缓存目录里；文件名是「文字 + 音色 + 语速 + 合成方式的版本」的指纹，任何一样变了都是另一份，所以声音和文字不会错位。一卒短，打开 App、回到前台、发现新内容时就提前合成好（`AppModel.prepareSpeech`）。文章长（一分钟的声音约 3 MB），打开哪篇才合成哪篇，离开就停，已经合成的留着（`Speaker.open` / `close`）；合成到哪了由 `Speaker.preparation` 告诉阅读页，显示成底部的一行小字和细进度条，合成完是「朗读已合成」。用户正在听的时候提前合成会让路。iPhone 上，正开着的那篇文章还在合成的时候屏幕不会自己熄（一锁屏 App 退到后台，合成就停了）；合成完、离开这一篇、或者这会儿不在合成（省电模式、机器发烫；合成到一半才遇上的，做完手上那一段就停），照常熄（`Speaker.updateKeepAwake`）。读到某一段时有存好的就直接播，没有才现合成，读完整段后顺手存下。总量超过 300 MB 从最久没用的删起。
5. **进度和跳转**。阅读页朗读全文时有进度条、上一句、下一句。进度按字数算，句子的位置由 `DailyArchKit` 的 `SpeechOutline` 算（系统自带的分句）。跳转是停掉当前的播放，从目标那一句的开头重新排（`Speaker.begin(at:)`）：那一段有存好的声音时，按词的时间把声音从那一句切开，立刻出声；没有时从那一句现合成，要等一两秒。

6. **暂停和快捷键**。暂停（`Speaker.pause` / `resume`）是播放器和声音设备一起停，排好队的声音留着，继续时接着播；暂停期间播放器不报时间，高亮和进度停在暂停那一刻记下的位置。暂停着的时候跳句等于取消暂停。朗读全文（不管正读着还是暂停着）的时候去读一个词、一句话（浮窗和提问卡片里的小喇叭），全文不会被丢掉：`Speaker.speak` 把它这一批的状态记在 `held` 里，界面用 `isReading` / `isPaused(_:)` / `progress(of:)` / `spokenRange(in:)` 问「我这一批」怎么样了，所以进度条还在、停在原地；那个词读完，全文回来，仍然暂停着，继续时从停下的那个词重新排队。只有能暂停的那一批（`speak(…, pausable: true)`）会这样留着。Mac 上阅读页朗读全文时，← 上一句、→ 下一句、空格 暂停 / 继续（`ReaderView.swift` 的 `SpeechKeys`）：这几个键不带修饰键，所以不是菜单快捷键，而是阅读页自己看这个窗口的按键，焦点在输入框里时不管。

改了「文字怎么变成音素」或者换了模型之后，要改 `Speaker.engine` 这个字符串，不然用户机器上存着的旧声音还会被拿来播。

需要知道的几点：

- **词性是估的**。record、present、read 这类词，名词和动词念法不同。原版用 spaCy 判断词性，这里用系统自带的 NaturalLanguage，再加几条看前后词的规则，偶尔会判断错。
- **词典里没有的词**。原版交给 espeak（GPL 协议，不能打进 App）。这里的做法是：技术词和专有名词提前用 espeak 念好存成补充词表（`KokoroKit/Sources/KokoroKit/Resources/extra_*.json`，由 `scripts/kokoro-extras/` 生成，espeak 念错的在那里手工改）；再没有的，拆成认识的词，或者按拼写猜。想让某个词念对，把它加进 `scripts/kokoro-extras/make_extras.py` 的 `OVERRIDES`。
- **速度**。Mac 上合成 9 秒的话用 1 秒。iOS 用的运行库版本旧一些（上游还没发新版的 iOS 包），同一段话慢五倍左右，见 `scripts/fetch-kokoro.sh` 开头的说明。iPhone 16 Pro 上实测（2026-12-14）：朗读时合成 10 秒的话用 6 秒，也就是只比实时快 1.7 倍，点下去三四秒出声。调用模型的那个线程在低优先级（utility）时还要再慢六七成，和实时差不多；所以正开着的那篇文章是用和朗读时一样的优先级合成的，只有没人等着的（一卒）才用低优先级。线程数试过 2、4、6，4 个最快。
- **内存**。模型加载后占三四百 MB。iOS 上 App 退到后台时会放掉，回到前台再加载。
- **退路**。模型没打进包或者加载失败时用系统自带的语音合成，「我的」页的说明里会写原因。

用到的东西和来源：Kokoro-82M 模型和音色（Apache-2.0，ONNX 版来自 onnx-community）、misaki 的发音词典（Apache-2.0）、ONNX Runtime（MIT；微软官方的预编译包在开发环境里下载不到，用的是 sherpa-onnx 团队从官方源码编出来的静态库）。下载地址、固定的版本和校验值都在 `scripts/fetch-kokoro.sh` 和 `scripts/kokoro.sha256` 里。这些东西的许可证原文和声明在 `DailyArch/Licenses/`，随 App 打包。

## 结构

```
project.yml            Xcode 工程的定义。工程文件由 XcodeGen 生成：cd app && xcodegen
DailyArch/             App 的界面代码
  DailyArchApp.swift     入口、登录状态、后台刷新
  Services.swift         学习数据在界面层的入口（LearningModel）
  Asks.swift             划词提问的状态（AskModel）：正在写的提问、正在回答的、出错的
  Translator.swift       选中句子和短语时的翻译：问服务端要，翻译过的记在本机
  Speaker.swift          朗读：调 KokoroKit 合成、存取缓存、提前合成、播放、告诉界面读到了哪个词
  Notifier.swift         本机通知、给小组件传数据
  Theme.swift            颜色、字体、按钮和卡片样式
  Views/Face.swift       会浮动的笑脸、来源色块、流动的渐变底色、「内容到达」的三个点
  Views/EnglishText.swift  可以点词、选句、拖选短语的英文正文和浮窗
  Views/AskViews.swift     排在正文下面的提问卡片：两档的输入区、问答、回答里可以加入复盘的英文句子
  Views/MacTextInput.swift Mac 上的多行输入框：随内容长高，超出后在框里滚动，带滚动条（包的是系统的文本框）
  Views/BlockViews.swift   实战的 12 种内容块
  Views/…                引导页、每日、阅读页、实战、复盘、我的、主框架
  DebugSnapshot.swift    开发用：不显示窗口，直接把 Mac 的界面渲染成图
  Fonts/                 打包的字体，见里面的 README
DailyArchWidget/       iOS 桌面小组件
KokoroKit/             本机朗读（Swift 包）：英文转音素、跑 Kokoro 模型、算每个词的时间
KokoroAssets/          模型、音色、发音词典，整个目录打进 App（不在 git 里，fetch-kokoro.sh 下载）
scripts/               fetch-kokoro.sh（下载上面这些）、kokoro-extras/（生成补充词表）、package-mac.sh（打可以分发的 Mac 包）
DailyArchKit/          不依赖界面的共享代码（Swift 包）：数据模型、接口调用、凭证存储、离线缓存、
                       分词、记忆算法、学习数据的本地存储和同步、朗读进度的换算（SpeechOutline）、
                       朗读声音的缓存（SpeechCache）、日志（Log）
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
# 再加 DA_LIVE_AI=1：真的向 AI 问一次（服务端要配了 DA_AI_API_KEY，会花一次提问的钱）

# 界面测试：在模拟器里把主要流程点一遍
cd app && TEST_RUNNER_DA_REG_CODE=<注册口令> xcodebuild test -project DailyArch.xcodeproj \
  -scheme DailyArch -destination 'platform=iOS Simulator,name=iPhone 17'
```

朗读的包单独测（要先跑过 `fetch-kokoro.sh`，否则相关测试跳过）：

```bash
cd app/KokoroKit && swift test
```

其中 `G2PTests` 把 App 自带的示例内容和一批刁钻的句子（三千多个词）转成音素，和 misaki 原版的输出逐词对比，不同的要少于 1.5%（现在是 0.9%，大多是有意不同：比如原版把 `/` 念成 slash，这里只停顿）。`EngineTests` 真的跑模型，检查出来的声音和每个词的时间。

界面测试需要服务端里有 `seed-sample.sh` **当天**推的示例内容和导入好的词典；不是默认的 8080 时用 `TEST_RUNNER_DA_URL` 指定地址。**Mac 锁着屏的时候系统不给声音输出，模拟器里一开始朗读 App 就会卡住然后崩**（崩在系统的音频服务里），所以带朗读的步骤（`testCreateReadAndSignOut` 的后半段、`testChooseVoice`）要在解锁的时候跑；锁着屏时可以加 `TEST_RUNNER_DA_SILENT_CLOCK=1`，朗读照常合成但不开声音设备，其余步骤照样能验证。测试时朗读照常合成和播放，只是音量为零（`DA_MUTE=1`）：

- `testCreateReadAndSignOut`：输错口令 → 输对 → 恢复码 → 每日 → 阅读、译文 → 点词、加入复盘、整句、长按选整句 → 在正文上滑动能滚动页面 → 朗读 → 读完了 → 翻日期 → 退出 → 重启仍在引导页。
- `testScenesReviewAndMe`：一卒加入复盘 → 实战项目、学完一节、各种内容块、对话练习 → 复习一轮 → 手动添加（词典自动带出）→ 条目详情 → 足迹 → 设备（生成关联码）→ Agent 接入（建令牌）→ 退出。
- `testDefaultServerAndFreeAccount`（要加 `TEST_RUNNER_DA_TIER_TEST=1`）：引导页是默认服务器、没有地址栏和口令栏、写着免费账户的限制 → 换成自己的、再换回来 → 点「开始」直接进去 → 提问卡片和选中翻译都说明是付费账户的功能 → 我的 › 账户里有等级、限制、用户 ID → Agent 接入的配额里有「今天一共」→ 退出后回到默认服务器。服务端要另外配：`DA_OPEN_REGISTRATION=true`、`DA_DEFAULT_TIER=free`，并且配了 AI（假上游就行）。这种配置下新用户都是免费账户，别的提问、翻译测试跑不过，所以平时不跑。
- `testAskAboutSelection`（要加 `TEST_RUNNER_DA_ASK_TEST=1`）：点词 → 提问 → 选一个常问问题 → 回答一段一段出来 → 追问 → 收起、展开 → 按住拖选一段短语（页面不能跟着滚）→ 上游报余额不足时的提示 → 回答到一半点停止 → 重启后还在 → 删除。它检查的是固定的回答内容，所以服务端的 `DA_AI_BASE_URL` 要指向一个假的上游，平时不跑。假上游是 `server/scripts/fake-ai-upstream.py`（用法在文件开头），它做到：最后一问里有 `FAIL` 时回 402，有 `SLOW` 时慢慢回，第一问的回答以「这里的」开头、以「正因为如此，重试才是安全的」结尾，追问的回答里有 `That is why`。
- `testReviseMyAnswerAndAddToNotebook`（要加 `TEST_RUNNER_DA_ASK_TEST=1`）：每日顶栏的加号（默认记单词、不带来源）→ 日读导航栏的加号（默认记句子、带来源）→ 点词 → 提问 → 切到「改我的回答」→ 一条要求都不选时发不出去 → 发出 → 改好的句子单独成块 → 加入复盘 → 实战首页和一节里的加号、去掉来源 → 记忆本里的条目带着来源和「我原来写的」→ 我的 › 提问预设里加一条、改一条、删一条 → 回到提问卡片，可选的要求跟着变。同样要对着假的上游跑：最后一问里有「我用英文写了下面这段话」时，它回一行以 `> ` 开头的 `We can generate keys from a counter…`，后面跟几条以 `- ` 开头的说明。
- `testSelectInsideAnAnswer`（要加 `TEST_RUNNER_DA_ASK_TEST=1`）：点词 → 提问 → 「改我的回答」里写一段带 `PARAGRAPHS` 的话 → 回答里两段改写各成一块、各有一个「加入复盘」（假上游这时只给第一段写「> 」）→ 点我自己写的那一条里的词出释义、没有「提问」→「整句」只到句号为止、有译文 → 点卡片的空白处收起浮窗 → 回答第二段里点词、整句、译文 → 长按说明行里箭头前的英文片段，只选中那一段 → 第二段加入复盘 → 浮窗开着的时候收起卡片，浮窗跟着收起。
- `testTranslatesSelection`（要加 `TEST_RUNNER_DA_ASK_TEST=1`）：长按选一句 → 浮窗里出现译文，只翻了选中的那一句 → 加入复盘 → 收起再选同一句，译文立刻就在。同样要对着假的上游跑：假上游收到翻译请求时把要翻的内容原样带回来，前面加「【译】」。
- `testReadAloudControls`：打开文章 → 底部那行「正在合成朗读」走到「朗读已合成」→ 朗读全文 → 进度条出现并自己往前走 → 暂停（进度停住）→ 继续（从停下的地方接着走）→ 暂停着点词、读这个词（进度条还在、停在原地，读完仍然暂停着，继续后接着走）→ 正读着的时候读一个词（全文停下来等着）、这时点下一句（跳过去接着读全文）→ 暂停着点下一句（跳过去接着读）→ 下一句、上一句（刚跳过来时退一句，读了一会儿之后回到句首）→ 点进度条跳到后面，页面跟着滚过去 → 拖回开头 → 一直点下一句直到读完，进度条收起 → 跳到最后一句等它自己读完。默认用 `DA_SILENT_CLOCK`（见下面的开发变量），锁着屏也能跑；加 `TEST_RUNNER_DA_REAL_AUDIO=1` 就走真的播放器（静音）。模拟器里存着上次合成的声音，所以除了第一次，跑的都是「直接播缓存」那条路；加 `TEST_RUNNER_DA_SPEECH_CACHE=off` 强制现合成，两条路都要过。
- `testChooseVoice`：我的 → 朗读音色 → 试听一个（等它自己读完）→ 选另一个 → 设置页跟着变。
- `testClearCache`：看过每日之后到「我的」→「缓存」那一行有大小 →「清除」→ 写着「已清除」、只剩不到 200 KB → 回到每日，内容重新下载得回来 → 再回「我的」，大小重新数过。
- `testNotificationAndWidget`（要加 `TEST_RUNNER_DA_NOTIFY_TEST=1`）：打开通知，等外面推一条新的一卒，看「内容到达」和通知横幅。需要另一个进程在测试写出 `ready.txt` 之后推内容，平时不跑。
- `testWidgetOnHomeScreen`（要加 `TEST_RUNNER_DA_WIDGET_TEST=1`）：把小组件加到模拟器桌面。它操作的是系统桌面，步骤跟系统版本和语言有关，平时不跑。

这些测试会在服务端留下测试用户，只对着本地的开发服务端跑。每条都要新建用户，服务端默认每小时只让注册 5 次，见 server/README 里 `DA_REGISTER_PER_HOUR` 的说明。

## 日志和崩溃

App 把运行日志写进系统的统一日志（`DailyArchKit/Sources/DailyArchKit/Log.swift`），subsystem 是 `dev.dailyarch.app`，分五类：`app`（启动、登录、退出、查新内容）、`api`（每个请求的路径、状态码、耗时）、`sync`（学习数据同步）、`speech`（朗读的开始、跳转、结束、出错）、`ask`（提问的发出、答完、出错）。不记令牌、凭证，也不记问了什么、答了什么。

```bash
# 写全路径 /usr/bin/log：zsh 里有个同名的内置命令，直接敲 log 可能跑到它那里去
# Mac：最近一小时的（开始 / 结束 / 出错这一级会存盘，App 崩了之后也查得到）
/usr/bin/log show --last 1h --info --predicate 'subsystem == "dev.dailyarch.app"'
# 实时看，连每个请求都有
/usr/bin/log stream --level debug --predicate 'subsystem == "dev.dailyarch.app"'

# iPhone：连上 Mac，在「控制台」App 左边选手机实时看；事后取：
sudo /usr/bin/log collect --device --last 1h --output phone.logarchive
/usr/bin/log show phone.logarchive --info --predicate 'subsystem == "dev.dailyarch.app"'
```

崩溃报告是系统记的：Mac 版和模拟器里的在 `~/Library/Logs/DiagnosticReports/DailyArch-*.ips`（报告里的 `procPath` 带 `CoreSimulator` 的是模拟器）；iPhone 上的在「设置 → 隐私与安全性 → 分析与改进 → 分析数据」，或者 Xcode 的 Devices 窗口里。

已知的一种：**Mac 锁着屏时在模拟器里朗读，App 会卡住然后崩**，栈里是 `AURemoteIO … _ReportRPCTimeout`。这是模拟器向系统要声音输出要不到，不是 App 的问题，只在模拟器里有。跑界面测试时会因此弹出「DailyArch quit unexpectedly」。

## 几个需要知道的做法

- **字体**：英文学习内容用 JetBrains Mono（不带连字的 NL 版），标题用 Newsreader，都随 App 打包，见 `DailyArch/Fonts/README.md`。
- **明文 HTTP**：App 只允许对本机和局域网地址走 HTTP，公网地址必须是 HTTPS。
- **凭证存在哪**：iOS 和正式构建存在系统钥匙串里。Mac 的开发构建存在 App 沙盒里的一个文件中，因为没有开发者账号签名的 Mac App 每次重新编译后读钥匙串都会弹密码框。
- **学习数据存在哪**：记忆本、复习记录、进度、足迹存在 App 沙盒里的一个 JSON 文件中，改动后自动同步到服务端。退出设备时本机这份会清掉，服务端的还在。
- **提问**：密钥不在 App 里，App 把问题交给服务端（`POST /v1/ai/ask`），回答一段一段传回来。问答存在学习数据里，跟着同步。服务端没开这个功能或者是旧版时，「提问」按钮还在，点了会在卡片里说明原因。旧版服务端不认识提问这种学习数据，带着它的那一批同步会被整批拒掉；App 遇到这种情况就先不传提问串（留在本机），别的数据照常同步，下次启动再试。
- **Mac 上的提问输入框**（`MacTextInput.swift`）：SwiftUI 的竖排 `TextField` 在 Mac 上超出行数之后没有滚动条，也不能用滚轮滚，所以 Mac 上换成了包系统文本框（`NSTextView` 放在 `NSScrollView` 里）的输入框；iOS 还是原来的 `TextField`。滚动条是自己画的一条细的，内容超出时一直显示（不跟系统「滚动时才显示」的设置走）。回车发送，Shift 或 Option 加回车换行；输入法还没选完字时的回车交给输入法。Esc 让出焦点（焦点在输入框里时，朗读的快捷键不管用）。
- **选中文字的手势**（`EnglishText.swift` 的 `touchLayer`）：点词和长按整句是一组互斥的手势。两条踩过的坑：「拖动中」的回调不能加在「长按接拖动」这个组合手势上，加了点词就不触发了，要加在组合里面的那个拖动手势上；iPhone 上不能再并排放一个最小距离为 0 的拖动手势，手指落在正文上的滑动会被它截走，页面滚不动（`testCreateReadAndSignOut` 里有一步专门检查）。Mac 上鼠标拖动不滚动页面，所以 Mac 用并行的拖动手势，不用先按住。
- **离线**：看过的内容和查过的词按原样缓存在磁盘上，没网时能读、能复习，并提示「离线中」。离线时的改动等有网了再同步。
- **清除缓存**：「我的 › 设置」里的「缓存」一行显示占用并可以一键清掉（`AppModel.cacheSize` / `clearCaches`，`DailyArchKit` 的 `LocalCaches`）。清的是系统缓存目录下 `DailyArch/` 整个文件夹（各个用户下载的内容、`speech/` 里合成好的朗读），只留当前用户的 `translations.json`；朗读那一部分经过 `Speaker.clearCache`，先停掉正在做的提前合成。学习数据在 Application Support 里，不受影响。
- **朗读**：模型在设备上跑，不联网，见上面「朗读」一节。App 因此大了一百多 MB。
- **自检**：带 `DA_SPEAK_TEST="一句英文"` 启动时，App 会静音读一遍，把多久出声、高亮依次走过哪些词打印到标准输出。改了朗读相关的代码之后可以用它在命令行里确认整条链路是通的。再加 `DA_SPEAK_TEST_PAUSE=秒数`，读到第三个词时会暂停这么久再继续，打印暂停期间高亮有没有动。加 `DA_SPEAK_TEST_ASIDE=一个词`，读到第三个词时插进来读这个词（和上一个一起用就是先暂停再读），打印原来那一批是不是还在、停在原地，读完之后接着往下读。加 `DA_SPEAK_TEST_PREPARE=1` 是不朗读、走「打开文章时合成」那条路，打印这段话合成了多少秒的声音、用了多久（已经在缓存里的不会重新合成，每次要换一段文字）。在 iPhone 上跑自检时 App 会保持亮屏，免得跑到一半锁屏。
- **通知**：没有付费开发者账号用不了苹果的远程推送，所以是 App 自己去问服务端：开着时每 15 分钟一次，iOS 在后台时由系统不定期叫醒（时机由系统决定，可能晚几十分钟到几小时）。两种通知默认都关着，在「我的」里打开。
- **小组件只有 iOS 版**，Mac 上没有做。小组件自己不联网，显示的是 App 上一次拿到的当天的一卒。
- **只有浅色**：目前强制浅色外观，深色模式还没设计。
- **开发用的启动变量**（只在 Debug 构建生效）：
  - `DA_DEFAULT_SERVER=http://127.0.0.1:8080`：把这个地址当成默认服务器，看引导页带默认服务器时的样子（开发构建不用包里写的那个，见「默认服务器」）。
  - `DA_AUTOSETUP_URL` + `DA_AUTOSETUP_CODE`：跳过引导页自动注册；换成 `DA_AUTOLINK_CODE` 则是用关联码或恢复码关联已有用户。
  - `DA_RESET=1`：启动时清掉本机凭证和改过的提问预设。`DA_SECTION=scenes|review|me`：启动后停在某个栏目。`DA_OPEN_FIRST_ARTICLE=1`：自动打开第一篇。
  - `DA_CHECK_SECONDS=3`：把「每 15 分钟问一次有没有新内容」调短。`DA_NOTIFY_ALWAYS=1`：App 在前台时也发通知。`DA_DUMP_PENDING=1`：把排好的复盘提醒打印出来。
  - `DA_EXPAND_ASKS=1`：所有提问卡片默认展开（截图检查用）。
  - `DA_SPEECH_CACHE=off`：朗读不读也不写缓存，每次都现合成。怀疑是缓存的问题时用它对照。`DA_NO_PREPARE=1`：不提前合成（缓存照常用）。这两个在正式构建里也有效。
  - `DA_SILENT_CLOCK=1`：朗读照常合成，但不开声音设备，「播到哪了」按时钟算。高亮、进度、跳句、读完收尾都照常，只是没有声音也不经过播放器。给锁着屏的 Mac 上跑界面测试用。
  - `DA_SNAPSHOT=1`（只有 Mac）：不显示窗口，把四个栏目各渲染成一张图存到 App 沙盒的临时目录（`~/Library/Containers/dev.dailyarch.app/Data/tmp/`），然后退出。

## 还没做的

- 真机上只验证到「用免费账号签名、装到 iPhone 上」这一步。装上之后的实际使用（小组件能不能读到内容、iOS 后台刷新多久被叫醒一次）还没有验证。
- 记忆本按来源筛选。
- 朗读：一卒和实战里的朗读没有进度条，也不能暂停；Mac 的朗读快捷键只在阅读页朗读全文时有；实战的内容不提前合成（读过一遍才有缓存）；合成好的声音占了多少空间没有显示，也没有手动清除的入口。
- 翻译：只有句子和短语；词典里查不到的单词不会转去问 AI。
- 提问预设只存在本机，不在设备之间同步，也不能调整顺序；「改我的回答」和新加的几处加号只在 iOS 模拟器里验证过，Mac 上只确认了能编译。
- 提问：问和答里的文字不能再用系统自带的选择（长按拷贝、Mac 上拖着选一段再 ⌘C），要复制就用浮窗里的「复制」或卡片菜单里的「复制全部问答」；没有「我问过的所有问题」的列表；Mac 上的鼠标拖选和提问卡片的实际操作没有验证过（只验证了 iOS 模拟器）。
- 一天有多条一卒时横滑（现在是上下排列）。
- Mac 的小组件；深色模式。
- 通知按来源和类型分别开关。
