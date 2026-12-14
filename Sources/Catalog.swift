import SwiftUI

enum CatalogKind: String, CaseIterable, Identifiable, Hashable {
    case articles = "专栏"
    case music = "音乐与音频"
    case matches = "赛事"
    case courses = "课堂"
    case index = "影视筛选"
    case comics = "漫画"
    case bubble = "粉丝小站"
    var id: Self { self }
    var prompt: String {
        switch self {
        case .articles: "搜索专栏或输入 cv 号、文集 rl 号"
        case .music: "输入 au 号、MA 音乐编号、UP 主 UID 或链接"
        case .matches: "搜索赛事、输入比赛编号或详情链接"
        case .courses: "输入课堂 ss / ep 编号、链接或授课 UP 主 UID"
        case .bubble: "输入小站编号或链接"
        case .index: "影视筛选"
        case .comics: "输入漫画 mc 号、作品或单话链接、UP 主 UID"
        }
    }
    static func route(_ input: String) -> Route? {
        if let comic = ComicAddress(input) { return .catalogLink(.comics, comic.entry) }
        let url = URLComponents(string: input)
        let host = url?.host?.lowercased()
        if let host, !(host == "bilibili.com" || host.hasSuffix(".bilibili.com")) { return nil }
        let path = url?.path ?? input
        let last = path.split(separator: "/").last.map(String.init) ?? input
        if host != nil {
            if path.hasPrefix("/bubble/home/") || path.hasPrefix("/tribee/home/"), let n = Int(last), n > 0 {
                return .catalogLink(.bubble, last)
            }
            if path.hasPrefix("/match/data/detail/") || path.hasPrefix("/match/singledata/"), let n = Int(last), n > 0
            {
                return .catalogLink(.matches, last)
            }
            if path.hasPrefix("/cheese/play/"), last.hasPrefix("ss") || last.hasPrefix("ep"),
                let n = Int(last.dropFirst(2)), n > 0
            {
                return .catalogLink(.courses, last)
            }
            if path.hasPrefix("/opus/"), let n = Int(last), n > 0 { return .catalogLink(.articles, "opus" + last) }
            if host == "music.bilibili.com",
                let key = url?.queryItems?.first(where: { $0.name == "music_id" })?.value, key.hasPrefix("MA")
            {
                return .catalogLink(.music, key)
            }
        }
        guard host != nil || last == input else { return nil }
        if last.hasPrefix("MA"), last.contains(where: { $0.isNumber }),
            last.dropFirst(2).allSatisfy({ $0.isLetter || $0.isNumber })
        {
            return .catalogLink(.music, last)
        }
        guard let n = Int(last.dropFirst(2)), n > 0 else { return nil }
        switch last.prefix(2).lowercased() {
        case "cv": return .article(n)
        case "rl": return .catalogLink(.articles, "rl\(n)")
        case "au": return .catalogLink(.music, "au\(n)")
        default: return nil
        }
    }
}

enum ChannelSection: String, CaseIterable, Identifiable {
    case series = "合集与系列"
    case article = "专栏"
    case audio = "音频"
    case course = "课堂"
    case coins = "投币视频"
    case likes = "点赞视频"
    case comics = "漫画"
    case pgc = "番剧"
    case guardList = "大航海"
    case supporters = "充电榜"
    case shop = "小店"
    var id: Self { self }
}

