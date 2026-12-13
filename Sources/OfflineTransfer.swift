import Foundation

extension CachedItem {
    var stage: URL { base.appendingPathComponent(".partial-" + id, isDirectory: true) }
    var files: [String] { separateAudio ? ["video.mp4", "audio.m4a"] : ["video.mp4"] }
    func validate() throws {
        guard video.id.count == 12, video.id.range(of: #"^BV[A-Za-z0-9]{10}$"#, options: .regularExpression) != nil,
            video.cid > 0,
            video.duration >= 0, video.duration < 31 * 86400,
            video.resume.isFinite, video.resume >= 0, video.resume <= 31 * 86400,
            video.cover.isEmpty || URL(string: video.cover)?.scheme == "https"
        else { throw ClientError("无效的缓存元数据") }
    }
}

/// Only transfer explicit files. An incoming folder can contain unrelated files,
/// links, and partial downloads. None of these become part of the local cache.
enum OfflineTransfer {
    static let fm = FileManager.default
    static func check(_ url: URL, folder: Bool = false, metadata: Bool = false) throws {
        let info = try url.resourceValues(forKeys: [
            .isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey,
        ])
        guard info.isSymbolicLink != true,
            folder ? info.isDirectory == true : info.isRegularFile == true && (info.fileSize ?? 0) > 0,
            !metadata || (info.fileSize ?? 0) <= 1024 * 1024
        else { throw ClientError("缓存文件不完整或含符号链接 · " + url.lastPathComponent) }
    }
    static func read(_ dir: URL, partial: Bool = false) throws -> CachedItem {
        try check(dir, folder: true)
        let metadata = dir.appendingPathComponent("entry.json")
        try check(metadata, metadata: true)
        var item = try JSONDecoder().decode(CachedItem.self, from: Data(contentsOf: metadata))
        item.base = dir.deletingLastPathComponent()
        try item.validate()
        guard dir.lastPathComponent == (partial ? ".partial-" : "") + item.id else {
            throw ClientError("文件夹与缓存编号不匹配")
        }
        if !partial {
            for file in item.files {
                let path = dir.appendingPathComponent(file)
                try check(path)
                item.byteCount += Int64(try path.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            }
        }
        return item
    }

    struct Entry {
        let item: CachedItem
        let tracks: [URL]
        let text: OfflineText
        init(_ folder: URL) throws {
            try OfflineTransfer.check(folder, folder: true)
            if folder.lastPathComponent.hasPrefix("BV") {
                let native = try OfflineTransfer.read(folder)
                item = native
                text = try OfflineText.read(in: folder)
                for segment in text.segments { _ = try BarrageDecoder.segment(segment) }
                tracks = native.files.map { folder.appendingPathComponent($0) }
                return
            }
            // Flutter's download/<av>/c_<cid>/<quality>/ and
            // download/s_<season>/<ep>/<quality>/ store DASH or one 0.mp4.
            let metadata = folder.appendingPathComponent("entry.json")
            try OfflineTransfer.check(metadata, metadata: true)
            guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? Object,
                json["is_completed"] as? Bool == true,
                [1, 2].contains(json.int("media_type")), json.int("type_tag") > 0,
                json.text("type_tag") == String(json.int("type_tag"))
            else { throw ClientError("不是已完成的 PiliPlus 缓存") }
            let part = json.object("page_data")
            let ep = json.object("ep")
            let cid = part.isEmpty ? json.object("source").int("cid") : part.int("cid")
            let folderName = part.isEmpty ? ep.text("episode_id") : "c_\(cid)"
            guard !folderName.isEmpty, folder.lastPathComponent == folderName else { throw ClientError("原版缓存分集编号不符") }
            var video = Video(
                id: json.text("bvid"), title: json.text("title"), cover: https(json.text("cover")),
                author: json.text("owner_name"), duration: json.int("total_time_milli") / 1000)
            video.cid = cid
            video.aid = json.int("avid")
            video.mid = json.int("owner_id")
            let dash = json.int("media_type") == 2
            let separate = dash && (json["has_dash_audio"] as? Bool == true)
            let description = json.text("quality_pithy_description")
            let name = part.isEmpty ? ep.text("index_title") : part.text("part")
            item = CachedItem(
                video: video, part: name.isEmpty ? video.title : name,
                quality: description.isEmpty ? json.text("type_tag") : description,
                separateAudio: separate,
                created: Date(timeIntervalSince1970: Double(json.int("time_create_stamp")) / 1000),
                qualityID: json.int("type_tag"))
            try item.validate()
            let media = folder.appendingPathComponent(String(json.int("type_tag")), isDirectory: true)
            try OfflineTransfer.check(media, folder: true)
            var files = [media.appendingPathComponent(dash ? "video.m4s" : "0.mp4")]
            if separate { files.append(media.appendingPathComponent("audio.m4s")) }
            for file in files { try OfflineTransfer.check(file) }
            tracks = files
            text = try OfflineText.legacy(json, in: folder)
        }
        func copy(to root: URL) throws -> CachedItem {
            let destination = root.appendingPathComponent(item.id, isDirectory: true)
            let temporary = root.appendingPathComponent(".incoming-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
            do {
                for (file, local) in zip(tracks, item.files) {
                    let target = temporary.appendingPathComponent(local)
                    try fm.copyItem(at: file, to: target)
                    try OfflineTransfer.check(target)
                    try OfflineTransfer.validateMedia(target)
                }
                try text.save(in: temporary)
                try JSONEncoder().encode(item).write(
                    to: temporary.appendingPathComponent("entry.json"), options: .atomic)
                try fm.moveItem(at: temporary, to: destination)
                return try OfflineTransfer.read(destination)
            } catch {
                try fm.removeItem(at: temporary)
                throw error
            }
        }
    }

    static func validateMedia(_ path: URL) throws {
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        let header = try file.read(upToCount: 12) ?? Data()
        guard header.count == 12, header[4..<8].elementsEqual("ftyp".utf8) else {
            throw ClientError("文件不是可导入的 MP4 音视频")
        }
    }

    struct Result {
        var items = [CachedItem]()
        var skipped = 0
        var supplemented = 0
        var failures = [String]()
        var message: String {
            var text = "完成 \(items.count) 项，跳过 \(skipped) 项"
            if supplemented > 0 { text += "，补入附件 \(supplemented) 项" }
            if let first = failures.first { text += "，失败 \(failures.count) 项 · \(first)" }
            return text
        }
    }
    static func export(_ items: [CachedItem], to folder: URL, from root: URL = CachedItem.root) throws -> Result {
        let destination = folder.appendingPathComponent(
            "PiliPlus-缓存-" + UUID().uuidString.prefix(8), isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        var result = Result()
        for item in items {
            do {
                try item.validate()
                let entry = try Entry(root.appendingPathComponent(item.id, isDirectory: true))
                result.items.append(try entry.copy(to: destination))
            } catch { result.failures.append(item.id + " · " + error.localizedDescription) }
        }
        return result
    }
    static func restore(_ folder: URL, to root: URL) throws -> Result {
        var result = Result()
        func collect(_ dir: URL, depth: Int) throws {
            try check(dir, folder: true)
            if fm.fileExists(atPath: dir.appendingPathComponent("entry.json").path) {
                let entry = try Entry(dir)
                let id = entry.item.id
                let current = root.appendingPathComponent(id, isDirectory: true)
                if fm.fileExists(atPath: current.path) {
                    if !entry.text.empty, try read(current).id == id,
                        !fm.fileExists(atPath: current.appendingPathComponent(OfflineText.filename).path)
                    {
                        try entry.text.save(in: current)
                        result.supplemented += 1
                    } else {
                        result.skipped += 1
                    }
                    return
                }
                if fm.fileExists(atPath: root.appendingPathComponent(".partial-" + id).path) {
                    result.skipped += 1
                    return
                }
                result.items.append(try entry.copy(to: root))
                return
            }
            guard depth < 2 else { throw ClientError("未找到 entry.json") }
            let children = try fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            for sub in children
            where sub.lastPathComponent.range(
                of: #"^(BV[A-Za-z0-9]{10}-[1-9][0-9]*|(?:s_|c_)?[1-9][0-9]*)$"#, options: .regularExpression) != nil
            {
                do { try collect(sub, depth: depth + 1) } catch {
                    result.failures.append(sub.lastPathComponent + " · " + error.localizedDescription)
                }
            }
        }
        try collect(folder, depth: 0)
        guard !result.items.isEmpty || result.supplemented > 0 || result.skipped > 0 || !result.failures.isEmpty
        else {
            throw ClientError("请选择导出的原生缓存，或原版 download 文件夹")
        }
        return result
    }
}

enum OfflineDownload {
    static let fm = FileManager.default
    static let chunk = 8 * 1024 * 1024

    static func prepare(_ item: CachedItem) throws {
        try item.validate()
        try fm.createDirectory(at: item.stage, withIntermediateDirectories: false)
        try JSONEncoder().encode(item).write(to: item.stage.appendingPathComponent("entry.json"), options: .atomic)
    }

    static func save(_ item: CachedItem, source: Source, progress: @Sendable (String) async -> Void) async throws {
        try OfflineTransfer.check(item.stage, folder: true)
        guard (source.audio != nil) == item.separateAudio else { throw ClientError("音轨已变更，请重新缓存") }
        for (location, name) in [(source.video, "video.mp4"), (source.audio, "audio.m4a")] {
            guard let location else { continue }
            guard let url = URL(string: location), url.scheme == "https" else { throw ClientError("无效的媒体地址") }
            let target = item.stage.appendingPathComponent(name)
            try await transfer(url, to: target, progress: progress)
            try OfflineTransfer.validateMedia(target)
        }
        try Task.checkCancellation()
        try fm.moveItem(at: item.stage, to: item.directory)
    }

    struct Validator: Codable {
        let file: String
        let length: Int
        let tag: String?
    }

    /// Accept only the requested contiguous interval. Renewed CDN URLs are safe
    /// to resume when the track identity, total length and validator agree.
    static func range(_ value: String?, offset: Int, length: Int) throws -> Int {
        let nums = value?.split(whereSeparator: { " -/".contains($0) }).map(String.init) ?? []
        guard nums.count == 4, nums[0] == "bytes", Int(nums[1]) == offset, let end = Int(nums[2]),
            let total = Int(nums[3]), total > 0, end < total, length > 0, length <= chunk, offset <= Int.max - length,
            end == offset + length - 1, value == "bytes \(offset)-\(end)/\(total)"
        else { throw ClientError("服务器返回了不连续的缓存分段") }
        return total
    }

    static func transfer(
        _ url: URL, to target: URL, session: URLSession = .shared, progress: @Sendable (String) async -> Void
    ) async throws {
        if fm.fileExists(atPath: target.path) {
            try OfflineTransfer.check(target)
            return
        }
        let partial = target.appendingPathExtension("part")
        let info = target.appendingPathExtension("info")
        var validator: Validator?
        var offset = 0
        if fm.fileExists(atPath: partial.path) {
            try OfflineTransfer.check(partial)
            try OfflineTransfer.check(info, metadata: true)
            let saved = try JSONDecoder().decode(Validator.self, from: Data(contentsOf: info))
            offset = try partial.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard saved.file == url.lastPathComponent, offset <= saved.length else {
                throw ClientError("媒体已更换，请移除未完成项目并重新缓存")
            }
            validator = saved
        }
        while offset != validator?.length {
            try Task.checkCancellation()
            guard offset <= Int.max - chunk else { throw ClientError("无效的媒体长度") }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            req.setValue(BiliService.agent, forHTTPHeaderField: "User-Agent")
            req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            req.setValue("bytes=\(offset)-\(offset+chunk-1)", forHTTPHeaderField: "Range")
            if let tag = validator?.tag { req.setValue(tag, forHTTPHeaderField: "If-Range") }
            let (tmp, response) = try await session.download(for: req)
            defer { if fm.fileExists(atPath: tmp.path) { try? fm.removeItem(at: tmp) } }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode),
                let size = try tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0,
                http.expectedContentLength <= 0 || http.expectedContentLength == size,
                !(http.mimeType ?? "").hasPrefix("text/"), http.mimeType != "application/json"
            else { throw ClientError("服务器未返回完整的音视频数据") }
            if http.statusCode == 200 {
                // A server ignoring Range sent the whole asset. Never append it.
                try fm.moveItem(at: tmp, to: target)
                if fm.fileExists(atPath: partial.path) { try fm.removeItem(at: partial) }
                if fm.fileExists(atPath: info.path) { try fm.removeItem(at: info) }
                return
            }
            let total = try range(http.value(forHTTPHeaderField: "Content-Range"), offset: offset, length: size)
            let etag = http.value(forHTTPHeaderField: "ETag")
            let tag = etag?.hasPrefix("\"") == true ? etag : http.value(forHTTPHeaderField: "Last-Modified")
            if let old = validator {
                guard old.length == total, old.tag == tag else { throw ClientError("媒体内容已变更，请重新缓存") }
                let handle = try FileHandle(forWritingTo: partial)
                defer { try? handle.close() }
                guard try handle.seekToEnd() == UInt64(offset) else { throw ClientError("缓存分段已变更") }
                try handle.write(contentsOf: Data(contentsOf: tmp))
            } else {
                let saved = Validator(file: url.lastPathComponent, length: total, tag: tag)
                try JSONEncoder().encode(saved).write(to: info, options: .atomic)
                try fm.moveItem(at: tmp, to: partial)
                validator = saved
            }
            offset += size
            await progress(
                (target.pathExtension == "mp4" ? "视频 " : "音频 ")
                    + (Double(offset) / Double(total)).formatted(.percent.precision(.fractionLength(0))))
        }
        try fm.moveItem(at: partial, to: target)
        try fm.removeItem(at: info)
    }
}
