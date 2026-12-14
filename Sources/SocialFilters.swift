import SwiftUI

struct SocialFeedPreferences: View {
    @AppStorage("regex.banWordForDyn") private var useRegex=false
    @AppStorage("banWordForDyn") private var words = ""
    @AppStorage("antiGoodsDyn") private var hideGoods = false
    @AppStorage("showDynDispute") private var disputes = false
    @AppStorage("showDynInteraction") private var interactions = true
    @AppStorage("defaultDynamicType") private var defaultType = "all"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("默认动态分类", selection: $defaultType) {
                Text("全部").tag("all")
                Text("投稿").tag("video")
                Text("番剧").tag("pgc")
                Text("专栏").tag("article")
            }.id("dynamicFilters").pointerHighlight()
            Toggle("屏蔽带货动态和相关转发", isOn: $hideGoods)
            Toggle("显示动态警告和争议提示", isOn: $disputes)
            Toggle("显示动态互动内容", isOn: $interactions)
            Text("动态关键词过滤").font(.headline)
            TextEditor(text: $words).pointerHighlight().font(.body).padding(4).frame(minHeight: 66, maxHeight: 115)
                .background(.background, in: .rect(cornerRadius: 7))
            PatternControl(title:"动态",value:words,enabled:$useRegex)
            Text("普通模式每行一个关键词，匹配正文、标题和转发的原动态。").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct PostInteraction {
    let author: String
    let mid: Int
    let vip: Bool
    let text: String
    let mentionLine: ArticleLine?

    init?(_ item: Object) {
        let desc = item.object("desc")
        var body = desc.text("text")
        let nodes = desc.items("rich_text_nodes")
        // A featured comment's leading AT is its author. Mentions later
        // in the sentence and like notifications are not authors.
        if item.int("type") == 1, let first = nodes.first, first.text("type") == "RICH_TEXT_NODE_TYPE_AT" {
            let raw = first.text("orig_text").isEmpty ? first.text("text") : first.text("orig_text")
            author = raw.trimmingCharacters(in: CharacterSet(charactersIn: "：: ").union(.whitespacesAndNewlines))
            mid = SocialMention.id(first)
            vip = isActiveVIP(first)
            if body.isEmpty {
                body = nodes.dropFirst().map { $0.text("orig_text").isEmpty ? $0.text("text") : $0.text("orig_text") }.joined()
            } else if body.hasPrefix(author + "：") || body.hasPrefix(author + ":") {
                body = String(body.dropFirst(author.count + 1))
            }
        } else {
            author = ""
            mid = 0
            vip = false
            if body.isEmpty {
                body = nodes.map { $0.text("orig_text").isEmpty ? $0.text("text") : $0.text("orig_text") }.joined()
            }
        }
        text = body.decodingHTMLEntities().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        mentionLine = Self.mentions(in: text, nodes: nodes.dropFirst(author.isEmpty ? 0 : 1))
    }

    // Preserve the order of the actual AT nodes. Two identical display
    // names in one interaction can point at different accounts.
    private static func mentions(in text: String, nodes: ArraySlice<Object>) -> ArticleLine? {
        var rest = text[...]
        var runs = [ArticleRun]()
        func append(_ part: Substring) {
            guard !part.isEmpty else { return }
            let run = ArticleRun(value: String(part))
            if part.contains("@") || part.contains("＠") { runs += PostLinks.plain(run) }
            else { runs.append(run) }
        }
        for node in nodes where node.text("type") == "RICH_TEXT_NODE_TYPE_AT" {
            let raw = node.text("orig_text").isEmpty ? node.text("text") : node.text("orig_text")
            let name = raw.decodingHTMLEntities().trimmingCharacters(in: .whitespacesAndNewlines)
            let label = SocialMention.label(name)
            guard !name.isEmpty, let range = rest.range(of: label) ?? rest.range(of: name),
                  let url = SocialMention.url(label, mid: SocialMention.id(node)) else { continue }
            append(rest[..<range.lowerBound])
            runs.append(ArticleRun(value: String(rest[range]), link: url))
            rest = rest[range.upperBound...]
        }
        guard !runs.isEmpty || rest.contains("@") || rest.contains("＠") else { return nil }
        append(rest)
        return runs.contains(where: { $0.link != nil }) ? ArticleLine(runs: runs) : nil
    }
}

struct SocialPostMetadata {
    let goods: Bool
    let matchText: String
    let dispute: String
    let interactions: [PostInteraction]
    init(modules: Object, original: Object) {
        let sources = [modules, original]
        let content = sources.map { $0.object("module_dynamic") }
        goods = content.contains { $0.object("additional").text("type") == "ADDITIONAL_TYPE_GOODS" }
        matchText = content.flatMap { item -> [String] in
            let major = item.object("major")
            let opus = major.object("opus")
            let title = ["archive", "ugc_season", "pgc", "courses", "article", "upower_common", "blocked"]
                .map { major.object($0).text("title") }
            return title + [
                opus.text("title"), opus.object("summary").text("text"), item.object("desc").text("text"),
            ]
        }.filter { !$0.isEmpty }.joined(separator: "\n").decodingHTMLEntities()
        dispute = sources.map { $0.object("module_dispute") }.flatMap { [$0.text("title"), $0.text("desc")] }.filter {
            !$0.isEmpty
        }.joined(separator: " · ")
        interactions = modules.object("module_interaction").items("items").compactMap(PostInteraction.init)
    }
    func hidden(words: String, hideGoods: Bool) -> Bool {
        hideGoods && goods || socialFiltered(matchText, words: words)
    }
}
