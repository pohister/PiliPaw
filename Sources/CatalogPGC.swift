import SwiftUI

struct IndexFilters {
    let fields: [CatalogFacet]
    let orders: [FolderOption]
    let ascending: Set<String>
    init(_ data: Object) {
        fields = data.items("filter").compactMap { group in
            let options = group.items("values").map { FolderOption(id: $0.text("keyword"), label: $0.text("name")) }
            guard !group.text("field").isEmpty, !options.isEmpty else { return nil }
            return CatalogFacet(id: group.text("field"), label: group.text("name"), options: options)
        }
        orders = data.items("order").map { FolderOption(id: $0.text("field"), label: $0.text("name")) }
        ascending = Set(
            data.items("order").filter { $0.text("sort").split(separator: ",").contains("1") }.map {
                $0.text("field")
            })
    }
    func defaults() -> [String: String] {
        var values = ["order": orders.first?.id ?? "2", "sort": "0"]
        for field in fields { values[field.id] = field.options.first?.id }
        return values
    }
}
@MainActor final class IndexModel: ObservableObject {
    @Published var kind: Int
    @Published var schedule = false
    @Published var fields: IndexFilters?
    @Published var selection = [String: String]()
    @Published var videos = [Video]()
    @Published var error: String?
    @Published var more = false
    @Published var busy = false
    @Published var expanded = true
    var page = 0
    private(set) var queryID = UUID()
    private let api: BiliService
    init(kind: Int, api: BiliService) {
        self.kind = kind
        self.api = api
    }
    func load(refresh: Bool) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        if refresh {
            fields = nil
            page = 0
        }
        if page == 0 {
            queryID = UUID()
            videos = []
            more = false
        }
        do {
            let type = kind == 102 ? ["index_type": "102", "type": "0"] : ["season_type": String(kind), "type": "0"]
            if fields == nil {
                let data = try await api.request("/pgc/season/index/condition", type).object("data")
                try Task.checkCancellation()
                let options = IndexFilters(data)
                fields = options
                selection = options.defaults()
            }
            var query = selection.merging(type) { _, v in v }
            query["page"] = String(page + 1)
            query["pagesize"] = "21"
            let data = try await api.request("/pgc/season/index/result", query).object("data")
            try Task.checkCancellation()
            var ids = Set(videos.map(\.id))
            let rows = data.items("list").compactMap { row -> Video? in
                guard row.int("season_id") > 0, ids.insert("ss" + row.text("season_id")).inserted else { return nil }
                let notes = [row.text("badge"), row.text("index_show"), row.text("order")].filter { !$0.isEmpty }
                    .joined(separator: " · ")
                return Video(
                    id: "ss" + row.text("season_id"), title: row.text("title"), cover: https(row.text("cover")),
                    author: notes)
            }
            videos += rows
            more = data.int("has_next") == 1 && !rows.isEmpty
            page += 1
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
struct PGCIndexView: View {
    @ObservedObject var library: Library
    @StateObject private var model: IndexModel
    init(library: Library, kind: Int) {
        self.library = library
        _model = StateObject(wrappedValue: IndexModel(kind: kind, api: library.api))
    }
    private func reloadResults() {
        model.page = 0
        Task { await model.load(refresh: false) }
    }
    private func choice(_ key: String) -> Binding<String> {
        Binding(
            get: { model.selection[key] ?? "" },
            set: { value in
                model.selection[key] = value
                if key == "order" { model.selection["sort"] = "0" }
                reloadResults()
            })
    }
    private static let tabs = [FeedTab(id: "102", title: "影视综合")]
        + SeasonCategory.all.map { FeedTab(id: String($0.id), title: $0.section.rawValue) }
        + [FeedTab(id: "calendar", title: "更新表", symbol: "calendar")]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                FeedTabStrip(tabs: Self.tabs, selected: model.schedule ? "calendar" : String(model.kind)) { id in
                    model.schedule = id == "calendar"
                    if let kind = Int(id), kind != model.kind { model.kind = kind }
                }.disabled(model.busy)
                Divider().frame(height: 18)
                Button("我的追番") { library.select(.followingAnime) }
                Button("我的追剧") { library.select(.followingFilms) }
            }
            .buttonStyle(.borderless).padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            if model.schedule { ScheduleView(library: library) } else { index }
        }
    }

    private func filters(_ schema: IndexFilters) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button { model.expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease")
                        Text("筛选条件")
                        Image(systemName: model.expanded ? "chevron.up" : "chevron.down").font(.caption2.bold())
                    }.padding(.horizontal, 11).frame(height: 30)
                        .background(Color.bili.opacity(model.expanded ? 0.14 : 0), in: Capsule())
                        .foregroundStyle(model.expanded ? Color.bili : Color.primary).contentShape(Capsule())
                }.buttonStyle(.plain).pointerHighlight(in: Capsule())
                    .accessibilityValue(model.expanded ? "展开" : "收起")
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Picker("排序", selection: choice("order")) {
                    ForEach(schema.orders) { option in Text(option.label).tag(option.id) }
                }.pointerHighlight().fixedSize()
                if schema.ascending.contains(model.selection["order"] ?? "") {
                    Picker("顺序", selection: choice("sort")) {
                        Text("降序").tag("0")
                        Text("升序").tag("1")
                    }.pointerHighlight().labelsHidden().fixedSize()
                }
                Button("重置") {
                    model.selection = schema.defaults()
                    reloadResults()
                }
            }
            if model.expanded {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 12)], spacing: 10) {
                    ForEach(schema.fields) { field in
                        Picker(field.label, selection: choice(field.id)) {
                            ForEach(field.options) { option in Text(option.label).tag(option.id) }
                        }.pointerHighlight()
                    }
                }
            }
        }.disabled(model.busy)
    }

    private var index: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let schema = model.fields {
                filters(schema)
            } else if model.busy {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
            if let error = model.error {
                HStack {
                    Text(error).foregroundStyle(.red)
                    Button("重试") { Task { await model.load(refresh: false) } }.disabled(model.busy)
                }
            }
            if model.videos.isEmpty && !model.busy && model.error == nil {
                ContentUnavailableView("暂无符合条件的影片", systemImage: "film")
            } else {
                List {
                    ForEach(model.videos) { video in
                        HStack(spacing: 12) {
                            Button {
                                library.open(video)
                            } label: {
                                HStack(spacing: 12) {
                                    Cover(url: video.cover, width: 150).frame(width: 56, height: 74).clipShape(
                                        .rect(cornerRadius: 6)).pointerHighlight()
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(video.title).font(.headline).lineLimit(2)
                                        Text(video.author).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button("点评") { library.show(.reviews(video)) }.hoverButtons(.borderless)
                        }
                    }
                }.automaticPaging(id: model.queryID, more: model.more, busy: model.busy, error: model.error) {
                    Task { await model.load(refresh: false) }
                }
            }
        }
        .pullToRefresh(id: model.queryID, enabled: !model.busy) { reloadResults() }
        .padding().task(id: model.kind) { await model.load(refresh: true) }
    }
}

