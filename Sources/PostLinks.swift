import SwiftUI

extension ArticleLine {
    var hasEmoji: Bool { runs.contains { if case .emoji = $0.media { return true }; return false } }
    var needsTitleLookup: Bool { runs.contains { $0.needsVideoTitle || $0.link?.host == "b23.tv" } }

    // Use the reply renderer for both feed implementations. Keep the small
    // gap between consecutive links so they remain separate click targets.
    var inlinePieces: [Comment.Piece] {
        var pieces = [Comment.Piece]()
        var linked = false
        for run in runs {
            if linked && run.link != nil { pieces.append(.text("\u{2002}")) }
            linked = run.link != nil
            if case .emoji(let url) = run.media {
                pieces.append(.sticker(name: run.value, url: url, large: run.scale >= 2))
            } else if let url = run.link {
                pieces.append(.link(.init(label: run.value, url: url, topicID: run.postTopic?.id,
                                          needsTitle: run.needsVideoTitle)))
            } else {
                pieces.append(.text(run.value))
            }
        }
        return pieces
    }
}

// Keep original text for searching, editing and copying. A link in a repost
// belongs to the segment that supplied it, especially for lottery business_id.
enum PostLinks {
    static func pictures(_ nodes: [Object]) -> [Comment.Picture] {
        nodes.filter { $0.text("type") == "RICH_TEXT_NODE_TYPE_VIEW_PICTURE" }
            .flatMap { $0.items("pics").compactMap(Comment.Picture.init(inline:)) }
    }

    static func caption(_ content: Object, dynamic: String) -> [ArticleRun] {
        let major = content.object("major")
        let opus = major.object("opus")
        let topic = content.object("topic")
        func captionRun(_ text: String) -> ArticleRun {
            ArticleRun(value: text.decodingHTMLEntities())
        }
        let sections = [
            summary(content.object("desc"), dynamic: dynamic, topic: topic),
            plain(captionRun(opus.text("title")), topic: topic),
            summary(opus.object("summary"), dynamic: dynamic, topic: topic),
            plain(captionRun(major.object("article").text("title"))),
            plain(captionRun(major.object("none").text("tips"))),
        ]
        return Array(sections.filter { !$0.isEmpty }.joined(separator: [ArticleRun(value: "\n")]))
    }

