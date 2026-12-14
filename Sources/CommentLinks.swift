import SwiftUI

// Dynamic rich nodes put size next to the URL. Reply emotes put it in meta.
struct InlineEmote {
    let url: String
    let large: Bool
    init?(_ item: Object) {
        guard let target = ["webp_url", "gif_url", "icon_url", "url"].lazy.compactMap({
            CatalogProduct.url(item.text($0))
        }).first else { return nil }
        url = target.absoluteString
        large = max(item.int("size"), item.object("meta").int("size")) >= 2
    }
}

extension Comment {
    // Rank exact API tokens before plain text detection. Match against the
    // original string once so substitutions never turn into new links.
    private static let references = try! NSRegularExpression(
        pattern: #"(?i)(?:(?:https?|bilibili)://|(?:www\.|m\.)?bilibili\.com/|b23\.tv/)[^\s<>"“”【】\[\]。，、！？；（）\p{Han}]+|#[^#\n]{1,100}#|(?<![a-z0-9_])(?:BV[a-z0-9]{10}|av[0-9]{1,16})(?![a-z0-9_])(?:\?[a-z0-9_&=.%+-]+)?|"#
            + SocialMention.pattern + "|[@＠]")
    private static let timestamp = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z_/.=&?])(?<![0-9][:：])(?:[0-9]{1,3}[:：][0-5][0-9]|[0-9]{1,3})[:：][0-5][0-9](?![0-9A-Za-z_]|[:：.][0-9])"#)

    static func mentionIDs(_ body: Object) -> [String: Int] {
        let map = body.object("at_name_to_mid")
        var ids = [String: Int]()
        for name in map.keys where !name.isEmpty && map.int(name) > 0 { ids[name] = map.int(name) }
        for member in body.items("members") {
            let name = member.text("uname").decodingHTMLEntities()
            let mid = member.int("mid")
            if !name.isEmpty && mid > 0 { ids[name] = mid }
        }
        return ids
    }

    static func pieces(_ message: String, body: Object, mentions: [String: Int]) -> [Piece] {
        let emotes = body.object("emote"), jumps = body.object("jump_url")
        let times = message.contains(":") || message.contains("：")
        let links = message.contains("@") || message.contains("＠") || message.contains("#")
            || message.contains("://") || message.contains("b23.tv/")
            || message.contains("bilibili.com/") || message.localizedCaseInsensitiveContains("bv")
            || message.localizedCaseInsensitiveContains("av")
        guard times || links || !emotes.isEmpty || !jumps.isEmpty else { return [] }

        var tokens = [(range: NSRange, piece: Piece)]()
        let text = message as NSString
        let all = NSRange(location: 0, length: text.length)
        func add(_ literal: String, _ piece: Piece) {
            guard !literal.isEmpty else { return }
            var remaining = all
            while remaining.length > 0 {
                let range = text.range(of: literal, options: .literal, range: remaining)
                guard range.location != NSNotFound else { break }
                tokens.append((range, piece))
                remaining = NSRange(location: NSMaxRange(range), length: text.length - NSMaxRange(range))
            }
        }
        for (name, data) in emotes {
            guard let entry = data as? Object, let emote = InlineEmote(entry) else { continue }
            add(name, .sticker(name: name, url: emote.url, large: emote.large))
        }
        for (word, data) in jumps {
            let key = word.decodingHTMLEntities()
            guard let jump = data as? Object else { continue }
            let isTopic = key.hasPrefix("#") && key.hasSuffix("#") && key.count > 2
            let target = isTopic ? Link.topic(key, body: body, jump: jump) : Link.reference(key, jump: jump)
            guard let link = target else { continue }
            add(key, .link(link))
        }
        if links {
            for match in references.matches(in: message, range: all) {
                var word = text.substring(with: match.range)
                while let last = word.last, ".,!?:;')".contains(last) { word.removeLast() }
                let link: Link?
                if word.first == "@" || word.first == "＠" {
                    let resolved = SocialMention.resolve(word, in: text, at: match.range.location, ids: mentions)
                    word = resolved.0
                    link = resolved.1.map { Link(label: word, url: $0) }
                } else {
                    link = word.first == "#" ? Link.topic(word, body: body) : Link.reference(word)
                }
                if let link {
                    tokens.append((NSRange(location: match.range.location, length: word.utf16.count), .link(link)))
                }
            }
        }
        if times {
            for match in timestamp.matches(in: message, range: all) {
                let label = text.substring(with: match.range)
                let seconds = label.split { $0 == ":" || $0 == "：" }.reduce(0) { $0 * 60 + Int($1)! }
                tokens.append((match.range, .timestamp(label, seconds)))
            }
        }
        guard !tokens.isEmpty else { return [] }
        tokens.sort { a, b in
            a.range.location == b.range.location ? a.range.length > b.range.length : a.range.location < b.range.location
        }
        var result = [Piece]()
        var start = 0
        for (range, piece) in tokens where range.location >= start {
            if range.location > start {
                result.append(.text(text.substring(with: NSRange(location: start, length: range.location - start))))
            }
            result.append(piece)
            start = NSMaxRange(range)
        }
        if start < text.length { result.append(.text(text.substring(from: start))) }
        return result
    }
}

