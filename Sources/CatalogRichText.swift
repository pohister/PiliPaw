import SwiftUI

extension BiliService {
    func catalogOpus(_ id: String) async throws -> Object {
        guard let reference = UInt64(id), reference > 0 else { throw ClientError("图文编号无效") }
        let features =
            "onlyfansVote,onlyfansAssetsV2,onlyfansOpusCard,decorationCard,htmlNewStyle,ugcDelete,editable,opusPrivateVisible,opusTribeeApprovedThread,opusTribeeRejectThread,opusTribeeFeatured,opusTribeeModifyCategory,opusTribeeRemoveThread,opusTribeeCoin,tribeeEdit,avatarAutoTheme,avatarTypeOpus,sunflowerStyle,articleEnhance,cardsEnhance,eva3CardOpus,eva3CardVideo,eva3CardComment,eva3CardVote,eva3CardUser"
        return try await request(
            "/x/polymer/web-dynamic/v1/opus/detail",
            [
                "id": id, "timezone_offset": "-480", "features": features,
            ], signed: true, referer: "https://www.bilibili.com/opus/" + id
        ).object("data")
    }
}
struct ArticleRun: Equatable {
    var value: String
    var bold = false
    var italic = false
    var struck = false
    var underline = false
    var mono = false
    var scale = 1.0
    var tint: UInt32?
    var link: URL?
    var postTopic: SocialTarget?
    var needsVideoTitle = false
    var media: ArticleMedia?
    var plain: Bool {
        media == nil && !bold && !italic && !struck && !underline && !mono && scale == 1 && tint == nil && link == nil
    }
    static func url(_ source: String) -> URL? {
        if let native = URL(string: source), native.scheme == "bilibili", SocialLink.native(native) != nil {
            return native
        }
        return CatalogProduct.url(source)
    }
    static func emoji(_ node: Object) -> Self {
        let emoji = node.object("emoji")
        let name = [node.text("orig_text"), node.text("text"), emoji.text("text")].first { !$0.isEmpty }
        var run = Self(value: name?.decodingHTMLEntities() ?? "[表情]")
        if let emote = InlineEmote(emoji), BiliService.catalogImageURL(emote.url) != nil {
            run.media = .emoji(emote.url)
            run.scale = emote.large ? 2 : 1
        }
        return run
    }
    static func node(_ node: Object) -> Self? {
        let rich = node.object("rich")
        if rich.text("type") == "RICH_TEXT_NODE_TYPE_EMOJI" { return emoji(rich) }
        if rich.text("type") == "RICH_TEXT_NODE_TYPE_VIEW_PICTURE" {
            return Self(value: rich.text("text").isEmpty ? "查看图片" : rich.text("text"))
        }
        let word = node.object("word")
        let formula = node.object("formula").text("latex_content")
        guard
            let text = [word.text("words"), rich.text("text"), rich.text("orig_text"), formula].first(where: {
                !$0.isEmpty
            })
        else { return nil }
        let root = word.isEmpty ? rich : word
        let style = root.object("style")
        var run = Self(
            value: formula.isEmpty ? text.decodingHTMLEntities() : text,
            bold: style.int("bold") == 1, italic: style.int("italic") == 1,
            struck: style.int("strikethrough") == 1, underline: style.int("underline") == 1, mono: !formula.isEmpty)
        let level = root.text("font_level").isEmpty ? style.text("font_level") : root.text("font_level")
        if let size = Double(root.text("font_size")), size > 0 {
            run.scale = min(2, max(0.7, size / 16))
        } else if level == "small" {
            run.scale = 13.0 / 16
        } else if level == "xxLarge" {
            run.scale = 1.5
        }
        let color = root.text("color")
        if color.hasPrefix("#"), color.count == 7 { run.tint = UInt32(color.dropFirst(), radix: 16) }
        run.link = url(rich.text("jump_url"))
        if !formula.isEmpty { run.media = .formula(formula) }
        if rich.text("type") == "RICH_TEXT_NODE_TYPE_VOTE", rich.int("rid") > 0 {
            run.link = URL(string: "piliplus-vote://show/" + rich.text("rid"))
        }
        if rich.text("type") == "RICH_TEXT_NODE_TYPE_AT" {
            run.value = SocialMention.label(run.value)
            run.link = SocialMention.url(run.value, mid: SocialMention.id(rich))
        }
        return run
    }
    func display(size: Double, heading: Bool, dark: Bool) -> AttributedString {
        var line = AttributedString(value)
        let font = Font.system(
            size: (size + (heading ? 4 : 0)) * scale, weight: heading || bold ? .bold : .regular,
            design: mono ? .monospaced : .default)
        line.font = italic ? font.italic() : font
        if let tint {
            let r = Double((tint >> 16) & 255) / 255
            let g = Double((tint >> 8) & 255) / 255
            let b = Double(tint & 255) / 255
            let luminosity = r * 0.299 + g * 0.587 + b * 0.114
            if dark ? luminosity > 0.37 : luminosity < 0.74 {
                line.foregroundColor = Color(red: r, green: g, blue: b)
            }
        }
        if struck { line.strikethroughStyle = .single }
        if underline { line.underlineStyle = .single }
        if let link { line.link = link }
        return line
    }
}
struct ArticleLine: Equatable {
    var runs: [ArticleRun]
    var heading = false
    var quote = false
    var alignment = 0
    var depth = 0
    var prefix = ""
    var content: String { runs.map(\.value).joined() }
    var part: ArticlePart {
        if !quote && depth == 0 && prefix.isEmpty && alignment == 0 && runs.allSatisfy(\.plain) {
            return heading ? .heading(content) : .paragraph(content)
        }
        return .styled(self)
    }
}
struct ArticleLineView: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.size == rhs.size && lhs.line == rhs.line }
    @Environment(\.colorScheme) private var scheme
    let line: ArticleLine
    let size: Double
    private var rendered: AttributedString {
        var value = AttributedString()
        for run in line.runs { value.append(run.display(size: size, heading: line.heading, dark: scheme == .dark)) }
        return value
    }
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if line.quote { Rectangle().fill(Color.bili.opacity(0.5)).frame(width: 3) }
            if !line.prefix.isEmpty { Text(line.prefix).font(.system(size: size)).foregroundStyle(.secondary) }
            Group {
                if line.runs.contains(where: { $0.media != nil }) {
                    ArticleMediaLine(line: line, size: size, dark: scheme == .dark)
                } else {
                    Text(rendered)
                }
            }.lineSpacing(6)
                .multilineTextAlignment(line.alignment == 1 ? .center : line.alignment == 2 ? .trailing : .leading)
                .frame(
                    maxWidth: .infinity,
                    alignment: line.alignment == 1 ? .center : line.alignment == 2 ? .trailing : .leading)
        }.padding(line.quote ? 10 : 0)
            .background(.quaternary.opacity(line.quote ? 0.5 : 0), in: .rect(cornerRadius: 6))
            .padding(.leading, CGFloat(min(6, line.depth) * 14))
    }
}

