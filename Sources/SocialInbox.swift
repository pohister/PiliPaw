import SwiftUI

enum SocialInbox: Int, CaseIterable {
    case recent = 1
    case others = 2
    case groups = 3
    case dustbin = 5
    case unread = 0
    var name: String {
        switch self {
        case .recent: "全部私信"
        case .others: "未关注人"
        case .groups: "应援团"
        case .dustbin: "被拦截"
        case .unread: "未读"
        }
    }
    func query(cursor: String) -> [String: String] {
        let kind = self == .unread ? 1 : rawValue
        var params = [
            "session_type": String(kind), "group_fold": "1", "unfollow_fold": kind == 1 ? "0" : "1", "sort_rule": "2",
            "mobi_app": "web", "build": "0", "size": "20",
        ]
        if !cursor.isEmpty { params["end_ts"] = cursor }
        return params
    }
}

enum SocialPreferenceSource: String, CaseIterable {
    case general = "消息接收"
    case limits = "功能权限"
    case words = "账号屏蔽词"
    case protection = "防骚扰"
    var path: String {
        switch self {
        case .general: "/link_setting/v1/link_setting/get"
        case .limits: "/link_setting/v1/link_setting/get_sys_setting"
        case .words: "/x/im/link_setting/get_block_words"
        case .protection: "/x/im/anti_disturb/get_disturb"
        }
    }
    var params: [String: String] {
        switch self {
        case .general: ["msg_notify": "1", "show_unfollowed_msg": "1", "build": "0", "mobi_app": "web"]
        case .limits: ["build": "0", "mobi_app": "web"]
        case .words: [:]
        case .protection: ["scene": "2"]
        }
    }
}

// The three original notification pages use *legacy* overrides. Keep them
// distinct from the combined reminder preferences supplied by newer accounts.
enum InboxNoticeScope: Int, CaseIterable {
    case all = 0, replies = 17, mentions = 18, likes = 19

    init(_ kind: Community) {
        switch kind {
        case .reply: self = .replies
        case .at: self = .mentions
        case .likes: self = .likes
        default: self = .all
        }
    }
    var title: String { MobileNoticePage.labels[rawValue] ?? "" }
}

struct InboxNoticeField: Identifiable {
    let id: String
    let title: String
    let values: [Int: String]
    let pages: [InboxNoticeScope]

    init(_ id: String, _ title: String, _ values: [Int: String], _ pages: [InboxNoticeScope] = []) {
        self.id = id
        self.title = title
        self.values = values
        self.pages = pages
    }
    static let all: [Self] = {
        let onOff = [1: "开启", 0: "关闭"]
        let scope = [0: "所有人", 1: "关注的人", 2: "不接收"]
        let reminder = [0: "接收", 2: "不接收"]
        return [
            Self("msg_notify", "消息提醒", [1: "开启", 3: "关闭"]),
            Self("set_comment", "回复我的", scope, [.replies]),
            Self("set_at", "提到我", scope, [.mentions]),
            Self("set_like", "收到的赞", [0: "接收", 5: "不接收"], [.likes]),
            Self("set_recv_reply", "回复与提到我的合并提醒", scope, [.replies, .mentions]),
            Self("set_recv_like", "收到喜欢提醒", reminder, [.likes]),
            Self("set_new_follow", "新增粉丝提醒", reminder),
            Self("ai_intercept", "智能拦截骚扰消息", onOff),
            Self("receive_unfollow_msg", "接收未关注人消息", onOff),
            Self("show_unfollowed_msg", "折叠未关注人消息", onOff),
            Self("should_receive_group", "接收应援团消息", onOff),
            Self("is_group_fold", "折叠应援团消息", onOff),
        ]
    }()
    static func available(_ page: InboxNoticeScope, data: Object, permissions: Object) -> [Self] {
        all.filter { field in
            (page == .all || field.pages.contains(page)) && Int(data.text(field.id)) != nil
                && (field.id != "receive_unfollow_msg" || permissions.int("is_receive_unfollow_wl") == 1)
        }
    }
}

