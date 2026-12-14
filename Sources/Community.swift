import SwiftUI

enum Community: String, CaseIterable, Identifiable {
    case sessions = "私信"
    case reply = "回复我的"
    case at = "提到我"
    case likes = "收到的赞"
    case system = "系统通知"
    case following = "关注"
    case fans = "粉丝"
    case blocked = "黑名单"
    var id: String { rawValue }
    var social: Bool { [.following, .fans, .blocked].contains(self) }
}

struct CommunityRow: Identifiable {
    let id: String
    var title: String
    let detail: String
    var mid = 0
    var avatar = ""
    var link = ""
    var likes = 0
    var pinned = false
    var silenced = false
    var unread = 0
    var seq = ""
    var notificationType = 0
    var oid = 0
    var timestamp: Date?

    mutating func applyChatCard(_ card: Object) {
        if !card.text("name").isEmpty { title = card.text("name") }
        // Some official sessions have a picture only in account_info.pic_url.
        if !card.text("face").isEmpty { avatar = https(card.text("face")) }
    }
}
struct ChatLine: Identifiable {
    let id: String
    let content: String
    let sender: Int
    let date: Date
    let sequence: String
    let order: UInt64
    let key: String
    let picture: String
    let type: Int
    let target: String
    let card: SocialMessageCard?
    let link: SocialLink?
    var withdrawn: Bool
    init(_ value: Object) {
        sequence = value.text("msg_seqno")
        order = UInt64(sequence) ?? 0
        key = value.text("msg_key")
        id = key.isEmpty ? "seq-" + sequence : key
        sender = value.int("sender_uid")
        date = Date(timeIntervalSince1970: TimeInterval(value.int("timestamp")))
        type = value.int("msg_type")
        let raw = value.text("content")
        let info = value["content"] as? Object ?? SocialMessageCard.decode(raw) ?? [:]
        let referenced =
            info.text("msg_key").isEmpty
            ? raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) : info.text("msg_key")
        target = (type == 5 || type == 8) && UInt64(referenced) != nil ? referenced : ""
        withdrawn = value.int("msg_status") == 1
        card = SocialMessageCard(type, info: info, sender: sender)
        let image = https(info.text("url"))
        // Load only Bilibili-hosted attachments from untrusted message bodies.
        if [2, 6].contains(type), let url = URL(string: image), url.scheme == "https",
            url.host?.hasSuffix(".hdslb.com") == true
        {
            picture = image
        } else {
            picture = ""
        }
        let values = ["content", "title", "text", "desc", "description", "attach_msg"].map(info.text).filter {
            !$0.isEmpty
        }
        if let card {
            content = card.summary.isEmpty ? "[" + card.label + "]" : card.summary
        } else if type == 2 || type == 6 {
            content = type == 6 ? "[自定义表情]" : "[图片]"
        } else if type == 5 {
            content = "撤回了一条消息"
        } else if !values.isEmpty {
            content = values.joined(separator: "\n")
        } else {
            content = "[消息类型 \(type)]"
        }
        if card != nil || withdrawn || [2, 5, 6, 8].contains(type) {
            link = nil
        } else {
            link =
                [info.text("jump_url"), info.text("jumpUrl"), info.text("url"), info.text("bvid"), content].lazy
                .compactMap(SocialLink.init).first
        }
    }
    static func merge(_ current: [ChatLine], _ incoming: [Object]) -> [ChatLine] {
        guard !incoming.isEmpty else { return current }
        var changed = [String: ChatLine]()
        for item in incoming {
            let line = ChatLine(item)
            changed[line.id] = line
        }
        var ordered = [ChatLine]()
        ordered.reserveCapacity(current.count + incoming.count)
        var recalled = Set<String>()
        for line in current {
            if !line.target.isEmpty { recalled.insert(line.target) }
            if line.withdrawn { changed[line.id]?.withdrawn = true }
        }
        for line in changed.values where !line.target.isEmpty { recalled.insert(line.target) }
        let batch = changed.values.sorted { $0.order < $1.order }
        var j = 0
        for old in current where changed[old.id] == nil {
            while j < batch.count && batch[j].order < old.order {
                ordered.append(batch[j])
                j += 1
            }
            ordered.append(old)
        }
        ordered.append(contentsOf: batch.dropFirst(j))
        if !recalled.isEmpty {
            for i in ordered.indices where recalled.contains(ordered[i].key) { ordered[i].withdrawn = true }
        }
        return ordered
    }
}

