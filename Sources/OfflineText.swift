import Foundation

// The archive contains the caption text and raw protobuf messages, never the
// signed media/subtitle URLs. All embedded paths are derived locally.
struct OfflineText: Codable {
    struct Track: Codable {
        let name: String
        let rows: [Cue]
        var generated: Bool? = nil
        var translated: Bool? = nil
    }
    static let filename = "offline-text.json"
    static let limit = 64 * 1024 * 1024
    var segments = [Data]()
    var tracks = [Track]()
    var chapters = [Cue]()
    var empty: Bool { segments.isEmpty && tracks.isEmpty && chapters.isEmpty }
    var summary: String { "弹幕 \(segments.count) 段，字幕 \(tracks.count) 种，章节 \(chapters.count) 个" }
    var options: [Subtitle] {
        tracks.indices.map {
            Subtitle(generated: tracks[$0].generated == true, id: String($0), name: tracks[$0].name,
                     translated: tracks[$0].translated == true)
        }
    }
    func bullets() throws -> [Bullet] {
        let rows = try segments.flatMap { try BarrageDecoder.segment($0) }
        return Bullet.placed(rows)
    }
    static func resource(_ file: URL, max: Int) throws -> Data {
        try OfflineTransfer.check(file)
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= max else {
            throw ClientError("离线附件过大")
        }
        return try Data(contentsOf: file, options: .mappedIfSafe)
    }
    static func legacy(_ json: Object, in folder: URL) throws -> Self {
        let fm = FileManager.default
        var result = Self()
        let pb = folder.appendingPathComponent("danmaku.pb")
        if fm.fileExists(atPath: pb.path) {
            let bytes = try resource(pb, max: limit)
            _ = try BarrageDecoder.segment(bytes)
            result.segments = [bytes]
        }
        let subs = folder.appendingPathComponent("subtitles")
        if !json.items("subtitles").isEmpty && fm.fileExists(atPath: subs.path) {
            try OfflineTransfer.check(subs, folder: true)
            var ids = Set<Int>()
            var total = 0
            for row in json.items("subtitles") {
                let id = row.int("id")
                guard id > 0 else { throw ClientError("缓存字幕编号无效") }
                guard ids.insert(id).inserted else { continue }
                let file = subs.appendingPathComponent("\(id).subtitle")
                guard fm.fileExists(atPath: file.path) else { continue }
                let data = try resource(file, max: min(limit - total, 8 * 1024 * 1024))
                total += data.count
                let track = Subtitle.parse(row, id: String(id))
                result.tracks.append(Track(name: track.name, rows: try Cue.read(data),
                                           generated: track.generated, translated: track.translated))
            }
        }
        return result
    }
    static func read(in folder: URL) throws -> Self {
        try OfflineTransfer.check(folder, folder: true)
        let url = folder.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let value = try JSONDecoder().decode(Self.self, from: resource(url, max: limit * 2))
        guard (value.chapters + value.tracks.flatMap(\.rows)).allSatisfy({ $0.valid }) else {
            throw ClientError("离线字幕时间无效")
        }
        return value
    }
    func save(in folder: URL) throws {
        guard !empty else { return }
        try OfflineTransfer.check(folder, folder: true)
        let bytes = try JSONEncoder().encode(self)
        guard bytes.count <= Self.limit * 2 else { throw ClientError("离线附件过大") }
        try bytes.write(to: folder.appendingPathComponent(Self.filename), options: .atomic)
    }
    static func load(_ item: CachedItem) async throws -> (Self, [Bullet]) {
        let value = try read(in: item.directory)
        try Task.checkCancellation()
        return (value, try value.bullets())
    }
    static func update(_ item: CachedItem, api: BiliService = .shared, comments: Bool, subtitles: Bool) async throws
        -> String
    {
        var value = try read(in: item.directory)
        var issues = [String]()
        let video = item.video
        if comments {
            do {
                var segments = [Data]()
                var total = 0
                let count = max(1, (video.duration + 359) / 360)
                for i in 1...count {
                    try Task.checkCancellation()
                    let bytes = try await api.barrageBytes(cid: video.cid, aid: video.aid ?? 0, index: i)
                    total += bytes.count
                    guard total <= limit else { throw ClientError("弹幕文件过大") }
                    _ = try BarrageDecoder.segment(bytes)
                    segments.append(bytes)
                }
                value.segments = segments
            } catch { issues.append("弹幕 · " + error.localizedDescription) }
        }
        if subtitles {
            do {
                let (options, chapters, _) = try await api.playbackData(video.id, cid: video.cid)
                var rows = [Track]()
                for track in options {
                    try Task.checkCancellation()
                    rows.append(Track(name: track.name, rows: try await api.cues(track),
                                      generated: track.generated, translated: track.translated))
                }
                if !rows.isEmpty { value.tracks = rows }
                if !chapters.isEmpty { value.chapters = chapters }
            } catch { issues.append("字幕 · " + error.localizedDescription) }
        }
        try Task.checkCancellation()
        try value.save(in: item.directory)
        if !issues.isEmpty { throw ClientError(issues.joined(separator: "，")) }
        return value.summary
    }
}

extension Cue {
    var valid: Bool { start.isFinite && end.isFinite && start >= 0 && end >= start && end < 32 * 86400 }
    static func read(_ data: Data) throws -> [Cue] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? Object,
            let rows = object["body"] as? [Object]
        else { throw ClientError("字幕格式无效") }
        return try rows.map {
            guard let start = Double($0.text("from")), let end = Double($0.text("to")),
                let content = $0["content"] as? String
            else { throw ClientError("字幕内容缺失") }
            let cue = Cue(start: start, end: end, text: content)
            guard cue.valid else { throw ClientError("字幕时间无效") }
            return cue
        }
    }
}
