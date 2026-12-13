import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications
import WebKit

// A single opt-in LaunchAgent runs one check with the same bundle identity as
// the application. Persist counts only. WebKit remains the sole session store.
@MainActor final class NoticeAgent: ObservableObject {
    static let shared = NoticeAgent()
    static let name = "local.piliplus.native.mac.notifications.plist"
    private let service = SMAppService.agent(plistName: name)
    private let defaults = UserDefaults.standard
    private let accountKey = "noticeAgentAccount"
    private let countsKey = "noticeAgentCounts"
    private let errorKey = "noticeAgentLastError"
    @Published var error: String?
    @Published var confirm = false
    @Published private(set) var status: SMAppService.Status = .notRegistered
    private var owner: Int { defaults.integer(forKey: accountKey) }
    func enabled(_ user: Int) -> Bool { user > 0 && owner == user }
    func refresh() {
        status = service.status
        error = defaults.string(forKey: errorKey)
    }
    func baseline(user: Int, mask: Int) -> SocialNoticeBaseline {
        guard enabled(user) else { return SocialNoticeBaseline() }
        return SocialNoticeBaseline(
            saved: defaults.dictionary(forKey: countsKey) as? [String: Int] ?? [:], mask: mask)
    }
    func save(_ value: SocialNoticeBaseline, user: Int, mask: Int) {
        guard enabled(user), defaults.integer(forKey: SocialNoticeKind.key(user)) == mask else { return }
        defaults.set(value.saved, forKey: countsKey)
        defaults.removeObject(forKey: errorKey)
    }
    func updateMask(user: Int, mask: Int) {
        guard enabled(user) else { return }
        if mask == 0 {
            disableForAccountChange()
        } else {
            save(baseline(user: user, mask: mask), user: user, mask: mask)
        }
    }
    func enable(user: Int) {
        guard user > 0, defaults.integer(forKey: SocialNoticeKind.key(user)) != 0 else { return }
        do {
            if service.status != .enabled && service.status != .requiresApproval { try service.register() }
            defaults.set(user, forKey: accountKey)
            defaults.removeObject(forKey: countsKey)
            defaults.removeObject(forKey: errorKey)
            refresh()
        } catch { self.error = "注册后台提醒失败 · " + error.localizedDescription }
    }
    func disableForAccountChange() {
        guard owner > 0 || status == .enabled || status == .requiresApproval else { return }
        defaults.removeObject(forKey: accountKey)
        defaults.removeObject(forKey: countsKey)
        defaults.removeObject(forKey: errorKey)
        do {
            if service.status == .enabled || service.status == .requiresApproval { try service.unregister() }
            refresh()
        } catch { self.error = "提醒已停止，移除系统后台项目失败 · " + error.localizedDescription }
    }

    // A command-line launch never requests permissions and never records a login.
    static func run() {
        guard shared.owner > 0 else { return }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        Task { @MainActor in
            await shared.check()
            exit(0)
        }
        NSApp.run()
    }
    private var appRunning: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return true }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
        }
    }
    private func check() async {
        let user = owner
        let mask = defaults.integer(forKey: SocialNoticeKind.key(user))
        let identity = defaults.string(forKey: "identity") ?? "main"
        func current() -> Bool {
            enabled(user) && defaults.integer(forKey: SocialNoticeKind.key(user)) == mask
                && (defaults.string(forKey: "identity") ?? "main") == identity && !appRunning
        }
        guard user > 0, mask != 0, current() else { return }
        let center = UNUserNotificationCenter.current()
        let auth = await center.notificationSettings()
        guard auth.authorizationStatus == .authorized || auth.authorizationStatus == .provisional else { return }
        let store =
            UUID(uuidString: identity).map { WKWebsiteDataStore(forIdentifier: $0) } ?? WKWebsiteDataStore.default()
        let cookies = await store.httpCookieStore.allCookies()
        guard current(),
            cookies.contains(where: {
                $0.name == "SESSDATA" && ($0.domain == "bilibili.com" || $0.domain.hasSuffix(".bilibili.com"))
            })
        else { return }
        let api = BiliService.shared
        await api.useWebSession(cookies)
        do {
            guard try await api.account()?.mid == user, current() else { return }
            let counts = try await api.socialNoticeCounts(user, mask: mask)
            guard current() else { return }
            var baseline = baseline(user: user, mask: mask)
            for type in baseline.changes(counts) {
                guard current() else { return }
                let content = UNMutableNotificationContent()
                content.title = "PiliPlus Native"
                content.body = "新消息 · " + type.name
                try await center.add(
                    UNNotificationRequest(identifier: type.identifier, content: content, trigger: nil))
            }
            if current() { save(baseline, user: user, mask: mask) }
        } catch {
            if current() { defaults.set("后台检查未成功，请检查网络及登录状态。", forKey: errorKey) }
        }
    }
}

struct BackgroundNoticeControls: View {
    let user: Int
    let mask: Int
    @ObservedObject private var agent = NoticeAgent.shared

    var body: some View {
        Toggle(
            "退出应用后继续检查",
            isOn: Binding(
                get: { agent.enabled(user) },
                set: { value in
                    if value { agent.confirm = true } else { agent.disableForAccountChange() }
                })
        ).disabled(mask == 0 && !agent.enabled(user))
            .alert("允许后台检查消息？", isPresented: $agent.confirm) {
                Button("注册后台项目") { agent.enable(user: user) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("在 macOS 注册后台项目。登录本机且未打开应用时，约每 90 秒读取当前账号已选类别的计数，首次建立基准。关闭此选项、关闭所有提醒或切换账号会停止并移除后台项目。")
            }
        if agent.status == .requiresApproval {
            Button("在系统设置中允许后台项目") { SMAppService.openSystemSettingsLoginItems() }
        } else if agent.enabled(user), agent.status != .enabled {
            Text("后台项目未就绪，请关闭后重新开启。").foregroundStyle(.secondary)
        } else if !agent.enabled(user), agent.status == .enabled {
            Button("移除未使用的后台项目") { agent.disableForAccountChange() }
        }
        if let error = agent.error { Text(error).foregroundStyle(.red) }
        Text("默认关闭。退出后由系统安排检查，睡眠期间暂停。仅保存所选类别的计数。").font(.caption).foregroundStyle(.secondary)
            .onAppear { agent.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                agent.refresh()
            }
    }
}
