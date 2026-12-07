import AVFoundation
import DailyArchKit
import KokoroKit
import os
import SwiftUI

/// 朗读。一次可以排多段，界面能知道读到了哪一段的哪个词。
///
/// 声音由打进 App 的 Kokoro 模型在本机合成（见 KokoroKit），不联网。
/// 模型没打进包或者加载失败时，退回系统自带的语音合成。
@MainActor
@Observable
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    struct Segment {
        let id: String
        let text: String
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

    var isSpeaking: Bool { batch != nil }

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

    static func label(for voice: KokoroVoice) -> String {
        "\(voice.name) · \(voice.british ? "英音" : "美音")\(voice.female ? "女声" : "男声")"
    }

    // MARK: 状态

    @ObservationIgnored private let kokoro: KokoroEngine?
    /// 每开始或停止一次朗读加一。合成和播放的回调靠它判断自己是不是已经过期。
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var job: Task<Void, Never>?
    /// 这一批要读的全部段落，和它们的「目录」。跳到别的位置时从这里重新开始合成。
    @ObservationIgnored private var queue: [Segment] = []
    @ObservationIgnored private var outline = SpeechOutline([])
    @ObservationIgnored private var voiceOverride: KokoroVoice?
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
        let words: [SpokenChunk.Word]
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
        // 耳机拔掉、来电话：停下来，不要自己接着读
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.batch != nil { Log.speech.notice("audio route changed, stopping") }
                self?.stop()
            }
        }
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.batch != nil { Log.speech.notice("audio session interrupted, stopping") }
                self?.stop()
            }
        }
        #endif
    }

    // MARK: 朗读

    /// voice 不传就用设置里选的那个；传了是试听。
    func speak(_ segments: [Segment], batch: String, voice: KokoroVoice? = nil) {
        stop()
        let usable = segments.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !usable.isEmpty else { return }
        #if os(iOS)
        // 静音键打开时也出声：这是用户主动点的朗读。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        self.batch = batch
        queue = usable
        outline = SpeechOutline(usable.map(\.text))
        voiceOverride = voice
        Log.speech.notice("speak \(batch, privacy: .public): \(usable.count) segments, \(self.outline.sentenceCount) sentences, voice \((voice ?? Self.voice).id, privacy: .public), speed \(Self.speed)\(self.clockOnly ? ", clock only" : "", privacy: .public)")
        begin(at: .start)
    }

    /// 从某一句开始合成和播放。开始朗读、上一句 / 下一句、拖进度条都走这里。
    private func begin(at position: SpeechOutline.Position) {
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
        job = Task { [weak self] in
            var started = false
            do {
                for index in position.segment..<queue.count {
                    let (text, shift) = Self.rest(of: queue[index].text, from: index == position.segment ? position.offset : 0)
                    let plan = try await kokoro.plan(text, voice: voice)
                    for (n, utterance) in plan.enumerated() {
                        // 合成比播放快得多。攒够二十秒就先歇着，不然读长文章时白白费电，用户中途停下的话也都白算了
                        while let self, self.generation == generation, self.bufferedSeconds > 20 {
                            try await Task.sleep(for: .milliseconds(300))
                        }
                        try Task.checkCancellation()
                        let chunk = try await kokoro.render(utterance, voice: voice, speed: speed)
                        guard let self, self.generation == generation else { return }
                        self.report?("synthesised \(String(format: "%.1f", chunk.duration))s of audio")
                        // 一段话读完停一下再读下一段
                        try self.schedule(
                            chunk, index: index, id: queue[index].id, shift: shift,
                            pause: n == plan.count - 1 ? 0.35 : 0, generation: generation)
                        started = true
                    }
                }
                guard let self, self.generation == generation else { return }
                self.synthesisDone = true
                Log.speech.info("synthesis finished")
                if self.unplayed == 0 { self.finish() }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == generation else { return }
                self.kokoroProblem = "\(error)"
                self.report?("failed: \(error)")
                Log.speech.error("speech failed (\(started ? "mid-way, stopping" : "before any sound, falling back to the system voice", privacy: .public)): \(String(describing: error), privacy: .public)")
                // 一个字都还没读出来就失败了：换系统语音读，别让用户白点一下
                if started { self.stop() } else { self.speakWithSystem(from: position) }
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
        guard batch != nil else { return }
        guard let next = outline.next(after: cursor) else { return stop() }
        begin(at: next)
        jumps += 1
    }

    /// 回退：这一句已经读了一会儿，就从句首重读；刚开头（或者刚跳过来还没出声）就退到上一句。
    func skipBack() {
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

    func speak(_ text: String, id: String) {
        speak([Segment(id: id, text: text)], batch: id)
    }

    func stop() {
        guard let batch else { return }
        Log.speech.notice("stop \(batch, privacy: .public) at \(Int(self.progress * 100))%")
        reset()
    }

    /// 读到头了。
    private func finish() {
        Log.speech.notice("finished \(self.batch ?? "", privacy: .public)")
        reset()
    }

    func toggle(_ segments: [Segment], batch: String) {
        if self.batch == batch { stop() } else { speak(segments, batch: batch) }
    }

    /// 提前把模型加载好，免得第一次点朗读时多等一两秒。
    func warmUp() {
        guard let kokoro else { return }
        let voice = Self.voice.id
        Task(priority: .utility) { try? await kokoro.warmUp(voice: voice) }
    }

    /// App 退到后台时调用：停止朗读，把模型占的三四百 MB 内存还给系统。
    func releaseMemory() {
        stop()
        guard let kokoro else { return }
        Task { await kokoro.unload() }
    }

    /// 自检用：DA_SPEAK_TEST=一句英文 启动时，静音读一遍，把模型用了多久、高亮依次走过哪些词打印出来。
    /// 用来在命令行里确认「合成 → 播放 → 高亮」整条链路是通的，真机上也能用它量合成速度。
    func selfTestIfRequested() async {
        guard let text = ProcessInfo.processInfo.environment["DA_SPEAK_TEST"], !text.isEmpty else { return }
        setvbuf(stdout, nil, _IOLBF, 0) // 输出被重定向到文件时也一行一行地写
        let wasMuted = muted
        muted = true
        defer { muted = wasMuted }
        let started = Date()
        func elapsed() -> String { String(format: "%.2f", Date().timeIntervalSince(started)) }
        print("SPEAK_TEST start voice=\(Self.voice.id) kokoro=\(kokoroProblem ?? "ok")")
        report = { print("SPEAK_TEST \($0) after \(elapsed())s") }
        defer { report = nil }
        speak(text, id: "self-test")
        var last: Range<Int>?
        var heard = false
        while batch != nil, Date().timeIntervalSince(started) < 120 {
            if let range = currentRange, range != last {
                if !heard { print("SPEAK_TEST first-word-after \(elapsed())s") }
                heard = true
                last = range
                print("SPEAK_TEST \(elapsed())s \((text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count)))")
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
        cursor = .start
        sentenceHeardSince = nil
        progress = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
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
        if !ids.isEmpty {
            ids = [:]
            synthesizer.stopSpeaking(at: .immediate)
        }
        remaining = 0
    }

    // MARK: Kokoro 的播放

    private func schedule(_ chunk: SpokenChunk, index: Int, id: String, shift: Int, pause: Double, generation: Int) throws {
        let frames = chunk.samples.count + Int(pause * KokoroEngine.sampleRate)
        guard frames > 0 else { return }
        if clockOnly {
            if clockStart == nil { clockStart = Date() }
            let start = max(scheduledEnd, played(compensated: false))
            timeline.append(Scheduled(index: index, id: id, start: start, length: chunk.samples.count, words: chunk.words, shift: shift))
            scheduledEnd = start + Int64(frames)
        } else {
            let (audio, player) = try startedAudio()
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                  let channel = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = AVAudioFrameCount(frames)
            chunk.samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: chunk.samples.count) }
            (channel + chunk.samples.count).update(repeating: 0, count: frames - chunk.samples.count)

            // 合成跟不上播放时，播放器会空转一会儿：这一段实际是从「现在」开始响的
            let start = max(scheduledEnd, position(audio, player, compensated: false))
            timeline.append(Scheduled(index: index, id: id, start: start, length: chunk.samples.count, words: chunk.words, shift: shift))
            scheduledEnd = start + Int64(frames)
            unplayed += 1
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    self.unplayed -= 1
                    if self.unplayed == 0, self.synthesisDone { self.finish() }
                }
            }
            if !player.isPlaying { player.play() }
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
        if !audio.isRunning {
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
        if clockOnly {
            return clockStart.map { Int64(Date().timeIntervalSince($0) * KokoroEngine.sampleRate) } ?? 0
        }
        guard let audio, let player else { return 0 }
        return position(audio, player, compensated: compensated)
    }

    /// 已经合成好、还没播的声音有多少秒。
    private var bufferedSeconds: Double {
        Double(scheduledEnd - played(compensated: false)) / KokoroEngine.sampleRate
    }

    /// 每秒二十几次：看播到哪了，把正在读的词告诉界面。
    private func tick() {
        guard batch != nil else { return }
        let now = played(compensated: true)
        // 没有播放器来通知「播完了」，自己看钟
        if clockOnly, synthesisDone, now >= scheduledEnd { return finish() }
        guard let playing = timeline.last(where: { $0.start <= now }) else { return }
        let seconds = Double(now - playing.start) / KokoroEngine.sampleRate
        // 词和词之间的空隙里，高亮留在刚读完的那个词上
        let range = playing.words.last(where: { $0.start <= seconds }).map {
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