    // A featured reply or sparse summary can supply only the rich tokens.
    // Preserve gaps in the original string, matching duplicate labels in order.
    static func tokens(_ nodes: ArraySlice<Object>, in source: String, body: Object,
                       dynamic: String, topic: Object = [:]) -> (runs: [ArticleRun], complete: Bool) {
        var complete = true
        var rest = source[...]
        var runs = [ArticleRun]()
        func append(_ part: Substring) {
            if !part.isEmpty { runs += plain(ArticleRun(value: String(part)), topic: topic, body: body) }
        }
        for node in nodes where node.text("type") != "RICH_TEXT_NODE_TYPE_TEXT" {
            var names = [node.text("orig_text"), node.text("text"), node.object("emoji").text("text")]
                .map { $0.decodingHTMLEntities().trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if node.text("type") == "RICH_TEXT_NODE_TYPE_AT", let name = names.first {
                names.insert(SocialMention.label(name), at: 0)
            }
            guard let range = names.lazy.compactMap({ rest.range(of: $0) }).first else {
                complete = false
                continue
            }
            append(rest[..<range.lowerBound])
            if node.text("type") == "RICH_TEXT_NODE_TYPE_EMOJI" {
                runs.append(.emoji(node))
            } else {
                let label = node.text("text").isEmpty ? String(rest[range]) : node.text("text").decodingHTMLEntities()
                runs += PostLinks.runs(ArticleRun(value: label), rich: node, dynamic: dynamic, topic: topic)
            }
            rest = rest[range.upperBound...]
        }
        append(rest)
        return (runs, complete)
    }

    static func summary(_ block: Object, dynamic: String, topic: Object = [:]) -> [ArticleRun] {
        let nodes = block.items("rich_text_nodes")
        if nodes.isEmpty {
            return plain(ArticleRun(value: block.text("text").decodingHTMLEntities()), topic: topic, body: block)
        }
        if !block.text("text").isEmpty && !nodes.contains(where: { $0.text("type") == "RICH_TEXT_NODE_TYPE_TEXT" }) {
            let text = block.text("text").decodingHTMLEntities()
            let parts = tokens(nodes[...], in: text, body: block, dynamic: dynamic, topic: topic)
            if parts.complete { return parts.runs }
        }
        return nodes.flatMap { node -> [ArticleRun] in
            if node.text("type") == "RICH_TEXT_NODE_TYPE_EMOJI" { return [.emoji(node)] }
            let text = node.text("text").isEmpty ? node.text("orig_text") : node.text("text")
            let item = ArticleRun(value: text.decodingHTMLEntities())
            if node.text("type") == "RICH_TEXT_NODE_TYPE_TEXT" { return plain(item, topic: topic, body: block) }
            return runs(item, rich: node, dynamic: dynamic, topic: topic)
        }
    }

    static func runs(_ input: ArticleRun, rich: Object, dynamic: String, topic: Object = [:]) -> [ArticleRun] {
        let type = rich.text("type")
        if type == "RICH_TEXT_NODE_TYPE_TEXT" || rich.isEmpty {
            return plain(input, topic: topic)
        }
        var run = input
        let jump = rich.text("jump_url")
        switch type {
        case "RICH_TEXT_NODE_TYPE_AT":
            run.value = SocialMention.label(run.value)
            run.link = SocialMention.url(run.value, mid: SocialMention.id(rich))
        case "RICH_TEXT_NODE_TYPE_TOPIC":
            return [tag(run, topic: topic, rich: rich)]
        case "RICH_TEXT_NODE_TYPE_VIEW_PICTURE":
            if !pictures([rich]).isEmpty { return [] }
            if let id = UInt64(rich.text("rid")), id > 0 {
                run.link = URL(string: "piliplus-photos://show/\(id)")
            } else { run.link = ArticleRun.url(jump) }
            if run.value.isEmpty { run.value = "查看图片" }
        case "RICH_TEXT_NODE_TYPE_OGV_SEASON":
            run.link = ArticleRun.url(jump)
            if run.link == nil, let id = UInt64(rich.text("rid")), id > 0 {
                run.link = URL(string: "https://www.bilibili.com/bangumi/play/ss\(id)")
            }
            if run.value.isEmpty { run.value = "查看视频" }
        case "RICH_TEXT_NODE_TYPE_VOTE":
            if rich.int("rid") > 0 { run.link = URL(string: "piliplus-vote://show/" + rich.text("rid")) }
            if run.value.isEmpty { run.value = "投票" }
        case "RICH_TEXT_NODE_TYPE_LOTTERY":
            if UInt64(dynamic) != nil {
                run.link = URL(string: "https://www.bilibili.com/h5/lottery/result?business_id=" + dynamic)
            }
            if run.value.isEmpty { run.value = "互动抽奖" }
        case "RICH_TEXT_NODE_TYPE_BV", "RICH_TEXT_NODE_TYPE_AV":
            let id = rich.text("rid")
            run.link = ArticleRun.url(jump) ?? videoURL(id)
            if run.value.isEmpty { run.value = id }
        case "RICH_TEXT_NODE_TYPE_WEB", "RICH_TEXT_NODE_TYPE_GOODS", "RICH_TEXT_NODE_TYPE_SEARCH":
            run.link = ArticleRun.url(jump)
            if type == "RICH_TEXT_NODE_TYPE_SEARCH", run.link == nil, !run.value.isEmpty {
                var search = URLComponents(string: "https://search.bilibili.com/all")
                search?.queryItems = [.init(name: "keyword", value: run.value)]
                run.link = search?.url
            }
            if run.value.isEmpty { run.value = jump }
        default:
            if run.link == nil { run.link = ArticleRun.url(jump) }
        }
        guard !run.value.isEmpty else { return [] }
        return [labeled(run)]
    }

    // A plain dynamic and a reply use the same parser. Preserve the surrounding
    // article typography while applying each token's destination and label.
    static func plain(_ run: ArticleRun, topic: Object = [:], body: Object = [:]) -> [ArticleRun] {
        guard !run.value.isEmpty else { return [] }
        guard run.link == nil, run.media == nil, !run.mono else { return [run] }
        let pieces = Comment.pieces(run.value, body: body, mentions: Comment.mentionIDs(body))
        guard !pieces.isEmpty else { return [run] }
        return pieces.map { piece in
            var part = run
            switch piece {
            case .text(let value), .timestamp(let value, _):
                part.value = value
            case .link(let link):
                part.value = link.label
                if link.topicID == "", !topic.isEmpty { return tag(part, topic: topic, rich: [:]) }
                part.link = link.url
                part.postTopic = link.run.postTopic
                part.needsVideoTitle = link.needsTitle
            case .sticker(let name, let url, let large):
                part.value = name
                part.media = .emoji(url)
                part.scale = large ? 2 : 1
            }
            return part
        }
    }

    static func tag(_ raw: ArticleRun, topic: Object, rich: Object) -> ArticleRun {
        var run = raw
        let name = run.value.trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespaces))
        guard !name.isEmpty else { return run }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "search.bilibili.com"
        url.path = "/all"
        url.queryItems = [URLQueryItem(name: "keyword", value: name)]
        let target = CatalogProduct.url(rich.text("jump_url"))
        let query = target.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
        let id = query?.first { $0.name == "topic_id" }?.value.flatMap(Int.init)
        let number = [id ?? 0, rich.int("rid"), topic.text("name") == name ? topic.int("id") : 0].first { $0 > 0 }
        run.postTopic = SocialTarget(id: number.map(String.init) ?? "", name: name)
        run.value = "#" + name + "#"
        run.link = target ?? url.url
        return run
    }

    static func videoURL(_ id: String) -> URL? {
        if id.count == 12, let code = Video.identifier(in: id) {
            return URL(string: "https://www.bilibili.com/video/" + code)
        }
        if let aid = Int(id.lowercased().hasPrefix("av") ? String(id.dropFirst(2)) : id),
           case .video(let code) = SocialLink.archive(aid) {
            return URL(string: "https://www.bilibili.com/video/" + code)
        }
        return nil
    }

    private static func link(in input: String) -> URL? {
        guard let range = input.range(of: #"(?i)(?:https?://|bilibili://|b23\.tv/)[a-z0-9._~:/?=&%+#-]+"#, options: .regularExpression)
        else { return nil }
        let raw = String(input[range])
        return URL(string: raw.lowercased().hasPrefix("b23.tv/") ? "https://" + raw : raw)
    }
    static func shortLink(_ input: String) -> URL? {
        guard let url = link(in: input), url.scheme == "https", url.host?.lowercased() == "b23.tv",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }
    static func playable(_ input: String) -> Video? {
        if let url = link(in: input) {
            if let direct = video(url) { return direct }
            if url.scheme == "http", var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                components.scheme = "https"
                return components.url.flatMap(video)
            }
            return nil
        }
        let split = input.split(separator: "?", maxSplits: 1)
        guard let first = split.first else { return nil }
        let raw = String(first)
        let suffix = split.count == 2 ? "?" + split[1] : ""
        if let bv = Video.identifier(in: raw), let url = URL(string: "https://www.bilibili.com/video/" + bv + suffix) {
            return video(url)
        }
        if raw.lowercased().hasPrefix("av"), let ref = videoURL(raw) {
            return URL(string: ref.absoluteString + suffix).flatMap(video)
        }
        if let pgc = Video.pgc(raw), let ref = pgc.link {
            return URL(string: ref.absoluteString + suffix).flatMap(video)
        }
        return nil
    }

    static func video(_ url: URL) -> Video? {
        guard let host = url.host?.lowercased() else { return nil }
        let item: Video?
        if url.scheme == "bilibili", case .video(let code) = SocialLink.native(url) {
            item = Video(id: code, title: code)
        } else if let pgc = Video.pgc(url.absoluteString) {
            item = pgc
        } else {
            guard url.scheme == "https",
                  host == "bilibili.com" || host.hasSuffix(".bilibili.com") || host == "b23.tv" else { return nil }
            if host == "live.bilibili.com", let room = Int(url.lastPathComponent), room > 0 {
                item = Video(id: "live:" + String(room), title: "直播间")
            } else {
                let components = url.pathComponents
                guard let raw = components.firstIndex(of: "video").flatMap({ components.dropFirst($0 + 1).first })
                        ?? (host == "b23.tv" ? components.last : nil),
                      let target = videoURL(raw) else { return nil }
                item = Video(id: target.lastPathComponent, title: target.lastPathComponent)
            }
        }
        guard var video = item else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        if let p = query?.first(where: { $0.name == "p" })?.value.flatMap(Int.init), p > 0 { video.partIndex = p }
        if let t = query?.first(where: { $0.name == "t" })?.value.flatMap(Double.init),
           t.isFinite, t >= 0, t < Double(Int.max) {
            video.resume = t
            video.explicitStart = true
        }
        return video
    }

    static func labeled(_ input: ArticleRun) -> ArticleRun {
        guard let target = input.link, let item = video(target) else { return input }
        var run = input
        let caption = run.value
        let hasTitle = !caption.isEmpty && caption != item.id && !caption.contains("://")
            && !caption.hasPrefix("b23.tv/") && !caption.hasPrefix("www.bilibili.com/")
            && videoURL(caption) == nil && !["网页链接", "视频链接", "查看视频"].contains(caption)
        run.value = "▶ " + (hasTitle ? caption : item.title)
        run.needsVideoTitle = !hasTitle && !item.live
        return run
    }
}

