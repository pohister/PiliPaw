import SwiftUI

extension Comment {
    static func authorID(in row: Object, member: Object) -> Int {
        let mid = row.int("mid")
        return mid > 0 ? mid : member.int("mid")
    }

    // Decode before splitting so filtering, copying, notes and inline content
    // all use the same text. Keep this on the service actor, away from scrolling.
    static func parse(_ row: Object, includePreview: Bool = true, uploader: Int = 0) -> Self {
        let member = row.object("member")
        let body = row.object("content")
        let message = body.text("message").decodingHTMLEntities()
        let id = row.int("rpid")
        let preview = includePreview ? row.items("replies").filter {
            $0.int("root") == id && $0.int("rpid") > 0
        }.map { parse($0, includePreview: false, uploader: uploader) } : []
        return Comment(
            id: id, author: member.text("uname"), avatar: https(member.text("avatar")), vip: isActiveVIP(member),
            text: message,
            likes: row.int("like"), authorID: authorID(in: row, member: member), replies: row.int("rcount"),
            root: row.int("root"), parent: row.int("parent"), action: row.int("action"),
            pictures: body.items("pictures").map { https($0.text("img_src")) },
            mentions: body.items("members").map { $0.text("uname") }.filter { !$0.isEmpty },
            product: message.contains("https://gaoneng.bilibili.com/tetris")
                || body.object("jump_url").values.contains { item in
                    let extra = (item as? Object)?.object("extra") ?? [:]
                    return extra.int("goods_cm_control") == 1 || extra["goods_item_id"] != nil
                        || extra["goods_prefetched_cache"] != nil
                },
            pieces: pieces(message, emotes: body.object("emote")), preview: preview, badges: MemberBadges(member),
            byline: Byline(row, member: member, uploader: uploader), ownerID: uploader,
            pinned: row.object("reply_control")["is_up_top"] as? Bool == true || row.int("is_up_top") == 1)
    }

    // Avoid extracting a valid-looking suffix from malformed times or URLs.
    private static let timestamp = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z_/.=&?])(?<![0-9][:：])(?:[0-9]{1,3}[:：][0-5][0-9]|[0-9]{1,3})[:：][0-5][0-9](?![0-9A-Za-z_]|[:：.][0-9])"#)

    private static func pieces(_ message: String, emotes: Object) -> [Piece] {
        let scanTimes = message.contains(":") || message.contains("：")
        guard scanTimes || !emotes.isEmpty else { return [] }
        var result = [Piece]()
        func appendText(_ text: Substring) {
            guard !text.isEmpty else { return }
            let value = String(text)
            var first = value.startIndex
            if scanTimes {
                for match in timestamp.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
                    guard let range = Range(match.range, in: value) else { continue }
                    if first < range.lowerBound { result.append(.text(String(value[first..<range.lowerBound]))) }
                    let label = value[range]
                    let seconds = label.split { $0 == ":" || $0 == "：" }.reduce(0) { $0 * 60 + Int($1)! }
                    result.append(.timestamp(String(label), seconds))
                    first = range.upperBound
                }
            }
            if first < value.endIndex { result.append(.text(String(value[first...]))) }
        }
        var start = message.startIndex
        var opening: String.Index?
        for i in message.indices where !emotes.isEmpty {
            if message[i] == "[" { opening = i }
            guard message[i] == "]", let first = opening else { continue }
            opening = nil
            let name = String(message[first...i])
            guard let entry = emotes[name] as? Object else { continue }
            let url = https(entry.text("url"))
            guard let link = URL(string: url), link.scheme == "https", link.host != nil else { continue }
            appendText(message[start..<first])
            result.append(.sticker(name: name, url: url, large: entry.object("meta").int("size") == 2))
            start = message.index(after: i)
        }
        appendText(message[start...])
        if result.count == 1, case .text = result[0] { return [] }
        return result
    }
}

struct CommentText: View {
    let entry: Comment
    var timeline: CommentTimeline?
    var probeLimit: Int?
    var body: some View {
        if entry.pieces.isEmpty {
            Text(verbatim: entry.text).probeParagraphBreak(probeLimit)
        } else if let timeline, entry.pieces.contains(where: { if case .timestamp = $0 { true } else { false } }) {
            TimedComment(player: timeline.player, aid: timeline.aid, pieces: entry.pieces, probeLimit: probeLimit)
                .id(entry.pieces)
        } else {
            StickerText(pieces: entry.pieces, probeLimit: probeLimit)
                .id(entry.pieces).accessibilityLabel(entry.text)
        }
    }
}