enum CatalogSource: Equatable {
    case browse(CatalogKind, String)
    case channel(Int, ChannelSection)
    case playlist(Int, Int, Bool)
}
enum CatalogTarget {
    case video(Video)
    case aid(Int)
    case route(Route)
    case child(CatalogSource)
    case present(CatalogDetail)
    case nothing
}
struct CatalogRow: Identifiable {
    let id: String
    let title: String
    var summary: String = ""
    var cover: String = ""
    var target: CatalogTarget = .nothing
    var track: Video?
    init(
        _ id: String, _ title: String, _ summary: String = "", _ cover: String = "",
        _ target: CatalogTarget = .nothing
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.cover = https(cover)
        self.target = target
    }
}
struct CatalogFacet: Identifiable {
    let id: String
    let label: String
    let options: [FolderOption]
}
struct FolderOption: Identifiable {
    let id: String
    let label: String
}
struct CatalogPage {
    var title = ""
    var summary = ""
    var items = [CatalogRow]()
    var more = false
    var facets = [CatalogFacet]()
    var track: Video?
    var musicID: String?
    var wished = false
    var feature: CatalogFeature?
    var link: URL?
    var store: URL?
    var storeTitle = "更多商品"
    var cursor: Int?
    var courseID: Int?
    var courseSaved = false
    var songs = [Video]()
    func songs(startingAt song: Video) -> [Video] {
        guard let index = songs.firstIndex(where: { $0.id == song.id }) else { return [] }
        return Array(songs[index...])
    }
    var playlist: [Video] {
        if !songs.isEmpty { return songs }
        return items.compactMap { row in
            if case .video(let v) = row.target { return v }
            return nil
        }
    }
}
@MainActor final class CatalogModel: ObservableObject {
    @Published var entry = ""
    @Published var active = CatalogSource.browse(.articles, "")
    @Published var page = CatalogPage()
    @Published var busy = false
    @Published var error: String?
    @Published var back = [CatalogSource]()
    @Published var selected = [String: String]()
    @Published var presentation: CatalogDetail?
    @Published private(set) var pageError: String?
    private(set) var queryID = UUID()
    private var pageNumber = 0
    private var received = Set<String>()
    private var task: Task<Void, Never>?
    let api: BiliService
    var videoPosition = SpaceGridPage.Position()
    init(api: BiliService = .shared) { self.api = api }

