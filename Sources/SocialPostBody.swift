import SwiftUI

struct SocialPostAttachment {
    let title: String
    let subtitle: String
    let cover: String
    let url: String
    let action: SocialLink?
    let videoCard: PostVideo?
    init?(_ additional: Object) {
        let kind = ["ugc", "common", "match", "goods", "upower_lottery"].first { !additional.object($0).isEmpty }
        guard let kind else { return nil }
        let info = additional.object(kind)
        let match = info.object("match_info")
        let product = info.items("items").first ?? [:]
        title =
            [info.text("title"), match.text("title"), product.text("name"), info.text("head_text")].first {
                !$0.isEmpty
            } ?? "附加卡片"
        subtitle = [
            info.text("desc1"), info.text("desc2"), info.text("desc_second"), info.object("desc").text("text"),
            match.text("center_bottom"), product.text("price"),
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        cover = SocialMessageCard.image(info.text("cover")) ?? SocialMessageCard.image(product.text("cover")) ?? ""
        let destination = [info.text("jump_url"), product.text("jump_url")].first { !$0.isEmpty } ?? ""
        url = destination
        action = SocialLink(destination)
        if var video = URL(string: https(destination)).flatMap(PostLinks.video) {
            video.title = title
            video.cover = cover
            videoCard = PostVideo(video, info: info, subtitle: subtitle)
        } else if case .video(let id) = action {
            videoCard = PostVideo(Video(id: id, title: title, cover: cover), info: info, subtitle: subtitle)
        } else {
            videoCard = nil
        }
    }
}

enum SocialCardsForEdit {
    static let kinds = ["reserve", "vote", "ugc", "common", "match", "goods", "upower_lottery", "eva3_video", "eva3_vote"]

    // Only reuse an actual server-provided edit envelope. Display-only records
    // such as goods titles are never guessed into an editable business ID.
    static func extract(_ object: Object) -> Object {
        let raw = object.object("attach_card")
        if !raw.isEmpty { return raw }
        let common = object.object("common_card")
        if !common.isEmpty { return ["common_card": common] }
        return [:]
    }

    static func sources(_ link: Object) -> [Object] {
        let card = link.object("card")
        var result = [link, card]
        for key in kinds where card[key] is Object {
            let value = card.object(key)
            result += [value, value.object("info")]
        }
        return result
    }

    // Select an existing, complete server envelope. Never combine two
    // incomplete envelopes or derive a card type from its displayed title.
    static func contains(_ candidate: Object, fields: Object) -> Bool {
        let common = fields.object("common_card")
        if common.isEmpty { return NSDictionary(dictionary: candidate).isEqual(to: fields) }
        var copy = candidate
        var actual = candidate.object("common_card")
        guard !actual.isEmpty else { return false }
        for key in ["type", "biz_id"] {
            let id = common.text(key)
            if !id.isEmpty && id != "0" && actual.text(key) != id { return false }
            actual[key] = common[key]
        }
        copy["common_card"] = actual.filter { common[$0.key] != nil }
        return NSDictionary(dictionary: copy).isEqual(to: fields)
    }

