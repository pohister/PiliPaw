import Foundation

enum CaptionFile {
    enum Format: String, CaseIterable { case srt, vtt, json }
    static let limit = 8 * 1024 * 1024

    static func read(_ file: URL) throws -> [Cue] {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= limit else {
            throw ClientError("请选择大小在 8 MiB 以内的字幕文件")
        }
        return try decode(Data(contentsOf: file, options: .mappedIfSafe), ext: file.pathExtension.lowercased())
    }
    static func decode(_ bytes: Data, ext: String) throws -> [Cue] {
        guard bytes.count <= limit else { throw ClientError("字幕文件过大") }
        var result = [Cue]()
        if ext == "json" {
            if let rows = try? JSONDecoder().decode([Cue].self, from: bytes) { result = rows }
            else { result = try Cue.read(bytes) }
        } else {
            guard let input = String(data: bytes, encoding: .utf8) else { throw ClientError("请使用 UTF-8 编码的字幕文件") }
            let content = input.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
            if ext == "ass" || ext == "ssa" {
                for row in content.components(separatedBy: "\n") where row.hasPrefix("Dialogue:") {
                    let parts = row.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
                    guard parts.count == 10, let start = seconds(String(parts[1])), let end = seconds(String(parts[2])) else {
                        throw ClientError("ASS 对话时间无效")
                    }
                    let text = String(parts[9]).replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
                        .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                    if !text.isEmpty { result.append(Cue(start: start, end: end, text: text)) }
                }
            } else {
                let blocks = content.components(separatedBy: "\n\n")
                for block in blocks {
                    let lines = block.components(separatedBy: "\n")
                    guard !block.hasPrefix("NOTE"), let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
                    let times = lines[i].components(separatedBy: "-->")
                    guard times.count == 2, let start = seconds(times[0]), let end = seconds(times[1]) else {
                        throw ClientError("字幕时间格式无效 · " + lines[i])
                    }
                    let text = lines.dropFirst(i+1).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: #"</?(?:b|u|i|v|c|font)(?:[ .][^>]*)?>"#, with: "", options: .regularExpression)
                        .decodingHTMLEntities()
                    if !text.isEmpty { result.append(Cue(start: start, end: end, text: text)) }
                }
            }
        }
        guard !result.isEmpty, result.count <= 100_000, result.allSatisfy({ $0.valid && $0.start < $0.end }) else {
            throw ClientError("未找到有效字幕，或字幕包含无效时间")
        }
        return result.sorted { $0.start < $1.start }
    }
    private static func seconds(_ value: String) -> Double? {
        guard let stamp = value.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
        let fields = stamp.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2 || fields.count == 3, let s = Double(fields.last!), (0..<60).contains(s),
              let m = Int(fields[fields.count - 2]), (0..<60).contains(m),
              let h = fields.count == 3 ? Int(fields[0]) : 0, (0...768).contains(h) else { return nil }
        return Double(h * 3600 + m * 60) + s
    }
    static func data(_ rows: [Cue], format: Format) throws -> Data {
        guard !rows.isEmpty, rows.allSatisfy(\.valid) else { throw ClientError("没有可导出的字幕") }
        if format == .json {
            let body = rows.map { ["from":$0.start, "to":$0.end, "content":$0.text] as Object }
            return try JSONSerialization.data(withJSONObject: ["body":body], options: [.prettyPrinted, .sortedKeys])
        }
        func stamp(_ time: Double) -> String {
            let n = Int((time * 1000).rounded())
            return String(format: "%02d:%02d:%02d", n / 3600000, n / 60000 % 60, n / 1000 % 60) +
                (format == .vtt ? "." : ",") + String(format:"%03d", n % 1000)
        }
        var text = format == .vtt ? "WEBVTT\n\n" : ""
        for (i, row) in rows.enumerated() {
            if format == .srt { text += "\(i + 1)\n" }
            let escaped = row.text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            text += stamp(row.start) + " --> " + stamp(row.end) + "\n" + escaped + "\n\n"
        }
        return Data(text.utf8)
    }
}

// A prefix maximum permits overlapping subtitle intervals without scanning
// the entire transcript at each playhead update.
struct CaptionIndex {
    let rows: [Cue]
    private let ends: [Double]
    init(_ cues: [Cue] = []) {
        rows = cues.sorted { $0.start < $1.start }
        var last = 0.0
        ends = rows.map { last = max(last, $0.end); return last }
    }
    func text(at time: Double) -> String? {
        var start = 0, end = ends.count
        while start < end {
            let mid = (start + end) / 2
            if ends[mid] <= time { start = mid+1 } else { end = mid }
        }
        guard start < rows.count, rows[start].start <= time else { return nil }
        return rows[start...].prefix { $0.start <= time }.filter { time < $0.end }.map(\.text).joined(separator: "\n")
    }
}

struct VideoOutline {
    let summary: String
    let points: [Cue]
    init(_ data: Object) throws {
        let model = data.object("model_result")
        summary = model.text("summary")
        points = model.items("outline").flatMap { section in
            section.items("part_outline").enumerated().compactMap { index, point -> Cue? in
                guard let time = Double(point.text("timestamp")), time.isFinite, time >= 0, !point.text("content").isEmpty else { return nil }
                let title = index == 0 && !section.text("title").isEmpty ? section.text("title") + "\n" : ""
                return Cue(start: time, end: time, text: title + point.text("content"))
            }
        }
        guard data.int("code") == 0, !summary.isEmpty || !points.isEmpty else { throw ClientError("站点暂未提供本分集的 AI 总结") }
    }
}

extension BiliService {
    func outline(_ video: Video, cid: Int) async throws -> VideoOutline {
        var params = ["bvid":video.id, "cid":String(cid)]
        if let mid = video.mid { params["up_mid"] = String(mid) }
        return try await VideoOutline(request("/x/web-interface/view/conclusion/get", params, signed: true).object("data"))
    }
}
