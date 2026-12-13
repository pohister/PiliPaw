import Foundation
import SwiftUI
import WebKit

/// bilibili.app.im.v1.GetImSettingsReply and Setting. The keys are server
/// setting types, not row offsets. Map entries are sorted for display only.
struct MobileNoticePage {
    typealias P = AudioProto
    static let roots = [0, 17, 18, 19]
    static let labels = [0: "全部", 17: "回复我的", 18: "提到我", 19: "收到的赞"]
    struct Choice: Equatable {
        let type: Int
        let text: String
        let selected: Bool
        func encoded(selected: Bool) -> Data {
            P.field(1, type) + P.field(2, text) + P.field(3, selected ? 1 : 0)
        }
    }
    enum Kind: Equatable {
        case toggle(Bool)
        case select([Choice], window: String?)
        case subpage(Int)
        case link(URL)
        case blocked, keywords, text
    }
    struct Row: Identifiable, Equatable {
        let id: Int
        let title: String
        let subtitle: String
        let summary: String
        let kind: Kind
        init(_ id: Int, _ title: String, _ kind: Kind, subtitle: String = "", summary: String = "") {
            self.id = id
            self.title = title
            self.kind = kind
            self.subtitle = subtitle
            self.summary = summary
        }
    }
    let type: Int
    let title: String
    let rows: [Row]

    static func readRequest(_ type: Int) throws -> Data {
        guard (0...26).contains(type) else { throw ClientError("此版本不支持该设置页") }
        return P.field(1, type)
    }
    static func site(_ raw: String) -> URL? {
        guard raw.utf8.count <= 2048, let url = URL(string: raw), url.scheme == "https", url.port == nil,
            url.user == nil, url.password == nil, let host = url.host?.lowercased(),
            host == "bilibili.com" || host.hasSuffix(".bilibili.com")
        else { return nil }
        return url
    }
    static func string(_ source: P, _ key: Int) throws -> String {
        let strings = source.repeated(key)
        guard !strings.isEmpty else { return "" }
        guard strings.count == 1, strings[0].count <= 8192, let value = String(data: strings[0], encoding: .utf8)
        else { throw P.malformed }
        return value
    }
    private static func choices(_ source: P, _ key: Int) throws -> [Choice] {
        let options = source.repeated(key)
        guard (1...128).contains(options.count) else { throw P.malformed }
        let list = try options.map { raw in
            let item = try P(raw)
            let label = try string(item, 2)
            guard !label.isEmpty, item.value(1) <= Int(Int32.max) else { throw P.malformed }
            return try Choice(type: item.value(1), text: label, selected: item.flag(3))
        }
        guard list.filter(\.selected).count <= 1 else { throw P.malformed }
        return list
    }
    // An embedded sub-settings map is a summary only. Opening a subpage
    // fetches its own current settings before presenting an editable control.
    private static func childSummary(_ page: P) throws -> String? {
        var toggle: String?
        for raw in page.repeated(1) {
            let child = try P(raw).message(2)
            if !child.repeated(2).isEmpty {
                if let selected = try choices(child.message(2), 1).first(where: \.selected) { return selected.text }
            } else if !child.repeated(1).isEmpty {
                let item = try child.message(1)
                if try item.flag(1) { toggle = try string(item, 2) }
            }
        }
        return toggle
    }

