import SwiftUI
import UserNotifications

enum SocialNoticeKind: Int, CaseIterable {
    case following, others, reply, mention, likes, system, fans
    var mask: Int { 1 << rawValue }
    var name: String {
        switch self {
        case .following: "已关注人的私信"
        case .others: "未关注人的私信"
        case .reply: "回复我的"
        case .mention: "提到我"
        case .likes: "收到的赞"
        case .system: "系统通知"
        case .fans: "粉丝数增长"
        }
    }
    static func key(_ user: Int) -> String { "socialNotificationKinds." + String(user) }
    static func kinds(_ mask: Int) -> [Self] { allCases.filter { mask & $0.mask != 0 } }
    var message: Bool { self == .following || self == .others }
    var identifier: String { "piliplus.social." + String(rawValue) }
}

// Only count differences leave this type. A new session establishes its own
// baseline, so old messages are never replayed as new notifications.
struct SocialNoticeBaseline {
    private var last: [SocialNoticeKind: Int] = [:]
    init(saved: [String: Int] = [:], mask: Int = 0) {
        for kind in SocialNoticeKind.kinds(mask) { last[kind] = saved[String(kind.rawValue)] }
    }
    var saved: [String: Int] { Dictionary(uniqueKeysWithValues: last.map { (String($0.key.rawValue), $0.value) }) }
    mutating func changes(_ values: [SocialNoticeKind: Int]) -> [SocialNoticeKind] {
        var increased = [SocialNoticeKind]()
        for type in SocialNoticeKind.allCases {
            guard let value = values[type], value >= 0 else { continue }
            if let old = last[type], value > old { increased.append(type) }
            last[type] = value
        }
        return increased
    }
}

extension BiliService {
    func socialFansCount(_ user: Int) async throws -> Int {
        let data = try await request(
            "/x/relation/stat", ["vmid": String(user)], referer: "https://space.bilibili.com/\(user)"
        ).object("data")
        guard data["follower"] != nil else { throw ClientError("未返回粉丝数") }
        return data.int("follower")
    }
    func socialNoticeCounts(_ user: Int, mask: Int) async throws -> [SocialNoticeKind: Int] {
        let transport = session
        let kinds = SocialNoticeKind.kinds(mask)
        var counts = [SocialNoticeKind: Int]()
        if kinds.contains(where: \.message) {
            let data = try await socialUnread(privateMessages: true)
            guard transport === session else { throw CancellationError() }
            if kinds.contains(.following), data["follow_unread"] != nil {
                counts[.following] = data.int("follow_unread")
            }
            if kinds.contains(.others), data["unfollow_unread"] != nil {
                counts[.others] = data.int("unfollow_unread")
            }
        }
        if kinds.contains(where: { !$0.message && $0 != .fans }) {
            let data = try await socialUnread(privateMessages: false)
            guard transport === session else { throw CancellationError() }
            let fields: [SocialNoticeKind: String] = [
                .reply: "reply", .mention: "at", .likes: "like", .system: "sys_msg",
            ]
            for (key, field) in fields where kinds.contains(key) && data[field] != nil {
                counts[key] = data.int(field)
            }
        }
        if kinds.contains(.fans) {
            counts[.fans] = try await socialFansCount(user)
            guard transport === session else { throw CancellationError() }
        }
        return counts
    }
}

@MainActor final class SocialNotificationState: ObservableObject {
    static let shared = SocialNotificationState()
    @Published var busy = false
    @Published var error: String?
    func enable(_ type: SocialNoticeKind, user: Int, library: Library) {
        guard !busy, user > 0 else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                guard library.account?.mid == user else { return }
                guard granted else { throw ClientError("请在系统设置的通知中允许 PiliPlus Native 发送通知。") }
                let key = SocialNoticeKind.key(user)
                UserDefaults.standard.set(UserDefaults.standard.integer(forKey: key) | type.mask, forKey: key)
            } catch { self.error = error.localizedDescription }
        }
    }
    func clear() {
        let ids = SocialNoticeKind.allCases.map(\.identifier)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        error = nil
    }
    func monitor(_ library: Library, user: Int, mask: Int) async {
        guard user > 0, mask != 0 else { return }
        let session = SocialAccount(library: library, user: user)
        let center = UNUserNotificationCenter.current()
        var baseline = NoticeAgent.shared.baseline(user: user, mask: mask)
        while !Task.isCancelled {
            do {
                try session.check()
                let auth = await center.notificationSettings()
                try session.check()
                guard auth.authorizationStatus == .authorized || auth.authorizationStatus == .provisional else {
                    error = "请在系统设置中允许通知，或关闭本机通知。"
                    return
                }
                let values = try await BiliService.shared.socialNoticeCounts(user, mask: mask)
                try session.check()
                error = nil
                let increases = baseline.changes(values)
                NoticeAgent.shared.save(baseline, user: user, mask: mask)
                for type in increases {
                    try session.check()
                    if NSApp.isActive {
                        library.flash("新消息 · " + type.name)
                    } else {
                        let content = UNMutableNotificationContent()
                        content.title = "PiliPlus Native"
                        content.body = "新消息 · " + type.name
                        try await center.add(
                            UNNotificationRequest(identifier: type.identifier, content: content, trigger: nil))
                    }
                }
            } catch {
                if Task.isCancelled || library.account?.mid != user { return }
                self.error = "本机通知检查失败 · " + error.localizedDescription
            }
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
        }
    }
}

