import SwiftUI

@MainActor private final class DiscoveryModel: ObservableObject {
    @Published var records = [SocialTarget]()
    @Published var busy = false
    @Published var error: String?
    @Published var favorites = false
    @Published var term = ""
    @Published var page = 0
    @Published var more = false
    @Published var category = ""
    @Published var ordering = 0
    @Published var categories = [Object]()
    @Published var orderOptions = [Object]()
    @Published var title = ""
    @Published var lastTerm = ""
    private var appliedCategory = ""
    private var appliedOrdering = 0
    var tribeMatches: Bool { category == appliedCategory && ordering == appliedOrdering }

    func load(mention: Bool = false, tribe: Bool = false, reset: Bool = true, api: BiliService = .shared) async {
        guard !busy, reset || (more && (!tribe || tribeMatches)) else { return }
        busy = true
        error = nil
        if reset { more = false }
        defer { busy = false }
        do {
            let key = reset ? term.trimmingCharacters(in: .whitespacesAndNewlines) : lastTerm
            let next = reset ? 1 : page + 1
            var fresh: [SocialTarget] = []
            var hasNext = false
            if tribe {
                guard let id = Int(key), id > 0 else { throw ClientError("请输入正整数小站编号") }
                var params = [
                    "tribee_id": key, "page_num": "\(next)", "page_size": "20", "web_location": "333.40165",
                ]
                if key == lastTerm {
                    if !category.isEmpty { params["category_id"] = category }
                    if ordering != 0 { params["sort_type"] = String(ordering) }
                }
                let data = try await api.request("/x/tribee/v1/dyn/all", params).object("data")
                if reset {
                    title = data.object("base_info").object("tribee_info").text("title")
                    categories = data.object("category").items("category_list")
                    orderOptions = data.object("sort_info").items("sort_items")
                    if key != lastTerm {
                        category = ""
                        ordering = data.object("sort_info").int("cur_sort_type")
                    }
                    appliedCategory = category
                    appliedOrdering = ordering
                }
                let feed = data.object("content")
                let items = feed.items("dyn_list")
                fresh = items.map { item in
                    let meta = item.object("meta")
                    return SocialTarget(
                        id: item.text("dyn_id"),
                        name: item.text("title") + "\n" + meta.text("author") + " · " + meta.text("time_text"))
                }
                hasNext = next * 20 < feed.int("count") && !items.isEmpty
            } else if mention {
                let data = try await api.socialMentions(key)
                fresh = data.items("groups").flatMap { $0.items("items") }.map {
                    SocialTarget(id: $0.text("uid"), name: $0.text("name"))
                }
            } else {
                let data: Object
                if favorites {
                    data = try await api.request(
                        "/x/topic/web/fav/list",
                        ["page_size": "24", "page_num": String(next), "web_location": "333.1387"]
                    ).object("data").object("topic_list")
                    hasNext = next * 24 < data.object("page_info").int("total")
                } else {
                    data = try await api.socialTopics(keyword: key, page: next)
                    hasNext = data.object("page_info").int("has_more") == 1
                }
                fresh = data.items("topic_items").map { SocialTarget(id: $0.text("id"), name: $0.text("name")) }
            }
            try Task.checkCancellation()
            if reset { records = [] }
            var ids = Set(records.map(\.id))
            let added = fresh.filter { !$0.id.isEmpty && !$0.name.isEmpty && ids.insert($0.id).inserted }
            records += added
            page = next
            lastTerm = key
            more = hasNext && !added.isEmpty
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct SocialLookup: View {
    let mentions: Bool
    var api: BiliService = .shared
    let choose: (SocialTarget) -> Void
    @StateObject private var model = DiscoveryModel()
    @FocusState private var searching: Bool
    var body: some View {
        VStack {
            HStack {
                if !mentions {
                    Picker("话题来源", selection: $model.favorites) {
                        Text("推荐").tag(false)
                        Text("已收藏").tag(true)
                    }.pointerHighlight().labelsHidden().pickerStyle(.segmented).fixedSize().onChange(of: model.favorites) { _, _ in
                        model.term = ""
                        model.records = []
                        Task { await model.load() }
                    }
                }
                if !model.favorites {
                    TextField(mentions ? "按昵称搜索用户" : "搜索话题", text: $model.term)
                        .focused($searching).pointerHighlight()
                        .onSubmit { Task { await model.load(mention: mentions, api: api) } }
                    Button("搜索") { Task { await model.load(mention: mentions, api: api) } }.disabled(model.busy)
                }
            }.disabled(model.busy && !mentions)
            if let error = model.error {
                SocialPageFailure(message: error) { Task { await model.load(mention: mentions, reset: !model.more, api: api) } }
            }
            if model.busy && model.records.isEmpty { ProgressView().controlSize(.small) }
            List {
                if !mentions && !model.favorites && model.lastTerm.isEmpty { Text("推荐话题").font(.headline) }
                ForEach(model.records) { row in
                    Button {
                        choose(row)
                    } label: {
                        HStack {
                            Text((mentions ? "@" : "#") + row.name)
                            Spacer()
                            if mentions { Text("UID \(row.id)").foregroundStyle(.secondary) }
                        }.padding(.vertical, 5).contentShape(Rectangle())
                    }.hoverButtons(.plain)
                }
                if !model.busy && model.records.isEmpty && model.error == nil { Text("暂无结果") }
            }.automaticPaging(
                id: "\(mentions)/\(model.favorites)/\(model.lastTerm)", more: model.more,
                busy: model.busy, error: model.error
            ) { Task { await model.load(mention: mentions, reset: false, api: api) } }
            .pullToRefresh(id: "\(mentions)/\(model.favorites)/\(model.lastTerm)", enabled: !model.busy) {
                Task { await model.load(mention: mentions, api: api) }
            }
        }.padding().task {
            if mentions { searching = true }
            await model.load(mention: mentions, api: api)
        }
    }
}
struct SocialTribe: View {
    @ObservedObject var library: Library
    var initialID: String = ""
    @StateObject private var model = DiscoveryModel()
    var body: some View {
        VStack {
            HStack {
                TextField("输入小站编号", text: $model.term).pointerHighlight().onSubmit { Task { await model.load(tribe: true) } }
                Button("进入小站") { Task { await model.load(tribe: true) } }
            }.disabled(model.busy)
            if let error = model.error {
                SocialPageFailure(message: error) {
                    Task { await model.load(tribe: true, reset: !model.more || !model.tribeMatches) }
                }
            }
            HStack {
                Text(model.title).font(.headline)
                if !model.categories.isEmpty {
                    Picker("分类", selection: $model.category) {
                        Text("全部").tag("")
                        ForEach(model.categories.indices, id: \.self) { i in
                            Text(model.categories[i].text("name")).tag(model.categories[i].text("id"))
                        }
                    }.pointerHighlight()
                }
                if !model.orderOptions.isEmpty {
                    Picker("排序", selection: $model.ordering) {
                        ForEach(model.orderOptions.indices, id: \.self) { i in
                            Text(model.orderOptions[i].text("text")).tag(model.orderOptions[i].int("sort_type"))
                        }
                    }.pointerHighlight()
                }
                if !model.title.isEmpty {
                    Button("应用") { Task { await model.load(tribe: true) } }
                }
            }.disabled(model.busy)
            if model.busy && model.records.isEmpty { ProgressView().controlSize(.small) }
            List {
                ForEach(model.records) { row in
                    Button(row.name) { library.show(.dynamicDetail(row.id)) }.hoverButtons(.plain).padding(.vertical, 6)
                }
            }.automaticPaging(
                id: "\(model.lastTerm)/\(model.category)/\(model.ordering)", more: model.more && model.tribeMatches,
                busy: model.busy, error: model.error
            ) { Task { await model.load(tribe: true, reset: false) } }
            .pullToRefresh(id: model.lastTerm, enabled: !model.busy && !model.term.isEmpty) {
                Task { await model.load(tribe: true) }
            }
        }.padding().task {
            if !initialID.isEmpty {
                model.term = initialID
                await model.load(tribe: true)
            }
        }
    }
}

@MainActor private final class VoteStore: ObservableObject {
    @Published var info: Object = [:]
    @Published var selected = Set<Int>()
    @Published var done = false
    @Published var anonymous = false
    @Published var error: String?
    @Published var busy = false
    var limit: Int { max(1, info.int("choice_cnt")) }
    func load(_ post: Post, voteAs: Int? = nil) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let data: Object
            if let uid = voteAs {
                let params: Object = [
                    "vote_id": post.voteID, "votes": selected.sorted(), "voter_uid": uid, "status": anonymous ? 1 : 0,
                    "op_bit": 0, "dynamic_id": Int(post.id) ?? 0,
                ]
                data = try await BiliService.shared.request(
                    "/x/vote/do_vote", user: uid, json: JSONSerialization.data(withJSONObject: params)
                ).object("data")
                done = true
            } else {
                data = try await BiliService.shared.request("/x/vote/vote_info", ["vote_id": "\(post.voteID)"])
                    .object("data")
                selected = Set(data["my_votes"] as? [Int] ?? [])
                done = !selected.isEmpty
            }
            info = data.object("vote_info")
            if info.isEmpty { throw ClientError("未返回投票详情") }
            if info.int("end_time") > 0 && info.int("end_time") < Int(Date().timeIntervalSince1970) { done = true }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct SocialVote: View {
    @ObservedObject var library: Library
    let post: Post
    @StateObject private var model = VoteStore()
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(model.info.text("title")).font(.title2.bold())
            Text(model.info.text("desc")).foregroundStyle(.secondary)
            Text("最多选 \(model.limit) 项 · \(model.info.int("join_num")) 人参与")
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if model.busy { ProgressView().controlSize(.small) }
            let rows = model.info.items("options")
            List(rows.indices, id: \.self) { index in
                let row = rows[index]
                let id = row.int("opt_idx")
                let checked = model.selected.contains(id)
                HStack {
                    Toggle(
                        row.text("opt_desc"),
                        isOn: Binding(
                            get: { checked },
                            set: { on in
                                if on {
                                    if model.limit == 1 { model.selected = [id] } else { model.selected.insert(id) }
                                } else {
                                    model.selected.remove(id)
                                }
                            })
                    ).disabled(
                        model.done || model.busy
                            || (!checked && model.limit > 1 && model.selected.count >= model.limit))
                    if !row.text("img_url").isEmpty {
                        Cover(url: https(row.text("img_url")), width: 240).frame(width: 95, height: 70)
                    }
                    Spacer()
                    Text("\(row.int("cnt")) 票").foregroundStyle(.secondary)
                }
            }
            if model.done {
                Text("已投票或投票已结束")
            } else if let user = library.account?.mid {
                HStack {
                    Toggle("匿名", isOn: $model.anonymous)
                    Spacer()
                    Button("提交投票") { Task { await model.load(post, voteAs: user) } }.disabled(
                        model.busy || model.selected.isEmpty)
                }
            } else {
                Text("登录后参与投票")
            }
        }.padding().task { await model.load(post) }
    }
}