    private static func decode(id: Int, setting: P, pageTitle: String) throws -> Row {
        let kinds = (1...4).filter { !setting.repeated($0).isEmpty }
        guard kinds.count == 1, let field = kinds.first, (1...26).contains(id) else {
            return Row(id, "暂不支持的设置（\(id)）", .text)
        }
        let value = try setting.message(field)
        switch field {
        case 1:
            let title = try string(value, 2)
            guard !title.isEmpty else { throw P.malformed }
            return try Row(id, title, .toggle(value.flag(1)), subtitle: string(value, 3))
        case 2:
            return try Row(id, pageTitle, .select(choices(value, 1), window: nil))
        case 4:
            return try Row(id, string(value, 1), .text)
        default:
            let title = try string(value, 3)
            let subtitle = try string(value, 4)
            let summary = try string(value, 5)
            let targets = [1, 2, 6, 7].filter { !value.repeated($0).isEmpty }
            guard targets.count == 1, let key = targets.first else {
                return Row(id, title, .text, subtitle: subtitle)
            }
            let target = try value.message(key)
            if key == 7 {
                let options = try choices(target, 2)
                return try Row(
                    id, title, .select(options, window: string(target, 1)), subtitle: subtitle,
                    summary: options.first(where: \.selected)?.text ?? summary)
            }
            if key == 1 {
                let type = target.value(4)
                if (1...26).contains(type) {
                    return try Row(
                        id, title, .subpage(type), subtitle: subtitle, summary: childSummary(target) ?? summary)
                }
            }
            if id == 12 || title == "黑名单" { return Row(id, title, .blocked, subtitle: subtitle) }
            if id == 26 || title == "消息屏蔽词" { return Row(id, title, .keywords, subtitle: subtitle) }
            let address = try string(target, key == 2 ? 1 : 3)
            let link = site(address)
            let info =
                key == 6
                ? try [string(target, 1), string(target, 2)].filter { !$0.isEmpty }.joined(separator: " · ")
                : subtitle
            return Row(id, title, link.map(Kind.link) ?? .text, subtitle: info, summary: link?.host ?? "未提供可打开的站内链接")
        }
    }
    init(type: Int, reply: P) throws {
        let header = try Self.string(reply, 1)
        let label = header.isEmpty ? Self.labels[type] ?? "消息设置" : header
        let entries = reply.repeated(2)
        guard entries.count <= 256 else { throw P.malformed }
        var seen = Set<Int>()
        rows = try entries.map { data in
            let entry = try P(data)
            let id = entry.value(1)
            guard seen.insert(id).inserted else { throw P.malformed }
            return try Self.decode(id: id, setting: entry.message(2), pageTitle: label)
        }.sorted { $0.id < $1.id }
        self.type = type
        title = label
    }
}

struct MobileNoticeChange {
    typealias P = AudioProto
    let page: Int
    let before: MobileNoticePage.Row
    let choice: Int
    let label: String
    let payload: Data
    init(page: Int, row: MobileNoticePage.Row, choice: Int) throws {
        let setting: Data
        switch row.kind {
        case .toggle(let enabled):
            guard choice == (enabled ? 0 : 1) else { throw ClientError("此开关没有变化") }
            label = enabled ? "关闭" : "开启"
            setting = P.field(1, P.field(1, choice) + P.field(2, row.title) + P.field(3, row.subtitle))
        case .select(let items, let window):
            guard items.indices.contains(choice), !items[choice].selected else { throw ClientError("选项没有变化") }
            label = items[choice].text
            var encoded = Data()
            for (i, item) in items.enumerated() {
                encoded.append(P.field(window == nil ? 1 : 2, item.encoded(selected: i == choice)))
            }
            if let window {
                let popup = P.field(1, window) + encoded
                let redirect =
                    P.field(3, row.title) + P.field(4, row.subtitle) + P.field(5, label) + P.field(7, popup)
                setting = P.field(3, redirect)
            } else {
                setting = P.field(2, encoded)
            }
        default: throw ClientError("该项不可编辑")
        }
        guard (1...26).contains(row.id) else { throw P.malformed }
        self.page = page
        self.before = row
        self.choice = choice
        payload = P.field(1, P.field(1, row.id) + P.field(2, setting))
    }

    private func matches(_ updated: MobileNoticePage.Row) -> Bool {
        switch (before.kind, updated.kind) {
        case (.toggle, .toggle(let on)): return (choice == 1) == on
        case (.select(let old, let window), .select(let current, let next)):
            guard (window == nil) == (next == nil), let selected = current.first(where: \.selected) else {
                return false
            }
            return selected.type == old[choice].type && selected.text == old[choice].text
        default: return false
        }
    }
    /// Called only by the native confirmation button. Never apply an optimistic
    /// value or replay a mutation when the network response is ambiguous.
    @MainActor func confirmed(request: (Bool, Data) async throws -> P) async throws -> MobileNoticePage {
        let read = try MobileNoticePage.readRequest(page)
        let current = try MobileNoticePage(type: page, reply: await request(false, read))
        guard current.rows.first(where: { $0.id == before.id }) == before else {
            throw ClientError("此项已发生变化，请刷新并重新确认")
        }
        try Task.checkCancellation()
        _ = try await request(true, payload)
        try Task.checkCancellation()
        let updated = try MobileNoticePage(type: page, reply: await request(false, read))
        guard let row = updated.rows.first(where: { $0.id == before.id }), matches(row) else {
            throw ClientError("未能核对新的设置，请刷新后查看")
        }
        return updated
    }
}

