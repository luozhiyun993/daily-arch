import AVFoundation
import KokoroKit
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

    // 系统语音（退路）
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var ids: [ObjectIdentifier: String] = [:]
    @ObservationIgnored private var remaining = 0

    private struct Scheduled {
        let id: String
        let start: Int64
        let length: Int
        let words: [SpokenChunk.Word]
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
        synthesizer.delegate = self
        // 耳机拔掉、来电话：停下来，不要自己接着读
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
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
        generation += 1
        guard let kokoro else {
            speakWithSystem(usable)
            return
        }
        let generation = self.generation
        let voice = (voice ?? Self.voice).id
        let speed = Self.speed
        job = Task { [weak self] in
            var started = false
            do {
                for segment in usable {
                    let plan = try await kokoro.plan(segment.text, voice: voice)
                    for (index, utterance) in plan.enumerated() {
                        // 合成比播放快得多。攒够二十秒就先歇着，不然读长文章时白白费电，用户中途停下的话也都白算了
                        while let self, self.generation == generation, self.bufferedSeconds > 20 {
                            try await Task.sleep(for: .milliseconds(300))
                        }
                        try Task.checkCancellation()
                        let chunk = try await kokoro.render(utterance, voice: voice, speed: speed)
                        guard let self, self.generation == generation else { return }
                        self.report?("synthesised \(String(format: "%.1f", chunk.duration))s of audio")
                        // 一段话读完停一下再读下一段
                        try self.schedule(chunk, id: segment.id, pause: index == plan.count - 1 ? 0.35 : 0, generation: generation)
                        started = true
                    }
                }
                guard let self, self.generation == generation else { return }
                self.synthesisDone = true
                if self.unplayed == 0 { self.reset() }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == generation else { return }
                self.kokoroProblem = "\(error)"
                self.report?("failed: \(error)")
                // 一个字都还没读出来就失败了：换系统语音读，别让用户白点一下
                if started { self.stop() } else { self.speakWithSystem(usable) }
            }
        }
    }

    func speak(_ text: String, id: String) {
        speak([Segment(id: id, text: text)], batch: id)
    }

    func stop() {
        guard batch != nil else { return }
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
        generation += 1
        job?.cancel()
        job = nil
        batch = nil
        currentID = nil
        currentRange = nil
        ticker?.invalidate()
        ticker = nil
        player?.stop()
        audio?.stop()
        timeline = []
        scheduledEnd = 0
        unplayed = 0
        synthesisDone = false
        if !ids.isEmpty {
            ids = [:]
            synthesizer.stopSpeaking(at: .immediate)
        }
        remaining = 0
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    // MARK: Kokoro 的播放

    private func schedule(_ chunk: SpokenChunk, id: String, pause: Double, generation: Int) throws {
        let (audio, player) = try startedAudio()
        let frames = chunk.samples.count + Int(pause * KokoroEngine.sampleRate)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        chunk.samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: chunk.samples.count) }
        (channel + chunk.samples.count).update(repeating: 0, count: frames - chunk.samples.count)

        // 合成跟不上播放时，播放器会空转一会儿：这一段实际是从「现在」开始响的
        let start = max(scheduledEnd, position(audio, player, compensated: false))
        timeline.append(Scheduled(id: id, start: start, length: chunk.samples.count, words: chunk.words))
        scheduledEnd = start + Int64(frames)
        unplayed += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                self.unplayed -= 1
                if self.unplayed == 0, self.synthesisDone { self.reset() }
            }
        }
        if !player.isPlaying { player.play() }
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
        if !audio.isRunning { try audio.start() }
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

    /// 已经合成好、还没播的声音有多少秒。
    private var bufferedSeconds: Double {
        guard let audio, let player else { return 0 }
        return Double(scheduledEnd - position(audio, player, compensated: false)) / KokoroEngine.sampleRate
    }

    /// 每秒二十几次：看播到哪了，把正在读的词告诉界面。
    private func tick() {
        guard let audio, let player, batch != nil else { return }
        let now = position(audio, player, compensated: true)
        guard let playing = timeline.last(where: { $0.start <= now }) else { return }
        let seconds = Double(now - playing.start) / KokoroEngine.sampleRate
        // 词和词之间的空隙里，高亮留在刚读完的那个词上
        let range = playing.words.last(where: { $0.start <= seconds })?.range
        if currentID != playing.id { currentID = playing.id }
        if currentRange != range { currentRange = range }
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

    private func speakWithSystem(_ segments: [Segment]) {
        remaining = segments.count
        let voice = Self.bestSystemVoice(for: Self.accent)
        for segment in segments {
            let utterance = AVSpeechUtterance(string: segment.text)
            utterance.voice = voice
            // 默认语速对学习者偏快，基准放慢一点。
            utterance.rate = Float(Double(AVSpeechUtteranceDefaultSpeechRate) * 0.9 * Self.speed)
            utterance.postUtteranceDelay = 0.15
            ids[ObjectIdentifier(utterance)] = segment.id
            synthesizer.speak(utterance)
        }
    }

    private func finished(_ key: ObjectIdentifier) {
        guard ids.removeValue(forKey: key) != nil else { return } // 已经被 stop() 清掉的旧朗读
        remaining -= 1
        if remaining <= 0 { reset() }
    }

    // 系统在后台线程回调，回到主线程再改状态。
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let id = self.ids[key] else { return }
            self.currentID = id
            self.currentRange = nil
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance
    ) {
        let key = ObjectIdentifier(utterance)
        let range = characterRange.location..<(characterRange.location + characterRange.length)
        Task { @MainActor in
            guard self.ids[key] != nil else { return }
            self.currentRange = range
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
