import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

// Keep original paragraph objects in memory. Only explicitly changed text runs
// are exported. Imported data cannot define paths, images, recipients or links.
struct SocialLayoutDraft: Identifiable {
    struct Patch: Codable {
        let signature: Data
        let title: String?
        let changes: [Int: String]
    }
    let id: String
    let owner: Int
    let reason: String
    let route: DynamicOriginalRoute?
    let originalTitle: String
    let original: [Object]
    let article: [ArticlePart]
    let signature: Data
    let fields: [String]
    let ranges: [Range<Int>]
    var title: String
    var edits: [Int: String] = [:]
    var hasChanges: Bool { title != originalTitle || !edits.isEmpty }

    static func requiresLayout(_ paragraphs: [Object]) -> Bool {
        var pastText = false
        for row in paragraphs {
            if !row.object("pic").isEmpty || !row.object("link_card").isEmpty {
                pastText = true
            } else if let text = row["text"] as? Object {
                if pastText || row.int("align") != 0 || row.object("format").int("align") != 0 { return true }
                for node in text.items("nodes") {
                    let run = node["word"] as? Object ?? node.object("rich")
                    let style = run.object("style")
                    if ["bold", "italic", "underline", "strikethrough"].contains(where: { style.int($0) == 1 })
                        || !run.text("color").isEmpty || run.int("font_size") > 0
                        || ["small", "xxLarge"].contains(run.text("font_level"))
                        || ["small", "xxLarge"].contains(style.text("font_level"))
                        || !node.object("formula").isEmpty
                    {
                        return true
                    }
                }
            } else {
                return true
            }
        }
        return false
    }

    // Match only the text-bearing leaves of an Opus. Card titles, message
    // targets, image metadata and other unknown fields remain immutable.
    private static func mapText(_ value: Object, depth: Int = 0, _ edit: (String) -> String) -> Object {
        guard depth <= 24 else { return value }
        var output = value
        for (node, key) in [("word", "words"), ("code", "content"), ("formula", "latex_content")] {
            if var field = value[node] as? Object, let original = field[key] as? String {
                field[key] = edit(original)
                output[node] = field
            }
        }
        for field in ["text", "heading", "blockquote", "list", "table", "nodes", "items", "children", "rows", "cells"] {
            if let object = value[field] as? Object {
                output[field] = mapText(object, depth: depth + 1, edit)
            } else if let children = value[field] as? [Object] {
                output[field] = children.map { mapText($0, depth: depth + 1, edit) }
            }
        }
        return output
    }