enum SocialPreferenceEdit {
    case fields([String: Int])
    case protection(Int, Int)
    case limit(Bool, Bool)
    case word(String, Bool)
    var source: SocialPreferenceSource {
        switch self {
        case .fields, .limit: .general
        case .word: .words
        case .protection: .protection
        }
    }
    // The web service can acknowledge a field without applying it. Verify
    // the returned account state before displaying any success indicator.
    @MainActor func confirmed(
        previous: Object, read: (SocialPreferenceSource) async throws -> Object, write: () async throws -> Void
    ) async throws -> Object {
        if case .fields(let patch) = self {
            let fresh = try await read(.general)
            for (key, value) in patch {
                guard let field = InboxNoticeField.all.first(where: { $0.id == key }),
                    field.values[value] != nil, let old = Int(previous.text(key)),
                    Int(fresh.text(key)) == old
                else { throw ClientError("账号提醒设置已变化，请刷新后重新确认") }
            }
        }
        try Task.checkCancellation()
        try await write()
        try Task.checkCancellation()
        let latest = try await read(source)
        let verified: Bool
        switch self {
        case .fields(let patch):
            verified = patch.allSatisfy { Int(latest.text($0.key)) == $0.value }
        case .word(let text, let add):
            verified = (latest["words"] is [Object] || latest["max_words_size"] != nil)
                && latest.items("words").contains { $0.text("content") == text } == add
        case .protection(let enabled, let id):
            verified = Int(latest.text("is_open")) == enabled && (enabled != 1 || Int(latest.text("selected_id")) == id)
        case .limit(let enabled, let following):
            let info = latest.object("anti_harassment")
            verified = Int(info.text("open")) == (enabled ? 1 : 0)
                && (!enabled || Int(info.text("me_flow_open")) == (following ? 1 : 0))
        }
        guard verified else { throw ClientError("账号设置的回读结果与本次修改不一致，请刷新核对") }
        return latest
    }
    var request: (String, [String: String]) {
        switch self {
        case .fields(let changes):
            var fields = changes.mapValues(String.init)
            fields["build"] = "0"
            fields["mobi_app"] = "web"
            return ("/link_setting/v1/link_setting/set", fields)
        case .protection(let enabled, let id):
            return ("/x/im/anti_disturb/set_disturb", ["is_open": String(enabled), "id": String(id)])
        case .limit(let enabled, let followOnly):
            return (
                "/link_setting/v1/link_setting/set_anti_harassment",
                [
                    "open": enabled ? "1" : "0", "show": "1", "flow_me_open": followOnly ? "0" : "1",
                    "me_flow_open": followOnly ? "1" : "0",
                ]
            )
        case .word(let value, let add):
            return ("/x/im/link_setting/" + (add ? "add" : "del") + "_block_word", ["content": value])
        }
    }
}

