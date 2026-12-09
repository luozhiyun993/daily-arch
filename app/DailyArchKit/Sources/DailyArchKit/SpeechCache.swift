import CryptoKit
import Foundation

/// 一段文字合成好的朗读声音，连同里面每个词的起止时间。
///
/// 声音和词的时间是一起存、一起取的，所以高亮不会和声音对不上；
/// 这一份属于哪段文字、哪个音色、哪个语速，由缓存的键决定（见 `SpeechCache.key`）。
public struct CachedSpeech: Sendable, Equatable {
    public struct Word: Sendable, Equatable {
        /// 这个词在原文里的位置（UTF-16 偏移）。
        public var range: Range<Int>
        /// 在这段声音里的起止时间，秒。
        public var from: Double
        public var to: Double

        public init(range: Range<Int>, from: Double, to: Double) {
            self.range = range
            self.from = from
            self.to = to
        }
    }

    public var sampleRate: Double
    /// 单声道。
    public var samples: [Float]
    public var words: [Word]

    public init(sampleRate: Double, samples: [Float], words: [Word]) {
        self.sampleRate = sampleRate
        self.samples = samples
        self.words = words
    }

    public var duration: Double { Double(samples.count) / sampleRate }

    /// 把一段接在后面：声音首尾相接，后一段里词的时间顺延。
    public mutating func append(samples more: [Float], words moreWords: [Word]) {
        let shift = duration
        samples += more
        words += moreWords.map { Word(range: $0.range, from: $0.from + shift, to: $0.to + shift) }
    }

    /// 从原文的第 offset 个字（UTF-16）开始往后的那一部分：声音从那个词前面一点切开，词的时间跟着前移。
    /// 那个位置之后已经没有词了，返回 nil。
    public func tail(from offset: Int) -> CachedSpeech? {
        guard offset > 0 else { return self }
        guard let first = words.firstIndex(where: { $0.range.lowerBound >= offset }) else { return nil }
        guard first > 0 else { return self }
        // 切在上一个词说完之后；两个词连得紧时最多往前留 0.12 秒，免得把这个词的起音切掉
        let start = min(words[first].from, max(words[first - 1].to, words[first].from - 0.12))
        let cut = min(samples.count, max(0, Int((start * sampleRate).rounded())))
        let shift = Double(cut) / sampleRate
        return CachedSpeech(
            sampleRate: sampleRate,
            samples: Array(samples[cut...]),
            words: words[first...].map { Word(range: $0.range, from: max(0, $0.from - shift), to: max(0, $0.to - shift)) })
    }
}

