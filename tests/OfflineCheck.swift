import Foundation

/// Force a local interruption after one segment, then continue on another
/// signed URL. No cookies, external network or user media directories involved.
private final class FixtureProtocol: URLProtocol {
    static let bytes = Data([0, 0, 0, 16]) + Data("ftypisomfixture".utf8)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let file = request.url!
        let start = request.value(forHTTPHeaderField: "Range")!.hasPrefix("bytes=0-") ? 0 : 8
        let whole = file.query == "whole"
        if (start == 8 && file.query == "first") || (start == 0 && file.query == "resume")
            || file.host != "test.invalid"
        {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let end = start == 0 && !whole ? 8 : Self.bytes.count
        var headers = [
            "Content-Type": "video/mp4", "Content-Length": String(end - (whole ? 0 : start)), "ETag": "\"1\"",
        ]
        if !whole { headers["Content-Range"] = "bytes \(start)-\(end-1)/\(Self.bytes.count)" }
        let response = HTTPURLResponse(
            url: file, statusCode: whole ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.bytes.subdata(in: (whole ? 0 : start)..<end))
        client?.urlProtocolDidFinishLoading(self)
    }
}
@main struct OfflineCheck {
    static func check(_ ok: Bool, _ message: String) throws { if !ok { throw ClientError(message) } }
    static func main() async throws {
        let fm = FileManager.default
        let sandbox = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: sandbox) }
        func folder(_ name: String) throws -> URL {
            let url = sandbox.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let mock = URLSession(configuration: config)
        defer { mock.invalidateAndCancel() }
        let bytes = FixtureProtocol.bytes
        for mode in ["resume", "whole"] {
            let target = sandbox.appendingPathComponent(mode + ".mp4")
            do {
                try await OfflineDownload.transfer(
                    URL(string: "https://test.invalid/file?first")!, to: target, session: mock
                ) { _ in }
                throw ClientError("模拟中断失败")
            } catch let err as URLError { try check(err.code == .networkConnectionLost, "网络错误") }
            try check(try Data(contentsOf: target.appendingPathExtension("part")) == bytes.prefix(8), "未保留已完成部分")
            try await OfflineDownload.transfer(
                URL(string: "https://test.invalid/file?" + mode)!, to: target, session: mock
            ) { _ in }
            try check(try Data(contentsOf: target) == bytes, "续传内容不符")
        }
        let bad = try? OfflineDownload.range("bytes 9-20/21", offset: 8, length: 12)
        try check(bad == nil, "错误偏移")
        print("PASS interrupted 206, renewed URL, full 200 replacement and rejected bad range")
        let origin = try folder("origin")
        var video = Video(id: "BV1YRxn6jE6e", title: "本地模拟")
        video.cid = 55
        let item = CachedItem(
            video: video, part: "P1", quality: "4K", separateAudio: true, created: Date(), qualityID: 120)
        let permission: Object = ["allow_download": 1, "can_watch": 1]
        let part: Object = ["id": 42, "cid": 55, "bvid": video.id, "rights": permission]
        let allowed: Object = ["rights": permission, "episodes": [part]]
        try OfflineEpisode.check(allowed, episode: 42, item: item)
        try OfflineEpisode.checkStream(["is_drm": 0])
        var blockedSeason = allowed
        blockedSeason["rights"] = ["allow_download": 0, "can_watch": 1]
        let denied: Void? = try? OfflineEpisode.check(blockedSeason, episode: 42, item: item)
        try check(denied == nil, "应拒绝未授权番剧")
        let missing: Void? = try? OfflineEpisode.check(allowed, episode: 43, item: item)
        try check(missing == nil, "应拒绝不匹配的分集")
        for stream: Object in [
            [:], ["is_drm": 1], ["is_drm": 0, "allow_download": 0],
            ["is_drm": 0, "dash": ["video": [["drm_type": 1]]]],
        ] {
            let accepted: Void? = try? OfflineEpisode.checkStream(stream)
            try check(accepted == nil, "应拒绝受保护或权限不明的视频流")
        }
        let pauseFolder = try folder(".partial-" + item.id)
        try JSONEncoder().encode(item).write(to: pauseFolder.appendingPathComponent("entry.json"))
        let hold = try OfflineTransfer.read(pauseFolder, partial: true)
        try check(hold.qualityID == 120, "未保留画质")
        print("PASS explicit PGC authorization, DRM rejection, persisted queue quality")
        let source = try folder("origin/" + item.id)
        try JSONEncoder().encode(item).write(to: source.appendingPathComponent("entry.json"))
        for filename in item.files + ["ignored"] { try bytes.write(to: source.appendingPathComponent(filename)) }
        let export = try folder("export")
        let out = try OfflineTransfer.export([item], to: export, from: origin)
        try check(out.items.count == 1, "导出失败")
        let bundle = try fm.contentsOfDirectory(at: export, includingPropertiesForKeys: nil)[0]
        let restored = try folder("other")
        let first = try OfflineTransfer.restore(bundle, to: restored)
        try check(first.items.first?.qualityID == 120, "导入丢失画质")
        let result = restored.appendingPathComponent(item.id)
        try check(try fm.contentsOfDirectory(atPath: result.path).count == 3, "仅允许导入指定文件")
        for file in item.files {
            try check(try Data(contentsOf: result.appendingPathComponent(file)) == bytes, "原始文件改变")
        }
        let next = try OfflineTransfer.restore(bundle, to: restored)
        try check(next.skipped == 1 && next.items.isEmpty, "已有缓存被覆盖")
        let sound = source.appendingPathComponent("audio.m4a")
        try fm.removeItem(at: sound)
        try fm.createSymbolicLink(at: sound, withDestinationURL: source.appendingPathComponent("ignored"))
        let blocked = try OfflineTransfer.restore(origin, to: try folder("symlink"))
        try check(blocked.failures.count == 1 && blocked.items.isEmpty, "未拒绝符号链接")
        var malicious = video
        malicious.id = "../tmp/escape"
        let unsafe = CachedItem(video: malicious, part: "P1", quality: "4K", separateAudio: false, created: Date())
        try JSONEncoder().encode(unsafe).write(to: source.appendingPathComponent("entry.json"), options: .atomic)
        let blocked2 = try OfflineTransfer.restore(origin, to: try folder("badID"))
        try check(blocked2.failures.count == 1 && blocked2.items.isEmpty, "未拒绝异常 ID")
        print("PASS native export/import, track preservation, duplicate protection, symlink and invalid id")
        let original = try folder("download")
        let episode = try folder("download/123/c_55")
        let tracks = try folder("download/123/c_55/120")
        var row: Object = [
            "media_type": 2, "has_dash_audio": true, "is_completed": true, "bvid": video.id, "avid": 123,
            "type_tag": "120", "title": "模拟", "page_data": ["cid": 55, "part": "P1"],
            "quality_pithy_description": "4K",
        ]
        let subtitles = try folder("download/123/c_55/subtitles")
        row["subtitles"] = [
            ["id": 77, "lan": "zh", "lan_doc": "中文"],
            ["id": 78, "lan": "ai-zh", "lan_doc": "中文（AI）", "type": 1, "ai_type": 1],
            ["id": 79, "lan": "en", "lan_doc": "English"],
        ]
        let pb = Data([10, 8, 16, 100, 24, 1, 58, 2, 65, 66])
        try pb.write(to: episode.appendingPathComponent("danmaku.pb"))
        for id in [77, 78, 79] {
            try JSONSerialization.data(withJSONObject: ["body": [["from": 0.3, "to": 1.2, "content": String(id)]]])
                .write(to: subtitles.appendingPathComponent("\(id).subtitle"))
        }
        let metadata = episode.appendingPathComponent("entry.json")
        try JSONSerialization.data(withJSONObject: row).write(to: metadata)
        for file in ["video.m4s", "audio.m4s"] { try bytes.write(to: tracks.appendingPathComponent(file)) }
        let legacy = try OfflineTransfer.restore(original, to: try folder("fromFlutter"))
        try check(legacy.items.first?.id == item.id && legacy.items.first?.separateAudio == true, "原版导入错误")
        let destination = sandbox.appendingPathComponent("fromFlutter")
        let text = try OfflineText.read(in: destination.appendingPathComponent(item.id))
        try check(
            try text.bullets().first?.text == "AB" && text.options.count == 3
                && text.tracks[1].rows.first?.text == "78", "原版多语言字幕或弹幕导入失败")
        let output = try folder("re-export")
        try FileManager.default.removeItem(
            at: destination.appendingPathComponent(item.id).appendingPathComponent(OfflineText.filename))
        let supplemental = try OfflineTransfer.restore(original, to: destination)
        try check(supplemental.supplemented == 1 && supplemental.items.isEmpty, "重复导入未补齐缺失的附件")
        let repeated = try OfflineTransfer.export(legacy.items, to: output, from: destination)
        try check(repeated.items.count == 1, "含附件的缓存导出失败")
        let folder2 = try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)[0]
        let text2 = try OfflineText.read(in: folder2.appendingPathComponent(item.id))
        try check(text2.segments == [pb] && text2.options.first?.name == "中文", "导出附件丢失")
        let tracks2 = text2.options
        try check(tracks2.map { $0.title(in: tracks2) } == ["中文（人工）", "中文（AI 翻译）", "English"]
                  && tracks2[1].generated, "导入和导出后同名字幕、AI 类型未保留")
        let alias = subtitles.appendingPathComponent("77.subtitle")
        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(at: alias, withDestinationURL: subtitles.appendingPathComponent("78.subtitle"))
        let deniedText = try OfflineTransfer.restore(original, to: try folder("badSub"))
        try check(deniedText.failures.count == 1 && deniedText.items.isEmpty, "不应读取符号链接字幕")
        print("PASS Flutter captions and protobuf import, native sidecar export and symlink rejection")
        row["type_tag"] = "../../"
        try JSONSerialization.data(withJSONObject: row).write(to: metadata, options: .atomic)
        let invalid = try OfflineTransfer.restore(original, to: try folder("badFlutter"))
        try check(invalid.items.isEmpty && invalid.failures.count == 1, "未拒绝异常目录")
        print("PASS Flutter DASH cache import, type_tag path validation")
    }
}