    func navigate(_ source: CatalogSource, push: Bool = false) {
        if push { back.append(active) } else { back = [] }
        active = source
        selected = [:]
        load()
    }
    func up() {
        if let parent = back.popLast() {
            active = parent
            selected = [:]
            load()
        }
    }
    func cancel() { task?.cancel() }
    func load(next: Bool = false) {
        guard !next || (!busy && page.more) else { return }
        task?.cancel()
        if !next {
            queryID = UUID()
            videoPosition = SpaceGridPage.Position()
            received.removeAll(keepingCapacity: true)
            pageNumber = 0
            page = CatalogPage()
        }
        let number = pageNumber + 1
        pageError = nil
        error = nil
        busy = true
        let current = active
        var filters = selected
        if next, let cursor = page.cursor { filters["searchAfter"] = String(cursor) }
        task = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                let result = try await api.catalogPage(current, page: number, filters: filters)
                try Task.checkCancellation()
                pageNumber = number
                let rows = result.items.filter { received.insert($0.id).inserted }
                var updated = next ? page : result
                if next {
                    updated.items.append(contentsOf: rows)
                    updated.cursor = result.cursor
                } else {
                    updated.items = rows
                }
                updated.songs += rows.compactMap(\.track)
                updated.more = !rows.isEmpty && result.more
                page = updated
            } catch { if !Task.isCancelled { pageError = error.localizedDescription } }
        }
    }
    func playAid(_ id: Int, library: Library) {
        if busy { return }
        busy = true
        task = Task {
            defer { busy = false }
            do {
                let row = try await api.request("/x/web-interface/view", ["aid": String(id)]).object("data")
                try Task.checkCancellation()
                guard let video = Video(row) else { throw ClientError("无法读取该视频") }
                library.open(video)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func updateCourse(_ id: Int, library: Library) {
        guard !busy, let user = library.account?.mid else { return }
        let removing = page.courseSaved
        busy = true
        error = nil
        task = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                let action = removing ? "del" : "add"
                _ = try await api.request(
                    "/pugv/app/web/favorite/" + action, form: ["season_id": String(id)], user: user)
                try Task.checkCancellation()
                if library.account?.mid == user { page.courseSaved = !removing }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func wish(_ id: String, library: Library) {
        guard !busy else { return }
        guard let mid = library.account?.mid else {
            error = "请先登录"
            return
        }
        busy = true
        task = Task {
            defer { busy = false }
            do {
                _ = try await api.request(
                    "/x/copyright-music-publicity/bgm/wish/update",
                    form: ["music_id": id, "state": page.wished ? "2" : "1"], user: mid)
                try Task.checkCancellation()
                page.wished.toggle()
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct CatalogView: View {
    @ObservedObject var library: Library
    let kind: CatalogKind
    var initial: String = ""
    @StateObject private var model = CatalogModel()
    var body: some View {
        if kind == .articles, initial.hasPrefix("opus") {
            ArticleView(library: library, aid: 0, opusID: String(initial.dropFirst(4)))
        } else if kind == .index {
            PGCIndexView(library: library, kind: Int(initial) ?? 1)
        } else {
            VStack {
                HStack {
                    LocalSearchField(kind.prompt, text: $model.entry, onExit: reset).pointerHighlight().onSubmit(submit)
                    Button(kind == .articles || kind == .matches ? "搜索" : "打开", action: submit).hoverButtons(
                        .borderedProminent)
                    if !model.entry.isEmpty {
                        Button("重置", action: reset)
                    }
                }
                CatalogBody(library: library, model: model)
            }.padding().onAppear {
                model.entry = initial
                model.navigate(.browse(kind, initial))
            }
        }
    }
    private func reset() {
        guard !model.entry.isEmpty else { return }
        model.entry = ""
        submit()
    }
    func submit() {
        let term = model.entry.trimmingCharacters(in: .whitespacesAndNewlines)
        if let route = CatalogKind.route(term) {
            if case .catalogLink(let page, let id) = route, page == kind, !id.hasPrefix("opus") {
                model.navigate(.browse(kind, id))
                return
            }
            library.show(route)
            return
        }
        model.navigate(.browse(kind, term))
    }
}
struct CatalogBody: View {
    @ObservedObject var library: Library
    @ObservedObject var model: CatalogModel
    var inSpace = false

    private var comicReader: ComicAddress? {
        guard case .browse(.comics, let entry) = model.active else { return nil }
        return ComicAddress(entry)
    }

    private var spaceVideos: [Video]? {
        guard inSpace, !model.page.items.isEmpty else { return nil }
        switch model.active {
        case .playlist, .channel(_, .coins), .channel(_, .likes), .channel(_, .pgc):
            let videos = model.page.playlist
            return videos.count == model.page.items.count ? videos : nil
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if !model.back.isEmpty { Button("返回") { model.up() }.keyboardShortcut(.cancelAction) }
                if !inSpace || !model.back.isEmpty {
                    Text(model.page.title).font(.headline).lineLimit(2).textSelection(.enabled)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                if let song = model.page.track { AudioSongActions(library: library, song: song) }
                if let id = model.page.musicID {
                    Button(model.page.wished ? "取消想听" : "想听") { model.wish(id, library: library) }.disabled(
                        model.busy)
                }
                if let course = model.page.courseID, library.account != nil {
                    Button(model.page.courseSaved ? "取消收藏课程" : "收藏课程") {
                        model.updateCourse(course, library: library)
                    }.foregroundStyle(Color.reaction(model.page.courseSaved)).disabled(model.busy)
                }
                if let link = model.page.link { ShareLink(item: link).labelStyle(.iconOnly) }
                if let link = model.page.store {
                    CatalogMerchant(library: library, url: link, label: model.page.storeTitle)
                }
                if !model.page.songs.isEmpty || playlist || model.page.courseID != nil {
                    Menu("播放已加载内容") {
                        Button("顺序播放") { play(model.page.playlist) }
                        Button("倒序播放") { play(Array(model.page.playlist.reversed())) }
                        Button("随机播放") { play(model.page.playlist.shuffled()) }
                        Button("添加至播放队列") { library.queue += model.page.playlist }
                    }.fixedSize().disabled(model.page.playlist.isEmpty)
                }
                if !inSpace {
                    Button("刷新", systemImage: "arrow.clockwise") { model.load() }
                        .labelStyle(.iconOnly).disabled(model.busy)
                }
            }
            if !model.page.summary.isEmpty {
                Text(model.page.summary).lineLimit(4).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let feature = model.page.feature { CatalogCardView(library: library, model: model, feature: feature) }
            if !model.page.facets.isEmpty {
                HStack {
                    ForEach(model.page.facets) { field in
                        Picker(
                            field.label,
                            selection: Binding(
                                get: { model.selected[field.id] ?? field.options.first?.id ?? "" },
                                set: {
                                    model.selected[field.id] = $0
                                    model.load()
                                })
                        ) {
                            ForEach(field.options) { option in Text(option.label).tag(option.id) }
                        }.pointerHighlight()
                    }
                }
            }
            if let message = model.error { Text(message).foregroundStyle(.red).textSelection(.enabled) }
            if let message = model.pageError {
                HStack {
                    Text(message).foregroundStyle(.red).textSelection(.enabled)
                    Button("重试") { model.load(next: model.page.more) }.disabled(model.busy)
                }
            }
            if model.page.items.isEmpty && !model.busy && model.error == nil && model.pageError == nil {
                if inSpace {
                    SpaceEmptyState(title: "暂无可见内容", icon: "rectangle.stack")
                } else {
                    ContentUnavailableView(
                        model.page.summary.isEmpty ? "暂无可见内容" : "请输入编号或链接", systemImage: "rectangle.stack")
                }
            } else if let videos = spaceVideos {
                VideoGrid(library: library, space: SpaceGridPage(
                    videos: videos, position: model.videoPosition,
                    more: model.page.more && !model.busy && model.pageError == nil,
                    load: { model.load(next: true) }
                )).id(model.queryID).padding(.horizontal, -16)
            } else if case .browse(.comics, let entry) = model.active, let comic = comicReader {
                CatalogComicView(library: library, id: comic.book, title: entry, notes: "", cover: "", opening: comic.chapter)
                    .id(entry)
            } else if case .present(.product(_))? = model.page.items.first?.target {
                CatalogShowcase(model: model, products: true)
            } else if case .present(.comic(_, _, _, _))? = model.page.items.first?.target {
                CatalogShowcase(model: model, products: false)
            } else {
                List {
                    ForEach(model.page.items) { item in
                        HStack(spacing: 10) {
                            Button {
                                if let song = item.track {
                                    play(model.page.songs(startingAt: song))
                                } else {
                                    open(item)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    if !item.cover.isEmpty {
                                        Cover(url: item.cover, width: 280).frame(width: 92, height: 57).clipShape(
                                            .rect(cornerRadius: 8))
                                    }
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(item.title).font(.body.weight(.medium)).lineLimit(2)
                                        if case .video(let video) = item.target, video.showsUploader,
                                           item.summary.hasPrefix(video.author) {
                                            VideoByline(video: video, follows: library.creatorFollows, text: item.summary)
                                                .font(.callout)
                                        } else if !item.summary.isEmpty {
                                            Text(item.summary).lineLimit(2).foregroundStyle(.secondary).font(.callout)
                                        }
                                    }
                                    Spacer()
                                    if item.track != nil {
                                        Image(systemName: "play.fill").foregroundStyle(Color.bili)
                                    } else if case .nothing = item.target {
                                    } else {
                                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                    }
                                }.padding(.vertical, 5).contentShape(Rectangle())
                            }.hoverButtons(.plain).disabled(model.busy && item.track == nil)
                            if item.track != nil {
                                Button("详情") { open(item) }.hoverButtons(.borderless)
                            }
                        }
                        .contextMenu {
                            if !item.cover.isEmpty {
                                Button("查看与保存封面") { model.presentation = .artwork(item.title, item.cover) }
                            }
                            if let song = item.track {
                                Button("从这首开始顺序播放已加载音频") { play(model.page.songs(startingAt: song)) }
                                Button("只播放这首") { play([song]) }
                                Button("音频详情") { open(item) }
                                Button("加入播放队列") { library.enqueue(song) }
                            }
                            Button("复制标题") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(item.title, forType: .string)
                            }
                        }
                    }
                }.automaticPaging(id: model.queryID, more: model.page.more, busy: model.busy, error: model.pageError) {
                    model.load(next: true)
                }
            }
        }
        .pullToRefresh(id: model.queryID, enabled: !model.busy && comicReader == nil) { model.load() }
        .childWindow("内容详情", item: $model.presentation) { detail in
            CatalogDetailView(library: library, detail: detail)
        }
        .onDisappear { model.cancel() }
    }
    private var playlist: Bool {
        if case .playlist = model.active { return true }
        return false
    }
    private func play(_ videos: [Video]) {
        guard !videos.isEmpty else { return }
        library.playAll(videos)
    }
    func open(_ item: CatalogRow) {
        switch item.target {
        case .video(let video):
            library.open(video)
        case .aid(let aid): model.playAid(aid, library: library)
        case .route(let route): library.show(route)
        case .child(let child): model.navigate(child, push: true)
        case .present(let detail): model.presentation = detail
        case .nothing: break
        }
    }
}
