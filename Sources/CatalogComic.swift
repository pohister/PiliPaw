import SwiftUI

struct ComicEpisode: Identifiable {
    let id: Int
    let ordinal: Double?
    let label: String
    let available: Bool
    let caption: String
    func official(_ book: Int) -> URL { URL(string: "https://manga.bilibili.com/mc\(book)/\(id)")! }
    init?(_ row: Object) {
        guard row.int("id") > 0 else { return nil }
        id = row.int("id")
        ordinal = Double(row.text("ord"))
        let number = row.text("short_title")
        let name = [number, row.text("title") == number ? "" : row.text("title")].filter { !$0.isEmpty }.joined(
            separator: " · ")
        label = name.isEmpty ? "第 \(row.text("ord")) 话" : name
        caption = [
            String(row.text("pub_time").prefix(10)), row.int("image_count") > 0 ? row.text("image_count") + " 页" : "",
            row.text("unlock_text"),
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        available = row["is_locked"] as? Bool == false && row.int("is_encrypted") == 0 && row.int("is_drm") == 0
    }
}
struct ComicCatalog {
    let title: String
    let summary: String
    let cover: String
    let byline: String
    let chapters: [ComicEpisode]
    let details: String
    static func parse(_ bytes: Data, expected: Int) throws -> ComicCatalog {
        // The official mobile site embeds the same visible catalogue as JSON.
        // Parse its data script only, without running scripts or reading cookies.
        let marker = Data(#"<script id="vike_pageContext" type="application/json">"#.utf8)
        guard let start = bytes.range(of: marker)?.upperBound,
            let end = bytes.range(of: Data("</script>".utf8), in: start..<bytes.endIndex)?.lowerBound,
            let root = try JSONSerialization.jsonObject(with: bytes[start..<end]) as? Object
        else { throw ClientError("官网未返回漫画目录，可在站点查看") }
        let row = root.object("data").object("seasonData")
        guard row.int("id") == expected, !row.text("title").isEmpty else { throw ClientError("此漫画不可用或已下架") }
        guard row.int("is_limit") == 0 else { throw ClientError("此漫画受站点阅读限制") }
        return ComicCatalog(row)
    }
    init(_ row: Object) {
        title = row.text("title")
        summary = row.text("evaluate")
        cover = https(row.text("vertical_cover"))
        byline = ((row["author_name"] as? [String]) ?? []).joined(separator: " / ")
        chapters = row.items("ep_list").compactMap(ComicEpisode.init)
        let genres = (row["styles"] as? [String] ?? []).joined(separator: " / ")
        details = [genres, row.int("is_finish") == 1 ? "已完结" : "连载中", "\(chapters.count) 话"].filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
extension BiliService {
    // The mall service uses a JSON POST to read a page of products.
    func shopPage(_ mid: String, after: Int) async throws -> CatalogPage {
        let tag = "cps_productTab_" + mid
        let fields: Object = ["from": tag, "searchAfter": after, "msource": tag, "pageSize": 8, "upMid": mid]
        let base = "https://mall.bilibili.com"
        let url = URL(string: base + "/community-hub/small_shop/feed/tab/item?mVersion=309")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(base + "/", forHTTPHeaderField: "Referer")
        req.setValue(base, forHTTPHeaderField: "Origin")
        req.httpBody = try JSONSerialization.data(withJSONObject: fields)
        let transport = session
        let (bytes, response) = try await transport.data(for: req)
        try Task.checkCancellation()
        guard transport === session else { throw CancellationError() }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
            let root = try JSONSerialization.jsonObject(with: bytes) as? Object, root["code"] != nil
        else { throw ClientError("站点未返回有效数据") }
        guard root.int("code") == 0 else {
            throw ClientError("小店 · " + root.text("message") + "（" + root.text("code") + "）")
        }
        return CatalogPage.shop(root.object("data"), after: after)
    }
    func catalogComic(_ id: Int) async throws -> ComicCatalog {
        guard id > 0, let url = URL(string: "https://manga.bilibili.com/m/detail/mc\(id)") else {
            throw ClientError("无效的漫画编号")
        }
        let transport = session
        let (bytes, response) = try await transport.data(from: url)
        try Task.checkCancellation()
        guard transport === session else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.host == "manga.bilibili.com"
        else { throw ClientError("漫画站点暂不可用") }
        return try ComicCatalog.parse(bytes, expected: id)
    }
}

@MainActor final class ComicReading: ObservableObject {
    @Published var book: ComicCatalog?
    @Published var error: String?
    @Published var current: ComicEpisode?
    @Published var loading = false
    @Published var reverse = false { didSet { applyFilter() } }
    @Published var unlockedOnly = false { didSet { applyFilter() } }
    @Published var term = "" { didSet { applyFilter() } }
    @Published var chapters = [ComicEpisode]()
    @Published var site: URL?
    func applyFilter() {
        guard let book else { return }
        let needle = term.trimmingCharacters(in: .whitespaces)
        var rows = book.chapters
        if unlockedOnly { rows.removeAll { !$0.available } }
        if !needle.isEmpty { rows.removeAll { !$0.label.localizedCaseInsensitiveContains(needle) } }
        if reverse { rows.reverse() }
        chapters = rows
    }
    func load(_ id: Int, opening: Int?) async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let value = try await BiliService.shared.catalogComic(id)
            try Task.checkCancellation()
            book = value
            applyFilter()
            if let opening {
                guard let chapter = value.chapters.first(where: { $0.id == opening }) else {
                    throw ClientError("目录中没有这个章节，请选择其他章节")
                }
                select(chapter, bookID: id)
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    func select(_ chapter: ComicEpisode, bookID: Int) {
        if chapter.available {
            current = chapter
        } else {
            site = chapter.official(bookID)
        }
    }
}
struct CatalogComicView: View {
    @ObservedObject var library: Library
    let id: Int
    let title: String
    let notes: String
    let cover: String
    var opening: Int? = nil
    @StateObject private var model = ComicReading()
    var body: some View {
        VStack {
            HStack {
                Text(model.book?.title ?? title).font(.headline).lineLimit(1)
                Spacer()
                if let link = URL(string: "https://manga.bilibili.com/detail/mc\(id)") {
                    ShareLink(item: link).labelStyle(.iconOnly)
                    Button("漫画官网") { model.site = link }
                    Link("浏览器打开", destination: link).pointerHighlight()
                }
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red)
                Button("重新加载") { Task { await model.load(id, opening: opening) } }.disabled(model.loading)
            }
            if model.loading { ProgressView().controlSize(.small) }
            HStack(alignment: .top) {
                let poster = model.book?.cover.isEmpty == false ? model.book?.cover ?? cover : cover
                if !poster.isEmpty {
                    Cover(url: poster, width: 360).frame(width: 105, height: 142).clipShape(
                        .rect(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.book?.byline ?? notes).font(.headline)
                    if let book = model.book { Text(book.details).foregroundStyle(.secondary) }
                    ScrollView {
                        Text(model.book?.summary ?? notes).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 106)
                }
            }
            if let book = model.book {
                HStack {
                    TextField("搜索章节", text: $model.term).localSearchTarget().pointerHighlight()
                    Toggle("仅看已解锁", isOn: $model.unlockedOnly)
                    Toggle("倒序显示", isOn: $model.reverse).toggleStyle(.button).pointerHighlight()
                }
                List(model.chapters) { chapter in
                    Button {
                        model.select(chapter, bookID: id)
                    } label: {
                        HStack {
                            Image(systemName: chapter.available ? "book" : "lock")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(chapter.label).lineLimit(1)
                                if !chapter.caption.isEmpty {
                                    Text(chapter.caption).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(chapter.available ? "阅读" : "站点查看").foregroundStyle(.secondary)
                            Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 3).contentShape(Rectangle())
                    }.hoverButtons(.plain).disabled(model.loading)
                }
                if model.chapters.isEmpty { Text(book.chapters.isEmpty ? "站点未提供可见章节" : "没有符合条件的章节") }
            }
            Text("已解锁章节可在应用内翻页。阅读权限由哔哩哔哩漫画官网确认。")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }.task(id: id) {
            if model.book == nil { await model.load(id, opening: opening) }
        }.childWindow("漫画阅读", item: $model.current) { chapter in
            if let book = model.book {
                ComicReaderPanel(store: library.webStore, bookID: id, book: book, start: chapter)
            }
        }.childWindow("哔哩哔哩漫画", isPresented: Binding(
            get: { model.site != nil }, set: { if !$0 { model.site = nil } }
        )) { [site = model.site] in
            if let url = site { SocialChild(title: "哔哩哔哩漫画") { SiteView(library: library, url: url) } }
        }
    }
}
