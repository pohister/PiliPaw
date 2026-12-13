import SwiftUI

extension SocialLink {
    static func archive(_ aid: Int) -> SocialLink? {
        // Same 51-bit archive mapping as the upstream IdUtils.av2bv.
        guard aid > 0, aid < 1 << 51 else { return nil }
        let alphabet = Array("FcwAPNKTMug3GV5Lj7EJnHpWsx4tb8haYeviqBz6rkCy12mUSDQX9RdoZf".utf8)
        var id = Array("BV1000000000".utf8)
        var number = ((1 << 51) | aid) ^ 23_442_827_791_579
        var index = 11
        while number > 0 {
            id[index] = alphabet[number % 58]
            index -= 1
            number /= 58
        }
        id.swapAt(3, 9)
        id.swapAt(4, 7)
        return .video(String(decoding: id, as: UTF8.self))
    }
    static func native(_ url: URL) -> SocialLink? {
        guard url.scheme == "bilibili", let host = url.host,
            let id = url.pathComponents.compactMap(Int.init).first, id > 0
        else { return nil }
        switch host {
        case "article", "read": return .article(id)
        case "space": return .author(id)
        case "video": return archive(id)
        case "dynamic", "opus": return .post(String(id))
        case "live": return .video("live:\(id)")
        default: return nil
        }
    }
}

extension CommunityRow {
    static func systemNotification(_ row: Object) -> CommunityRow {
        let text = row.text("content")
        let wrapped = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? Object
        let rendered = wrapped?.text("web") ?? ""
        return CommunityRow(
            id: row.text("id"), title: row.text("title"), detail: rendered.isEmpty ? text : rendered,
            link: row.text("url"))
    }
}