extension BiliService {
    func people(_ kind: Community, user: Int, page: Int, cursor: String) async throws -> ([CommunityRow], String) {
        var rows = [CommunityRow]()
        if kind.social { return try await contactsPage(kind, owner: user, page: page) }
        if kind == .sessions { return try await sessionRows(.recent, cursor: cursor) }
        let ref = "https://message.bilibili.com/"
        var params = ["platform": "web", "mobi_app": "web", "build": "0", "web_location": "333.40164"]
        if kind == .system {
            if !cursor.isEmpty { params["cursor"] = cursor }
            params["page_size"] = "20"
            let entries = try await request(
                "/x/sys-msg/query_notify_list", params, host: "message.bilibili.com", referer: ref
            ).items("data")
            return (
                entries.map(CommunityRow.systemNotification),
                entries.count == 20 ? entries.last?.text("cursor") ?? "" : ""
            )
        }
        let channel = kind == .reply ? "reply" : kind == .at ? "at" : "like"
        let tokens = cursor.split(separator: ",")
        if tokens.count == 2 {
            params["id"] = String(tokens[0])
            params[channel + "_time"] = String(tokens[1])
        }
        let data = try await request("/x/msgfeed/" + channel, params, referer: ref).object("data")
        let group = kind == .likes ? data.object("total") : data
        let next = group.object("cursor")
        rows = group.items("items").map { entry in
            let sender = entry.items("users").first ?? entry.object("user")
            let item = entry.object("item")
            let desc = ["source_content", "target_reply_content", "title", "desc", "target_name"].map(item.text)
                .filter { !$0.isEmpty }.joined(separator: " · ").decodingHTMLEntities()
            return CommunityRow(
                id: entry.text("id"), title: sender.text("nickname"), detail: desc, mid: sender.int("mid"),
                avatar: https(sender.text("avatar")),
                link: item.text("native_uri").isEmpty ? https(item.text("uri")) : item.text("native_uri"),
                likes: entry.int("counts"),
                silenced: entry.int("notice_state") == 1, notificationType: item.int("business_id"),
                oid: item.int("subject_id"))
        }
        return (rows, next.int("is_end") != 1 && next.int("id") > 0 ? next.text("id") + "," + next.text("time") : "")
    }
}

enum ChatSubmission {
    case text(String)
    case image(URL)
    case revoke(ChatLine)
}

@MainActor struct SocialAccount {
    let library: Library
    let user: Int
    func check() throws {
        try Task.checkCancellation()
        guard user > 0, library.account?.mid == user else { throw ClientError("账号已切换，请重新打开会话") }
    }
}

struct SocialPageFailure: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        HStack {
            Text(message).foregroundStyle(.red)
            Button("重试", action: retry).hoverButtons(.borderless)
        }
    }
}

@MainActor final class PeopleModel: ObservableObject {
    var visibleLine: String?
    var nearLatest = true
    private(set) var entriesVersion = 0
    @Published var entries = [CommunityRow]() { didSet { entriesVersion &+= 1 } }
    @Published var page = 0
    @Published var cursor = ""
    @Published var keyword = ""
    @Published var busy = false
    @Published var error: String?
    private(set) var linesVersion = 0
    @Published var lines = [ChatLine]() { didSet { linesVersion &+= 1 } }
    @Published var text = ""
    @Published var videos = [Video]()
    @Published var name = ""
    @Published var vip = false
    @Published var badges = MemberBadges()
    @Published var bio = ""
    @Published var avatar = ""
    @Published var stats = ""
    @Published var followed = false
    @Published var more = false
    @Published var pageError: String?
    @Published var tags = [FollowTag]()
    @Published var term = ""
    @Published var group: Int?
    @Published var frequent = false
    @Published var editor = false
    @Published var member: CommunityRow?
    @Published var relations = false
    @Published var settings = false
    @Published var scope: SocialInbox = .recent
    @Published var contacts = false
    @Published var ownerContacts = false
    @Published var contactKind: Community = .following
    @Published var groupChat: CommunityRow?
    @Published var isGroupChat = false
    @Published var dustbinCount = 0
    @Published var dustbinAction: DustbinAction = .read
    @Published var confirmDustbin = false
    @Published var reportLine: ChatLine?
    @Published var deleteRow: CommunityRow?
    @Published var confirm = false
    @Published var withdraw: ChatLine?
    @Published var photo: SocialTarget?
    @Published var attachment: URL?
    @Published var unread = [Community: Int]()
    @Published var notice: CommunityRow?
    @Published var countsError: String?
    @Published var channel: ChannelSection?
    var videoPosition = SpaceGridPage.Position()
    let api: BiliService
    init(api: BiliService = .shared) { self.api = api }

