import Foundation
import KokoroORT

/// Kokoro 自带的英语音色。文件名的头两个字母：a/b 是美音/英音，f/m 是女声/男声。
public struct KokoroVoice: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    /// 作者给的音质评级在 B- 以上的几个。
    public let recommended: Bool

    public var british: Bool { id.hasPrefix("b") }
    public var female: Bool { id.dropFirst().hasPrefix("f") }

    public static let standard = "af_heart"

    /// 每组里按作者给的音质评级从高到低排。
    public static let all: [KokoroVoice] = [
        ("af_heart", true), ("af_bella", true), ("af_nicole", true), ("af_aoede", false), ("af_kore", false),
        ("af_sarah", false), ("af_nova", false), ("af_sky", false), ("af_alloy", false), ("af_jessica", false),
        ("af_river", false),
        ("am_michael", true), ("am_fenrir", true), ("am_puck", true), ("am_echo", false), ("am_eric", false),
        ("am_liam", false), ("am_onyx", false), ("am_adam", false), ("am_santa", false),
        ("bf_emma", true), ("bf_isabella", false), ("bf_alice", false), ("bf_lily", false),
        ("bm_george", true), ("bm_fable", true), ("bm_lewis", false), ("bm_daniel", false),
    ].map { KokoroVoice(id: $0.0, name: $0.0.dropFirst(3).capitalized, recommended: $0.1) }

    public static func named(_ id: String) -> KokoroVoice? { all.first { $0.id == id } }
}

/// 合成出来的一小段声音，和里面每个词的起止时间。
public struct SpokenChunk: Sendable {
    public struct Word: Sendable, Equatable {
        /// 这个词在原文里的位置（UTF-16 偏移）。
        public let range: Range<Int>
        public let start: Double
        public let end: Double
    }

    /// 24 kHz 单声道。
    public let samples: [Float]
    public let words: [Word]
    public var duration: Double { Double(samples.count) / KokoroEngine.sampleRate }
}

public enum KokoroError: Error, CustomStringConvertible {
    case missing(String)
    case model(String)

    public var description: String {
        switch self {
        case .missing(let name): return "缺少文件 \(name)"
        case .model(let message): return "模型出错：\(message)"
        }
    }
}