/// 合成好的朗读声音在磁盘上的缓存。
///
/// 朗读是设备上的模型现合成的，点下去要等。把合成结果存下来之后，再读同一段就是直接播，
/// 跳到别的句子也不用重新合成。App 会趁空闲把当天的内容提前合成好放进来。
///
/// 每段文字一个文件：文件头（JSON：采样率、采样数、每个词的位置和时间）后面跟着 16 位的声音数据。
/// 放在系统缓存目录里，系统空间紧张时可能被清掉，清掉了就重新合成。
public actor SpeechCache {
    private let directory: URL
    private let limit: Int
    private static let magic = Data("DASPEECH1\n".utf8)

    /// limit 是总大小的上限（字节）。超过之后从最久没用过的开始删。
    public init(directory: URL, limit: Int = 300 << 20) {
        self.directory = directory
        self.limit = limit
    }

    public static func standard() -> SpeechCache {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return SpeechCache(directory: base.appendingPathComponent("DailyArch/speech", isDirectory: true))
    }

    /// 缓存的键：文字、音色、语速、合成方式，任何一个变了都是另一份。
    /// 文字改了一个字键就不一样，所以不会拿旧的声音去配新的文字。
    public nonisolated static func key(text: String, voice: String, speed: Double, engine: String) -> String {
        let material = "\(engine)\n\(voice)\n\(String(format: "%.3f", speed))\n\(text)"
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func url(_ key: String) -> URL {
        let safe = key.filter { $0.isHexDigit }
        return directory.appendingPathComponent("\(safe).speech")
    }

    public func contains(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: url(key).path)
    }

    /// 这些键里已经有声音的那几个。界面用它算「这篇文章合成了多少」，一次问完。
    public func present(_ keys: [String]) -> Set<String> {
        Set(keys.filter(contains))
    }

    /// 读一份。文件不完整或者格式不对时当作没有，并把坏文件删掉。
    public func load(_ key: String) -> CachedSpeech? {
        let file = url(key)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        guard let speech = Self.decode(data) else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        // 记一下「刚用过」，清理时最久没用的先删
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return speech
    }

    public func store(_ speech: CachedSpeech, key: String) {
        guard !speech.samples.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Self.encode(speech).write(to: url(key), options: .atomic)
        } catch {
            Log.speech.error("could not store speech: \(error.localizedDescription, privacy: .public)")
            return
        }
        prune()
    }

    /// 现在一共占了多少字节。
    public func size() -> Int {
        files().reduce(0) { $0 + $1.size }
    }

    public func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func files() -> [(url: URL, size: Int, used: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let found = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        return found.filter { $0.pathExtension == "speech" }.compactMap { file in
            guard let values = try? file.resourceValues(forKeys: keys) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
    }

    /// 超过上限时，从最久没用过的开始删，删到上限的八成。
    private func prune() {
        var all = files()
        var total = all.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        all.sort { $0.used < $1.used }
        for file in all where total > limit * 4 / 5 {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    // MARK: 文件格式

    private struct Header: Codable {
        var sampleRate: Double
        var samples: Int
        /// 每个词四个数：起始位置、结束位置、开始的毫秒、结束的毫秒。
        var words: [[Int]]
    }

    static func encode(_ speech: CachedSpeech) throws -> Data {
        let header = Header(
            sampleRate: speech.sampleRate, samples: speech.samples.count,
            words: speech.words.map {
                [$0.range.lowerBound, $0.range.upperBound, Int(($0.from * 1000).rounded()), Int(($0.to * 1000).rounded())]
            })
        let json = try JSONEncoder().encode(header)
        var data = magic
        withUnsafeBytes(of: UInt32(json.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(json)
        // 模型给的是 -1 到 1 的小数，存成 16 位整数，大小减半，听不出区别
        let pcm = speech.samples.map { Int16((max(-1, min(1, $0)) * 32767).rounded()).littleEndian }
        pcm.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: $0.baseAddress, count: $0.count)) }
        return data
    }

    static func decode(_ data: Data) -> CachedSpeech? {
        let prefix = magic.count + 4
        guard data.count > prefix, data.prefix(magic.count) == magic else { return nil }
        let length = data.subdata(in: magic.count..<prefix).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard length > 0, data.count >= prefix + length,
              let header = try? JSONDecoder().decode(Header.self, from: data.subdata(in: prefix..<(prefix + length))),
              header.sampleRate > 0, header.samples > 0,
              data.count == prefix + length + header.samples * 2 else { return nil }
        var samples = [Float](repeating: 0, count: header.samples)
        data.subdata(in: (prefix + length)..<data.count).withUnsafeBytes { raw in
            for i in 0..<header.samples {
                samples[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32767
            }
        }
        var words: [CachedSpeech.Word] = []
        words.reserveCapacity(header.words.count)
        for word in header.words {
            guard word.count == 4, word[0] >= 0, word[1] >= word[0], word[3] >= word[2] else { return nil }
            words.append(.init(range: word[0]..<word[1], from: Double(word[2]) / 1000, to: Double(word[3]) / 1000))
        }
        return CachedSpeech(sampleRate: header.sampleRate, samples: samples, words: words)
    }
}
