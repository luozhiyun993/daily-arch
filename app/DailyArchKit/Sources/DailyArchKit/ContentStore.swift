import Foundation

/// 把服务端的原始响应按原样存在磁盘上，离线时能读已经看过的内容。
///
/// 这里只缓存服务端下发的只读内容。用户自己产生的学习数据（记忆本、进度）
/// 需要同步和冲突处理，在 LearningStore 里。
public struct DiskCache: Sendable {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// 系统缓存目录下、按用户分开的缓存。
    public static func standard(userID: String) -> DiskCache {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return DiskCache(directory: base.appendingPathComponent("DailyArch/\(userID)", isDirectory: true))
    }

    private func url(_ key: String) -> URL {
        // key 只会是日期或 UUID，这里再过滤一遍，保证不会拼出目录外的路径。
        let safe = key.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return directory.appendingPathComponent("\(safe).json")
    }

    public func read(_ key: String) -> Data? {
        try? Data(contentsOf: url(key))
    }

    public func write(_ key: String, _ data: Data) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(key), options: .atomic)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// App 放在系统缓存目录里的全部东西：各个用户下载过的内容、合成好的朗读、翻译。设置里的「清除缓存」用它。
public enum LocalCaches {
    /// 系统缓存目录下 App 自己的那个文件夹。`DiskCache.standard`、`SpeechCache.standard` 都在它里面。
    public static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DailyArch", isDirectory: true)
    }

    /// root 里的每个文件：相对 root 的路径和大小。keeping 里的（相对路径）不在内。
    private static func files(in root: URL, keeping: Set<String>) -> [(path: String, size: Int)] {
        let fm = FileManager.default
        return ((try? fm.subpathsOfDirectory(atPath: root.path)) ?? []).compactMap { path in
            guard !keeping.contains(path),
                  let attributes = try? fm.attributesOfItem(atPath: root.appendingPathComponent(path).path),
                  attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
            return (path, (attributes[.size] as? NSNumber)?.intValue ?? 0)
        }
    }

    /// 一共占了多少字节。keeping 是相对 root 的路径，这些文件不算（清除时也不删的那些）。
    public static func size(in root: URL = root, keeping: Set<String> = []) -> Int {
        files(in: root, keeping: keeping).reduce(0) { $0 + $1.size }
    }

    /// 把 root 里的文件全删掉，keeping 里的留着；删空了的文件夹也一起删。
    public static func clear(in root: URL = root, keeping: Set<String> = []) {
        let fm = FileManager.default
        for file in files(in: root, keeping: keeping) {
            try? fm.removeItem(at: root.appendingPathComponent(file.path))
        }
        // 从最深的往上：里面什么都不剩的文件夹删掉
        let folders = ((try? fm.subpathsOfDirectory(atPath: root.path)) ?? []).sorted { $0.count > $1.count }
        for path in folders {
            let url = root.appendingPathComponent(path)
            if (try? fm.contentsOfDirectory(atPath: url.path))?.isEmpty == true { try? fm.removeItem(at: url) }
        }
    }
}

/// 内容的读取入口：先给缓存，再拿最新的。
public actor ContentStore {
    private let client: APIClient
    private let cache: DiskCache

    public init(client: APIClient, cache: DiskCache) {
        self.client = client
        self.cache = cache
    }

    public func cachedDaily(day: String) -> Daily? {
        cache.read("daily-\(day)").flatMap { try? ServerJSON.decode(Daily.self, from: $0) }
    }

    public func fetchDaily(day: String) async throws -> Daily {
        let data = try await client.dailyData(day: day)
        let daily = try HTTP.decode(Daily.self, data)
        cache.write("daily-\(day)", data)
        return daily
    }

    public func cachedArticle(id: String) -> Article? {
        cache.read("content-\(id)").flatMap { try? ServerJSON.decode(Article.self, from: $0) }
    }

    public func fetchArticle(id: String) async throws -> Article {
        let data = try await client.contentData(id: id)
        let article = try HTTP.decode(Article.self, data)
        cache.write("content-\(id)", data)
        return article
    }

    // MARK: 词典

    private func dictKey(_ word: String) -> String {
        "dict-" + String(word.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
    }

    /// 查词：查过的直接用缓存（词典内容不会变）。
    public func lookup(_ word: String) async throws -> DictResult {
        let key = dictKey(word)
        if let data = cache.read(key), let hit = try? ServerJSON.decode(DictResult.self, from: data) {
            return hit
        }
        // 词会被拼进路径（空格等由系统转义），先去掉会改变路径含义的字符。
        let safe = String(word.map { "/?#%\\".contains($0) ? " " : $0 })
        let data = try await client.dictData(word: safe)
        let result = try HTTP.decode(DictResult.self, data)
        cache.write(key, data)
        return result
    }

    // MARK: 实战

    public func cachedTracks() -> [Track]? {
        cache.read("tracks").flatMap { try? ServerJSON.decode(TrackList.self, from: $0) }?.tracks
    }

    public func fetchTracks() async throws -> [Track] {
        let data = try await client.tracksData()
        let list = try HTTP.decode(TrackList.self, data)
        cache.write("tracks", data)
        return list.tracks
    }

    public func cachedScene(id: String) -> LearningScene? {
        cache.read("scene-\(id)").flatMap { try? ServerJSON.decode(LearningScene.self, from: $0) }
    }

    public func fetchScene(id: String) async throws -> LearningScene {
        let data = try await client.sceneData(id: id)
        let scene = try HTTP.decode(LearningScene.self, data)
        cache.write("scene-\(id)", data)
        return scene
    }

    public func clearCache() {
        cache.clear()
    }
}
