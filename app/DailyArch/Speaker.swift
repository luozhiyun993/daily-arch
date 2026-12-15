import AVFoundation
import DailyArchKit
import KokoroKit
import os
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 朗读。一次可以排多段，界面能知道读到了哪一段的哪个词。
///
/// 声音由打进 App 的 Kokoro 模型在本机合成（见 KokoroKit），不联网。
/// 模型没打进包或者加载失败时，退回系统自带的语音合成。
///
/// 合成要时间，所以合成过的声音连同每个词的时间一起存在磁盘上（`SpeechCache`）：
/// 再读同一段、跳到别的句子，都是直接播存好的。
///
/// 什么时候提前合成：一卒短，新内容一到就合成（`prepare`）；文章长，一篇要占十几 MB，
/// 用户打开哪篇才合成哪篇，离开就停（`open` / `close`），合成到哪了通过 `preparation` 告诉界面。
@MainActor
@Observable
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    struct Segment {
        let id: String
        let text: String
    }

    /// 正开着的那篇文章的朗读声音合成到哪了。
    struct Preparation: Equatable {
        /// 哪一篇。和朗读这一篇时的 batch 是同一个名字。
        let name: String
        /// 合成好的占多少，0 到 1，按字数算。
        let fraction: Double
        /// 还在往下合成。没合成完又不在合成的情况：省电模式、机器发烫，或者有几段没合成出来；
        /// 这时点朗读照旧是边合成边读。
        let working: Bool

        var ready: Bool { fraction >= 1 }
    }

    /// 正在读的那一段。
    private(set) var currentID: String?
    /// 正在读的词在这一段里的位置（UTF-16 偏移）。
    private(set) var currentRange: Range<Int>?
    /// 这一批朗读的名字（比如文章的 id），界面用它判断「是不是我在读」。
    private(set) var batch: String?
    /// 本机模型用不了的原因。为 nil 表示朗读用的是 Kokoro。
    private(set) var kokoroProblem: String?
    /// 这一批读到了整篇的哪里，0 到 1（按字数算，见 SpeechOutline）。
    private(set) var progress: Double = 0
    /// 用户每跳一次（上一句、下一句、拖进度条）加一。阅读页看到它变了，就把正在读的那一段滚到眼前。
    private(set) var jumps = 0
    /// 正开着的那篇文章合成到哪了。没开着文章、或者朗读用的不是本机模型（没有可以提前合成的）时为 nil。
    private(set) var preparation: Preparation?
    /// 暂停着：这一批还在（`batch` 不变），声音停在原地，继续时从停下的地方接着读。
    private(set) var isPaused = false
    /// 被插进来的一小段朗读（点词、读一句）压在下面的那一批。只有能暂停的那种（文章）会被这样留着：
    /// 这期间它在界面上还在，算暂停着，停在原地；那一小段读完或者被停掉，它回到 `batch`，仍然暂停着。
    private(set) var held: Held?

    /// 被压着的那一批停在了哪。
    struct Held {
        let batch: String
        let progress: Double
        let currentID: String?
        let currentRange: Range<Int>?
        fileprivate let queue: [Segment]
        fileprivate let outline: SpeechOutline
        fileprivate let voice: KokoroVoice?
        fileprivate let cursor: SpeechOutline.Position
        fileprivate let heardSince: Date?
    }

    var isSpeaking: Bool { batch != nil }

    // 界面问的是「我这一批」怎么样了。它被一小段别的压着的时候，`batch` 是那一小段的名字，所以不能只看 `batch`。

    /// 这一批还在不在：正读着、暂停着，或者被一小段别的压着。
    func isReading(_ name: String) -> Bool { batch == name || held?.batch == name }

    /// 这一批是不是停着：暂停了，或者被一小段别的压着。
    func isPaused(_ name: String) -> Bool { held?.batch == name || (batch == name && isPaused) }

    /// 这一批读到了整篇的哪里，0 到 1。
    func progress(of name: String) -> Double {
        if let held, held.batch == name { return held.progress }
        return batch == name ? progress : 0
    }

    /// 这一段里正在读（或者停在）哪个词。
    func spokenRange(in id: String) -> Range<Int>? {
        if currentID == id { return currentRange }
        if let held, held.currentID == id { return held.currentRange }
        return nil
    }

    // MARK: 设置

    static let voiceKey = "kokoroVoice"

    /// 用户选的音色。
    static var voice: KokoroVoice {
        let saved = UserDefaults.standard.string(forKey: voiceKey) ?? KokoroVoice.standard
        return KokoroVoice.named(saved) ?? KokoroVoice.named(KokoroVoice.standard)!
    }

    /// 口音跟着音色走：en-US 或 en-GB。
    static var accent: String { voice.british ? "en-GB" : "en-US" }

    /// 语速倍数：0.8 慢、1.0 正常、1.2 快。
    static var speed: Double {
        let value = UserDefaults.standard.double(forKey: "speechSpeed")
        return value == 0 ? 1.0 : value
    }

    /// 一篇文章朗读时的各段文字。提前合成和真正朗读都从这里取，保证是同一份。
    static func texts(of article: Article) -> [String] {
        (article.blocks ?? []).map { InlineMarkdown.plain($0.text) }
    }

    static func label(for voice: KokoroVoice) -> String {
        "\(voice.name) · \(voice.british ? "英音" : "美音")\(voice.female ? "女声" : "男声")"
    }

    // MARK: 状态

    @ObservationIgnored private let kokoro: KokoroEngine?
    /// 合成好的声音。DA_SPEECH_CACHE=off 时不用（排查问题时用来确认是不是缓存的事）。
    @ObservationIgnored private let cache: SpeechCache? =
        ProcessInfo.processInfo.environment["DA_SPEECH_CACHE"] == "off" ? nil : .standard()
    /// 缓存的键里带着它：换了模型或者改了「文字怎么变成音素」，就改这个字符串，旧的声音自然作废。
    static let engine = "kokoro-82m-q8/1"
    /// 等着提前合成的文字，排在前面的先做。
    @ObservationIgnored private var wanted: [String] = []
    /// 最近让提前合成过的文字：用户换了音色或语速之后，照着它再合成一遍。
    @ObservationIgnored private var remembered: [String] = []
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var prepareRun = 0
    /// 正开着的那篇文章：名字和它的各段文字。
    @ObservationIgnored private var watched: (name: String, texts: [String])?
    /// 每查一次「合成到哪了」加一：查是异步的，只认最后一次的结果。
    @ObservationIgnored private var watchRun = 0
    /// 正在跑命令行自检（见 `selfTestIfRequested`）。
    @ObservationIgnored private var selfTesting = false
    /// 每清一次缓存加一（见 `clearCache`）。清之前就在跑的合成任务靠它知道自己手上那一段不用再放回去重做。
    @ObservationIgnored private var cacheEpoch = 0
    /// App 在后台（`releaseMemory` 到下一次 `warmUp` 之间）：这期间不自己重新开始合成。
    @ObservationIgnored private var backgrounded = false
    /// 合成不出声音的段落（只有符号、没有能念的词）。这种段落不会进缓存，算进度时当作已经好了，不然永远到不了头。
    @ObservationIgnored private var silent: Set<String> = []
    /// 每开始或停止一次朗读加一。合成和播放的回调靠它判断自己是不是已经过期。
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var job: Task<Void, Never>?
    /// 这一批要读的全部段落，和它们的「目录」。跳到别的位置时从这里重新开始合成。
    @ObservationIgnored private var queue: [Segment] = []
    @ObservationIgnored private var outline = SpeechOutline([])
    @ObservationIgnored private var voiceOverride: KokoroVoice?
    /// 这一批能暂停（阅读页的朗读全文）。别的朗读插进来时它不会被丢掉，见 `held`。
    @ObservationIgnored private var pausable = false
    /// 暂停着，但排好队的声音已经没了（刚从 `held` 回来）：继续时要从 `cursor` 重新排。
    @ObservationIgnored private var parked = false
    /// 现在读到的位置。
    @ObservationIgnored private var cursor = SpeechOutline.Position.start
    /// 现在这一句是什么时候开始响的。跳过去之后还没出声时为 nil。
    @ObservationIgnored private var sentenceHeardSince: Date?

    // Kokoro 的播放
    @ObservationIgnored private var audio: AVAudioEngine?
    @ObservationIgnored private var player: AVAudioPlayerNode?
    @ObservationIgnored private let format = AVAudioFormat(standardFormatWithSampleRate: KokoroEngine.sampleRate, channels: 1)!
    /// 已经排进播放器的每一小段：从第几个采样开始、多长、里面每个词的时间。
    @ObservationIgnored private var timeline: [Scheduled] = []
    @ObservationIgnored private var scheduledEnd: Int64 = 0
    /// 自检时把中间步骤报出来：合成和播放要能分开看（锁屏时系统不给声音输出，但合成照常）。
    @ObservationIgnored private var report: ((String) -> Void)?
    @ObservationIgnored private var unplayed = 0
    @ObservationIgnored private var synthesisDone = false
    @ObservationIgnored private var ticker: Timer?
    /// 自检和界面测试时不出声（DA_MUTE=1）：整条链路照常跑，只是音量为零。
    @ObservationIgnored private var muted = ProcessInfo.processInfo.environment["DA_MUTE"] == "1"
    /// 界面测试用（DA_SILENT_CLOCK=1，只在 Debug 构建生效）：照常合成，但不开声音设备，「播到哪了」按墙上的钟算。
    /// Mac 锁着屏时系统不给声音输出，模拟器里一开声音设备 App 就崩；有了它，进度、高亮、跳句这些还能测。
    @ObservationIgnored private let clockOnly: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment["DA_SILENT_CLOCK"] == "1"
        #else
        false
        #endif
    }()
    @ObservationIgnored private var clockStart: Date?
    /// 暂停时播到了第几个采样。暂停期间播放器不报时间，「播到哪了」就用它。
    @ObservationIgnored private var frozen: Int64?
    /// 继续之后，播放器报的时间不会比暂停时更早；它偶尔一时报不出来（刚重新开动），拿这个垫着。
    @ObservationIgnored private var resumedFrom: Int64 = 0

    // 系统语音（退路）
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var ids: [ObjectIdentifier: Spoken] = [:]
    @ObservationIgnored private var remaining = 0

    private struct Scheduled {
        /// 第几段。
        let index: Int
        let id: String
        let start: Int64
        let length: Int
        let words: [CachedSpeech.Word]
        /// 这一小段是从段落的第几个字开始合成的：词的位置要加上它才是在整段里的位置。
        let shift: Int
    }

    /// 交给系统语音的一段。
    private struct Spoken {
        let index: Int
        let shift: Int
    }

    override init() {
        var problem: String?
        if let assets = Bundle.main.url(forResource: "KokoroAssets", withExtension: nil) {
            do {
                kokoro = try KokoroEngine(assets: assets)
            } catch {
                kokoro = nil
                problem = "\(error)"
            }
        } else {
            kokoro = nil
            problem = "这个版本没有带语音模型"
        }
        super.init()
        kokoroProblem = problem
        if let problem { Log.speech.error("kokoro unavailable, using the system voice: \(problem, privacy: .public)") }
        synthesizer.delegate = self
        // 用户在设置里换了音色或语速：准备好的声音是按旧设置合成的，按新的再来一遍
        var settings = "\(Self.voice.id) \(Self.speed)"
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                let now = "\(Self.voice.id) \(Self.speed)"
                guard now != settings else { return }
                settings = now
                self?.settingsChanged()
            }
        }
        // 耳机拔掉、来电话：全都停下来，不要自己接着读。被一个词压着的那一篇也不留：
        // 这两个通知会来不止一次（中断开始和结束各一次），只停当前这一批的话，那一篇会先回来、下一次通知又被丢掉
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.batch != nil { Log.speech.notice("audio route changed, stopping") }
                self?.stopAll()
            }
        }
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.batch != nil { Log.speech.notice("audio session interrupted, stopping") }
                self?.stopAll()
            }
        }
        #endif
        // 省电模式关了、机器凉下来了：没合成完的接着做。反过来（打开省电模式、变烫）不用在这里管，
        // 合成的循环每做一段之前自己会看（见 `resumePreparing`）。这两个通知不一定在主线程上发
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.backgrounded else { return }
                    self.resumePreparing()
                }
            }
        }
    }

    // MARK: 朗读

    /// voice 不传就用设置里选的那个；传了是试听。
    /// pausable：这一批在界面上能暂停。读着或者暂停着它的时候再读一小段别的，它不会被丢掉，停在原地等着。
    func speak(_ segments: [Segment], batch: String, voice: KokoroVoice? = nil, pausable: Bool = false) {
        let keep = pausable ? nil : shelved(for: batch)
        held = nil
        stop()
        held = keep
        let usable = segments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !usable.isEmpty else { return bringBack() }
        activateSession()
        self.batch = batch
        self.pausable = pausable
        queue = usable
        outline = SpeechOutline(usable.map(\.text))
        voiceOverride = voice
        Log.speech.notice("speak \(batch, privacy: .public): \(usable.count) segments, \(self.outline.sentenceCount) sentences, voice \((voice ?? Self.voice).id, privacy: .public), speed \(Self.speed)\(self.clockOnly ? ", clock only" : "", privacy: .public)")
        begin(at: .start)
    }

    /// 要读名叫 incoming 的一小段了：现在这一批（或者已经被压着的那一批）要不要留着。
    private func shelved(for incoming: String) -> Held? {
        if let held { return held.batch == incoming ? nil : held }
        guard let current = batch, current != incoming, pausable else { return nil }
        Log.speech.notice("set aside \(current, privacy: .public) at \(Int(self.progress * 100))% for \(incoming, privacy: .public)")
        return Held(
            batch: current, progress: progress, currentID: currentID, currentRange: currentRange,
            queue: queue, outline: outline, voice: voiceOverride, cursor: cursor, heardSince: sentenceHeardSince)
    }

    /// 压着它的那一小段完了：被压着的那一批回来，暂停着，位置、高亮和进度都是放下时的样子。
    private func bringBack() {
        guard let held else { return }
        self.held = nil
        batch = held.batch
        queue = held.queue
        outline = held.outline
        voiceOverride = held.voice
        cursor = held.cursor
        sentenceHeardSince = held.heardSince
        currentID = held.currentID
        currentRange = held.currentRange
        progress = held.progress
        pausable = true
        isPaused = true
        parked = true
        Log.speech.notice("back to \(held.batch, privacy: .public) at \(Int(held.progress * 100))%, paused")
    }

    /// 上一句、下一句、进度条、暂停键管的是能暂停的那一批。它被一小段别的压着时，先把那一小段停掉，让它回来。
    private func returnToHeld() {
        if held != nil { stop() }
    }

    private func activateSession() {
        #if os(iOS)
        // 静音键打开时也出声：这是用户主动点的朗读。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    /// 从某一句开始合成和播放。开始朗读、上一句 / 下一句、拖进度条都走这里。
    /// 暂停着的时候跳句，跳过去就接着读：按上一句 / 下一句是想听那一句。
    private func begin(at position: SpeechOutline.Position) {
        // 暂停时把声音让给了别的 App，现在要回来
        if isPaused { activateSession() }
        halt()
        guard queue.indices.contains(position.segment) else { return reset() }
        cursor = position
        sentenceHeardSince = nil
        Log.speech.info("begin at segment \(position.segment) offset \(position.offset)")
        // 合成要一两秒才出声，进度和「正在读哪一段」先跳过去
        currentID = queue[position.segment].id
        currentRange = nil
        progress = outline.progress(position)
        guard let kokoro else {
            speakWithSystem(from: position)
            return
        }
        let generation = self.generation
        let voice = (voiceOverride ?? Self.voice).id
        let speed = Self.speed
        let queue = self.queue
        let cache = self.cache
        job = Task { [weak self] in
            var started = false
            var fromCache = 0
            var synthesised = 0
            do {
                for index in position.segment..<queue.count {
                    let whole = queue[index].text
                    let offset = index == position.segment ? position.offset : 0
                    let key = SpeechCache.key(text: whole, voice: voice, speed: speed, engine: Self.engine)

                    // 这一段已经合成过：直接播存好的。从句子中间开始的话，声音和词的时间一起从那个词切开
                    if let cached = await cache?.load(key), cached.sampleRate == KokoroEngine.sampleRate {
                        while let self, self.generation == generation, self.bufferedSeconds > 20 {
                            try await Task.sleep(for: .milliseconds(300))
                        }
                        try Task.checkCancellation()
                        guard let self, self.generation == generation else { return }
                        if let part = cached.tail(from: offset) {
                            self.report?("cached \(String(format: "%.1f", part.duration))s of audio")
                            try self.schedule(
                                part.samples, words: part.words, index: index, id: queue[index].id, shift: 0,
                                pause: 0.35, generation: generation)
                            started = true
                        }
                        fromCache += 1
                        continue
                    }
                    synthesised += 1

                    let (text, shift) = Self.rest(of: whole, from: offset)
                    let plan = try await kokoro.plan(text, voice: voice)
                    var kept = CachedSpeech(sampleRate: KokoroEngine.sampleRate, samples: [], words: [])
                    for (n, utterance) in plan.enumerated() {
                        // 合成比播放快得多。攒够二十秒就先歇着，不然读长文章时白白费电，用户中途停下的话也都白算了
                        while let self, self.generation == generation, self.bufferedSeconds > 20 {
                            try await Task.sleep(for: .milliseconds(300))
                        }
                        try Task.checkCancellation()
                        let chunk = try await kokoro.render(utterance, voice: voice, speed: speed)
                        guard let self, self.generation == generation else { return }
                        self.report?("synthesised \(String(format: "%.1f", chunk.duration))s of audio")
                        let words = chunk.words.map { CachedSpeech.Word(range: $0.range, from: $0.start, to: $0.end) }
                        // 一段话读完停一下再读下一段
                        try self.schedule(
                            chunk.samples, words: words, index: index, id: queue[index].id, shift: shift,
                            pause: n == plan.count - 1 ? 0.35 : 0, generation: generation)
                        started = true
                        if shift == 0 { kept.append(samples: chunk.samples, words: words) }
                    }
                    // 这一段是从头完整合成的：存起来，下次直接播
                    if shift == 0 {
                        if kept.samples.isEmpty { self?.silent.insert(key) } else { await cache?.store(kept, key: key) }
                        self?.refreshPreparation()
                    }
                }
                guard let self, self.generation == generation else { return }
                self.synthesisDone = true
                Log.speech.notice("everything is queued: \(fromCache) segments from the cache, \(synthesised) synthesised just now")
                // 按时钟算的测试模式里没有播放器来数「还剩几段没播」，读没读完由 tick() 看钟决定
                if !self.clockOnly, self.unplayed == 0 { self.finish() }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == generation else { return }
                self.kokoroProblem = "\(error)"
                self.report?("failed: \(error)")
                Log.speech.error("speech failed (\(started ? "mid-way, stopping" : "before any sound, falling back to the system voice", privacy: .public)): \(String(describing: error), privacy: .public)")
                // 一个字都还没读出来就失败了：换系统语音读，别让用户白点一下
                if started {
                    self.stop()
                } else {
                    if self.isPaused { self.activateSession() }
                    self.isPaused = false
                    self.frozen = nil
                    self.speakWithSystem(from: position)
                }
            }
        }
    }

    /// 一段文字从第 offset 个字（UTF-16）往后的部分。切不开时（不在字符边界上）退回整段。
    private static func rest(of text: String, from offset: Int) -> (String, Int) {
        guard offset > 0,
              let index = text.utf16.index(text.utf16.startIndex, offsetBy: offset, limitedBy: text.utf16.endIndex),
              let start = String.Index(index, within: text) else { return (text, 0) }
        return (String(text[start...]), offset)
    }

    // MARK: 进度

    /// 下一句。已经是最后一句时就是读完了。
    func skipForward() {
        returnToHeld()
        guard batch != nil else { return }
        guard let next = outline.next(after: cursor) else { return stop() }
        begin(at: next)
        jumps += 1
    }

    /// 回退：这一句已经读了一会儿，就从句首重读；刚开头（或者刚跳过来还没出声）就退到上一句。
    func skipBack() {
        returnToHeld()
        guard batch != nil else { return }
        if let since = sentenceHeardSince, Date().timeIntervalSince(since) > 1.5 {
            begin(at: outline.sentenceStart(cursor))
        } else {
            begin(at: outline.previous(before: cursor))
        }
        jumps += 1
    }

    /// 跳到整篇的某个位置（0 到 1），从那里所在的那一句的开头读起。
    func seek(to fraction: Double) {
        returnToHeld()
        guard batch != nil else { return }
        begin(at: outline.position(at: fraction))
        jumps += 1
    }

    /// 读到了一个新的词。
    private func move(to position: SpeechOutline.Position) {
        if sentenceHeardSince == nil || outline.sentenceStart(position) != outline.sentenceStart(cursor) {
            sentenceHeardSince = Date()
        }
        cursor = position
        let value = outline.progress(position)
        if value != progress { progress = value }
    }

    // MARK: 暂停

    /// 暂停。已经合成好排着队的声音都留着，继续时接着播。
    func pause() {
        guard let batch, !isPaused, held == nil else { return }
        // 先记下停在哪：播放器一停就不报时间了
        frozen = played(compensated: false)
        isPaused = true
        player?.pause()
        // 声音设备也停下，不然它空转着费电
        audio?.pause()
        if !ids.isEmpty { synthesizer.pauseSpeaking(at: .immediate) }
        #if os(iOS)
        // 别的 App 的声音被我们压低了，暂停的时候还给它们
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
        Log.speech.notice("pause \(batch, privacy: .public) at \(Int(self.progress * 100))%")
    }

    /// 从暂停的地方接着读。
    func resume() {
        returnToHeld()
        guard let batch, isPaused else { return }
        // 中间读过一小段别的，原来排好队的声音已经没了：从停下的那个词重新排
        if parked {
            Log.speech.notice("resume \(batch, privacy: .public) after reading something else")
            return begin(at: cursor)
        }
        let at = frozen ?? 0
        isPaused = false
        frozen = nil
        resumedFrom = at
        activateSession()
        if clockOnly {
            if clockStart != nil { clockStart = Date().addingTimeInterval(-Double(at) / KokoroEngine.sampleRate) }
        } else if let audio, let player {
            do {
                if !audio.isRunning { try audio.start() }
                player.play()
            } catch {
                Log.speech.error("audio engine did not restart after a pause: \(String(describing: error), privacy: .public)")
                // 接不上了：从停下的那一句重新开始，会重新开声音设备
                return begin(at: outline.sentenceStart(cursor))
            }
        }
        if !ids.isEmpty { synthesizer.continueSpeaking() }
        Log.speech.notice("resume \(batch, privacy: .public)")
    }

    func togglePause() {
        // 被压着的那一批在界面上是暂停着的，按一下是要接着读它
        if isPaused || held != nil { resume() } else { pause() }
    }

    func speak(_ text: String, id: String) {
        speak([Segment(id: id, text: text)], batch: id)
    }

    /// 停掉正在出声的这一批。它要是压着另一批（见 `held`），那一批回来，暂停着。
    func stop() {
        guard let batch else { return }
        Log.speech.notice("stop \(batch, privacy: .public) at \(Int(self.progress * 100))%")
        reset()
    }

    /// 不读这一批了，不管它正读着、暂停着，还是被一小段别的压着。别的朗读不受影响。
    func stop(batch name: String) {
        if let held, held.batch == name {
            Log.speech.notice("stop \(name, privacy: .public) at \(Int(held.progress * 100))% (it was set aside)")
            self.held = nil
        }
        if batch == name { stop() }
    }

    /// 全都停下，被压着的那一批也不留。
    func stopAll() {
        held = nil
        stop()
    }

    /// 读到头了。
    private func finish() {
        Log.speech.notice("finished \(self.batch ?? "", privacy: .public)")
        reset()
    }

    func toggle(_ segments: [Segment], batch: String, pausable: Bool = false) {
        if isReading(batch) { stop(batch: batch) } else { speak(segments, batch: batch, pausable: pausable) }
    }

    /// 提前把模型加载好，免得第一次点朗读时多等一两秒。
    func warmUp() {
        backgrounded = false
        guard let kokoro else { return }
        let voice = Self.voice.id
        Task(priority: .utility) { try? await kokoro.warmUp(voice: voice) }
        resumePreparing()
    }

    /// App 退到后台时调用：停止朗读，把模型占的三四百 MB 内存还给系统。
    func releaseMemory() {
        backgrounded = true
        stopAll()
        preparing?.cancel()
        preparing = nil
        refreshPreparation()
        guard let kokoro else { return }
        Task { await kokoro.unload() }
    }

    // MARK: 提前合成

    /// 把这些文字提前合成好存起来，之后点朗读就不用等。文字必须和真正朗读时的一字不差（缓存按文字认）。
    /// urgent：用户正开着这一篇，排到最前面。
    func prepare(_ texts: [String], urgent: Bool = false) {
        guard kokoro != nil, cache != nil else { return }
        let usable = texts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !usable.isEmpty else { return }
        let known = Set(usable)
        wanted.removeAll { known.contains($0) }
        if urgent { wanted.insert(contentsOf: usable, at: 0) } else { wanted.append(contentsOf: usable) }
        remembered.removeAll { known.contains($0) }
        remembered.append(contentsOf: usable)
        if remembered.count > 600 { remembered.removeFirst(remembered.count - 600) }
        resumePreparing()
    }

    /// 用户打开了一篇文章：它的声音排到最前面合成，`preparation` 开始报告合成到哪了。
    /// texts 必须和朗读这一篇时用的一字不差；name 和朗读它时的 batch 用同一个。
    func open(_ texts: [String], name: String) {
        // 上一篇没来得及说「离开」就开了下一篇
        if let watched, watched.name != name { close(name: watched.name) }
        let usable = texts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard kokoro != nil, cache != nil, !usable.isEmpty else {
            watched = nil
            watchRun += 1
            preparation = nil
            updateKeepAwake()
            return
        }
        // 文字变了（文章更新了）：旧的那几段不用再合成
        if let watched { withdraw(watched.texts) }
        watched = (name, usable)
        prepare(usable, urgent: true)
        refreshPreparation()
    }

    /// 用户离开了这篇文章：还没合成的不合成了，省得占着地方。已经合成的留着，下次打开接着来。
    func close(name: String) {
        guard let watched, watched.name == name else { return }
        self.watched = nil
        // 正查到一半的「合成到哪了」作废：不然它查完会把这一篇的进度又写回来，屏幕就一直亮着
        watchRun += 1
        preparation = nil
        updateKeepAwake()
        withdraw(watched.texts)
    }

    private func withdraw(_ texts: [String]) {
        let gone = Set(texts)
        wanted.removeAll { gone.contains($0) }
        remembered.removeAll { gone.contains($0) }
    }

    /// 正开着的那篇文章还在合成的时候不让屏幕自己熄：iPhone 一锁屏 App 就退到后台，合成跟着停，
    /// 用户放下手机等它合成完，回来发现没动。合成完了、离开了这一篇、或者这会儿不在合成（省电模式、机器发烫），照常熄。
    /// Mac 上屏幕熄了 App 照样跑，不用管。
    private func updateKeepAwake() {
        #if os(iOS)
        let synthesising = preparation.map { $0.working && !$0.ready } ?? false
        let wanted = synthesising || selfTesting
        if UIApplication.shared.isIdleTimerDisabled != wanted {
            UIApplication.shared.isIdleTimerDisabled = wanted
            Log.speech.info("screen stays awake: \(wanted)")
        }
        #endif
    }

    /// 重新数一遍：正开着的那篇文章有多少已经合成好了。每存下一段、开始或停止合成、换了设置之后都要调。
    private func refreshPreparation() {
        guard let watched, let cache else {
            if preparation != nil { preparation = nil }
            updateKeepAwake()
            return
        }
        watchRun += 1
        let run = watchRun
        let voice = Self.voice.id
        let speed = Self.speed
        let keys = watched.texts.map { SpeechCache.key(text: $0, voice: voice, speed: speed, engine: Self.engine) }
        Task { [weak self] in
            let stored = await cache.present(keys)
            guard let self, self.watchRun == run else { return }
            var done = 0
            var total = 0
            for (text, key) in zip(watched.texts, keys) {
                let size = text.utf16.count
                total += size
                if stored.contains(key) || self.silent.contains(key) { done += size }
            }
            let now = Preparation(
                name: watched.name, fraction: total > 0 ? Double(done) / Double(total) : 1,
                working: self.preparing != nil)
            if self.preparation != now { self.preparation = now }
            self.updateKeepAwake()
        }
    }

    /// 设置里的「清除缓存」：合成好的声音全部删掉，之后用到哪段再合成哪段。
    func clearCache() async {
        guard let cache else { return }
        // 正合成着的那一段做完会存进来，先停掉
        cacheEpoch += 1
        preparing?.cancel()
        preparing = nil
        await cache.clear()
        // 清的这一会儿里可能又起了一个（上一个收尾时、省电模式的通知）：一样停掉，它手上那一段也不放回去
        cacheEpoch += 1
        preparing?.cancel()
        preparing = nil
        // 还开着的那篇文章接着要用，重新排上；别的（一卒）等下次检查新内容时再合成，不在这里立刻又把缓存填上
        wanted = watched?.texts ?? []
        remembered = wanted
        Log.speech.notice("speech cache cleared")
        refreshPreparation()
        resumePreparing()
    }

    /// 用户换了音色或语速：最近准备过的内容按新的设置再合成一遍。旧设置的声音留在缓存里，放久了会被清掉。
    func settingsChanged() {
        wanted = remembered
        resumePreparing()
        refreshPreparation()
    }

    /// 省电模式下、机器发烫时不提前合成：那是在替用户花电。
    private static var mayPrepare: Bool {
        let process = ProcessInfo.processInfo
        if process.environment["DA_NO_PREPARE"] == "1" || process.isLowPowerModeEnabled { return false }
        return process.thermalState == .nominal || process.thermalState == .fair
    }

    private func resumePreparing() {
        guard preparing == nil, !wanted.isEmpty, let kokoro, let cache, Self.mayPrepare else { return }
        prepareRun += 1
        let run = prepareRun
        let epoch = cacheEpoch
        defer { refreshPreparation() }
        preparing = Task(priority: .utility) { [weak self] in
            var made = 0
            var seconds = 0.0
            let began = Date()
            // 每做一段之前都看一眼还该不该做：合成到一半用户打开了省电模式、或者机器烫起来了，做完手上这一段就停
            while let self, !Task.isCancelled, !self.wanted.isEmpty, Self.mayPrepare {
                let text = self.wanted.removeFirst()
                let voice = Self.voice.id
                let speed = Self.speed
                let key = SpeechCache.key(text: text, voice: voice, speed: speed, engine: Self.engine)
                if await cache.contains(key) { continue }
                do {
                    let plan = try await kokoro.plan(text, voice: voice)
                    var speech = CachedSpeech(sampleRate: KokoroEngine.sampleRate, samples: [], words: [])
                    for utterance in plan {
                        // 用户正在听的时候让路：模型一次只能算一段，不能让正在读的那一篇等。暂停着的时候不用让
                        while self.batch != nil, !self.isPaused { try await Task.sleep(for: .milliseconds(400)) }
                        try Task.checkCancellation()
                        // 用户正开着这一篇、看着它合成：用和朗读时一样的优先级。在 iPhone 上量过，
                        // 调用模型的这个线程在低优先级时，同一段话要多花六七成的时间（它会被排到小核上，别的线程都得等它）。
                        // 没人等着的（提前合成的一卒）还是慢慢来，不和界面抢
                        let urgent = self.watched?.texts.contains(text) == true
                        let chunk = try await Task(priority: urgent ? .userInitiated : .utility) {
                            try await kokoro.render(utterance, voice: voice, speed: speed)
                        }.value
                        speech.append(
                            samples: chunk.samples,
                            words: chunk.words.map { CachedSpeech.Word(range: $0.range, from: $0.start, to: $0.end) })
                    }
                    try Task.checkCancellation()
                    if speech.samples.isEmpty {
                        self.silent.insert(key)
                    } else {
                        await cache.store(speech, key: key)
                        made += 1
                        seconds += speech.duration
                    }
                    self.refreshPreparation()
                } catch is CancellationError {
                    // 做到一半被打断（App 退到后台）：放回去，回来再做。
                    // 是被「清除缓存」打断的就不放了：还要的那些它已经重新排过，放回去等于刚清完又合成一段
                    if self.cacheEpoch == epoch { self.wanted.insert(text, at: 0) }
                    break
                } catch {
                    Log.speech.error("could not prepare speech: \(String(describing: error), privacy: .public)")
                }
            }
            if made > 0 {
                Log.speech.notice("prepared \(made) segments, \(Int(seconds))s of audio, in \(String(format: "%.1f", Date().timeIntervalSince(began)))s")
            }
            guard let self else { return }
            if self.prepareRun == run {
                self.preparing = nil
                self.refreshPreparation()
            }
            // 还有没做的：被打断时正做着的那一段是在上面才放回去的，要是 App 这时已经回到前台，
            // `warmUp` 那一次看到的还是空的，没人会再来做它。在后台、省电模式、机器发烫时这里什么也不做
            if !self.backgrounded { self.resumePreparing() }
        }
    }

    /// 自检用：DA_SPEAK_TEST=一句英文 启动时，静音读一遍，把模型用了多久、高亮依次走过哪些词打印出来。
    /// 用来在命令行里确认「合成 → 播放 → 高亮」整条链路是通的，真机上也能用它量合成速度。
    func selfTestIfRequested() async {
        guard let text = ProcessInfo.processInfo.environment["DA_SPEAK_TEST"], !text.isEmpty else { return }
        setvbuf(stdout, nil, _IOLBF, 0) // 输出被重定向到文件时也一行一行地写
        // 自检是从电脑上一遍一遍启动 App 来跑的，手机一锁屏就启动不了：这次启动期间不让屏幕自己熄
        selfTesting = true
        updateKeepAwake()
        let wasMuted = muted
        muted = true
        defer { muted = wasMuted }
        let started = Date()
        func elapsed() -> String { String(format: "%.2f", Date().timeIntervalSince(started)) }
        print("SPEAK_TEST start voice=\(Self.voice.id) kokoro=\(kokoroProblem ?? "ok")")
        report = { print("SPEAK_TEST \($0) after \(elapsed())s") }
        defer { report = nil }
        // DA_SPEAK_TEST_PREPARE=1：不朗读，走「打开文章时合成」那条路，量合成这段话用了多久。
        // 已经在缓存里的不会重新合成，所以每次要换一段没合成过的文字
        if ProcessInfo.processInfo.environment["DA_SPEAK_TEST_PREPARE"] == "1" {
            open([text], name: "self-test")
            while preparation?.ready != true, Date().timeIntervalSince(started) < 300 {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let took = Date().timeIntervalSince(started)
            let key = SpeechCache.key(text: text, voice: Self.voice.id, speed: Self.speed, engine: Self.engine)
            let seconds = await cache?.load(key)?.duration ?? 0
            print("SPEAK_TEST prepared \(String(format: "%.1f", seconds))s of audio in \(String(format: "%.2f", took))s ready=\(preparation?.ready == true)")
            close(name: "self-test")
            print("SPEAK_TEST done after \(elapsed())s problem=\(kokoroProblem ?? "none")")
            return
        }
        // DA_SPEAK_TEST_ASIDE=一个词：读到第三个词时插进来读它（和上面的暂停一起用，就是先暂停再读它）。
        // 看的是原来那一批还在、停在原地，这个词读完之后能从停下的地方接着读
        var aside = ProcessInfo.processInfo.environment["DA_SPEAK_TEST_ASIDE"].flatMap { $0.isEmpty ? nil : $0 }
        speak([Segment(id: "self-test", text: text)], batch: "self-test", pausable: aside != nil)
        var last: Range<Int>?
        var heard = false
        // DA_SPEAK_TEST_PAUSE=秒数：读到第三个词时暂停这么久再继续，看暂停期间高亮不动、继续之后接着往下走
        var pauseFor = Double(ProcessInfo.processInfo.environment["DA_SPEAK_TEST_PAUSE"] ?? "")
        var words = 0
        while batch != nil, Date().timeIntervalSince(started) < 120 {
            if let range = currentRange, range != last {
                if !heard { print("SPEAK_TEST first-word-after \(elapsed())s") }
                heard = true
                last = range
                words += 1
                print("SPEAK_TEST \(elapsed())s \((text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count)))")
                if words == 3, let word = aside {
                    aside = nil
                    if pauseFor != nil { pause() }
                    pauseFor = nil
                    let at = progress(of: "self-test")
                    print("SPEAK_TEST aside at \(elapsed())s, paused before it: \(isPaused)")
                    speak(word, id: "self-test-aside")
                    print("SPEAK_TEST during aside: batch=\(batch ?? "nil") still reading=\(isReading("self-test")) paused=\(isPaused("self-test")) progress kept=\(progress(of: "self-test") == at) highlight kept=\(spokenRange(in: "self-test") == last)")
                    while batch == "self-test-aside", Date().timeIntervalSince(started) < 60 {
                        try? await Task.sleep(for: .milliseconds(15))
                    }
                    print("SPEAK_TEST aside over at \(elapsed())s: batch=\(batch ?? "nil") paused=\(isPaused) progress kept=\(progress == at) highlight kept=\(currentRange == last)")
                    try? await Task.sleep(for: .seconds(1))
                    print("SPEAK_TEST resuming at \(elapsed())s, moved while waiting: \(currentRange != last)")
                    last = nil // 继续是从停下的那个词重新读的，它会再报一次
                    resume()
                } else if words == 3, let seconds = pauseFor {
                    pauseFor = nil
                    pause()
                    print("SPEAK_TEST paused at \(elapsed())s")
                    try? await Task.sleep(for: .seconds(seconds))
                    print("SPEAK_TEST resuming at \(elapsed())s, moved while paused: \(currentRange != last)")
                    resume()
                }
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        print("SPEAK_TEST done after \(elapsed())s problem=\(kokoroProblem ?? "none")")
    }

    private func reset() {
        halt()
        batch = nil
        currentID = nil
        currentRange = nil
        queue = []
        outline = SpeechOutline([])
        voiceOverride = nil
        pausable = false
        cursor = .start
        sentenceHeardSince = nil
        progress = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
        bringBack()
    }

    /// 停掉正在合成和播放的声音，但这一批朗读还在（接下来会从别的位置重新开始）。
    private func halt() {
        generation += 1
        job?.cancel()
        job = nil
        ticker?.invalidate()
        ticker = nil
        player?.stop()
        audio?.stop()
        timeline = []
        scheduledEnd = 0
        unplayed = 0
        synthesisDone = false
        clockStart = nil
        isPaused = false
        parked = false
        frozen = nil
        resumedFrom = 0
        if !ids.isEmpty {
            ids = [:]
            synthesizer.stopSpeaking(at: .immediate)
        }
        remaining = 0
    }

    // MARK: Kokoro 的播放

    /// 把一小段声音排进播放器。words 里的时间是相对这一小段开头的。
    private func schedule(
        _ samples: [Float], words: [CachedSpeech.Word], index: Int, id: String, shift: Int, pause: Double, generation: Int
    ) throws {
        let frames = samples.count + Int(pause * KokoroEngine.sampleRate)
        guard frames > 0 else { return }
        if clockOnly {
            if clockStart == nil { clockStart = Date() }
            let start = max(scheduledEnd, played(compensated: false))
            timeline.append(Scheduled(index: index, id: id, start: start, length: samples.count, words: words, shift: shift))
            scheduledEnd = start + Int64(frames)
        } else {
            let (audio, player) = try startedAudio()
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                  let channel = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = AVAudioFrameCount(frames)
            if !samples.isEmpty {
                samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
            }
            (channel + samples.count).update(repeating: 0, count: frames - samples.count)

            // 合成跟不上播放时，播放器会空转一会儿：这一段实际是从「现在」开始响的
            let start = max(scheduledEnd, played(compensated: false))
            timeline.append(Scheduled(index: index, id: id, start: start, length: samples.count, words: words, shift: shift))
            scheduledEnd = start + Int64(frames)
            unplayed += 1
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    self.unplayed -= 1
                    if self.unplayed == 0, self.synthesisDone { self.finish() }
                }
            }
            // 暂停着的时候只排队，不出声
            if !isPaused, !player.isPlaying { player.play() }
        }
        if ticker == nil {
            let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            // common 模式：滚动页面的时候高亮也要跟着走
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        }
    }

    private func startedAudio() throws -> (AVAudioEngine, AVAudioPlayerNode) {
        let audio: AVAudioEngine, player: AVAudioPlayerNode
        if let existing = self.audio, let node = self.player {
            (audio, player) = (existing, node)
        } else {
            audio = AVAudioEngine()
            player = AVAudioPlayerNode()
            audio.attach(player)
            audio.connect(player, to: audio.mainMixerNode, format: format)
            self.audio = audio
            self.player = player
        }
        audio.mainMixerNode.outputVolume = muted ? 0 : 1
        // 暂停着的时候声音设备是停的，继续时再开
        if !audio.isRunning, !isPaused {
            do {
                try audio.start()
            } catch {
                Log.speech.error("audio engine did not start: \(String(describing: error), privacy: .public)")
                throw error
            }
        }
        return (audio, player)
    }

    /// 播放器现在播到第几个采样。compensated 时减掉输出设备的延迟（蓝牙耳机能有零点几秒），用来对高亮。
    private func position(_ audio: AVAudioEngine, _ player: AVAudioPlayerNode, compensated: Bool) -> Int64 {
        guard let rendered = player.lastRenderTime, rendered.isSampleTimeValid,
              let time = player.playerTime(forNodeTime: rendered) else { return 0 }
        var sample = Double(time.sampleTime) * KokoroEngine.sampleRate / time.sampleRate
        if compensated { sample -= audio.outputNode.presentationLatency * KokoroEngine.sampleRate }
        return Int64(max(0, sample))
    }

    /// 现在播到第几个采样。
    private func played(compensated: Bool) -> Int64 {
        if let frozen { return frozen }
        if clockOnly {
            return clockStart.map { Int64(Date().timeIntervalSince($0) * KokoroEngine.sampleRate) } ?? 0
        }
        guard let audio, let player else { return 0 }
        let latency = compensated ? Int64(audio.outputNode.presentationLatency * KokoroEngine.sampleRate) : 0
        return max(position(audio, player, compensated: compensated), resumedFrom - latency, 0)
    }

    /// 已经合成好、还没播的声音有多少秒。
    private var bufferedSeconds: Double {
        Double(scheduledEnd - played(compensated: false)) / KokoroEngine.sampleRate
    }

    /// 每秒二十几次：看播到哪了，把正在读的词告诉界面。
    private func tick() {
        guard batch != nil, !isPaused else { return }
        let now = played(compensated: true)
        // 没有播放器来通知「播完了」，自己看钟
        if clockOnly, synthesisDone, now >= scheduledEnd { return finish() }
        guard let playing = timeline.last(where: { $0.start <= now }) else { return }
        let seconds = Double(now - playing.start) / KokoroEngine.sampleRate
        // 词和词之间的空隙里，高亮留在刚读完的那个词上
        let range = playing.words.last(where: { $0.from <= seconds }).map {
            ($0.range.lowerBound + playing.shift)..<($0.range.upperBound + playing.shift)
        }
        if currentID != playing.id { currentID = playing.id }
        if currentRange != range {
            currentRange = range
            if let range { move(to: .init(segment: playing.index, offset: range.lowerBound)) }
        }
    }

    // MARK: 系统语音（退路）

    /// 这个口音下设备上装着的最好的系统音色：优质 > 增强 > 默认。
    static func bestSystemVoice(for accent: String) -> AVSpeechSynthesisVoice? {
        let installed = AVSpeechSynthesisVoice.speechVoices().filter { voice in
            voice.language == accent
                && !voice.voiceTraits.contains(.isNoveltyVoice)
                && !voice.voiceTraits.contains(.isPersonalVoice)
        }
        let best = installed.max { $0.quality.rawValue < $1.quality.rawValue }
        if let best, best.quality != .default { return best }
        return AVSpeechSynthesisVoice(language: accent)
    }

    private func speakWithSystem(from position: SpeechOutline.Position) {
        remaining = queue.count - position.segment
        let voice = Self.bestSystemVoice(for: Self.accent)
        for index in position.segment..<queue.count {
            let (text, shift) = Self.rest(of: queue[index].text, from: index == position.segment ? position.offset : 0)
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = voice
            // 默认语速对学习者偏快，基准放慢一点。
            utterance.rate = Float(Double(AVSpeechUtteranceDefaultSpeechRate) * 0.9 * Self.speed)
            utterance.postUtteranceDelay = 0.15
            ids[ObjectIdentifier(utterance)] = Spoken(index: index, shift: shift)
            synthesizer.speak(utterance)
        }
    }

    private func finished(_ key: ObjectIdentifier) {
        guard ids.removeValue(forKey: key) != nil else { return } // 已经被 stop() 清掉的旧朗读
        remaining -= 1
        if remaining <= 0 { finish() }
    }

    // 系统在后台线程回调，回到主线程再改状态。
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let spoken = self.ids[key], self.queue.indices.contains(spoken.index) else { return }
            self.currentID = self.queue[spoken.index].id
            self.currentRange = nil
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance
    ) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let spoken = self.ids[key] else { return }
            let start = characterRange.location + spoken.shift
            self.currentRange = start..<(start + characterRange.length)
            self.move(to: .init(segment: spoken.index, offset: start))
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(key) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(key) }
    }
}