struct CommentTimeline {
    let player: Playback
    let aid: Int
}

// Only rows with timestamps follow player changes. A comment window can
// outlive its originating player or remain open after the queue advances.
private struct TimedComment: View {
    @ObservedObject var player: Playback
    let aid: Int
    let pieces: [Comment.Piece]
    let probeLimit: Int?

    private var duration: Double {
        guard player.ready, !player.video.live, player.aid == aid, player.window != nil else { return 0 }
        return player.clock.duration
    }
    var body: some View {
        StickerText(pieces: pieces, probeLimit: probeLimit, duration: duration)
            .id(duration)
            .tint(.blue)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "piliplus-time", let seconds = Int(url.lastPathComponent),
                      duration > 0, Double(seconds) <= duration else { return .discarded }
                player.seek(Double(seconds))
                return .handled
            })
    }
}

private extension Text {
    // At an explicit line break SwiftUI can draw an ellipsis without reporting
    // isTruncated. Measure one extra line of the same text, reusing sticker images.
    func probeParagraphBreak(_ limit: Int?) -> some View {
        background {
            if let limit {
                self.lineLimit(limit + 1).fixedSize(horizontal: false, vertical: true).hidden()
            }
        }
    }
}

@MainActor private final class StickerLine: ObservableObject {
    @Published private(set) var line = Text("")
    private let missing: Set<String>
    private let duration: Double
    private var images = [String: CGImage]()
    private var failed = Set<String>()

    init(_ pieces: [Comment.Piece], duration: Double) {
        self.duration = duration
        var pending = Set<String>()
        for case let .sticker(_, url, _) in pieces {
            if let bitmap = ImageStore.shared.cachedBitmap("\(url)@96") { images[url] = bitmap }
            else { pending.insert(url) }
        }
        missing = pending
        line = Self.compose(pieces, images, failed, duration)
    }

    private static func compose(_ pieces: [Comment.Piece], _ images: [String: CGImage], _ failed: Set<String>,
                                _ duration: Double) -> Text {
        pieces.reduce(Text("")) { result, piece in
            switch piece {
            case .text(let value): return Text("\(result)\(Text(verbatim: value))")
            case let .timestamp(label, seconds):
                guard duration > 0, Double(seconds) <= duration else { return Text("\(result)\(Text(verbatim: label))") }
                var link = AttributedString(label)
                link.link = URL(string: "piliplus-time://seek/\(seconds)")
                return Text("\(result)\(Text(link))")
            case let .sticker(name, url, large):
                if failed.contains(url) { return Text("\(result)\(Text(verbatim: name))") }
                // Reserve identical baseline and dimensions while the image is
                // in flight so an image arrival doesn't move adjacent replies.
                let side: CGFloat = large ? 36 : 18
                let size = NSSize(width: side, height: side)
                let image: NSImage
                if let bitmap = images[url] {
                    image = NSImage(cgImage: bitmap, size: size)
                } else {
                    image = NSImage(size: size, flipped: false) { rect in
                        NSColor.tertiaryLabelColor.setFill()
                        NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
                        return true
                    }
                }
                let symbol = Text(Image(nsImage: image).renderingMode(.original)).baselineOffset(-(side - 10) / 2)
                return Text("\(result)\(symbol)")
            }
        }
    }

    func load(_ pieces: [Comment.Piece]) async {
        guard !missing.isEmpty else { return }
        await withTaskGroup(of: (String, CGImage?).self) { group in
            for url in missing where images[url] == nil && !failed.contains(url) {
                group.addTask {
                    do { return (url, try await ImageStore.shared.loadBitmap(url, width: 96)) }
                    catch { return (url, nil) }
                }
            }
            for await (url, bitmap) in group {
                if Task.isCancelled { return }
                if let bitmap { images[url] = bitmap } else { failed.insert(url) }
                line = Self.compose(pieces, images, failed, duration)
            }
        }
    }
}

private struct StickerText: View {
    let pieces: [Comment.Piece]
    let probeLimit: Int?
    @StateObject private var model: StickerLine
    init(pieces: [Comment.Piece], probeLimit: Int?, duration: Double = 0) {
        self.pieces = pieces
        self.probeLimit = probeLimit
        _model = StateObject(wrappedValue: StickerLine(pieces, duration: duration))
    }
    var body: some View {
        model.line.probeParagraphBreak(probeLimit).task { await model.load(pieces) }
    }
}