struct CatalogReview: Identifiable {
    let id: Int
    let score: Int
    let mid: Int
    let author: String
    let avatar: String
    let title: String
    let body: String
    let date: String
    let article: Int
    let votes: Int
    let liked: Bool
    let disliked: Bool
    init?(_ row: Object) {
        guard row.int("review_id") > 0 else { return nil }
        id = row.int("review_id")
        score = min(5, max(0, row.int("score") / 2))
        mid = row.object("author").int("mid")
        author = row.object("author").text("uname")
        avatar = https(row.object("author").text("avatar"))
        title = row.text("title")
        body = row.text("content")
        date = row.text("push_time_str")
        article = row.int("article_id")
        let stats = row.object("stat")
        votes = stats.int("likes")
        liked = stats.int("liked") == 1
        disliked = stats.int("disliked") == 1
    }
}
enum CatalogReviewAction {
    case vote(Int, Bool)
    case delete(Int)
    case write(Int?, Int, String, Bool)
    func payload(_ media: Int) throws -> (String, [String: String]) {
        guard media > 0 else { throw ClientError("未能读取影片编号") }
        var fields = ["media_id": String(media)]
        switch self {
        case .vote(let id, let positive):
            fields["review_type"] = "2"
            fields["review_id"] = String(id)
            return (positive ? "action/like" : "action/dislike", fields)
        case .delete(let id):
            fields["review_id"] = String(id)
            return ("short/del", fields)
        case .write(let id, let score, let text, let share):
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...5).contains(score), (1...100).contains(clean.count) else {
                throw ClientError("请选择评分，短评应为 1 到 100 字")
            }
            fields["score"] = String(score * 2)
            fields["content"] = clean
            if let id { fields["review_id"] = String(id) } else if share { fields["share_feed"] = "1" }
            return (id == nil ? "short/post" : "short/modify", fields)
        }
    }
}
@MainActor final class ReviewModel: ObservableObject {
    @Published var list = [CatalogReview]()
    @Published var long = false
    @Published var sort = 0
    @Published var total = 0
    @Published var busy = false
    @Published var error: String?
    @Published var composing = false
    @Published var share = false
    @Published var score = 0
    @Published var text = ""
    @Published var editing: Int?
    @Published var deleting: Int?
    @Published var confirming = false
    @Published var media = 0
    @Published var message = ""
    @Published var cursor = ""
    @Published private(set) var pageError: String?
    private let api = BiliService.shared
    func load(_ video: Video, next: Bool = false) async {
        guard !busy, !next || !cursor.isEmpty else { return }
        error = nil
        pageError = nil
        busy = true
        defer { busy = false }
        if !next {
            list = []
            cursor = ""
            total = 0
        }
        do {
            if media == 0 {
                let field = video.id.hasPrefix("ep") ? "ep_id" : "season_id"
                let root = try await api.request("/pgc/view/web/season", [field: String(video.id.dropFirst(2))])
                let data = root.object("result").isEmpty ? root.object("data") : root.object("result")
                media = data.int("media_id")
            }
            guard media > 0 else { throw ClientError("该影片暂未开放点评") }
            var params = ["media_id": String(media), "ps": "20", "sort": String(sort), "web_location": "666.19"]
            if !cursor.isEmpty { params["cursor"] = cursor }
            let root = try await api.request(long ? "/pgc/review/long/list" : "/pgc/review/short/list", params)
            try Task.checkCancellation()
            let data = root.object("data")
            var ids = Set(list.map(\.id))
            let rows = data.items("list").compactMap(CatalogReview.init).filter { ids.insert($0.id).inserted }
            list += rows
            total = max(data.int("total"), data.int("count"))
            let mark = data.text("next")
            cursor = rows.isEmpty || mark == cursor || mark == "0" ? "" : mark
        } catch { if !Task.isCancelled { pageError = error.localizedDescription } }
    }
    func compose(_ item: CatalogReview?) {
        editing = item?.id
        text = item?.body ?? ""
        score = item?.score ?? 0
        share = false
        composing = true
    }
    func submit(_ action: CatalogReviewAction, library: Library, video: Video) async {
        guard !busy else { return }
        guard let user = library.account?.mid else {
            error = "请先登录"
            return
        }
        busy = true
        error = nil
        message = ""
        do {
            let (path, fields) = try action.payload(media)
            _ = try await api.request("/pgc/review/" + path, form: fields, user: user)
            guard user == library.account?.mid else {
                busy = false
                return
            }
            composing = false
            message = "操作成功"
            busy = false
            await load(video)
        } catch {
            busy = false
            self.error = error.localizedDescription
        }
    }
}
struct ReviewsView: View {
    @ObservedObject var library: Library
    let video: Video
    @StateObject private var model = ReviewModel()
    private func act(_ action: CatalogReviewAction) {
        Task { await model.submit(action, library: library, video: video) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(video.title).font(.headline).lineLimit(1)
            HStack {
                Picker("类型", selection: $model.long) {
                    Text("短评").tag(false)
                    Text("长评").tag(true)
                }.pointerHighlight().labelsHidden().pickerStyle(.segmented).frame(width: 155)
                Picker("排序", selection: $model.sort) {
                    Text("默认").tag(0)
                    Text("最新").tag(1)
                }.pointerHighlight().frame(width: 113)
                if model.total > 0 { Text("\(model.total) 条").foregroundStyle(.secondary) }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                if !model.long {
                    Button("写短评") {
                        if library.account == nil {
                            library.showLogin = true
                        } else {
                            model.compose(nil)
                        }
                    }.disabled(model.media == 0)
                }
                Button("刷新") { Task { await model.load(video) } }
            }.disabled(model.busy || model.composing)
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if let error = model.pageError {
                HStack {
                    Text(error).foregroundStyle(.red)
                    Button("重试") { Task { await model.load(video, next: !model.cursor.isEmpty) } }
                        .disabled(model.busy || model.composing)
                }
            }
            if !model.message.isEmpty { Text(model.message).foregroundStyle(.secondary) }
            if model.composing { editor }
            if model.list.isEmpty && !model.busy && model.error == nil && model.pageError == nil {
                ContentUnavailableView("还没有点评", systemImage: "text.bubble")
            } else {
                List(model.list) { item in review(item).disabled(model.busy || model.composing) }
                    .automaticPaging(
                        id: "\(video.id)-\(model.long)-\(model.sort)", more: !model.cursor.isEmpty,
                        busy: model.busy || model.composing, error: model.pageError
                    ) {
                        Task { await model.load(video, next: true) }
                    }
            }
        }
        .pullToRefresh(id: "\(video.id)-\(model.long)-\(model.sort)", enabled: !model.busy && !model.composing && !model.confirming) {
            Task { await model.load(video) }
        }
        .padding().task(id: "\(model.long)-\(model.sort)") { await model.load(video) }
            .confirmationDialog("删除自己的短评？", isPresented: $model.confirming) {
                if let id = model.deleting { Button("删除", role: .destructive) { act(.delete(id)) } }
            }
    }
    var editor: some View {
        VStack {
            HStack {
                ForEach(1...5, id: \.self) { score in
                    Button {
                        model.score = score
                    } label: {
                        Image(systemName: model.score >= score ? "star.fill" : "star").foregroundStyle(.orange)
                    }.hoverButtons(.plain).help("\(score) 星")
                }
                Spacer()
                if model.editing == nil { Toggle("同时发动态", isOn: $model.share) }
                Text("\(model.text.count)/100").monospacedDigit()
            }
            TextField("写下你的感受", text: $model.text, axis: .vertical).pointerHighlight().lineLimit(2...4)
            HStack {
                Spacer()
                Button("取消") { model.composing = false }
                Button(model.editing == nil ? "发布短评" : "保存修改") {
                    act(.write(model.editing, model.score, model.text, model.share))
                }.hoverButtons(.borderedProminent)
                    .disabled(model.score == 0 || model.text.isEmpty || model.text.count > 100)
            }
        }.disabled(model.busy)
    }
    func review(_ item: CatalogReview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                AuthorLink(library: library, mid: item.mid, avatar: item.avatar, name: item.author)
                Text(String(repeating: "★", count: item.score)).foregroundStyle(.orange)
                Spacer()
                Text(item.date).font(.caption).foregroundStyle(.secondary)
            }
            if !item.title.isEmpty { Text(item.title).font(.headline) }
            Text(item.body).textSelection(.enabled)
            HStack {
                if item.article > 0 { Button("阅读全文") { library.show(.article(item.article)) } }
                if !model.long {
                    Button((item.liked ? "已赞 " : "赞 ") + String(item.votes)) { act(.vote(item.id, true)) }
                        .tint(Color.reaction(item.liked))
                    Button(item.disliked ? "取消踩" : "踩") { act(.vote(item.id, false)) }
                        .tint(Color.reaction(item.disliked))
                    Spacer()
                    if library.account?.mid == item.mid {
                        Button("编辑") { model.compose(item) }
                        Button("删除", role: .destructive) {
                            model.deleting = item.id
                            model.confirming = true
                        }
                    }
                }
            }.hoverButtons(.borderless)
        }.padding(.vertical, 6)
    }
}