private enum MobileNoticeRoute: Identifiable {
    case blocked, keywords
    case link(URL)
    var id: String {
        switch self {
        case .blocked: return "黑名单"
        case .keywords: return "消息屏蔽词与接收范围"
        case .link(let url): return url.host ?? "站内说明"
        }
    }
}

@MainActor private final class MobileNoticeModel: ObservableObject {
    @Published var showing = false
    @Published var grant: MobileGrant?
    @Published var page: MobileNoticePage?
    @Published var trail = [0]
    @Published var busy = false
    @Published var message: String?
    @Published var problem: String?
    @Published var pending: MobileNoticeChange?
    @Published var confirm = false
    @Published var route: MobileNoticeRoute?
    var task: Task<Void, Never>?

    func clear() {
        task?.cancel()
        task = nil
        grant = nil
        page = nil
        pending = nil
        problem = nil
        message = nil
        trail = [0]
        busy = false
        confirm = false
        route = nil
    }
    func propose(_ row: MobileNoticePage.Row, _ value: Int) {
        guard !busy, let page else { return }
        do {
            pending = try MobileNoticeChange(page: page.type, row: row, choice: value)
            confirm = true
        } catch { problem = error.localizedDescription }
    }
    func load(library: Library, user: Int, trail path: [Int], change: MobileNoticeChange? = nil) {
        guard !busy, let grant, let type = path.last else { return }
        guard path.count <= 26, Set(path).count == path.count else {
            problem = "设置页出现循环"
            return
        }
        if let change, change.page != type {
            problem = "设置页面已切换，请刷新"
            return
        }
        message = nil
        problem = nil
        pending = nil
        busy = true
        task = Task {
            defer {
                if !Task.isCancelled {
                    busy = false
                    task = nil
                }
            }
            var submitting = false
            @MainActor func check() throws {
                try Task.checkCancellation()
                guard grant.mid == user, grant.scope == .imSettings, library.account?.mid == user else {
                    throw ClientError("账号已切换")
                }
            }
            do {
                try check()
                if let change {
                    let web = try await BiliService.shared.account()
                    try check()
                    guard web?.mid == user else { throw ClientError("网页登录已失效") }
                    let result = try await change.confirmed { write, bytes in
                        try check()
                        if write { submitting = true }
                        return try await grant.settings(write: write, payload: bytes, current: library.account?.mid)
                    }
                    try check()
                    page = result
                    message = "已核对保存结果。\(change.before.title) · \(change.label)"
                } else {
                    let req = try MobileNoticePage.readRequest(type)
                    let reply = try await grant.settings(write: false, payload: req, current: library.account?.mid)
                    try check()
                    page = try MobileNoticePage(type: type, reply: reply)
                    trail = path
                }
            } catch {
                guard !Task.isCancelled else { return }
                if submitting { page = nil }
                problem = error.localizedDescription + (submitting ? "。请刷新以核对最终结果。" : "")
            }
        }
    }
}

struct MobileNoticeSettings: View {
    @ObservedObject var library: Library
    let user: Int
    @StateObject private var model = MobileNoticeModel()

    var body: some View {
        Button("移动端消息提醒设置…") { model.showing = true }
            .childWindow("移动端消息提醒设置", isPresented: $model.showing, onDismiss: { model.clear() }) {
                MobileNoticePanel(library: library, user: user, model: model)
            }
            .onChange(of: library.account?.mid) { _, mid in
                if mid != user {
                    model.clear()
                    model.showing = false
                }
            }
    }
}