    static func attachment(data: Object, opus: Object?, alternate: Object? = nil) throws -> Object {
        let content = data.object("modules").object("module_dynamic")
        let additional = content.object("additional")
        var candidates = [Object]()
        for detail in [data, alternate].compactMap({ $0 }) {
            let dynamic = detail.object("modules").object("module_dynamic")
            let major = dynamic.object("major")
            let extra = dynamic.object("additional")
            candidates += [detail, dynamic, extra, major, major.object("common"), major.object("upower_common")]
            for key in kinds where extra[key] is Object {
                candidates += [extra.object(key), extra.object(key).object("info")]
            }
        }
        if let item = opus?.object("item") {
            candidates.append(item)
            for module in item.items("modules") {
                candidates.append(module.object("module_dynamic"))
                for block in module.object("module_content").items("paragraphs") {
                    let link = block.object("link_card")
                    candidates += sources(link)
                }
            }
        }
        let cards = candidates.map(extract).filter { !$0.isEmpty }
        guard !cards.isEmpty else { return [:] }
        guard let result = cards.first(where: { candidate in cards.allSatisfy { contains(candidate, fields: $0) } }) else {
            throw ClientError("完整图文和摘要的附卡不一致，已停止编辑")
        }
        if let common = result["common_card"] as? Object,
            common.int("type") <= 0 || common.text("biz_id").isEmpty || common.text("biz_id") == "0"
        {
            throw ClientError("原卡片回写标识不完整")
        }
        if let rid = Int(additional.object("reserve").text("rid")), !result.isEmpty,
            result.object("common_card").int("biz_id") != rid || result.object("common_card").int("type") != 14
        {
            throw ClientError("预约卡片身份不一致")
        }
        return result
    }
}

extension SocialDraft {
    mutating func preserveLinkCard(_ link: Object) throws {
        let card = link.object("card")
        let vote = SocialEdit.vote(card)
        let missing = ClientError("网页编辑接口缺少原卡片的完整标识，已保留原文")
        if !vote.isEmpty {
            let id = vote.text("vote_id")
            guard (Int(id) ?? 0) > 0 else { throw missing }
            if let old = fragments.first(where: { $0.kind == 4 }) {
                guard old.target == id else { throw missing }
            } else {
                let label = vote.text("title").isEmpty ? vote.text("desc") : vote.text("title")
                if !text.isEmpty {
                    fragments.append(
                        try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_TEXT", "orig_text": text]))
                    text = ""
                }
                fragments.append(
                    try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_VOTE", "orig_text": label, "rid": id]))
            }
            return
        }
        guard let originalCard else { throw missing }
        for raw in SocialCardsForEdit.sources(link) {
            let attached = SocialCardsForEdit.extract(raw)
            if !attached.isEmpty && SocialCardsForEdit.contains(originalCard, fields: attached) { return }
        }
        let expected = originalCard.object("common_card").text("biz_id")
        guard !expected.isEmpty else { throw missing }
        for name in ["reserve", "common", "ugc", "eva3_video", "goods", "match", "upower_lottery"] {
            let info = card.object(name)
            if !info.isEmpty
                && [info.text("biz_id"), info.text("rid"), info.text("aid"), info.object("info").text("aid")].contains(
                    expected)
            {
                return
            }
        }
        throw missing
    }

    mutating func mergeBody(_ fullParts: [SocialFragment]) throws {
        let unavailable = ClientError("摘要和完整图文的内容不一致，未覆盖原文")
        var prefix = fragments
        var trailingVote: SocialFragment?
        if prefix.last?.kind == 4, !fullParts.contains(where: { $0.kind == 4 }) {
            trailingVote = prefix.removeLast()
        }
        let original = prefix.map(\.text).joined() + text
        let full = fullParts.map(\.text).joined()
        guard !full.isEmpty else {
            if !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw unavailable }
            return
        }
        var trimmed = original
        while trimmed.last == "…" || trimmed.last == "." { trimmed.removeLast() }
        // Matching offsets preserve repeated display names even if the full
        // endpoint omitted individual rich-text nodes in a plain word span.
        let plainPrefix = full.hasPrefix(trimmed)
        if !plainPrefix {
            let compact = trimmed.filter { !$0.isWhitespace }
            guard full.filter({ !$0.isWhitespace }).hasPrefix(compact) else { throw unavailable }
        }
        struct Token {
            let start: Int
            let end: Int
            var node: SocialFragment
        }
        func tokens(_ input: [SocialFragment]) -> [Token] {
            var offset = 0
            var result = [Token]()
            for node in input {
                let start = offset
                offset += node.text.utf16.count
                if !node.label.isEmpty { result.append(Token(start: start, end: offset, node: node)) }
            }
            return result
        }
        var merged = tokens(fullParts)
        let summary = tokens(prefix)
        for (order, old) in summary.enumerated() {
            let next: Int?
            if plainPrefix {
                next = merged.firstIndex { $0.start == old.start }
            } else {
                next = merged.indices.contains(order) ? order : nil
            }
            if let next {
                let current = merged[next].node
                guard old.node.text == current.text, old.node.kind == current.kind else { throw unavailable }
                if current.kind == 2 && old.node.target != current.target {
                    let choices = [old.node.target, current.target].filter { !$0.isEmpty }
                    merged[next].node.candidates = choices.count > 1 ? choices : []
                    merged[next].node.target = choices.count == 1 ? choices[0] : ""
                } else if old.node.target != current.target {
                    throw unavailable
                }
            } else {
                guard plainPrefix, old.end <= trimmed.utf16.count else { throw unavailable }
                merged.append(old)
            }
        }
        if merged.isEmpty && trailingVote == nil {
            text = full
            fragments = []
            return
        }
        fragments = []
        text = ""
        let source = full as NSString
        var previous = 0
        func plain(_ start: Int, _ end: Int) throws -> SocialFragment {
            try SocialFragment(node: [
                "type": "RICH_TEXT_NODE_TYPE_TEXT",
                "orig_text": source.substring(with: NSRange(location: start, length: end - start)),
            ])
        }
        for token in merged.sorted(by: { $0.start < $1.start }) {
            guard token.start >= previous, token.end <= source.length else { throw unavailable }
            if token.start > previous { fragments.append(try plain(previous, token.start)) }
            fragments.append(token.node)
            previous = token.end
        }
        if previous < source.length { fragments.append(try plain(previous, source.length)) }
        if let trailingVote { fragments.append(trailingVote) }
    }
}

struct PostReading {
    let dynamic: String
    var title = ""
    var body = [ArticlePart]()
    var originalStart: Int?
    var aspectRatios = [String: Double]()
    var pictureWidths = [String: Int]()