// Resolve only bare links without a title. A normal BV rich node already
// provides the title and must not generate a detail request for every row.
final class ShortPostLink: NSObject, URLSessionTaskDelegate {
    static let shared = ShortPostLink()
    private static let session = URLSession(configuration: .ephemeral, delegate: shared, delegateQueue: nil)
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    static func expand(_ url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"), let destination = CatalogProduct.url(location)
        else { throw ClientError("短链接暂时无法解析") }
        return destination
    }
}

@MainActor final class PostLinkTitles: ObservableObject {
    @Published private var enriched: (source: ArticleLine, line: ArticleLine)?
    func rendering(_ source: ArticleLine) -> ArticleLine {
        guard let enriched, enriched.source == source else { return source }
        return enriched.line
    }
    @Published var error: String?
    private var shortLinks = [URL: Task<URL, Error>]()
    func destination(_ url: URL) async throws -> URL {
        if let request = shortLinks[url] { return try await request.value }
        let request = Task { try await ShortPostLink.expand(url) }
        shortLinks[url] = request
        return try await request.value
    }
    func resolve(_ input: ArticleRun, using api: BiliService) async throws -> ArticleRun {
        var run = input
        if let url = run.link, url.host == "b23.tv", PostLinks.video(url) == nil {
            run.link = try await destination(url)
            try Task.checkCancellation()
            run = PostLinks.labeled(run)
        }
        if run.needsVideoTitle, let url = run.link, let video = PostLinks.video(url) {
            let detail = try await video.season ? api.seriesDetail(video) : api.detail(video.id)
            run.value = "▶ " + detail.video.title
            run.needsVideoTitle = false
        }
        return run
    }