    init(
        source: Object, post: Post, expanded: Object?, paragraphs: [Object], reason: String,
        column: CatalogArticle? = nil
    ) throws {
        id = post.id
        owner = post.mid
        self.reason = reason
        route = try DynamicOriginalRoute(
            post: post, source: source,
            columnID: DynamicOriginalRoute.columnID(post: post, source: source, expanded: expanded))
        let dynamic = source.object("modules").object("module_dynamic")
        let major = dynamic.object("major")
        let header = expanded?.object("item").items("modules").first { $0["module_title"] is Object }
        if let column {
            guard post.mid == column.mid, column.dynamic.isEmpty || post.id == column.dynamic else {
                throw ClientError("专栏和动态的作者或原文编号不符")
            }
        }
        article = column?.body ?? []
        originalTitle =
            column?.title ?? header?.object("module_title").text("text") ?? major.object("opus").text("title")
        title = originalTitle
        var blocks = paragraphs
        if !article.isEmpty {
            blocks = article.map { part in
                var words: [Object] = []
                _ = part.editingText { text in
                    words.append(["word": ["words": text]])
                    return text
                }
                return ["text": ["nodes": words], "kind": part.editKind]
            }
        }
        if blocks.isEmpty {
            let desc = dynamic.object("desc")
            var nodes: [Object] = desc.items("rich_text_nodes").map { item in
                if item.text("type") == "RICH_TEXT_NODE_TYPE_TEXT" {
                    return [
                        "word": ["words": item.text("orig_text").isEmpty ? item.text("text") : item.text("orig_text")]
                    ]
                }
                return ["rich": item]
            }
            if nodes.isEmpty && !desc.text("text").isEmpty { nodes = [["word": ["words": desc.text("text")]]] }
            if !nodes.isEmpty { blocks.append(["text": ["nodes": nodes]]) }
            let photos = major.object("draw").items("items").map { ["url": $0.text("src")] }
            if !photos.isEmpty { blocks.append(["pic": ["pics": photos]]) }
            if !major.isEmpty && photos.isEmpty { blocks.append(["link_card": ["card": major]]) }
        }
        if !dynamic.object("additional").isEmpty, dynamic.object("additional").text("type") != "ADDITIONAL_TYPE_NONE",
            !blocks.contains(where: { $0["link_card"] is Object })
        {
            blocks.append(["link_card": ["card": dynamic.object("additional")]])
        }
        // Include an independent final paragraph so a card-only post is useful
        // even when none of its original fields are safe to change.
        blocks.append(["text": ["nodes": [["word": ["words": ""]]]]])
        original = blocks
        var leaves: [String] = []
        var indexes: [Range<Int>] = []
        for row in blocks {
            let start = leaves.count
            _ = Self.mapText(row) { text in
                leaves.append(text)
                return text
            }
            indexes.append(start..<leaves.count)
        }
        fields = leaves
        ranges = indexes
        // Strip live card counters and button state from the text fingerprint.
        // An unrelated vote should not invalidate a saved text revision.
        let immutable: [Object] = blocks.map { row in
            var copy = row
            if let link = row["link_card"] as? Object {
                let card = link.object("card")
                copy["link_card"] = card.keys.sorted().map { key -> Object in
                    let item = card.object(key)
                    let info = item.object("info")
                    var record: Object = ["kind": key]
                    for name in ["title", "id", "rid", "aid", "bvid", "biz_id", "vote_id", "mid"] {
                        record[name] = item[name] ?? info[name]
                    }
                    return record
                }
            }
            return copy
        }
        let fingerprint: Object = [
            "owner": owner, "id": id, "private": post.isPrivate, "title": originalTitle,
            "source": post.originalID, "paragraphs": immutable,
        ]
        signature = Data(
            SHA256.hash(data: try JSONSerialization.data(withJSONObject: fingerprint, options: .sortedKeys)))
    }

    mutating func update(_ value: String, index: Int) { edits[index] = fields[index] == value ? nil : value }
    func row(_ index: Int) -> Object {
        var position = ranges[index].lowerBound
        return Self.mapText(original[index]) { text in
            defer { position += 1 }
            return edits[position] ?? text
        }
    }
    func articlePart(_ index: Int) -> ArticlePart? {
        guard article.indices.contains(index) else { return nil }
        var position = ranges[index].lowerBound
        return article[index].editingText { text in
            defer { position += 1 }
            return edits[position] ?? text
        }
    }
    func save() throws -> Data {
        let data = try JSONEncoder().encode(
            Patch(signature: signature, title: title == originalTitle ? nil : title, changes: edits))
        guard data.count <= 4 * 1024 * 1024 else { throw ClientError("修改稿超过 4 MB，请减少文字") }
        return data
    }
    mutating func restore(_ data: Data) throws {
        guard data.count <= 4 * 1024 * 1024 else { throw ClientError("修改稿超过 4 MB") }
        let patch = try JSONDecoder().decode(Patch.self, from: data)
        guard patch.signature == signature, patch.changes.keys.allSatisfy(fields.indices.contains) else {
            throw ClientError("修改稿与当前账号或原文版本不一致")
        }
        title = patch.title ?? originalTitle
        edits = patch.changes
    }
    func plainCopy() -> SocialDraft {
        var copy = SocialDraft()
        copy.title = title
        copy.isPrivate = true
        copy.text = ranges.map { range in
            range.map { edits[$0] ?? fields[$0] }.joined()
        }.filter { !$0.isEmpty }.joined(separator: "\n")
        return copy
    }
}