extension CatalogArticle {
    static func opus(_ data: Object) throws -> Self {
        let item = data.object("item")
        let basic = item.object("basic")
        let modules = item.items("modules")
        func module(_ key: String) -> Object { modules.first { $0[key] is Object }?.object(key) ?? [:] }
        let owner = module("module_author")
        let author: Object = ["mid": owner.int("mid"), "name": owner.text("name"), "face": owner.text("face")]
        var content = module("module_content")
        let stats = module("module_stat")
        let restriction = module("module_blocked")
        let headings = module("module_title")
        if content.items("paragraphs").isEmpty && !restriction.isEmpty { throw ClientError("该图文在当前账号下不可读") }
        // Photo posts may keep the entire gallery above the text, outside the paragraphs.
        let album = module("module_top").object("display").object("album").items("pics")
        if !album.isEmpty {
            let paragraphs = content.items("paragraphs")
            let inline = Set(paragraphs.flatMap { $0.object("pic").items("pics").map { https($0.text("url")) } })
            let extra = album.filter { !inline.contains(https($0.text("url"))) }
            if !extra.isEmpty { content["paragraphs"] = [["pic": ["pics": extra]]] + paragraphs }
        }
        let values: Object = [
            "title": headings.text("text"), "author": author, "dyn_id_str": item.text("id_str"),
            "publish_time": owner.int("pub_ts"), "stats": ["reply": stats.object("comment").int("count")],
            "opus": ["content": content], "reply_type": basic.int("comment_type"),
            "reply_id": basic.int("comment_id_str"),
        ]
        var article = try Self(values)
        if !restriction.isEmpty { article.body.append(.paragraph("当前账号只能查看部分内容")) }
        return article
    }
    mutating func richParagraphs(_ rows: [Object], level: Int = 0, quote: Bool = false, prefix: String = "") {
        guard level <= 12 else { return }
        for (index, row) in rows.enumerated() {
            var inline = [Comment.Picture]()
            for field in ["text", "heading"] {
                let nodes = row.object(field).items("nodes")
                if !dynamic.isEmpty { inline += PostLinks.pictures(nodes.map { $0.object("rich") }) }
                let runs = nodes.flatMap { node -> [ArticleRun] in
                    guard let run = ArticleRun.node(node) else { return [] }
                    if dynamic.isEmpty { return [run] }
                    return PostLinks.runs(run, rich: node.object("rich"), dynamic: dynamic)
                }
                if !runs.isEmpty {
                    let align = row["align"] == nil ? row.object("format").int("align") : row.int("align")
                    body.append(
                        ArticleLine(
                            runs: runs, heading: field == "heading", quote: quote, alignment: align, depth: level,
                            prefix: index == 0 ? prefix : ""
                        ).part)
                }
            }
            var pictures = row.object("pic").items("pics").compactMap(Comment.Picture.init(inline:))
            for image in inline where !pictures.contains(where: { $0.url == image.url }) { pictures.append(image) }
            let images = pictures.map { pic -> String in
                let url = pic.url
                let w = pic.width
                let h = pic.height
                if w > 0 { pictureWidths[url] = w }
                if w > 0, h > 0 {
                    let ratio = Double(w) / Double(h)
                    if (0.04...32).contains(ratio) { aspectRatios[url] = ratio }
                }
                return url
            }
            if images.count > 1 {
                body.append(.gallery(images))
            } else if let first = images.first {
                body.append(.image(first))
            }
            if row["line"] is Object {
                if let url = BiliService.catalogImageURL(row.object("line").object("pic").text("url")) {
                    body.append(.image(url.absoluteString))
                } else {
                    body.append(.divider)
                }
            }
            let code = row.object("code").text("content")
            if !code.isEmpty { body.append(.code(code)) }
            let list = row.object("list")
            let children = list.items("children")
            let items = children.isEmpty ? list.items("items") : children
            for (i, item) in items.enumerated() {
                let rows = children.isEmpty ? [["text": item]] : item.items("children")
                richParagraphs(rows, level: level + 1, quote: quote, prefix: list.int("style") == 2 ? "\(i+1)." : "•")
            }
            if let block = row["blockquote"] as? Object {
                richParagraphs(block.items("children"), level: level + 1, quote: true)
            }
            let card = row.object("link_card").object("card")
            body += ArticleReference.cards(card).map(ArticlePart.reference)
        }
    }
}