    func load(_ kind: Community, _ session: SocialAccount, reset: Bool = false) async {
        let mid = session.user
        guard !busy, reset || more else { return }
        busy = true
        error = nil
        pageError = nil
        if reset { more = false }
        let previousPage = page
        defer { busy = false }
        do {
            try session.check()
            let rows: [CommunityRow]
            let next: String
            if kind == .sessions {
                (rows, next) = try await api.sessionRows(scope, cursor: reset ? "" : cursor)
            } else if kind == .following {
                if reset || page == 0 {
                    let fetchedTags = try await api.followTags()
                    try session.check()
                    tags = fetchedTags
                    if let group, !tags.contains(where: { $0.id == group }) { self.group = nil }
                }
                (rows, next) = try await api.followingList(
                    user: mid, group: group, term: term, frequent: frequent, page: reset ? 1 : page + 1)
            } else {
                (rows, next) = try await api.people(
                    kind, user: mid, page: reset ? 1 : page + 1, cursor: reset ? "" : cursor)
            }
            try session.check()
            var ids = reset ? Set<String>() : Set(entries.map(\.id))
            let fresh = rows.filter { ids.insert($0.id).inserted }
            if reset {
                entries = fresh
                page = 0
            } else {
                entries += fresh
            }
            more = !next.isEmpty && (reset || next != cursor)
            cursor = next
            page += 1
            if kind == .sessions && scope != .groups && !fresh.isEmpty {
                let cards = try await api.chatMemberCards(fresh.map(\.id))
                try session.check()
                var resolved = entries
                for index in resolved.indices.suffix(fresh.count) {
                    let card = cards.object(resolved[index].id)
                    resolved[index].applyChatCard(card)
                }
                entries = resolved
            }
        } catch {
            guard !Task.isCancelled else { return }
            // Resolving session avatars can fail after the page itself was committed.
            if !reset && page == previousPage { pageError = error.localizedDescription }
            else { self.error = error.localizedDescription }
        }
    }
    func loadCounts(_ session: SocialAccount) async {
        countsError = nil
        do {
            try session.check()
            let data = try await api.socialUnread(privateMessages: false)
            try session.check()
            unread = [
                .likes: data.int("like"), .at: data.int("at"), .reply: data.int("reply"),
                .system: data.int("sys_msg"),
            ]
            let chats = try await api.socialUnread(privateMessages: true)
            try session.check()
            dustbinCount = chats.int("dustbin_unread")
            unread[.sessions] = chats.int("follow_unread") + chats.int("unfollow_unread")
        } catch { if !Task.isCancelled { countsError = error.localizedDescription } }
    }
    func mutate(_ row: CommunityRow, _ kind: Community, user: Int, action: ChatCommand? = nil, remove: Bool = false) {
        guard !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                if let action {
                    try await api.chatCommand(action, to: row.mid, user: user)
                } else {
                    try await api.notification(row, kind: kind, user: user, remove: remove)
                }
                guard let i = entries.firstIndex(where: { $0.id == row.id }) else { return }
                if remove {
                    entries.remove(at: i)
                } else if case .pin(let yes) = action {
                    entries[i].pinned = yes
                    let changed = entries.remove(at: i)
                    entries.insert(changed, at: yes ? 0 : entries.prefix(while: { $0.pinned }).count)
                } else if case .read = action {
                    entries[i].unread = 0
                } else {
                    entries[i].silenced.toggle()
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    func chat(_ mid: Int, session: SocialAccount, earlier: Bool = false, action: ChatSubmission? = nil) async {
        guard !busy, !earlier || more else { return }
        let user = session.user
        let group = isGroupChat
        busy = true
        error = nil
        if earlier { pageError = nil }
        defer { busy = false }
        do {
            try session.check()
            if let action {
                switch action {
                case .revoke(let revoke):
                    guard revoke.sender == user else { throw ClientError("只能撤回自己发送的消息") }
                    try await api.chatSend(.withdraw(revoke.key), to: mid, user: user, group: group)
                    try session.check()
                    if let i = lines.firstIndex(where: { $0.id == revoke.id }) { lines[i].withdrawn = true }
                case .image(let file):
                    let photo = try await api.uploadSocialPhoto(file, business: "im", user: user)
                    try session.check()
                    try await api.chatSend(.image(photo), to: mid, user: user, group: group)
                    try session.check()
                    if file == attachment { attachment = nil }
                case .text(let draft):
                    try await api.chatSend(.text(draft), to: mid, user: user, group: group)
                    try session.check()
                    if text == draft { text = "" }
                }
            }
            let cursor = earlier ? lines.first?.sequence ?? "" : ""
            let messages = try await api.chatHistory(mid, before: cursor, group: group, user: user)
            try session.check()
            let count = lines.count
            let merged = try await SocialDecode.messages(lines, messages)
            try session.check()
            lines = merged
            if earlier || page == 0 {
                more = messages.count >= 30 && count < lines.count && lines.first?.sequence != cursor
            }
            page += 1
        } catch {
            guard !Task.isCancelled, session.library.account?.mid == user else { return }
            if earlier { pageError = error.localizedDescription } else { self.error = error.localizedDescription }
        }
    }
    func author(_ mid: Int, refresh: Bool, profile: Bool = false) async {
        guard !busy, refresh || more else { return }
        busy = true
        error = nil
        if refresh {
            more = false
            term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        defer { busy = false }
        do {
            let next = refresh ? 1 : page + 1
            let search = term
            async let uploads = api.space(mid, search: search, page: next)
            if refresh && (name.isEmpty || profile) {
                let data = try await api.card(mid)
                try Task.checkCancellation()
                let card = data.object("card")
                vip = isActiveVIP(card)
                badges = MemberBadges(card)
                name = card.text("name")
                avatar = https(card.text("face"))
                bio = card.text("sign")
                followed = data.int("following") == 1
                stats = "粉丝 \(countText(data.int("follower")))  ·  投稿 \(countText(data.int("archive_count")))"
            }
            let result = try await uploads
            try Task.checkCancellation()
            var seen = refresh ? Set<String>() : Set(videos.map(\.id))
            let added = result.filter { seen.insert($0.id).inserted }
            if refresh {
                videoPosition = SpaceGridPage.Position()
                videos = added
            } else { videos += added }
            page = next
            more = !added.isEmpty && result.count >= 30
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct CommunityView: View {
    @ObservedObject var library: Library
    let kind: Community
    var body: some View {
        if let user = library.account?.mid {
            CommunityBrowser(library: library, user: user, initial: kind).id(user)
        } else {
            Text("请先登录")
        }
    }
}

private struct CommunityBrowser: View {
    let library: Library
    let user: Int
    private var selection: State<(Community, PeopleModel)>

    init(library: Library, user: Int, initial: Community) {
        self.library = library
        self.user = user
        selection = State(initialValue: (initial, PeopleModel(api: library.api)))
    }
    var body: some View {
        let (kind, model) = selection.wrappedValue
        AccountCommunityView(library: library, kind: kind, user: user, model: model) { page, scope in
            guard page != kind || scope != model.scope else { return }
            // Keep the counts, but isolate in-flight requests, filters and paging by folder.
            let next = PeopleModel(api: library.api)
            next.scope = scope
            next.unread = model.unread
            next.dustbinCount = model.dustbinCount
            selection.wrappedValue = (page, next)
        }.id(ObjectIdentifier(model))
    }
}

private struct AccountCommunityView: View {
    @AppStorage("trackpadActions") private var gestures = true
    @ObservedObject var library: Library
    let kind: Community
    let user: Int
    var session: SocialAccount { SocialAccount(library: library, user: user) }
    @ObservedObject var model: PeopleModel
    let select: (Community, SocialInbox) -> Void
    @AppStorage("socialHidePreview") var hidePreview = false
    @AppStorage("socialKeywords") var words = ""
    @StateObject private var projection = SocialProjection<CommunityRow>()
    var criteria: SocialProjectionKey {
        SocialProjectionKey(
            version: model.entriesVersion, words: kind.social ? "" : words,
            search: kind == .following ? "" : model.keyword, unread: kind == .sessions && model.scope == .unread)
    }
    var pagingID: String {
        "\(user)/\(kind.rawValue)/\(model.scope.rawValue)/\(model.group ?? 0)/\(model.frequent)/\(model.term)"
    }
    func reload() {
        Task {
            await model.load(kind, session, reset: true)
            if !kind.social { await model.loadCounts(session) }
        }
    }
    var heading: some View {
        HStack {
            Picker("类别", selection: Binding(get: { kind }, set: { library.show(.community($0), login: true) })) {
                ForEach(Community.allCases.filter(\.social)) { item in Text(item.rawValue).tag(item) }
            }.pointerHighlight().pickerStyle(.segmented).labelsHidden()
            Spacer()
            Button("搜索全部联系人", systemImage: "person.crop.circle.badge.magnifyingglass") { model.contacts = true }
            Button("刷新", systemImage: "arrow.clockwise") { reload() }.labelStyle(.iconOnly).disabled(model.busy)
        }
    }
    private func messages(compact: Bool) -> some View {
        HStack(spacing: 0) {
            if !compact {
                MessageNavigation(model: model, kind: kind, select: select)
                Divider()
            }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if compact {
                        MessageNavigation(model: model, kind: kind, select: select, compact: true)
                    } else {
                        Text(kind == .sessions ? model.scope.name : kind.rawValue).font(.title3.weight(.semibold))
                    }
                    Spacer(minLength: 0)
                    if model.scope == .dustbin { DustbinControls(model: model, user: user) }
                    Button("通讯录", systemImage: "person.2") { model.contacts = true }.help("通讯录")
                    Button("刷新", systemImage: "arrow.clockwise") { reload() }.disabled(model.busy).help("刷新")
                    Button("消息设置", systemImage: "gearshape") { model.settings = true }.help("消息设置")
                }.labelStyle(.iconOnly).padding(.horizontal, compact ? 12 : 20).frame(height: 54)
                if compact { MessageSearch(model: model).padding(.horizontal, 12).padding(.bottom, 10) }
                Divider()
                rows
            }
        }
    }
    private func clearFollowSearch() {
        model.keyword = ""
        if !model.term.isEmpty { model.term = ""; reload() }
    }
    var followHeading: some View {
        HStack {
            Picker("分组", selection: $model.group) {
                Text("全部关注").tag(Optional<Int>.none)
                ForEach(model.tags) { tag in Text("\(tag.name) · \(tag.count)").tag(Optional(tag.id)) }
            }.pointerHighlight().frame(maxWidth: 200).onChange(of: model.group) { _, _ in reload() }.disabled(!model.term.isEmpty)
            Picker("排序", selection: $model.frequent) {
                Text("最近关注").tag(false)
                Text("最常访问").tag(true)
            }.pointerHighlight().frame(maxWidth: 156).onChange(of: model.frequent) { _, _ in reload() }.disabled(!model.term.isEmpty)
            LocalSearchField("搜索全部关注", text: $model.keyword, onExit: clearFollowSearch).pointerHighlight().onSubmit {
                model.term = model.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                reload()
            }
            if !model.term.isEmpty {
                Button("清除", systemImage: "xmark.circle", action: clearFollowSearch).labelStyle(.iconOnly)
            }
            Button("管理分组") {
                model.member = nil
                model.editor = true
            }
        }.disabled(model.busy)
    }
    func open(_ row: CommunityRow) {
        if kind == .sessions {
            if model.scope == .groups { model.groupChat = row } else { library.show(.chat(row.mid, row.title)) }
        } else if kind.social {
            library.show(.author(row.mid))
        } else {
            model.notice = row
        }
    }
    private func confirmRemoval(_ row: CommunityRow) {
        model.deleteRow = row
        model.confirm = true
    }
    private func pin(_ row: CommunityRow) {
        model.mutate(row, kind, user: user, action: .pin(!row.pinned))
    }
    func actions(_ row: CommunityRow) -> some View {
        Group {
            if kind.social {
                if kind == .following {
                    Button("分组") {
                        model.member = row
                        model.editor = true
                    }
                }
                Button("私信") { library.show(.chat(row.mid, row.title)) }
                let action = kind == .following ? 2 : kind == .fans ? 7 : 6
                let name = kind == .following ? "取消关注" : kind == .fans ? "移除粉丝" : "解除屏蔽"
                Button(name) { library.show(.confirm(name, "确认对「\(row.title)」执行此操作？", .follow(row.mid, action))) }
            } else {
                Menu {
                    if kind == .sessions && model.scope == .groups {
                        Button("打开群聊") { model.groupChat = row }
                        Button(row.silenced ? "恢复群提醒" : "群免打扰") {
                            model.mutate(row, kind, user: user, action: .groupMute(!row.silenced))
                        }
                    } else {
                        if kind == .sessions {
                            Button(row.pinned ? "取消置顶" : "置顶会话") {
                                pin(row)
                            }
                            Button(row.silenced ? "恢复消息提醒" : "消息免打扰") {
                                model.mutate(row, kind, user: user, action: .mute(!row.silenced))
                            }
                            if row.unread > 0 && !row.seq.isEmpty {
                                Button("标记已读") { model.mutate(row, kind, user: user, action: .read(row.seq)) }
                            }
                        }
                        if kind == .likes {
                            Button(row.silenced ? "恢复此条通知" : "不再通知此条") { model.mutate(row, kind, user: user) }
                        }
                        if row.mid > 0 { Button("查看用户空间") { library.show(.author(row.mid)) } }
                        Divider()
                        Button(kind == .sessions ? "移除会话" : "删除通知", role: .destructive) {
                            confirmRemoval(row)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle())
                }.hoverMenus(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("更多操作").accessibilityLabel("更多操作")
            }
        }.disabled(model.busy)
    }
    func item(_ row: CommunityRow) -> some View {
        HStack(spacing: 10) {
            if kind.social {
                if !row.avatar.isEmpty {
                    ProfileAvatar(library: library, mid: row.mid, avatar: row.avatar, name: row.title, diameter: 42)
                        .hoverButtons(.plain)
                }
                Button { open(row) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.title).font(.headline).lineLimit(1)
                        Text(row.detail).foregroundStyle(.secondary).lineLimit(2)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.hoverButtons(.plain)
            } else {
                MessageSummary(row: row, kind: kind, group: model.scope == .groups, hidePreview: hidePreview,
                               open: { open(row) }, profile: { library.show(.author(row.mid)) })
            }
            actions(row)
        }.padding(.vertical, 5)
    }
    @ViewBuilder private var rows: some View {
        if let error = model.error { Text(error).foregroundStyle(.red) }
        if let error = model.countsError { Text("未读数获取失败 · " + error).font(.caption).foregroundStyle(.secondary) }
        if model.busy && model.entries.isEmpty { ProgressView().controlSize(.small) }
        List {
            let entries = projection.visible(model.entries, criteria)
            ForEach(entries) { row in
                item(row).swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if gestures && kind == .sessions && model.scope != .groups {
                        Button("移除会话", systemImage: "trash", role: .destructive) { confirmRemoval(row) }
                            .disabled(model.busy)
                        Button(row.pinned ? "取消置顶" : "置顶", systemImage: row.pinned ? "pin.slash" : "pin") {
                            pin(row)
                        }.tint(.orange).disabled(model.busy)
                    }
                }
            }
            if entries.isEmpty && projection.ready(criteria) && !model.busy && model.error == nil {
                if model.more { Text("当前页没有匹配的内容") }
                else if !model.keyword.isEmpty { Text("没有匹配的内容") }
                else if kind == .sessions { Text(model.scope == .unread ? "没有未读私信" : "暂无会话") }
                else { Text(kind.social ? "暂无内容" : "暂无通知") }
            }
            if let error = model.pageError {
                SocialPageFailure(message: error) { Task { await model.load(kind, session) } }
            }
        }.automaticPaging(
            id: pagingID, more: model.more, busy: model.busy || !projection.ready(criteria), error: model.pageError
        ) { Task { await model.load(kind, session) } }
        .pullToRefresh(id: pagingID, enabled: !model.busy) { reload() }
    }
    var body: some View {
        Group {
            if kind.social {
                VStack {
                    heading
                    if kind == .following { followHeading }
                    rows
                }.padding()
            } else {
                GeometryReader { space in messages(compact: space.size.width < 660) }
            }
        }.task {
            if model.page == 0 { await model.load(kind, session, reset: true) }
        }.task {
            if !kind.social && model.unread[.sessions] == nil { await model.loadCounts(session) }
        }
        .task(id: criteria) { await projection.refresh(model.entries, criteria) }
        .childWindow("通讯录", isPresented: $model.contacts) {
            SocialChild(title: "通讯录") {
                SocialContactPicker(
                    library: library, selection: .constant([]), initial: kind.social ? kind : .following,
                    browse: true, includeBlocked: true
                ).padding()
            }
        }
        .childWindow("群聊", item: $model.groupChat) { room in
            SocialChild(title: room.title) {
                Dialogue(library: library, mid: room.mid, name: room.title, groupMode: true)
            }
        }
        .childWindow("关注分组", isPresented: $model.editor) {
            FollowEditor(library: library, member: model.member, updated: reload)
        }
        .childWindow("消息设置", isPresented: $model.settings) {
            MessagePreferences(library: library, initial: InboxNoticeScope(kind))
        }
        .childWindow("通知详情", item: $model.notice) { row in
            SocialChild(title: kind.rawValue) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(row.title).font(.title2.bold())
                    if kind == .likes && row.likes > 1 {
                        SocialPeopleList(library: library, card: row).frame(minHeight: 225)
                    }
                    ScrollView {
                        Text(row.detail).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack {
                        if let link = SocialLink(row.link) ?? SocialLink(row.detail) {
                            Button("查看相关内容") { link.open(library) }
                        }
                        if row.oid > 0 && row.notificationType > 0 {
                            Button("查看评论") { library.show(.repliesFor(row.notificationType, row.oid, row.title)) }
                        }
                        if row.mid > 0 { Button("查看空间") { library.show(.author(row.mid)) } }
                    }
                }.padding()
            }
        }
        .alert(kind == .sessions ? "移除会话？" : "删除这条通知？", isPresented: $model.confirm) {
            Button("取消", role: .cancel) {}
            Button("确认", role: .destructive) {
                if let row = model.deleteRow { model.mutate(row, kind, user: user, remove: true) }
            }
        } message: {
            Text(model.deleteRow?.title ?? "")
        }
    }
}

struct Dialogue: View {
    @ObservedObject var library: Library
    let mid: Int
    let name: String
    var groupMode = false
    var body: some View {
        if let user = library.account?.mid {
            AccountDialogue(library: library, mid: mid, name: name, groupMode: groupMode, user: user,
                            model: PeopleModel(api: library.api)).id(user)
        } else {
            Text("请先登录")
        }
    }
}

private struct AccountDialogue: View {
    @FocusState private var composing: Bool
    @ObservedObject var library: Library
    let mid: Int
    let name: String
    let groupMode: Bool
    let user: Int
    var session: SocialAccount { SocialAccount(library: library, user: user) }
    @StateObject var model = PeopleModel()
    @AppStorage("socialHideImages") var hideImages = false
    @AppStorage("socialKeywords") var words = ""
    @AppStorage("socialRefresh") var refresh = false
    @StateObject private var projection = SocialProjection<ChatLine>()
    var criteria: SocialProjectionKey {
        SocialProjectionKey(version: model.linesVersion, words: words, hideImages: hideImages, chatOwner: user)
    }
    @ViewBuilder func content(_ line: ChatLine, mine: Bool) -> some View {
        if line.withdrawn {
            Text("消息已撤回").font(.callout).foregroundStyle(.secondary)
        } else if let card = line.card {
            SocialMessageCardView(library: library, model: model, card: card)
        } else if !line.picture.isEmpty {
            Button {
                model.photo = SocialTarget(id: line.picture, name: "图片")
            } label: {
                Cover(url: line.picture, width: 460).frame(width: 204, height: 142).clipShape(.rect(cornerRadius: 12))
            }.hoverButtons(.plain)
        } else {
            Text(line.content).textSelection(.enabled).padding(10)
                .background(
                    mine ? Color.bili.opacity(0.18) : Color.primary.opacity(0.07), in: .rect(cornerRadius: 12))
            if let link = line.link { Button("查看分享") { link.open(library) } }
        }
    }
    func bubble(_ line: ChatLine) -> some View {
        let mine = line.sender == library.account?.mid
        return HStack {
            if mine { Spacer(minLength: 60) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                HStack {
                    Text(line.date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(
                        .secondary)
                    if groupMode && !mine {
                        Button("UID \(line.sender)") { library.show(.author(line.sender)) }.controlSize(.small)
                    }
                    if mine && !line.withdrawn && !line.key.isEmpty && Date().timeIntervalSince(line.date) < 120 {
                        Button("撤回") {
                            model.withdraw = line
                            model.confirm = true
                        }.controlSize(.small).disabled(model.busy)
                    }
                }
                content(line, mine: mine)
                    .pointerHighlight().contextMenu {
                        if !line.withdrawn {
                            Button("复制内容") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(
                                    line.picture.isEmpty ? line.content : line.picture, forType: .string)
                            }
                            if !mine && !groupMode && line.sender == mid && !line.key.isEmpty {
                                Button("举报这条私信…") { model.reportLine = line }
                            }
                        }
                    }
            }
            if !mine { Spacer(minLength: 60) }
        }.id(line.id)
    }
    var transcript: some View {
        let lines = projection.visible(model.lines, criteria)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 13) {
                    if let error = model.pageError {
                        SocialPageFailure(message: error) { Task { await model.chat(mid, session: session, earlier: true) } }
                    }
                    ForEach(lines) { line in bubble(line) }
                }.scrollTargetLayout()
            }
            .scrollPosition(id: $model.visibleLine, anchor: .top)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY <= 48
            } action: { _, value in model.nearLatest = value }
            .automaticPaging(
                id: "\(user)/\(groupMode)/\(mid)", more: model.more, busy: model.busy || !projection.ready(criteria),
                error: model.pageError, edge: .top
            ) { Task { await model.chat(mid, session: session, earlier: true) } }
            .onChange(of: lines.last?.id) { previous, id in
                if let id, previous == nil || model.nearLatest || lines.last?.sender == user {
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
        }
    }
    private func sendMessage() {
        let draft = model.text
        Task { await model.chat(mid, session: session, action: .text(draft)) }
    }
    var composer: some View {
        VStack {
            if let file = model.attachment {
                HStack {
                    Text(file.lastPathComponent).lineLimit(1)
                    Button("取消") { model.attachment = nil }
                    Button(groupMode ? "发送群图片" : "发送图片") {
                        Task { await model.chat(mid, session: session, action: .image(file)) }
                    }
                    .hoverButtons(.borderedProminent)
                }
            }
            HStack {
                SocialEmojiButton(text: $model.text, business: "reply")
                Button("选择图片", systemImage: "photo") {
                    if let file = pickSocialPhoto().first { model.attachment = file }
                }.labelStyle(.iconOnly)
                TextField(groupMode ? "发给应援团 \(name)" : "发给 \(name) · UID \(mid)", text: $model.text, axis: .vertical).pointerHighlight()
                    .lineLimit(1...5).focused($composing)
                Button(groupMode ? "发送群消息" : "发送私信", action: sendMessage)
                    .hoverButtons(.borderedProminent)
                    .background { if composing { SocialInput(send: sendMessage) } }
                    .disabled(model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.disabled(model.busy || library.account == nil || model.isGroupChat != groupMode)
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if !groupMode {
                    Button("会话列表", systemImage: "bubble.left.and.bubble.right") {
                        library.show(.community(.sessions), login: true)
                    }.labelStyle(.iconOnly).help("会话列表")
                    Button { library.show(.author(mid)) } label: {
                        Text(verbatim: name).font(.title3.weight(.semibold)).lineLimit(1)
                    }.hoverButtons(.plain).help("查看用户空间")
                } else {
                    Text(name).font(.title3.weight(.semibold)).lineLimit(1)
                }
                Spacer()
                Button("刷新", systemImage: "arrow.clockwise") {
                    Task { await model.chat(mid, session: session) }
                }.labelStyle(.iconOnly).disabled(model.busy).help("刷新")
                if !groupMode {
                    Button("会话设置", systemImage: "gearshape") { model.settings = true }
                        .labelStyle(.iconOnly).help("会话设置")
                }
            }.padding(.horizontal, 16).frame(height: 54)
            Divider()
            if let error = model.error { Text(error).foregroundStyle(.red).padding(8) }
            if model.busy && model.lines.isEmpty { ProgressView().controlSize(.small) }
            transcript.contentMargins(16, for: .scrollContent)
            Divider()
            composer.padding(12).background(.bar)
        }.task {
            model.isGroupChat = groupMode
            await model.chat(mid, session: session)
        }
        .task(id: criteria) { await projection.refresh(model.lines, criteria) }
        .task(id: refresh) {
            while refresh && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                if model.error == nil { await model.chat(mid, session: session) }
            }
        }
        .childWindow("会话设置", isPresented: $model.settings) { ChatSettings(library: library, mid: mid, name: name) }
        .childWindow("私信图片", item: $model.photo) { SocialPhotoViewer(source: $0.id) }
        .childWindow("举报私信", item: $model.reportLine) { line in
            SocialReportView(library: library, mid: mid, name: name, line: line)
        }
        .alert("撤回已发消息？", isPresented: $model.confirm) {
            Button("取消", role: .cancel) {}
            Button("撤回", role: .destructive) {
                if let line = model.withdraw {
                    Task { await model.chat(mid, session: session, action: .revoke(line)) }
                }
            }
        }
    }
}

struct SpaceEmptyState: View {
    let title: String
    let icon: String
    var body: some View {
        ViewThatFits(in: .vertical) {
            ContentUnavailableView(title, systemImage: icon)
            Text(title).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AuthorView: View {
    @ObservedObject var library: Library
    let mid: Int
    @StateObject private var model: PeopleModel
    @StateObject private var catalog: CatalogModel

    init(library: Library, mid: Int, api: BiliService = .shared) {
        self.library = library
        self.mid = mid
        _model = StateObject(wrappedValue: PeopleModel(api: api))
        _catalog = StateObject(wrappedValue: CatalogModel(api: api))
    }

    private var profile: some View {
        HStack(spacing: 14) {
            Avatar(url: model.avatar, diameter: 64, badge: model.badges.avatar)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    MemberName(name: model.name, vip: model.vip, level: model.badges.level).font(.title2.bold()).lineLimit(1)
                    Text("UID \(String(mid))").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !model.stats.isEmpty { Text(model.stats).font(.callout).lineLimit(1) }
                if !model.bio.isEmpty {
                    Text(model.bio).foregroundStyle(.secondary).lineLimit(2).font(.callout).help(model.bio)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if library.account?.mid != mid {
                Button(model.followed ? "取消关注" : "关注") {
                    let followed = model.followed
                    if library.account == nil { library.showLogin = true }
                    else {
                        library.perform(.follow(mid, followed ? 2 : 1), "已更新关注状态") { model.followed = !followed }
                    }
                }.disabled(model.name.isEmpty)
                Button("私信") { library.show(.chat(mid, model.name), login: true) }
            }
            Button("动态") { library.show(.dynamics(mid)) }
            Button("收藏") { library.show(.shelves(mid)) }
            if library.account != nil {
                Menu("更多", systemImage: "ellipsis.circle") {
                    Button("关注关系") { model.relations = true }
                    Button("查看关注列表") {
                        model.contactKind = .following
                        model.ownerContacts = true
                    }
                    Button("查看粉丝列表") {
                        model.contactKind = .fans
                        model.ownerContacts = true
                    }
                    if model.followed { Button("设置分组与特别关注") { model.editor = true } }
                }.labelStyle(.iconOnly).menuIndicator(.hidden).help("更多")
            }
        }.fixedSize()
    }

    private func clearVideoSearch() {
        model.keyword = ""
        if !model.term.isEmpty { reloadVideos() }
    }
    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            LocalSearchField("搜索投稿", text: $model.keyword, onExit: clearVideoSearch).textFieldStyle(.plain)
                .onSubmit { reloadVideos() }
            if !model.keyword.isEmpty || !model.term.isEmpty {
                Button(action: clearVideoSearch) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain).help("清空搜索")
            }
        }
        .padding(.horizontal, 10).frame(height: 28)
        .background(.quaternary.opacity(0.45), in: .capsule)
        .disabled(model.busy)
    }

    private func select(_ channel: ChannelSection?) {
        guard channel != model.channel else { return }
        model.channel = channel
        if let channel { catalog.navigate(.channel(mid, channel)) }
    }
    private func tab(_ channel: ChannelSection?) -> some View {
        let active = model.channel == channel
        return Button {
            select(channel)
        } label: {
            Text(channel?.rawValue ?? "视频")
                .font(.body.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? Color.bili : Color.primary)
                .padding(.horizontal, 10).frame(height: 36)
                .contentShape(Rectangle())
                .overlay(alignment: .bottom) {
                    if active { Capsule().fill(Color.bili).frame(height: 3).padding(.horizontal, 9) }
                }
        }.buttonStyle(.plain)
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var tabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    tab(nil).id(0)
                    ForEach(ChannelSection.allCases) { channel in tab(channel) }
                }.padding(.horizontal, 12)
            }.fixedSize(horizontal: false, vertical: true)
                .onChange(of: model.channel) { _, channel in
                    if let channel { proxy.scrollTo(channel) } else { proxy.scrollTo(0) }
                }
        }
    }