extension Comment.Link {
    static func topic(_ label: String, body: Object, jump: Object = [:]) -> Self? {
        let name = String(label.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let topics = body.object("topics")
        let topic = topics[name] as? Object ?? body.items("topics").first {
            $0.text("topic_name") == name || $0.text("name") == name
        } ?? [:]
        let id = max(topic.int("id"), topic.int("topic_id"), topics.int(name))
        var rich = topic
        if let target = [jump.text("pc_url"), jump.text("jump_url")].first(where: { !$0.isEmpty }) {
            rich["jump_url"] = target
        }
        let run = PostLinks.tag(ArticleRun(value: label), topic: ["name": name, "id": id], rich: rich)
        guard let url = run.link else { return nil }
        return Self(label: run.value, url: url, topicID: run.postTopic?.id ?? "")
    }

    private static func target(_ raw: String) -> URL? {
        if raw.isEmpty { return nil }
        if raw.hasPrefix("b23.tv/") || raw.hasPrefix("bilibili.com/") || raw.hasPrefix("www.bilibili.com/")
            || raw.hasPrefix("m.bilibili.com/") {
            return CatalogProduct.url("https://" + raw)
        }
        if raw.hasPrefix("bilibili://video/"), let url = URL(string: raw),
           let item = PostLinks.videoURL(url.lastPathComponent) {
            var parts = URLComponents(url: item, resolvingAgainstBaseURL: false)
            parts?.percentEncodedQuery = url.query(percentEncoded: true)
            return parts?.url
        }
        if let web = ArticleRun.url(raw) { return web }
        let id = String(raw.prefix(while: { $0 != "?" }))
        guard id.lowercased().hasPrefix("av") || id.lowercased().hasPrefix("bv"),
              let url = PostLinks.videoURL(id) else { return nil }
        return URL(string: url.absoluteString + raw.dropFirst(id.count))
    }

    static func reference(_ token: String, jump: Object = [:]) -> Self? {
        let candidates = [jump.text("pc_url"), jump.text("jump_url"), jump.text("app_url_schema"), token]
        guard let url = candidates.lazy.compactMap({ target($0.decodingHTMLEntities()) }).first else { return nil }
        let title = jump.text("title").decodingHTMLEntities()
        let value = title.isEmpty ? (PostLinks.video(url) == nil ? token : url.absoluteString) : title
        let run = PostLinks.labeled(ArticleRun(value: value, link: url))
        return Self(label: run.value, url: url, needsTitle: run.needsVideoTitle)
    }

    var run: ArticleRun {
        let topic = topicID.map { SocialTarget(id: $0, name: String(label.dropFirst().dropLast())) }
        return ArticleRun(value: label, link: url, postTopic: topic, needsVideoTitle: needsTitle)
    }

    @MainActor func follow(in library: Library) {
        let open = OpenURLAction { target in
            if target.scheme == "bilibili" || target.host == "bilibili.com" || target.host?.hasSuffix(".bilibili.com") == true {
                if let action = SocialLink(target.absoluteString) { action.open(library); return .handled }
                if let route = CatalogKind.route(target.absoluteString) { library.show(route); return .handled }
                if target.scheme == "https" { library.show(.web(label, target)); return .handled }
            }
            return target.scheme == "https" ? .systemAction : .discarded
        }
        if !PostLineView.follow(url, on: ArticleLine(runs: [run]), library: library,
                                openTopic: { library.show(.topic($0)) }, open: open, resolve: ShortPostLink.expand) {
            open(url)
        }
    }
}

// Keep resolution local to one discussion. Prepare only mounted rows, and
// retain the original comment text for copying, filtering and notes.
@MainActor final class CommentDisplay: ObservableObject {
    private let titles = PostLinkTitles()
    private let api: BiliService
    @Published private var rendered = [Comment.Link: Comment.Link]()
    private var requests = [Comment.Link: Task<Void, Never>]()
    @Published private var dimensions = [String: CGSize]()

    init(api: BiliService = .shared) { self.api = api }
    deinit { for task in requests.values { task.cancel() } }

    func prepare(_ entry: Comment) {
        for case .link(let link) in entry.pieces {
            guard link.needsTitle || (link.url.host == "b23.tv" && PostLinks.video(link.url) == nil),
                  requests[link] == nil, rendered[link] == nil else { continue }
            requests[link] = Task { [weak self, titles, api] in
                do {
                    let run = try await titles.resolve(link.run, using: api)
                    guard !Task.isCancelled, let url = run.link else { return }
                    self?.rendered[link] = Comment.Link(label: run.value, url: url)
                } catch {
                    // The original link remains actionable if title lookup fails.
                    if !Task.isCancelled {
                        self?.rendered[link] = link
                        NSLog("Comment link preview failed (%ld)", (error as NSError).code)
                    }
                }
                self?.requests[link] = nil
            }
        }
    }

    func record(_ size: CGSize, source: String) {
        if dimensions[source] != size { dimensions[source] = size }
    }

    var hasUpdates: Bool { !rendered.isEmpty || !dimensions.isEmpty }

    func display(_ source: Comment) -> Comment {
        var entry = source
        if !rendered.isEmpty {
            for (i, piece) in source.pieces.enumerated() {
                if case .link(let link) = piece, let result = rendered[link] {
                    entry.pieces[i] = .link(result)
                }
            }
        }
        if source.pictures.count == 1, let picture = source.pictures.first, !picture.hasSize,
           let size = dimensions[picture.url] {
            entry.pictures[0].width = Int(size.width)
            entry.pictures[0].height = Int(size.height)
        }
        return entry
    }
}