struct SocialNotificationMonitor: ViewModifier {
    @ObservedObject var library: Library
    func body(content: Content) -> some View {
        content.background {
            if let user = library.account?.mid {
                SocialNoticeTimer(library: library, user: user).id(user)
            }
        }
    }
}

private struct SocialNoticeTimer: View {
    @ObservedObject var library: Library
    let user: Int
    @AppStorage var mask: Int
    init(library: Library, user: Int) {
        self.library = library
        self.user = user
        _mask = AppStorage(wrappedValue: 0, SocialNoticeKind.key(user))
    }
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: mask) { await SocialNotificationState.shared.monitor(library, user: user, mask: mask) }
            .onChange(of: mask) { old, value in
                if old != 0 { SocialNotificationState.shared.clear() }
                NoticeAgent.shared.updateMask(user: user, mask: value)
            }
            .onDisappear { if mask != 0 { SocialNotificationState.shared.clear() } }
    }
}

@MainActor private final class NoticeNavigation: ObservableObject {
    @Published var accountSettings: RemoteInboxStore?
    @Published var loading = false
    private var work: Task<Void, Never>?
    func open(_ user: Int, library: Library) {
        guard !loading else { return }
        loading = true
        work = Task {
            let settings = RemoteInboxStore(initial: .all, remindersOnly: true)
            await settings.load(user)
            guard !Task.isCancelled else { return }
            loading = false
            work = nil
            if library.account?.mid == user { accountSettings = settings }
        }
    }
    func cancel() {
        work?.cancel()
        work = nil
        loading = false
        accountSettings = nil
    }
}

struct SocialNotificationSettings: View {
    @ObservedObject var library: Library
    var showAccountLink = true
    @StateObject private var navigation = NoticeNavigation()
    var body: some View {
        Section("macOS 本机消息通知") {
            if let user = library.account?.mid {
                SocialNoticeToggles(library: library, user: user).id(user)
                if showAccountLink {
                    Button(navigation.loading ? "正在读取账号提醒…" : "哔哩哔哩账号提醒设置…") {
                        navigation.open(user, library: library)
                    }
                    .disabled(navigation.loading)
                    .childWindow("账号提醒设置", item: $navigation.accountSettings) { settings in
                        SocialChild(title: "账号提醒设置") {
                            RemoteInboxSettings(library: library, loaded: settings) { EmptyView() }
                        }
                    }
                    .onChange(of: library.account?.mid) { _, _ in navigation.cancel() }
                    .onDisappear { if navigation.loading { navigation.cancel() } }
                }
                if MobileRegistration(info: Bundle.main.infoDictionary ?? [:]) != nil {
                    MobileNoticeSettings(library: library, user: user).id(user)
                }
            } else {
                Text("登录后可为当前账号开启本机通知。")
            }
        }
    }
}
private struct SocialNoticeToggles: View {
    @ObservedObject var library: Library
    @ObservedObject private var status = SocialNotificationState.shared
    @AppStorage var mask: Int
    let user: Int
    init(library: Library, user: Int) {
        self.library = library
        self.user = user
        _mask = AppStorage(wrappedValue: 0, SocialNoticeKind.key(user))
    }
    var body: some View {
        Text("仅当前账号生效。应用运行时每 90 秒检查一次计数，增加时仅提示类别。不会读取私信正文或自动标记已读。").font(.caption).foregroundStyle(.secondary)
        ForEach(SocialNoticeKind.allCases, id: \.self) { type in
            Toggle(
                type.name,
                isOn: Binding(
                    get: { mask & type.mask != 0 },
                    set: { enabled in
                        if enabled { status.enable(type, user: user, library: library) } else { mask &= ~type.mask }
                    })
            ).disabled(status.busy)
        }
        BackgroundNoticeControls(user: user, mask: mask)
        if mask != 0 { Button("关闭所有本机通知") { mask = 0 } }
        if let error = status.error { Text(error).foregroundStyle(.red) }
    }
}