extension BiliService {
    func socialPreferences(_ part: SocialPreferenceSource) async throws -> Object {
        try await request(
            part.path, part.params, host: "api.vc.bilibili.com", referer: "https://message.bilibili.com/"
        ).object("data")
    }
    func saveSocialPreference(_ edit: SocialPreferenceEdit, user: Int) async throws {
        let (path, fields) = edit.request
        if case .word = edit {
            _ = try await request(
                path, host: "api.vc.bilibili.com", referer: "https://message.bilibili.com/", user: user,
                json: JSONEncoder().encode(fields))
        } else {
            _ = try await request(
                path, host: "api.vc.bilibili.com", referer: "https://message.bilibili.com/", form: fields, user: user)
        }
    }
    func chatMemberCards(_ ids: [String]) async throws -> Object {
        // The current PC API keys cards by UID instead of returning an ordered list.
        try await request(
            "/x/polymer/pc-electron/v1/user/cards",
            ["uids": ids.joined(separator: ","), "build": "0", "mobi_app": "web"],
            referer: "https://message.bilibili.com/"
        ).object("data")
    }
    func sessionRows(_ inbox: SocialInbox, cursor: String) async throws -> ([CommunityRow], String) {
        let data = try await socialSessions(cursor: cursor, inbox: inbox)
        let page = data.items("session_list")
        let sessions = page.filter {
            $0.int("talker_id") > 0 && $0.int("session_type") == ((inbox == .groups) ? 2 : 1)
        }
        let rows = sessions.map { item -> CommunityRow in
            let mid = item.int("talker_id")
            let card = item.object("account_info")
            let msg = ChatLine(item.object("last_msg"))
            let name = inbox == .groups ? item.text("group_name") : card.text("name")
            let face = inbox == .groups ? item.text("group_cover")
                : (card.text("face").isEmpty ? card.text("pic_url") : card.text("face"))
            return CommunityRow(
                id: String(mid), title: name.isEmpty ? "UID \(mid)" : name,
                detail: msg.withdrawn ? "消息已撤回" : msg.content, mid: mid, avatar: https(face),
                pinned: item.int("top_ts") > 0 || item.int("is_top") == 1, silenced: item.int("is_dnd") == 1,
                unread: item.int("unread_count"),
                seq: item.text("max_seqno").isEmpty ? msg.sequence : item.text("max_seqno"),
                timestamp: msg.date.timeIntervalSince1970 > 0 ? msg.date : nil)
        }
        return (rows, data.int("has_more") == 1 ? page.last?.text("session_ts") ?? "" : "")
    }
    func groupMessages(_ id: Int, before: String) async throws -> [Object] {
        var params = [
            "talker_id": String(id), "session_type": "2", "size": "30", "sender_device_id": "1", "build": "0",
            "mobi_app": "web", "web_location": "333.1296",
        ]
        if !before.isEmpty { params["end_seqno"] = before }
        return try await request(
            "/svr_sync/v1/svr_sync/fetch_session_msgs", params, signed: true, host: "api.vc.bilibili.com",
            referer: "https://message.bilibili.com/"
        ).object("data").items("messages")
    }
}

