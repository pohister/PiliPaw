import SwiftUI

struct FollowTag: Identifiable {
    let id: Int
    var name: String
    let count: Int
    var custom: Bool { ![0, -10, -2].contains(id) }
    init?(_ row: Object) {
        guard let key = Int(row.text("tagid")), !row.text("name").isEmpty else { return nil }
        id = key
        name = row.text("name")
        count = row.int("count")
    }
}
enum FollowEdit {
    case add(String)
    case delete(Int)
    case rename(Int, String)
    case order([Int])
    case assign(Int, Set<Int>)
    case special(Int, Bool)
    var payload: (String, [String: String]) {
        switch self {
        case .add(let name): ("tag/create", ["tag": name])
        case .delete(let id): ("tag/del", ["tagid": "\(id)"])
        case .rename(let id, let name): ("tag/update", ["tagid": "\(id)", "name": name])
        case .order(let ids): ("tags/update_sort", ["tagids": ids.map(String.init).joined(separator: ",")])
        case .assign(let id, let groups):
            (
                "tags/addUsers",
                [
                    "fids": "\(id)",
                    "tagids": groups.isEmpty ? "0" : groups.sorted().map(String.init).joined(separator: ","),
                ]
            )
        case .special(let id, let add): ("tag/special/" + (add ? "add" : "del"), ["fid": "\(id)"])
        }
    }
}
extension BiliService {
    func followTags() async throws -> [FollowTag] {
        try await request("/x/relation/tags").items("data").compactMap(FollowTag.init)
    }
    func editFollow(_ edit: FollowEdit, user: Int) async throws {
        let (path, params) = edit.payload
        _ = try await request(
            "/x/relation/" + path,
            ["x-bili-device-req-json": "{\"platform\":\"web\",\"device\":\"pc\",\"spmid\":\"333.1387\"}"],
            referer: "https://space.bilibili.com/\(user)/relation/follow", form: params, user: user)
    }
    func followingList(user: Int, group: Int?, term: String, frequent: Bool, page: Int) async throws -> (
        [CommunityRow], String
    ) {
        var path = "/x/relation/followings"
        var params = [
            "vmid": "\(user)", "pn": "\(page)", "ps": "30", "order": "desc",
            "order_type": frequent ? "attention" : "",
        ]
        if !term.isEmpty {
            path += "/search"
            params["name"] = term
            params["order_type"] = "attention"
            params["gaia_source"] = "main_web"
            params["web_location"] = "333.999"
        } else if let group {
            path = "/x/relation/tag"
            params.removeValue(forKey: "vmid")
            params["mid"] = "\(user)"
            params["tagid"] = "\(group)"
        }
        let response = try await request(
            path, params, signed: !term.isEmpty, referer: "https://space.bilibili.com/\(user)/relation/follow")
        let data = response.object("data")
        let rows = group != nil && term.isEmpty ? response.items("data") : data.items("list")
        let more = data.int("total") > 0 ? page * 30 < data.int("total") : rows.count == 30
        return (rows.compactMap(CommunityRow.member), more ? String(page + 1) : "")
    }
}
extension CommunityRow {
    static func member(_ row: Object) -> CommunityRow? {
        guard row.int("mid") > 0 else { return nil }
        return CommunityRow(
            id: row.text("mid"), title: row.text("uname"), detail: row.text("sign"), mid: row.int("mid"),
            avatar: https(row.text("face")))
    }
}