    // Resolve only a post's leading single picture. Later article paragraphs
    // stay lazy, and a grid already has fixed tile sizes.
    @MainActor mutating func sizeOpeningPicture() async throws {
        for part in body {
            if case .gallery = part { return }
            guard case .image(let url) = part else { continue }
            guard aspectRatios[url] == nil else { return }
            let store = ImageStore.shared
            let size: CGSize
            if let preview = store.galleryPreview(url) {
                size = preview.pixelSize
            } else {
                do {
                    size = try await store.loadAsset(url, width: 400, use: .album).pixelSize
                } catch {
                    try Task.checkCancellation()
                    // The article is still readable if the small preview is
                    // unavailable. CatalogPicture reports full image errors.
                    NSLog("动态预览图尺寸读取失败 (%ld)", (error as NSError).code)
                    return
                }
            }
            aspectRatios[url] = size.width / size.height
            return
        }
    }

    // A long post can interleave several albums and individual pictures.
    // Build their reading order on click, keeping repeated URLs distinct.
    @MainActor func openPhoto(in paragraph: Int, offset: Int) {
        var sources = [String]()
        var selected = 0
        for (i, part) in body.enumerated() {
            if i == paragraph { selected = sources.count + offset }
            switch part {
            case .image(let url): sources.append(url)
            case .gallery(let urls): sources += urls
            default: break
            }
        }
        PhotoGallery.open(sources, at: selected, widths: sources.map { pictureWidths[$0] ?? 0 })
    }
}

extension BiliService {
    // A repost has its own ID and commentary, but the original ID owns the full article.
    func socialArticle(_ post: Post, source: Object) async throws -> PostReading? {
        var segments = [post]
        if let original = Post(source.object("orig")), let repost = Post(source.filter { $0.key != "orig" }) {
            segments = [repost, original]
        }
        guard segments.contains(where: { $0.hasOpus || $0.articleID > 0 }) else { return nil }
        var reading = PostReading(dynamic: post.id)
        for (index, part) in segments.enumerated() {
            if index == 1 { reading.originalStart = reading.body.count }
            // Some full paragraphs omit dimensions already present in the summary.
            for (url, size) in zip(part.segment.pictures, part.segment.dimensions) where size.width > 1 {
                reading.pictureWidths[url] = Int(size.width)
                if size.height > 1 { reading.aspectRatios[url] = size.width / size.height }
            }
            guard part.hasOpus || part.articleID > 0 else {
                if let line = part.segment.captionLine { reading.body.append(.styled(line)) }
                else if !part.text.isEmpty { reading.body.append(.paragraph(part.text)) }
                if !part.pictures.isEmpty {
                    reading.body.append(.gallery(part.pictures))
                }
                continue
            }
            let article = try await fullArticle(part)
            if index == 0 { reading.title = article.title }
            else if !article.title.isEmpty { reading.body.append(.heading(article.title)) }
            reading.body += part.readingOrder(article.body)
            reading.aspectRatios.merge(article.aspectRatios) { _, new in new }
            reading.pictureWidths.merge(article.pictureWidths) { _, new in new }
        }
        return reading
    }

