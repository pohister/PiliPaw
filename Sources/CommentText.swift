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
        let mentions = mentionIDs(body)
        let id = row.int("rpid")
        let preview = includePreview ? row.items("replies").filter {
            $0.int("root") == id && $0.int("rpid") > 0
        }.map { parse($0, includePreview: false, uploader: uploader) } : []
        return Comment(
            id: id, author: member.text("uname"), avatar: https(member.text("avatar")), vip: isActiveVIP(member),
            text: message,
            likes: row.int("like"), authorID: authorID(in: row, member: member), replies: row.int("rcount"),
            root: row.int("root"), parent: row.int("parent"), action: row.int("action"),
            pictures: body.items("pictures").compactMap { image in
                guard let url = CatalogProduct.url(image.text("img_src")) else { return nil }
                return Picture(url: url.absoluteString, width: image.int("img_width"), height: image.int("img_height"))
            },
            mentions: Array(mentions.keys),
            product: message.contains("https://gaoneng.bilibili.com/tetris")
                || body.object("jump_url").values.contains { item in
                    let extra = (item as? Object)?.object("extra") ?? [:]
                    return extra.int("goods_cm_control") == 1 || extra["goods_item_id"] != nil
                        || extra["goods_prefetched_cache"] != nil
                },
            pieces: pieces(message, body: body, mentions: mentions), preview: preview, badges: MemberBadges(member),
            byline: Byline(row, member: member, uploader: uploader), ownerID: uploader,
            pinned: row.object("reply_control")["is_up_top"] as? Bool == true || row.int("is_up_top") == 1)
    }

}

struct CommentText: View {
    let library: Library
    let entry: Comment
    var timeline: CommentTimeline?
    var probeLimit: Int?
    var body: some View {
        if entry.pieces.isEmpty {
            Text(verbatim: entry.text).probeParagraphBreak(probeLimit)
        } else if let timeline, entry.pieces.contains(where: { if case .timestamp = $0 { true } else { false } }) {
            TimedComment(library: library, player: timeline.player, aid: timeline.aid, pieces: entry.pieces, probeLimit: probeLimit)
                .id(entry.pieces)
        } else {
            StickerText(library: library, pieces: entry.pieces, probeLimit: probeLimit)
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
    let library: Library
    @ObservedObject var player: Playback
    let aid: Int
    let pieces: [Comment.Piece]
    let probeLimit: Int?

    private var duration: Double {
        guard player.ready, !player.video.live, player.aid == aid, player.window != nil else { return 0 }
        return player.clock.duration
    }
    var body: some View {
        StickerText(library: library, pieces: pieces, probeLimit: probeLimit, duration: duration)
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

// Preserve prepared text (including links and article styles) between frames.
// Only the image symbols change when an animated sticker advances.
enum InlineElement {
    case text(Text)
    case sticker(String, String, Bool)

    init(_ piece: Comment.Piece, duration: Double) {
        switch piece {
        case .text(let value): self = .text(Text(verbatim: value))
        case .link(let link):
            var value = AttributedString(link.label)
            value.link = link.url
            value.foregroundColor = .blue
            self = .text(Text(value))
        case let .timestamp(label, seconds):
            var value = AttributedString(label)
            if duration > 0, Double(seconds) <= duration {
                value.link = URL(string: "piliplus-time://seek/\(seconds)")
            }
            self = .text(Text(value))
        case let .sticker(name, url, large): self = .sticker(name, url, large)
        }
    }
}

@MainActor private final class StickerLine: ObservableObject {
    @Published private(set) var line = Text("")
    private let pending: Set<String>
    @Published private(set) var animated = false
    weak var host: NSView?
    private let pieces: [InlineElement]
    private var images = [String: CGImage]()
    private var failed = Set<String>()

    init(_ pieces: [InlineElement]) {
        self.pieces = pieces
        var pending = Set<String>()
        for case let .sticker(_, url, _) in pieces {
            if let asset = ImageStore.shared.cachedAsset(url, width: 96, use: .sticker) {
                images[url] = asset.poster
                if asset.animation != nil { pending.insert(url) }
            } else { pending.insert(url) }
        }
        self.pending = pending
        line = Self.compose(pieces, images, failed)
    }

    private static func compose(_ pieces: [InlineElement], _ images: [String: CGImage], _ failed: Set<String>) -> Text {
        pieces.reduce(Text("")) { result, piece in
            switch piece {
            case .text(let value): return Text("\(result)\(value)")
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

    func load() async {
        guard !pending.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for url in pending where !failed.contains(url) {
                group.addTask { @MainActor [self] in
                    do {
                        let asset = try await ImageStore.shared.loadAsset(url, width: 96, use: .sticker)
                        guard !Task.isCancelled else { return }
                        if images[url] !== asset.poster {
                            images[url] = asset.poster
                            line = Self.compose(pieces, images, failed)
                        }
                        guard let file = asset.animation else { return }
                        if !animated { animated = true }
                        await file.play(visible: { host?.canAnimateImage == true }) { frame in
                            images[url] = frame
                            line = Self.compose(pieces, images, failed)
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        failed.insert(url)
                        line = Self.compose(pieces, images, failed)
                    }
                }
            }
        }
    }
}

// Only animated stickers need a view to check clipping and window visibility.
private struct StickerVisibility: NSViewRepresentable {
    let model: StickerLine
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        model.host = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { model.host = view }
}

struct InlineStickerText: View {
    private let probeLimit: Int?
    @StateObject private var model: StickerLine
    init(_ elements: @autoclosure @escaping () -> [InlineElement], probeLimit: Int? = nil) {
        self.probeLimit = probeLimit
        _model = StateObject(wrappedValue: StickerLine(elements()))
    }
    var body: some View {
        model.line.probeParagraphBreak(probeLimit)
            .background { if model.animated { StickerVisibility(model: model).allowsHitTesting(false) } }
            .task { await model.load() }
    }
}

private struct StickerText: View {
    let library: Library
    @Environment(\.openURL) private var open
    let pieces: [Comment.Piece]
    let probeLimit: Int?
    var duration: Double = 0
    var body: some View {
        InlineStickerText(pieces.map { InlineElement($0, duration: duration) }, probeLimit: probeLimit)
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == "piliplus-time" { open(url); return .handled }
                for case .link(let link) in pieces where link.url == url {
                    link.follow(in: library)
                    return .handled
                }
                return .discarded
            })
    }
}