    private func reloadVideos() {
        Task { await model.author(mid, refresh: true) }
    }
    private func nextPage() {
        Task { await model.author(mid, refresh: false) }
    }
    private func refresh() {
        if model.channel == nil { Task { await model.author(mid, refresh: true, profile: true) } }
        else { catalog.load() }
    }
    @ViewBuilder private var videos: some View {
        if let error = model.error {
            SocialPageFailure(message: error) {
                if model.more { nextPage() } else { reloadVideos() }
            }.padding(.horizontal, 20)
        }
        if model.videos.isEmpty {
            if model.busy { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if model.error == nil {
                SpaceEmptyState(title: model.term.isEmpty ? "暂无投稿" : "未找到相关投稿", icon: "play.rectangle")
            }
        } else {
            VideoGrid(library: library, space: SpaceGridPage(
                videos: model.videos, position: model.videoPosition,
                more: model.more && !model.busy && model.error == nil, load: nextPage
            ))
            .overlay(alignment: .bottom) {
                if model.busy { ProgressView().controlSize(.small).padding(6).allowsHitTesting(false) }
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                profile
                actions
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 8)
            tabs
            Divider()
            VStack(spacing: 0) {
                if model.channel == nil {
                    search.padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 8)
                    VStack(spacing: 0) { videos }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .pullToRefresh(id: "\(mid)/\(model.term)", enabled: !model.busy) { refresh() }
                } else {
                    CatalogBody(library: library, model: catalog, inSpace: true)
                        .padding(.horizontal, 16).padding(.top, 8)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background {
                    SocialTabSwipe { direction in
                        let channels = ChannelSection.allCases
                        let index = (model.channel.flatMap { channels.firstIndex(of: $0) } ?? -1) + direction
                        if index == -1 { select(nil) }
                        else if channels.indices.contains(index) { select(channels[index]) }
                    }
                }
        }
        .task { await model.author(mid, refresh: true) }
        .preference(key: PanelControls.self, value: .init(refresh: refresh))
        .childWindow("空间联系人", isPresented: $model.ownerContacts) {
            SocialChild(title: model.name) {
                SocialContactPicker(
                    library: library, selection: .constant([]), browseOwner: mid, initial: model.contactKind,
                    browse: true
                ).padding()
            }
        }
        .childWindow("关注关系", isPresented: $model.relations) { MutualView(library: library, mid: mid) }
        .childWindow("关注分组", isPresented: $model.editor) {
            FollowEditor(
                library: library,
                member: CommunityRow(id: String(mid), title: model.name, detail: model.bio, mid: mid)
            ) {}
        }
    }
}