    func resolve(_ source: ArticleLine) async {
        if enriched?.source == source, error == nil { return }
        if error != nil { error = nil }
        var result = source
        for i in source.runs.indices {
            let run = source.runs[i]
            guard run.link != nil else { continue }
            do {
                result.runs[i] = try await resolve(run, using: .shared)
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
        if !Task.isCancelled, result != source { enriched = (source, result) }
    }
}

struct PostLineView: View {
    let library: Library
    let line: ArticleLine
    let openTopic: ((SocialTarget) -> Void)?
    var detail: String?
    var prepared: AttributedString?
    @Environment(\.openURL) private var open
    @StateObject private var titles = PostLinkTitles()

    var body: some View {
        if let prepared {
            content(line, caption: prepared)
        } else {
            content(titles.rendering(line))
                .task(id: line) { await titles.resolve(line) }
                .help(titles.error ?? "")
        }
    }

    private func content(_ rendered: ArticleLine, caption: AttributedString? = nil) -> some View {
        Group {
            if let detail {
                Button { library.show(.dynamicDetail(detail)) } label: {
                    if rendered.hasEmoji {
                        let pieces = rendered.inlinePieces
                        InlineStickerText(pieces.map { InlineElement($0, duration: 0) })
                            .id(pieces).accessibilityLabel(rendered.content).multilineTextAlignment(.leading)
                    } else {
                        Text(caption ?? Self.caption(rendered)).multilineTextAlignment(.leading)
                    }
                }.buttonStyle(ReplyTextStyle()).accessibilityHint("查看动态详情")
            } else {
                ArticleLineView(line: rendered, size: 15)
            }
        }
        .tint(.blue)
        .environment(\.openURL, OpenURLAction { url in
            Self.follow(url, on: rendered, library: library, openTopic: openTopic, open: open, resolve: titles.destination)
                ? .handled : .systemAction
        })
    }

    static func follow(_ url: URL, on rendered: ArticleLine, library: Library,
                       openTopic: ((SocialTarget) -> Void)?, open: OpenURLAction,
                       resolve: ((URL) async throws -> URL)? = nil) -> Bool {
        let run = rendered.runs.first { $0.link == url }
        if url.scheme == "piliplus-photos" {
            library.openPostPhotos(url)
        } else if let topic = run?.postTopic, let openTopic {
            if topic.id.isEmpty {
                Task {
                    do {
                        let items = try await BiliService.shared.socialTopics(keyword: topic.name).items("topic_items")
                        if let match = items.first(where: { $0.text("name") == topic.name && $0.int("id") > 0 }) {
                            openTopic(SocialTarget(id: match.text("id"), name: topic.name))
                        } else {
                            library.show(.web(topic.name, url))
                        }
                    } catch {
                        library.flash(error.localizedDescription)
                        library.show(.web(topic.name, url))
                    }
                }
            } else { openTopic(topic) }
        } else if url.host == "space.bilibili.com", let mid = Int(url.lastPathComponent), mid > 0 {
            library.show(.author(mid))
        } else if url.host == "search.bilibili.com", url.path == "/upuser",
                  let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "keyword" })?.value, !name.isEmpty {
            library.show(.userSearch(name))
        } else if var video = PostLinks.video(url) {
            if let label = run?.value, label.hasPrefix("▶ ") { video.title = String(label.dropFirst(2)) }
            library.open(video)
        } else if url.host == "b23.tv", let resolve {
            // A click before the preview finishes joins the same lookup.
            Task {
                do {
                    let target = try await resolve(url)
                    if let video = PostLinks.video(target) { library.open(video) }
                    else { open(target) }
                } catch {
                    library.flash(error.localizedDescription)
                    NSWorkspace.shared.open(url)
                }
            }
        } else if url.host == "www.bilibili.com", url.path == "/h5/lottery/result" {
            library.show(.web("互动抽奖", url))
        } else if url.scheme == "https", let host = url.host, host != "bilibili.com",
                  !host.hasSuffix(".bilibili.com") {
            return false
        } else {
            open(url)
        }
        return true
    }

    static func caption(_ line: ArticleLine) -> AttributedString {
        var result = AttributedString()
        var previousLink = false
        for run in line.runs {
            if previousLink && run.link != nil { result.append(AttributedString("\u{2002}")) }
            previousLink = run.link != nil
            var item = AttributedString(run.value)
            if let link = run.link {
                item.link = link
                item.foregroundColor = .blue
            }
            result.append(item)
        }
        return result
    }
}