private struct MobileNoticePanel: View {
    @ObservedObject var library: Library
    let user: Int
    @ObservedObject var model: MobileNoticeModel
    @Environment(\.closePanel) private var closePanel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("移动端消息提醒设置").font(.title3.bold())
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("关闭") { closePanel() }.disabled(model.busy)
            }
            Text("修改会同步至哔哩哔哩账号。本机通知仍由 macOS 通知开关管理。")
                .foregroundStyle(.secondary).font(.callout)
            if model.grant == nil {
                Divider()
                MobileAuthorization(library: library, user: user, scope: .imSettings, grant: $model.grant)
            } else {
                content.onAppear { load([0]) }
            }
        }
        .padding(20).frame(idealWidth: 530)
        .panelCloseDisabled(model.busy)
        .alert("确认修改账号提醒设置？", isPresented: $model.confirm, presenting: model.pending) { change in
            Button("取消", role: .cancel) { model.pending = nil }
            Button("确认修改") { model.load(library: library, user: user, trail: model.trail, change: change) }
        } message: { change in
            Text("UID \(String(user))\n\(change.before.title) · \(change.label)")
        }
        .childWindow("提醒设置详情", item: $model.route) { route in
            SocialChild(title: route.id) {
                switch route {
                case .keywords: RemoteInboxSettings(library: library) { EmptyView() }.id(user)
                case .blocked: CommunityView(library: library, kind: .blocked)
                case .link(let url): NoticeSite(url: url)
                }
            }
        }
    }
    private func load(_ path: [Int]) { model.load(library: library, user: user, trail: path) }
    private var content: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("提醒类型", selection: Binding(get: { model.trail.first ?? 0 }, set: { load([$0]) })) {
                ForEach(MobileNoticePage.roots, id: \.self) { type in
                    Text(MobileNoticePage.labels[type] ?? "").tag(type)
                }
            }.pointerHighlight().labelsHidden().pickerStyle(.segmented)
            HStack {
                if model.trail.count > 1 {
                    Button("返回", systemImage: "chevron.left") { load(Array(model.trail.dropLast())) }
                        .keyboardShortcut(.cancelAction)
                }
                Text(model.page?.title ?? "账号消息设置").font(.headline)
                Spacer()
                Button("刷新", systemImage: "arrow.clockwise") { load(model.trail) }
            }
            if let problem = model.problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
            if let message = model.message { Text(message).foregroundStyle(.secondary) }
            Form {
                if let rows = model.page?.rows, !rows.isEmpty {
                    ForEach(rows) { row in item(row) }
                } else if !model.busy {
                    Text(model.problem == nil ? "本页暂无可用设置" : "未能加载，请刷新。")
                }
            }.formStyle(.grouped).frame(idealHeight: 320)
        }.disabled(model.busy)
    }
    private func detail(_ row: MobileNoticePage.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.title)
            if !row.subtitle.isEmpty { Text(row.subtitle).font(.caption).foregroundStyle(.secondary) }
        }
    }
    @ViewBuilder private func item(_ row: MobileNoticePage.Row) -> some View {
        switch row.kind {
        case .toggle(let on):
            Toggle(isOn: Binding(get: { on }, set: { model.propose(row, $0 ? 1 : 0) })) { detail(row) }.toggleStyle(.switch).pointerHighlight()
        case .select(let choices, let window):
            if let window {
                LabeledContent {
                    Menu(row.summary.isEmpty ? "选择…" : row.summary) {
                        if !window.isEmpty { Text(window) }
                        ForEach(choices.indices, id: \.self) { i in
                            Button(choices[i].text) { model.propose(row, i) }.disabled(choices[i].selected)
                        }
                    }.fixedSize()
                } label: {
                    detail(row)
                }
            } else {
                ForEach(choices.indices, id: \.self) { i in
                    Button {
                        model.propose(row, i)
                    } label: {
                        HStack {
                            Text(choices[i].text)
                            Spacer()
                            if choices[i].selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }.contentShape(Rectangle())
                    }.hoverButtons(.plain).disabled(choices[i].selected)
                }
            }
        case .text:
            VStack(alignment: .leading) {
                detail(row)
                if !row.summary.isEmpty { Text(row.summary).foregroundStyle(.secondary) }
            }
        case .blocked, .keywords, .subpage, .link:
            Button {
                switch row.kind {
                case .blocked: model.route = .blocked
                case .keywords: model.route = .keywords
                case .subpage(let id): load(model.trail + [id])
                case .link(let url): model.route = .link(url)
                default: break
                }
            } label: {
                HStack {
                    detail(row)
                    Spacer()
                    if !row.summary.isEmpty { Text(row.summary).foregroundStyle(.secondary) }
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.hoverButtons(.plain)
        }
    }
}

/// The server may supply a help page. Open it only on an explicit click,
/// isolated from the account cookie store and with navigation restricted to Bilibili.
private struct NoticeSite: NSViewRepresentable {
    let url: URL
    final class Delegate: NSObject, WKNavigationDelegate {
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let permit =
                action.request.httpMethod == "GET" && action.targetFrame?.isMainFrame == true
                && MobileNoticePage.site(action.request.url?.absoluteString ?? "") != nil
            decisionHandler(permit ? .allow : .cancel)
        }
        func webView(
            _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            decisionHandler(
                MobileNoticePage.site(response.response.url?.absoluteString ?? "") == nil ? .cancel : .allow)
        }
    }
    func makeCoordinator() -> Delegate { Delegate() }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: url))
        return web
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Delegate) { view.stopLoading() }
}