@MainActor final class FollowStore: ObservableObject {
    @Published var tags = [FollowTag]()
    @Published var selected = Set<Int>()
    @Published var special = false
    @Published var loaded = false
    @Published var name = ""
    @Published var rename: FollowTag?
    @Published var removal: FollowTag?
    @Published var confirm = false
    @Published var changes = false
    @Published var error: String?
    @Published var busy = false
    @Published var result: String?
    @Published var page = 0
    @Published var more = false
    @Published var people = [CommunityRow]()
    @Published var mode = 0
    let api = BiliService.shared
    func load(_ target: Int?) async throws {
        let groups = try await api.followTags()
        tags = groups.filter(\.custom)
        if let target {
            let relation = try await api.request("/x/relation", ["fid": "\(target)"]).object("data")
            guard [2, 6].contains(relation.int("attribute")) else { throw ClientError("请先关注这位用户") }
            selected = Set((relation["tag"] as? [Int] ?? []).filter { $0 != 0 && $0 != -10 })
            special = relation.int("special") == 1
        }
        changes = false
        loaded = true
    }
    func run(_ task: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        result = nil
        Task {
            defer { busy = false }
            do { try await task() } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func move(_ src: Int, to destination: Int) {
        tags.swapAt(src, destination)
        changes = true
    }
    func links(_ mid: Int, reset: Bool) {
        guard reset || more else { return }
        run {
            if reset {
                self.page = 0
                self.more = false
                self.people = []
            }
            let path = self.mode == 0 ? "same/followings" : "followings/followed_upper"
            let response = try await self.api.request(
                "/x/relation/" + path, ["pn": "\(self.page+1)", "vmid": "\(mid)", "web_location": "333.789"],
                referer: "https://space.bilibili.com/\(mid)"
            ).object("data")
            var ids = Set(self.people.map(\.mid))
            let rows = response.items("list").compactMap(CommunityRow.member).filter { ids.insert($0.mid).inserted }
            self.people += rows
            self.page += 1
            self.more = !rows.isEmpty && self.people.count < response.int("total")
        }
    }
}

struct FollowEditor: View {
    @ObservedObject var library: Library
    let member: CommunityRow?
    let updated: () -> Void
    @StateObject private var state = FollowStore()
    @Environment(\.closePanel) private var closePanel

    func save(_ edit: FollowEdit, finish: Bool = false) {
        guard let user = library.account?.mid else {
            state.error = "请先登录"
            return
        }
        state.run {
            try await state.api.editFollow(edit, user: user)
            guard user == library.account?.mid else { return }
            state.name = ""
            state.rename = nil
            updated()
            if finish {
                closePanel()
                return
            }
            state.result = "已保存"
            try await state.load(member?.mid)
        }
    }
    var main: some View {
        VStack {
            HStack {
                Text(member.map { "设置分组 · " + $0.title } ?? "管理关注分组").font(.headline)
                Spacer()
                Button("关闭") { closePanel() }.keyboardShortcut(.cancelAction)
            }
            if let error = state.error {
                Text(error).foregroundStyle(.red)
                Button("重新载入") { state.run { try await state.load(member?.mid) } }
            }
            if let result = state.result { Text(result).foregroundStyle(.secondary) }
            if state.busy { ProgressView().controlSize(.small) }
            if state.loaded {
                if let member {
                    HStack {
                        Button(state.special ? "取消特别关注" : "设为特别关注") { save(.special(member.mid, !state.special)) }
                            .disabled(state.changes)
                        Spacer()
                        Button("恢复默认分组") {
                            state.selected = []
                            state.changes = true
                        }
                        Button("保存分组") { save(.assign(member.mid, state.selected), finish: true) }.disabled(
                            !state.changes
                        ).hoverButtons(.borderedProminent)
                    }
                    List(state.tags) { group in
                        Toggle(
                            group.name,
                            isOn: Binding(
                                get: { state.selected.contains(group.id) },
                                set: { on in
                                    if on { state.selected.insert(group.id) } else { state.selected.remove(group.id) }
                                    state.changes = true
                                }))
                    }
                    if state.tags.isEmpty { Text("可在「关注 → 管理分组」中新建自定义分组。") }
                } else {
                    groups
                }
            }
        }.padding(18).frame(idealWidth: 470, idealHeight: 429).disabled(state.busy)
    }
    var groups: some View {
        VStack {
            HStack {
                TextField(state.rename == nil ? "新分组名称" : "分组名称", text: $state.name).pointerHighlight()
                if state.rename != nil {
                    Button("取消") {
                        state.rename = nil
                        state.name = ""
                    }
                }
                Button(state.rename == nil ? "新建" : "保存名称") {
                    let name = state.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let target = state.rename { save(.rename(target.id, name)) } else { save(.add(name)) }
                }.disabled(state.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.disabled(state.changes)
            List {
                ForEach(Array(state.tags.enumerated()), id: \.element.id) { index, item in
                    HStack {
                        Text(item.name)
                        Text("\(item.count)").foregroundStyle(.secondary)
                        Spacer()
                        Button("改名") {
                            state.name = item.name
                            state.rename = item
                        }.disabled(state.changes)
                        Button("上移", systemImage: "chevron.up") { state.move(index, to: index - 1) }.labelStyle(
                            .iconOnly
                        ).disabled(index == 0)
                        Button("下移", systemImage: "chevron.down") { state.move(index, to: index + 1) }.labelStyle(
                            .iconOnly
                        ).disabled(index + 1 == state.tags.count)
                        Button("删除", role: .destructive) {
                            state.removal = item
                            state.confirm = true
                        }.disabled(state.changes)
                    }.hoverButtons(.borderless)
                }
            }
            Button("保存排序") { save(.order(state.tags.map(\.id))) }.disabled(!state.changes)
        }
        .confirmationDialog("确认删除该分组？", isPresented: $state.confirm, presenting: state.removal) { tag in
            Button("删除「\(tag.name)」", role: .destructive) { save(.delete(tag.id)) }
        }
    }
    var body: some View {
        main.onAppear { state.run { try await state.load(member?.mid) } }.panelCloseDisabled(state.busy)
    }
}
struct MutualView: View {
    @ObservedObject var library: Library
    let mid: Int
    @StateObject private var state = FollowStore()
    var body: some View {
        SocialChild(title: "关注关系") {
            VStack {
                Picker("关系", selection: $state.mode) {
                    Text("共同关注").tag(0)
                    Text("我关注的人中也关注了 TA").tag(1)
                }.pointerHighlight().labelsHidden().pickerStyle(.segmented).disabled(state.busy)
                    .onChange(of: state.mode) { _, _ in state.links(mid, reset: true) }
                if state.busy && state.people.isEmpty { ProgressView().controlSize(.small) }
                if let error = state.error {
                    SocialPageFailure(message: error) { state.links(mid, reset: state.page == 0) }
                }
                List {
                    ForEach(state.people) { row in
                        Button {
                            library.show(.author(row.mid))
                        } label: {
                            HStack {
                                Avatar(url: row.avatar, diameter: 38)
                                Text(row.title)
                                Spacer()
                                Text(row.detail).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.hoverButtons(.plain)
                    }
                    if !state.busy && state.people.isEmpty && state.error == nil { Text("暂无相关用户") }
                }.automaticPaging(
                    id: "\(mid)/\(state.mode)", more: state.more, busy: state.busy, error: state.error
                ) { state.links(mid, reset: false) }
                .pullToRefresh(id: [mid, state.mode], enabled: !state.busy) { state.links(mid, reset: true) }
            }.padding().onAppear { state.links(mid, reset: true) }
        }
    }
}