@MainActor final class RemoteInboxStore: ObservableObject, Identifiable {
    @Published var scope: InboxNoticeScope
    let remindersOnly: Bool
    init(initial: InboxNoticeScope, remindersOnly: Bool = false) {
        scope = initial
        self.remindersOnly = remindersOnly
    }
    @Published var entries = [String: Int]()
    @Published var general = Object()
    @Published var permissions = Object()
    var fields: [InboxNoticeField] {
        InboxNoticeField.available(scope, data: general, permissions: permissions)
    }
    @Published var anti = Object()
    @Published var option = 0
    @Published var protect = 0
    @Published var restrictUsers = false
    @Published var followingOnly = false
    @Published var words = [String]()
    @Published var word = ""
    @Published var maxWords = 200
    @Published var maxLength = 20
    @Published var loadedWords = false
    @Published var busy = false
    @Published var alert = false
    @Published var question = ""
    @Published var error: String?
    @Published var status: String?
    var pending: SocialPreferenceEdit?
    let api = BiliService.shared
    var session: Int?
    func apply(_ data: Object, part: SocialPreferenceSource) {
        switch part {
        case .general:
            general = data
            entries = [:]
            let options = data.object("anti_harassment")
            restrictUsers = options.int("open") == 1
            followingOnly = options.int("me_flow_open") == 1
        case .limits: permissions = data
        case .words:
            words = data.items("words").map { $0.text("content") }.filter { !$0.isEmpty }.reversed()
            if data.int("max_words_size") > 0 { maxWords = data.int("max_words_size") }
            if data.int("max_word_length") > 0 { maxLength = data.int("max_word_length") }
            loadedWords = true
        case .protection:
            anti = data
            option = data.int("selected_id")
            protect = data.int("is_open")
            if !data.items("options").contains(where: { $0.int("id") == option }) {
                option = data.items("options").first?.int("id") ?? 0
            }
        }
    }
    func load(_ user: Int) async {
        guard user > 0, !busy else { return }
        session = user
        busy = true
        error = nil
        status = nil
        defer { busy = false }
        var failures = [String]()
        // The account reminder panel only needs these two endpoints. Missing
        // permission data must hide the privileged option, not all settings.
        do {
            let settings = try await api.socialPreferences(.general)
            var limits = Object()
            do {
                limits = try await api.socialPreferences(.limits)
            } catch {
                failures.append("功能权限 · " + error.localizedDescription)
            }
            try Task.checkCancellation()
            guard !InboxNoticeField.available(.all, data: settings, permissions: limits).isEmpty else {
                throw ClientError("站点没有返回可识别的账号提醒选项。请检查网页登录后刷新。")
            }
            apply(limits, part: .limits)
            apply(settings, part: .general)
        } catch {
            guard !Task.isCancelled else { return }
            failures.append("账号提醒 · " + error.localizedDescription)
        }
        if remindersOnly {
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
            return
        }
        await withTaskGroup(of: (SocialPreferenceSource, Result<Object, Error>).self) { group in
            for part in [SocialPreferenceSource.words, .protection] {
                group.addTask { [api] in
                    do { return (part, .success(try await api.socialPreferences(part))) } catch {
                        return (part, .failure(error))
                    }
                }
            }
            for await (part, result) in group {
                guard !Task.isCancelled else { return }
                switch result {
                case .success(let data): apply(data, part: part)
                case .failure(let error): failures.append(part.rawValue + " · " + error.localizedDescription)
                }
            }
        }
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }
    func ask(_ action: SocialPreferenceEdit, _ text: String) {
        question = text
        pending = action
        alert = true
    }
    func save(_ library: Library) {
        guard let session, session == library.account?.mid, let pending, !busy else {
            error = "登录已变化，请重新打开设置"
            return
        }
        self.pending = nil
        let owner = SocialAccount(library: library, user: session)
        busy = true
        status = nil
        error = nil
        Task {
            defer { busy = false }
            do {
                let result = try await pending.confirmed(previous: general) { source in
                    try owner.check()
                    return try await api.socialPreferences(source)
                } write: {
                    try owner.check()
                    try await api.saveSocialPreference(pending, user: session)
                }
                try owner.check()
                apply(result, part: pending.source)
                if case .word(_, true) = pending { word = "" }
                status = "账号设置已保存并核对"
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct RemoteInboxSettings<LocalSettings: View>: View {
    @ObservedObject var library: Library
    @StateObject private var store: RemoteInboxStore
    let localSettings: () -> LocalSettings

    init(library: Library, initial: InboxNoticeScope = .all, loaded: RemoteInboxStore? = nil,
         @ViewBuilder localSettings: @escaping () -> LocalSettings) {
        self.library = library
        _store = StateObject(wrappedValue: loaded ?? RemoteInboxStore(initial: initial))
        self.localSettings = localSettings
    }
    var user: Int { library.account?.mid ?? 0 }
    func choice(_ key: String, _ title: String, _ values: [Int: String]) -> some View {
        let previous = store.general.int(key)
        return Group {
            if store.general[key] != nil {
                Picker(
                    title,
                    selection: Binding(
                        get: { store.entries[key] ?? previous },
                        set: { value in
                            if value == previous {
                                store.entries.removeValue(forKey: key)
                            } else {
                                store.entries[key] = value
                            }
                        })
                ) {
                    ForEach(values.keys.sorted(), id: \.self) { value in Text(values[value] ?? "").tag(value) }
                    if values[previous] == nil { Text("沿用当前设置").tag(previous) }
                }.pointerHighlight()
            }
        }
    }
    var options: some View {
        let fields = store.fields
        return Section("账号 · 消息提醒和接收范围") {
            Picker("提醒类别", selection: $store.scope) {
                ForEach(InboxNoticeScope.allCases, id: \.self) { page in Text(page.title).tag(page) }
            }.pointerHighlight().labelsHidden().pickerStyle(.segmented)
            if fields.isEmpty {
                Text("这个账号当前没有可用的此类提醒设置。").foregroundStyle(.secondary)
            }
            ForEach(fields) { field in
                choice(field.id, field.title, field.values)
            }
            if fields.contains(where: { $0.id == "set_recv_reply" }) {
                Text("合并提醒会同时影响回复和提及。只保存你改过的项目。").font(.caption).foregroundStyle(.secondary)
            }
            Button(store.entries.isEmpty ? "保存提醒与接收范围" : "保存 \(store.entries.count) 项修改") {
                let summary = InboxNoticeField.all.compactMap { field -> String? in
                    guard let code = store.entries[field.id], let text = field.values[code] else { return nil }
                    return field.title + " · " + text
                }
                store.ask(.fields(store.entries), "同步至当前账号（UID \(String(user))）？\n" + summary.joined(separator: "\n"))
            }.disabled(store.entries.isEmpty)
        }
    }
    @ViewBuilder var protection: some View {
        let options = store.anti.items("options")
        if !options.isEmpty {
            Section("账号 · 防骚扰设置") {
                Picker("仅接收指定用户的消息", selection: $store.protect) {
                    Text("开启").tag(1)
                    Text("关闭").tag(store.anti.int("is_open") == 0 ? 0 : 3)
                }.pointerHighlight()
                Picker("接收范围", selection: $store.option) {
                    ForEach(options.indices, id: \.self) { i in
                        Text(options[i].text("name")).tag(options[i].int("id"))
                    }
                }.pointerHighlight()
                if !store.anti.text("content").isEmpty { Text(store.anti.text("content")).font(.caption) }
                if !store.anti.text("end_time").isEmpty { Text("有效期至 " + store.anti.text("end_time")).font(.caption) }
                Button("应用防骚扰设置") { store.ask(.protection(store.protect, store.option), "更改账号接收私信的用户范围？") }
            }
        }
        if store.general.object("anti_harassment").int("show") == 1 {
            Section("账号 · 一键防骚扰") {
                Toggle("限制私信、弹幕、评论和提及", isOn: $store.restrictUsers)
                Picker("允许的用户", selection: $store.followingOnly) {
                    Text("关注我 7 天以上").tag(false)
                    Text("我关注的人").tag(true)
                }.pointerHighlight()
                Button("应用限制") {
                    store.ask(
                        .limit(store.restrictUsers, store.followingOnly), "确认修改一键防骚扰？启用后 7 天内仅接收指定用户的私信、弹幕和评论，并关闭提及。")
                }.disabled(!store.entries.isEmpty)
            }
        }
    }
    var keywordControls: some View {
        Section("账号 · 消息屏蔽词 \(store.words.count) / \(store.maxWords)") {
            HStack {
                TextField("最多 \(store.maxLength) 字", text: $store.word).pointerHighlight()
                let text = store.word.trimmingCharacters(in: .whitespacesAndNewlines)
                Button("添加") { store.ask(.word(text, true), "屏蔽包含「\(text)」的消息？") }.disabled(
                    text.isEmpty || text.count > store.maxLength || store.words.count >= store.maxWords
                        || store.words.contains(text))
            }
            ForEach(store.words, id: \.self) { word in
                HStack {
                    Text(word)
                    Spacer()
                    Button("移除", role: .destructive) { store.ask(.word(word, false), "从账号屏蔽词移除「\(word)」？") }
                }
            }
        }
    }
    var accountSections: some View {
        Group {
            Section("哔哩哔哩账号") {
                if user == 0 {
                    Text("登录后可管理账号消息设置")
                } else {
                    HStack {
                        Text(library.account?.name ?? "")
                        Spacer()
                        if store.busy { ProgressView().controlSize(.small) }
                        Button("刷新") { Task { await store.load(user) } }.disabled(store.busy)
                    }
                }
                if let error = store.error { Text(error).foregroundStyle(.red) }
                if let status = store.status { Text(status).foregroundStyle(.secondary) }
            }
            if user > 0 {
                if !store.general.isEmpty { options }
                if !store.remindersOnly && store.scope == .all {
                    protection
                    if store.loadedWords { keywordControls }
                }
            }
        }.disabled(store.busy)
    }
    var body: some View {
        // A grouped Form can insert or remove individual sections as the four
        // requests finish. Keep the load and confirmation on the stable parent.
        Form {
            accountSections
            localSettings()
        }
        .formStyle(.grouped)
        .task(id: user) {
            if store.session != user { await store.load(user) }
        }
        .alert("修改账号消息设置", isPresented: $store.alert) {
            Button("取消", role: .cancel) { store.pending = nil }
            Button("确认修改") { store.save(library) }
        } message: {
            Text(store.question)
        }
    }
}