    private func fullArticle(_ post: Post) async throws -> CatalogArticle {
        let article: CatalogArticle
        if post.hasOpus {
            let data = try await catalogOpus(post.id)
            let fallback = data.object("fallback")
            if fallback.isEmpty {
                article = try CatalogArticle.opus(data)
                guard article.dynamic == post.id else { throw ClientError("图文身份不符") }
            } else {
                guard fallback.int("type") == 2, fallback.int("id") > 0 else { throw ClientError("当前图文无法展开") }
                article = try await catalogArticle(fallback.int("id"))
            }
        } else {
            article = try await catalogArticle(post.articleID)
        }
        guard article.mid == 0 || article.mid == post.mid else { throw ClientError("图文作者不符") }
        return article
    }
}

// Detail paragraphs are separate lazy rows. A long Opus does not create a
// single row containing every inline picture, gallery and clip simultaneously.
struct SocialReadingPart: View {
    @ObservedObject var library: Library
    let part: ArticlePart
    var aspectRatios: [String: Double] = [:]
    var pictureWidths: [String: Int] = [:]
    var openPhoto: ((Int) -> Void)?
    var openTopic: ((SocialTarget) -> Void)?
    @ViewBuilder var body: some View {
        switch part {
        case .image(let url):
            let preview = ImageStore.shared.galleryPreview(url)
            let picture = CatalogPicture(url: url, width: 1200, aspect: aspectRatios[url], use: .picture,
                                         preview: preview?.visibleFraction == 1 ? preview?.poster : nil)
            Group {
                if let ratio = aspectRatios[url] {
                    // Swapping in decoded pixels must not resize the surrounding text.
                    Color.clear.aspectRatio(ratio, contentMode: .fit).overlay { picture }
                } else {
                    picture.frame(maxWidth: .infinity)
                }
            }.contentShape(Rectangle()).pointerHighlight().onTapGesture { openPhoto?(0) }
        case .gallery(let urls):
            let dimensions = urls.map { url -> CGSize in
                guard let width = pictureWidths[url], let ratio = aspectRatios[url], ratio > 0 else { return .zero }
                return CGSize(width: Double(width), height: Double(width) / ratio)
            }
            TimelineAlbum(sources: urls, dimensions: dimensions, tile: 164) { index in
                if let openPhoto { openPhoto(index) }
                else { PhotoGallery.open(urls, at: index) }
            }
        case .styled(let line):
            if line.runs.contains(where: { $0.link != nil }) {
                PostLineView(library: library, line: line, openTopic: openTopic)
            } else {
                ArticleLineView(line: line, size: 15)
            }
        case .paragraph(let text): Text(text).textSelection(.enabled)
        case .heading(let heading): Text(heading).font(.headline)
        case .clip(let bv, let title):
            Button("▶ " + title) {
                library.open(Video(id: bv, title: title))
            }.buttonStyle(.plain).foregroundStyle(.blue)
        case .code(let source): Text(source).font(.body.monospaced()).textSelection(.enabled)
        case .reference(let card):
            if let video = PostVideo(reference: card) {
                PostVideoCard(library: library, card: video)
            } else {
                ArticleReferenceView(card: card)
            }
        case .divider: Divider()
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading) {
                    ForEach(rows.indices, id: \.self) { i in
                        GridRow { ForEach(rows[i].indices, id: \.self) { j in Text(rows[i][j]).padding(5) } }
                    }
                }
            }.background { VerticalScrollRelay() }
        }
    }
}