/// 在设备上跑的朗读引擎：英文 → 音素 → Kokoro 模型 → 声音。
/// 模型和词典第一次用到时才加载（占两三百 MB 内存，加载要一两秒），之后一直留着。
public actor KokoroEngine {
    public static let sampleRate = 24_000.0
    /// 一段准备好、还没合成的文字。
    public struct Utterance: Sendable {
        let ids: [Int64]
        let words: [(range: Range<Int>, first: Int, count: Int)]
    }

    /// 模型一次最多吃 510 个音素。
    static let modelLimit = 510
    /// 每次合成多长：短了开口快，长了语调连贯。大约是十来秒的话。
    static let chunkTarget = 220
    /// 第一段至少这么长（大约两秒的话），再短听起来就是蹦词了。
    static let firstChunkMinimum = 30

    private let assets: URL
    private let vocab: [Unicode.Scalar: Int64]
    private let spaceID: Int64?
    private var session: OpaquePointer?
    private var phonemizers: [Bool: EnglishG2P] = [:]
    private var styles: [String: [Float]] = [:]

    /// assets 是 scripts/fetch-kokoro.sh 准备好的那个目录。只检查文件在不在，不加载模型。
    public init(assets: URL) throws {
        self.assets = assets
        for name in ["model_quantized.onnx", "config.json", "lexicon/us_gold.json", "voices/\(KokoroVoice.standard).bin"] {
            guard FileManager.default.fileExists(atPath: assets.appendingPathComponent(name).path) else {
                throw KokoroError.missing(name)
            }
        }
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: assets.appendingPathComponent("config.json")))
        guard let table = (config as? [String: Any])?["vocab"] as? [String: Any] else { throw KokoroError.missing("config.json 里的 vocab") }
        var vocab: [Unicode.Scalar: Int64] = [:]
        for (symbol, id) in table {
            guard symbol.unicodeScalars.count == 1, let scalar = symbol.unicodeScalars.first, let id = id as? Int else { continue }
            vocab[scalar] = Int64(id)
        }
        self.vocab = vocab
        spaceID = vocab[" "]
    }

    deinit {
        if let session { kokoro_session_free(session) }
    }

    /// 提前把模型和词典加载好，免得第一次点朗读时等。
    public func warmUp(voice: String) throws {
        _ = try loadSession()
        _ = try phonemizer(british: KokoroVoice.named(voice)?.british ?? false)
        _ = try style(voice)
    }

    /// 把模型和词典从内存里放掉（三四百 MB）。下次用到时会重新加载。
    public func unload() {
        if let session { kokoro_session_free(session) }
        session = nil
        phonemizers = [:]
        styles = [:]
    }

    /// 把一段文字切成几小段，每段算好音素。很快，不跑模型。
    public func plan(_ text: String, voice: String) throws -> [Utterance] {
        let tokens = try phonemizer(british: KokoroVoice.named(voice)?.british ?? false)(text)
        return split(tokens).compactMap(utterance)
    }

    /// 合成一小段。在 Mac 上大约是实时的十分之一，手机上慢一些。
    public func render(_ utterance: Utterance, voice: String, speed: Double) throws -> SpokenChunk {
        let session = try loadSession()
        let table = try style(voice)
        let rows = table.count / 256
        let row = min(utterance.ids.count, rows - 1)
        let style = Array(table[(row * 256)..<(row * 256 + 256)])
        let padded = [0] + utterance.ids + [0]

        var wave: UnsafeMutablePointer<Float>?
        var durations: UnsafeMutablePointer<Float>?
        var waveCount: Int32 = 0, durationCount: Int32 = 0
        var message = [CChar](repeating: 0, count: 512)
        let status = kokoro_session_run(
            session, padded, Int32(padded.count), style, Float(min(max(speed, 0.5), 2.0)),
            &wave, &waveCount, &durations, &durationCount, &message, Int32(message.count))
        defer {
            kokoro_free(wave)
            kokoro_free(durations)
        }
        guard status == 0, let wave, let durations else { throw KokoroError.model(String(cString: message)) }
        let samples = Array(UnsafeBufferPointer(start: wave, count: Int(waveCount)))
        let frames = Array(UnsafeBufferPointer(start: durations, count: Int(durationCount)))
        return SpokenChunk(samples: samples, words: KokoroEngine.timings(utterance, frames: frames, samples: samples.count))
    }

    // MARK: 加载

    private func loadSession() throws -> OpaquePointer {
        if let session { return session }
        var message = [CChar](repeating: 0, count: 512)
        // 四个线程：手机上是两个大核加两个小核，再多反而被小核拖慢
        let threads = Int32(min(4, max(2, ProcessInfo.processInfo.activeProcessorCount)))
        let path = assets.appendingPathComponent("model_quantized.onnx").path
        guard let created = kokoro_session_create(path, threads, &message, Int32(message.count)) else {
            throw KokoroError.model(String(cString: message))
        }
        session = created
        return created
    }

    private func phonemizer(british: Bool) throws -> EnglishG2P {
        if let loaded = phonemizers[british] { return loaded }
        let created = try EnglishG2P(british: british, lexiconDirectory: assets.appendingPathComponent("lexicon"))
        // 两本词典各占几十 MB，只留正在用的那个口音
        phonemizers = [british: created]
        return created
    }

    /// 音色文件是 510×256 个小数：第 n 行是「这句话有 n 个音素」时用的音色向量。
    private func style(_ voice: String) throws -> [Float] {
        if let loaded = styles[voice] { return loaded }
        let url = assets.appendingPathComponent("voices/\(voice).bin")
        guard let data = try? Data(contentsOf: url), data.count >= 256 * 4 else { throw KokoroError.missing("voices/\(voice).bin") }
        let values = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        styles = [voice: values]
        return values
    }

    // MARK: 切段

    private func size(_ token: PhonemeToken) -> Int {
        token.phonemes.unicodeScalars.reduce(0) { $0 + (vocab[$1] == nil ? 0 : 1) } + (token.whitespace ? 1 : 0)
    }

    /// 先按句子切，再把短句子拼到差不多长。第一段只放一句，让声音尽快出来。
    func split(_ tokens: [PhonemeToken]) -> [[PhonemeToken]] {
        var sentences: [[PhonemeToken]] = []
        var current: [PhonemeToken] = []
        var index = 0
        func endsSentence(_ token: PhonemeToken) -> Bool { token.phonemes.last.map { ".!?…".contains($0) } ?? false }
        while index < tokens.count {
            current.append(tokens[index])
            if endsSentence(tokens[index]), tokens[index].text.allSatisfy({ !$0.isLetter && !$0.isNumber }) {
                // 句号后面紧跟的引号、括号留在这一句
                while index + 1 < tokens.count, ["”", ")", ".", "!", "?"].contains(tokens[index + 1].phonemes) {
                    index += 1
                    current.append(tokens[index])
                }
                sentences.append(current)
                current = []
            }
            index += 1
        }
        if !current.isEmpty { sentences.append(current) }

        // 第一句太长的话，在第一个逗号处先断开：合成越短，点了朗读之后越快出声
        if let first = sentences.first, first.reduce(0, { $0 + size($1) }) > 90 {
            var total = 0
            for (i, token) in first.enumerated() {
                total += size(token)
                if total > 90 { break }
                if total >= KokoroEngine.firstChunkMinimum, [",", ";", ":", "—"].contains(token.phonemes), i + 1 < first.count {
                    sentences[0] = Array(first[...i])
                    sentences.insert(Array(first[(i + 1)...]), at: 1)
                    break
                }
            }
        }

        var chunks: [[PhonemeToken]] = []
        var pending: [PhonemeToken] = []
        var pendingSize = 0
        for sentence in sentences.flatMap(pieces) {
            let sentenceSize = sentence.reduce(0) { $0 + size($1) }
            let target = chunks.isEmpty ? KokoroEngine.firstChunkMinimum : KokoroEngine.chunkTarget
            if !pending.isEmpty, pendingSize >= target || pendingSize + sentenceSize > KokoroEngine.chunkTarget {
                chunks.append(pending)
                pending = []
                pendingSize = 0
            }
            pending += sentence
            pendingSize += sentenceSize
        }
        if !pending.isEmpty { chunks.append(pending) }
        return chunks
    }

    /// 一句话太长、模型一次吃不下时：优先在冒号分号处断，其次逗号，实在没有就硬断。
    private func pieces(_ sentence: [PhonemeToken]) -> [[PhonemeToken]] {
        let limit = KokoroEngine.modelLimit - 60
        var rest = sentence[...]
        var result: [[PhonemeToken]] = []
        while rest.reduce(0, { $0 + size($1) }) > limit {
            var total = 0
            var fits = rest.startIndex
            var strong: Int?, weak: Int?
            for i in rest.indices {
                total += size(rest[i])
                if total > limit { break }
                fits = i
                if [":", ";"].contains(rest[i].phonemes) { strong = i }
                if [",", "—"].contains(rest[i].phonemes) { weak = i }
            }
            let cut = strong ?? weak ?? fits
            result.append(Array(rest[...cut]))
            rest = rest[(cut + 1)...]
        }
        if !rest.isEmpty { result.append(Array(rest)) }
        return result
    }

    private func utterance(_ tokens: [PhonemeToken]) -> Utterance? {
        var ids: [Int64] = []
        var words: [(range: Range<Int>, first: Int, count: Int)] = []
        var pendingSpace = false
        for token in tokens {
            let symbols = token.phonemes.unicodeScalars.compactMap { vocab[$0] }
            if !symbols.isEmpty {
                if pendingSpace, !ids.isEmpty, let spaceID { ids.append(spaceID) }
                pendingSpace = false
                if ids.count + symbols.count > KokoroEngine.modelLimit { break }
                if token.text.contains(where: { $0.isLetter || $0.isNumber }) {
                    words.append((token.range, ids.count, symbols.count))
                }
                ids += symbols
            }
            if token.whitespace { pendingSpace = true }
        }
        return ids.isEmpty ? nil : Utterance(ids: ids, words: words)
    }

    /// 模型除了声音还给出每个音素占多少帧，据此算出每个词在这段声音里的起止时间。
    static func timings(_ utterance: Utterance, frames: [Float], samples: Int) -> [SpokenChunk.Word] {
        // frames 比音素多两个：开头和结尾各补了一个空音素
        guard frames.count == utterance.ids.count + 2, samples > 0 else { return [] }
        var edges = [0.0]
        edges.reserveCapacity(frames.count + 1)
        for frame in frames { edges.append(edges[edges.count - 1] + Double(max(1, frame.rounded()))) }
        guard let total = edges.last, total > 0 else { return [] }
        // 实际的声音长度和帧数之和可能差一点，按比例对齐
        let secondsPerFrame = Double(samples) / total / sampleRate
        // 开头的空音素里，靠后的几帧其实已经在起音了（misaki 也是这么处理的）
        let lead = min(3.0, edges[1])
        return utterance.words.map { word in
            let start = max(0, edges[word.first + 1] - lead) * secondsPerFrame
            let end = max(0, edges[word.first + 1 + word.count] - lead) * secondsPerFrame
            return SpokenChunk.Word(range: word.range, start: start, end: end)
        }
    }
}