@MainActor final class SocialLayoutState: ObservableObject {
    @Published var draft: SocialLayoutDraft
    @Published var error: String?
    @Published var info: String?
    @Published var copy = false
    @Published var preview = false
    @Published var closing = false
    @Published var importing = false
    @Published var openingOriginal = false
    private var savedTitle: String
    private var savedEdits = [Int: String]()
    var unsaved: Bool { savedTitle != draft.title || savedEdits != draft.edits }
    init(_ draft: SocialLayoutDraft) {
        self.draft = draft
        savedTitle = draft.title
    }
    func rememberSave() {
        savedTitle = draft.title
        savedEdits = draft.edits
    }
}

struct SocialLayoutEditor: View {
    @ObservedObject var library: Library
    @StateObject private var model: SocialLayoutState
    let submitted: () -> Void
    let refreshed: () -> Void
    @Environment(\.closePanel) private var closePanel
    init(library: Library, draft: SocialLayoutDraft, refreshed: @escaping () -> Void, submitted: @escaping () -> Void) {
        self.library = library
        self.refreshed = refreshed
        self.submitted = submitted
        _model = StateObject(wrappedValue: SocialLayoutState(draft))
    }
    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "动态修改稿.json"
        panel.message = "将修改过的文字以明文保存在所选位置。再次编辑同一条原动态时可载入。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.draft.save().write(to: url, options: .atomic)
            model.rememberSave()
            model.info = "修改稿已保存"
            model.error = nil
        } catch { model.error = error.localizedDescription }
    }
    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 4 * 1024 * 1024 + 1) ?? Data()
            try model.draft.restore(data)
            model.rememberSave()
            model.info = "已载入修改稿"
            model.error = nil
        } catch { model.error = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(model.draft.route == nil ? "编辑本地副本" : "修订原文").font(.headline)
                Spacer()
                Toggle("预览", isOn: $model.preview).toggleStyle(.button).pointerHighlight()
                Button("载入修改稿") { if model.unsaved { model.importing = true } else { load() } }
                Button("保存修改稿", action: save).disabled(!model.draft.hasChanges)
                Button("关闭") { if model.unsaved { model.closing = true } else { closePanel() } }
            }
            Text(model.draft.reason).foregroundStyle(.secondary)
            Text("按原顺序修改文字，保留图片、样式与卡片。修改稿仅保存文字改动，需从同一条动态载入，不会覆盖原动态。")
                .font(.callout)
            if let error = model.error { Text(error).foregroundStyle(.red) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.preview {
                        Text(model.draft.title).font(.title2.bold())
                    } else {
                        TextField("标题", text: $model.draft.title).pointerHighlight()
                    }
                    ForEach(model.draft.original.indices, id: \.self) { i in
                        block(i)
                    }
                }.padding(5)
            }
            Divider()
            HStack {
                if let info = model.info { Text(info).foregroundStyle(.secondary) }
                Spacer()
                Button("复制正文") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.draft.plainCopy().text, forType: .string)
                    model.info = "已复制文字"
                }
                Button("用文字新建动态…") { model.copy = true }
                if model.draft.route != nil {
                    Button("站内编辑原文…") { model.openingOriginal = true }.hoverButtons(.borderedProminent)
                }
            }
            Text("新动态默认仅自己可见，不带原图、提及和卡片，发布前可继续编辑与确认。").font(.caption).foregroundStyle(.secondary)
        }.padding(18).frame(idealWidth: 620, idealHeight: 690)
            .panelCloseDisabled(model.unsaved) { model.closing = true }
            .onChange(of: library.account?.mid) { _, _ in closePanel() }
            .confirmationDialog("关闭后会丢失未保存的修改。", isPresented: $model.closing) {
                Button("放弃并关闭", role: .destructive) { closePanel() }
            }
            .confirmationDialog("载入文件会替换当前修改。", isPresented: $model.importing) {
                Button("选择文件") { load() }
            }
            .childWindow("站内编辑原文", isPresented: $model.openingOriginal) {
                if let route = model.draft.route, library.account?.mid == model.draft.owner {
                    DynamicRevisionView(library: library, draft: model.draft, route: route, refreshed: refreshed)
                }
            }
            .childWindow("动态编辑器", isPresented: $model.copy) {
                if library.account?.mid == model.draft.owner {
                    RichPostEditor(library: library, original: nil, topic: nil, startingDraft: model.draft.plainCopy())
                    {
                        submitted()
                    }
                }
            }
    }
    private func block(_ index: Int) -> some View {
        let row = model.draft.row(index)
        let isAddition = index == model.draft.original.count - 1
        return VStack(alignment: .leading, spacing: 6) {
            if !isAddition || model.draft.edits[model.draft.ranges[index].lowerBound] != nil {
                if let part = model.draft.articlePart(index) {
                    SocialReadingPart(library: library, part: part).allowsHitTesting(false)
                } else {
                    SocialLayoutPreview(library: library, row: row).allowsHitTesting(false)
                }
            }
            if !model.preview {
                ForEach(model.draft.ranges[index], id: \.self) { field in
                    HStack(alignment: .top) {
                        TextField(
                            isAddition ? "追加内容" : "文字",
                            text: Binding(
                                get: { model.draft.edits[field] ?? model.draft.fields[field] },
                                set: {
                                    model.draft.update($0, index: field)
                                    model.info = nil
                                }), axis: .vertical
                        ).pointerHighlight()
                        .lineLimit(1...15)
                        if model.draft.edits[field] != nil {
                            Button("还原") {
                                model.draft.edits[field] = nil
                                model.info = nil
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct SocialLayoutPreview: View {
    let library: Library
    let row: Object
    var body: some View {
        let parts = (try? CatalogArticle(["opus": ["content": ["paragraphs": [row]]]]))?.body ?? []
        if parts.isEmpty {
            let card = row.object("link_card").object("card")
            let label = card.values.compactMap { ($0 as? Object)?.text("title") }.first { !$0.isEmpty }
            Label(label ?? "保留此段原始格式", systemImage: "lock").foregroundStyle(.secondary)
        } else {
            ForEach(parts.indices, id: \.self) { index in
                SocialReadingPart(library: library, part: parts[index])
            }
        }
    }
}

extension ArticlePart {
    fileprivate var editKind: String {
        switch self {
        case .styled(let line): return "styled-" + String(line.heading) + "-" + String(line.depth)
        case .paragraph: return "paragraph"
        case .heading: return "heading"
        case .code: return "code"
        case .table(let rows): return "table-" + rows.map { String($0.count) }.joined(separator: ",")
        case .image(let url): return "image-" + url
        case .gallery(let urls): return "gallery-" + urls.joined(separator: "\n")
        case .reference(let card): return "card-" + (card.destination?.absoluteString ?? card.title)
        case .clip(let id, _): return "video-" + id
        case .divider: return "divider"
        }
    }
    fileprivate func editingText(_ transform: (String) -> String) -> ArticlePart {
        switch self {
        case .styled(let line):
            let runs = line.runs.map { run -> ArticleRun in
                guard run.media == nil && run.link == nil,
                    !run.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { return run }
                var word = run
                word.value = transform(run.value)
                return word
            }
            return .styled(
                ArticleLine(
                    runs: runs, heading: line.heading, quote: line.quote,
                    alignment: line.alignment, depth: line.depth, prefix: line.prefix))
        case .paragraph(let value): return .paragraph(transform(value))
        case .heading(let value): return .heading(transform(value))
        case .code(let value): return .code(transform(value))
        case .table(let rows): return .table(rows.map { $0.map(transform) })
        case .image, .gallery, .reference, .clip, .divider: return self
        }
    }
}