@MainActor final class SocialPeoplePage: ObservableObject {
    @Published var items = [CommunityRow]()
    @Published var live = [CommunityRow]()
    @Published private(set) var directory = [CommunityRow]()
    private(set) var directoryPage: Int?
    private(set) var retryFromStart = false
    @Published var busy = false
    @Published var more = false
    @Published var error: String?
    @Published var term = ""
    private var offset = ""
    private var page = 0
    private let api: BiliService
    init(api: BiliService = .shared) { self.api = api }
    // The portal can end after only a handful of recently active people.
    // Continue horizontally through the account's full following list.
    func loadCreators(owner: Int) async {
        guard !busy else { return }
        if more { return await load(nil) }
        guard let page = directoryPage else { return }
        retryFromStart = false
        busy = true
        error = nil
        defer { busy = false }
        do {
            let (rows, next) = try await api.followingList(user: owner, group: nil, term: "", frequent: true, page: page)
            try Task.checkCancellation()
            directory += rows
            directoryPage = Int(next)
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    func load(_ card: CommunityRow?, reset: Bool = false, preserveTail: Bool = false) async {
        guard !busy, reset || more else { return }
        retryFromStart = reset
        busy = true
        error = nil
        defer { busy = false }
        do {
            let next = reset ? 1 : page + 1
            let rows: [CommunityRow]
            if let card {
                let data = try await api.request(
                    "/x/msgfeed/like_detail",
                    [
                        "card_id": card.id, "pn": "\(next)", "last_mid": reset ? "0" : items.last?.id ?? "0",
                        "platform": "web", "mobi_app": "web", "build": "0", "web_location": "333.40164",
                    ], referer: "https://message.bilibili.com/"
                ).object("data")
                rows = data.items("items").compactMap { entry in
                    let user = entry.object("user")
                    guard user.int("mid") > 0 else { return nil }
                    let date = Date(timeIntervalSince1970: TimeInterval(entry.int("like_time")))
                    return CommunityRow(
                        id: user.text("mid"), title: user.text("nickname"),
                        detail: date.formatted(date: .abbreviated, time: .shortened), mid: user.int("mid"),
                        avatar: https(user.text("avatar")))
                }
                more = data.object("page").int("is_end") == 0
            } else {
                let list: Object
                if reset {
                    let result = try await api.request(
                        "/x/polymer/web-dynamic/v1/portal", ["up_list_more": "1", "web_location": "333.1365"],
                        referer: "https://t.bilibili.com/"
                    ).object("data")
                    list = result.object("up_list")
                    if page == 0 { directoryPage = 1 }
                    live = result.object("live_users").items("items").compactMap { item in
                        guard item.int("room_id") > 0 else { return nil }
                        return CommunityRow(
                            id: item.text("room_id"), title: item.text("uname"), detail: item.text("title"),
                            mid: item.int("mid"), avatar: https(item.text("face")))
                    }
                } else {
                    list = try await api.request(
                        "/x/polymer/web-dynamic/v1/uplist",
                        ["offset": offset, "platform": "web", "web_location": "333.1365"],
                        referer: "https://t.bilibili.com/"
                    ).object("data")
                }
                rows = list.items("items").compactMap { item in
                    guard item.int("mid") > 0 else { return nil }
                    return CommunityRow(
                        id: item.text("mid"), title: item.text("uname"),
                        detail: "", mid: item.int("mid"),
                        avatar: https(item.text("face")), unread: item.int("has_update"))
                }
                if reset && preserveTail && page > 1 && list.int("has_more") == 1 {
                    // A new first page can reorder recently active creators.
                    // Keep the cursor of the last page already browsed.
                    var ids = Set<Int>()
                    items = (rows + items).filter { ids.insert($0.mid).inserted }
                    return
                }
                more = list.int("has_more") == 1 && !list.text("offset").isEmpty && (reset || offset != list.text("offset"))
                offset = list.text("offset")
            }
            try Task.checkCancellation()
            page = next
            if reset { items = [] }
            var seen = Set(items.map(\.id))
            let fresh = rows.filter { seen.insert($0.id).inserted }
            items += fresh
            if fresh.isEmpty || (card != nil && items.count >= (card?.likes ?? 0)) { more = false }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct SocialPeopleList: View {
    @ObservedObject var library: Library
    let card: CommunityRow
    @StateObject private var state = SocialPeoplePage()
    func matches(_ row: CommunityRow) -> Bool {
        state.term.isEmpty || row.title.localizedCaseInsensitiveContains(state.term)
    }
    func row(_ item: CommunityRow) -> some View {
        HStack {
            ProfileAvatar(library: library, mid: item.mid, avatar: item.avatar, name: item.title)
                .hoverButtons(.plain)
            Button { library.show(.author(item.mid)) } label: {
                HStack {
                    Text(item.title)
                    Spacer()
                    Text(item.detail).foregroundStyle(.secondary).lineLimit(1)
                }.contentShape(Rectangle())
            }.hoverButtons(.plain)
        }
    }
    var body: some View {
        VStack {
            HStack {
                TextField("筛选已加载用户", text: $state.term).localSearchTarget().pointerHighlight()
                Button("刷新", systemImage: "arrow.clockwise") { Task { await state.load(card, reset: true) } }
                    .labelStyle(.iconOnly).disabled(state.busy)
            }
            if let error = state.error {
                SocialPageFailure(message: error) { Task { await state.load(card, reset: !state.more) } }
            }
            if state.busy && state.items.isEmpty { ProgressView().controlSize(.small) }
            List {
                Section("点赞用户") {
                    ForEach(state.items.filter(matches)) { item in row(item) }
                    if state.items.isEmpty && state.error == nil && !state.busy { Text("暂无内容") }
                }
            }.automaticPaging(
                id: "\(library.account?.mid ?? 0)/\(card.id)", more: state.more, busy: state.busy, error: state.error
            ) { Task { await state.load(card) } }
            .pullToRefresh(id: card.id, enabled: !state.busy) {
                Task { await state.load(card, reset: true) }
            }
        }.padding().task { await state.load(card, reset: true) }
    }
}