private extension PostVideo {
    init?(reference card: ArticleReference) {
        guard card.kind == .video, var video = card.destination.flatMap(PostLinks.video) else { return nil }
        video.title = card.title
        video.cover = card.image
        self.init(video, subtitle: card.caption)
    }
}

struct PostVideoCard: View {
    let library: Library
    let card: PostVideo
    private var video: Video { card.video }

    var body: some View {
        Button { library.open(video) } label: {
            HStack(spacing: 12) {
                Cover(url: video.cover, width: 320)
                    .frame(width: 130, height: 73)
                    .overlay {
                        Image(systemName: "play.fill").font(.callout).foregroundStyle(.white)
                            .padding(7).background(.black.opacity(0.5), in: Circle())
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if video.duration > 0 {
                            Text(clockText(Double(video.duration))).font(.caption.monospacedDigit())
                                .foregroundStyle(.white).padding(3)
                                .background(.black.opacity(0.65), in: .rect(cornerRadius: 4)).padding(4)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 8)).pointerHighlight()
                VStack(alignment: .leading, spacing: 7) {
                    Text(verbatim: video.title).font(.headline)
                    if card.plays != nil || card.danmaku != nil {
                        HStack(spacing: 12) {
                            if let plays = card.plays {
                                Label(plays, systemImage: "play.rectangle").accessibilityLabel("播放量 " + plays)
                            }
                            if let danmaku = card.danmaku {
                                Label(danmaku, systemImage: "text.bubble").accessibilityLabel("弹幕 " + danmaku)
                            }
                        }.font(.callout).labelStyle(CompactLabel()).foregroundStyle(.secondary)
                    } else if !card.subtitle.isEmpty {
                        Text(verbatim: card.subtitle).font(.callout).foregroundStyle(.secondary)
                    }
                }.multilineTextAlignment(.leading)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint("在新窗口播放视频")
        .help(card.badge.map { $0 + " · " + video.title } ?? video.title)
        .contextMenu {
            GridCardActions(video: video, library: library, bookmarked: library.bookmarked(video), inWatchLater: false)
        }
    }
}

extension View {
    func postCardBackground(_ style: some ShapeStyle, radius: CGFloat) -> some View {
        background { RoundedRectangle(cornerRadius: radius).fill(style).allowsHitTesting(false) }
    }
}

struct SocialAttachmentView: View {
    @ObservedObject var library: Library
    let card: SocialPostAttachment
    let postID: String?

    private var title: some View {
        VStack(alignment: .leading) {
            Text(card.title).font(.headline)
            if !card.subtitle.isEmpty { Text(card.subtitle).font(.caption).foregroundStyle(.secondary) }
        }.multilineTextAlignment(.leading).contentShape(Rectangle())
    }

    var body: some View {
        HStack {
            if !card.cover.isEmpty {
                Button {
                    if let action = card.action { action.open(library) }
                    else { PhotoGallery.open([card.cover], at: 0) }
                } label: {
                    Cover(url: card.cover, width: 220).frame(width: 110, height: 65)
                        .clipShape(.rect(cornerRadius: 7)).contentShape(Rectangle())
                }.hoverButtons(.plain).accessibilityLabel("查看" + card.title)
            }
            if let postID {
                Button { library.show(.dynamicDetail(postID)) } label: { title }
                    .buttonStyle(.plain).accessibilityHint("查看动态详情")
            } else if let action = card.action {
                Button { action.open(library) } label: { title }.buttonStyle(.plain)
            } else {
                title
            }
            Spacer()
            if let action = card.action {
                Button("查看") { action.open(library) }
            } else if !card.url.isEmpty {
                Button("复制卡片链接") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(card.url, forType: .string)
                    library.flash("已复制卡片链接")
                }
            }
        }.padding(10).postCardBackground(.quaternary, radius: 9)
    }
}
