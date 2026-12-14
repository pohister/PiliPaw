import SwiftUI
import WebKit

struct ServiceDirectory: View {
    @ObservedObject var library: Library
    private let sites = [
        ("创作中心", "square.and.arrow.up", "https://member.bilibili.com/"),
        ("会员中心", "crown", "https://account.bilibili.com/big"),
    ]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Text("发现").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 12)], spacing: 12) {
                    ForEach(CatalogKind.allCases) { kind in
                        tile(
                            kind.rawValue,
                            [
                                "专栏": "newspaper", "音乐与音频": "music.note", "赛事": "trophy", "影视筛选": "film",
                                "粉丝小站": "person.3", "课堂": "graduationcap", "漫画": "book.pages",
                            ][kind.rawValue] ?? "square.stack"
                        ) { library.show(.catalog(kind)) }
                    }
                }
                Divider()
                Text("资料与工具").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 12)], spacing: 12) {
                    tile("搜索与发现", "magnifyingglass") { library.show(.search) }
                    tile("播放队列", "list.triangle") { library.show(.queue) }
                    tile("本机笔记", "note.text") { library.show(.notes) }
                    tile("社区管理", "person.2.badge.gearshape") { library.show(.socialCenter, login: true) }
                    tile("我的评论", "bubble.left.and.text.bubble.right") { library.show(.myReplies, login: true) }
                    tile("登录设备", "desktopcomputer") { library.show(.devices, login: true) }
                    tile("空间隐私", "person.badge.shield.checkmark") { library.show(.privacy, login: true) }
                    tile("账号记录", "clock.arrow.circlepath") { library.show(.logs, login: true) }
                    tile("备份与恢复", "externaldrive") { library.show(.localData) }
                    if let mid = library.account?.mid { tile("我的空间", "person.circle") { library.show(.author(mid)) } }
                    ForEach([Community.following, .fans, .blocked, .sessions, .at, .reply, .likes, .system]) { kind in
                        tile(kind.rawValue, kind.social ? "person.2" : "envelope") {
                            library.show(.community(kind), login: true)
                        }
                    }
                }
                Divider()
                Text("哔哩哔哩网页").font(.headline)
                Text("使用当前账号的网页会话。可在页面中选择用原生播放器打开视频。").font(.callout).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 12)], spacing: 12) {
                    ForEach(sites.indices, id: \.self) { index in
                        let item = sites[index]
                        tile(item.0, item.1) { library.show(.web(item.0, URL(string: item.2)!)) }
                    }
                }
            }.padding(22)
        }
    }
    func tile(_ name: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon).foregroundStyle(Color.bili).frame(width: 22)
                Text(name)
                Spacer()
            }
            .padding(.horizontal, 12).frame(height: 53).background(
                .quaternary.opacity(0.6), in: .rect(cornerRadius: 13))
        }.hoverButtons(.plain)
    }
}

@MainActor final class SiteSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var current: URL?
    @Published var error: String?
    @Published var back = false
    weak var browser: WKWebView?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        current = webView.url
        back = webView.canGoBack
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error)
    {
        if (error as NSError).code != NSURLErrorCancelled { self.error = error.localizedDescription }
    }
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if action.targetFrame?.isMainFrame == true, let url = action.request.url {
            let host = url.host?.lowercased() ?? ""
            guard url.scheme == "https", host == "bilibili.com" || host.hasSuffix(".bilibili.com") || host == "b23.tv"
            else {
                error = "此链接需要在外部浏览器中打开"
                decisionHandler(.cancel)
                return
            }
            error = nil
        }
        decisionHandler(.allow)
    }
}

struct EmbeddedSite: NSViewRepresentable {
    let store: WKWebsiteDataStore
    let url: URL
    let session: SiteSession
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = session
        view.uiDelegate = session
        session.browser = view
        view.load(URLRequest(url: url))
        return view
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) {
        nsView.stopLoading()
        nsView.pauseAllMediaPlayback(completionHandler: nil)
    }
}
struct SiteView: View {
    @ObservedObject var library: Library
    let url: URL
    @StateObject var session = SiteSession()
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("返回") { session.browser?.goBack() }.keyboardShortcut(.cancelAction).disabled(!session.back)
                Button("刷新") { session.browser?.reload() }
                Text((session.current ?? url).host ?? "").foregroundStyle(.secondary)
                Spacer()
                Button("用原生播放器打开") {
                    guard let current = session.browser?.url else { return }
                    let text = current.absoluteString
                    if Video.identifier(in: text) != nil || current.host == "live.bilibili.com"
                        || Video.pgc(text) != nil
                    {
                        library.search = text
                        library.submit()
                    } else {
                        session.error = "请先在网页中打开普通视频、番剧季页面或直播间"
                    }
                }
                Link("在浏览器打开", destination: session.current ?? url).pointerHighlight()
            }.padding(10)
            if let error = session.error { Text(error).foregroundStyle(.red) }
            EmbeddedSite(store: library.webStore, url: url, session: session)
        }
    }
}

enum SearchKind: String, CaseIterable, Identifiable {
    case video = "视频"
    case user = "用户"
    case series = "番剧"
    case film = "影视"
    case live = "直播"
    case article = "专栏"
    var id: String { rawValue }
    var type: String {
        switch self {
        case .video: "video"
        case .user: "bili_user"
        case .series: "media_bangumi"
        case .film: "media_ft"
        case .live: "live_room"
        case .article: "article"
        }
    }
    var resultKey: String {
        switch self {
        case .user: "mid"
        case .series, .film: "season_id"
        case .live: "roomid"
        case .article: "id"
        case .video: "bvid"
        }
    }
}

private struct SearchHit {
    let row: Object
    let title: String
    let cover: String
    init(_ row: Object) {
        self.row = row
        let text = [row.text("title"), row.text("uname"), row.text("name")].first { !$0.isEmpty } ?? ""
        title = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        cover = https(["cover", "pic", "upic", "user_cover", "uface"].map(row.text).first { !$0.isEmpty } ?? "")
    }
}
@MainActor final class SearchData: ObservableObject {
    @Published var term = ""
    @Published var trends = [String]()
    @Published var trendsRevision = 0
    @Published var trendsError: String?
    @Published var kind = SearchKind.video
    @Published fileprivate var rows = [SearchHit]()
    @Published var busy = false
    @Published var error: String?
    @Published var page = 0
    @Published var more = false
    private(set) var keyword = ""
    private var received = Set<String>()
    init(user: String? = nil) {
        if let user {
            kind = .user
            term = user
        }
    }
    func exitSearch() {
        term = ""
        keyword = ""
        rows = []
        more = false
        error = nil
    }
    func run(_ library: Library, next: Bool = false, refresh: Bool = false) {
        guard !busy, !next || more else { return }
        if !next && !refresh {
            let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return }
            keyword = query
        }
        if kind == .video {
            library.search = keyword
            library.submit()
            return
        }
        if !next {
            received.removeAll(keepingCapacity: true)
            rows = []
            page = 0
            more = false
        }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let data = try await BiliService.shared.request(
                    "/x/web-interface/wbi/search/type",
                    [
                        "search_type": kind.type, "keyword": keyword, "page": "\(page+1)", "page_size": "20",
                        "platform": "pc", "web_location": "1430654",
                    ],
                    signed: true, referer: "https://search.bilibili.com/\(kind.type)"
                ).object("data")
                guard data.text("v_voucher").isEmpty else { throw ClientError("需要完成哔哩哔哩验证") }
                let incoming = data.items("result").filter {
                    let key = $0.text(kind.resultKey)
                    return key.isEmpty || received.insert(key).inserted
                }
                rows += incoming.map(SearchHit.init)
                page += 1
                more = !incoming.isEmpty && page < data.int("numPages")
                if rows.isEmpty { error = "没有匹配的结果" }
            } catch { self.error = error.localizedDescription }
        }
    }
}
struct SearchHub: View {
    @ObservedObject var library: Library
    @StateObject private var state: SearchData

    init(library: Library, user: String? = nil) {
        self.library = library
        _state = StateObject(wrappedValue: SearchData(user: user))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                LocalSearchField("输入关键词", text: $state.term, onExit: state.exitSearch)
                    .pointerHighlight().onSubmit { state.run(library) }
                if state.busy { ProgressView().controlSize(.small) }
                Button("搜索") { state.run(library) }.hoverButtons(.borderedProminent)
            }.disabled(state.busy)
            Picker("分类", selection: $state.kind) { ForEach(SearchKind.allCases) { Text($0.rawValue).tag($0) } }.pointerHighlight()
                .pickerStyle(.segmented)
                .disabled(state.busy).onChange(of: state.kind) { _, _ in
                    state.rows = []
                    state.more = false
                    state.error = nil
                }
            if let error = state.error {
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    if state.more {
                        Button("重试") { state.run(library, next: true) }.disabled(state.busy)
                    }
                }
            }
            List {
                if state.rows.isEmpty && !library.searches.isEmpty {
                    HStack {
                        Text("搜索历史").font(.headline)
                        Spacer()
                        Button("清空") {
                            library.searches = []
                            UserDefaults.standard.removeObject(forKey: library.localKey("searches"))
                        }
                    }
                    ForEach(library.searches, id: \.self) { term in
                        Button(term) {
                            state.term = term
                            state.run(library)
                        }.hoverButtons(.plain)
                    }
                }
                if state.rows.isEmpty && !state.busy {
                    Section("实时热搜") {
                        if let error = state.trendsError { Text(error).foregroundStyle(.secondary) }
                        ForEach(state.trends.indices, id: \.self) { i in
                            Button {
                                state.term = state.trends[i]
                                state.run(library)
                            } label: {
                                HStack {
                                    Text("\(i+1)").monospacedDigit().foregroundStyle(i < 3 ? Color.bili : .secondary)
                                        .frame(width: 26)
                                    Text(state.trends[i])
                                }
                            }.hoverButtons(.plain)
                        }
                    }
                }
                ForEach(state.rows.indices, id: \.self) { i in
                    let item = state.rows[i]
                    Button {
                        open(item.row, title: item.title)
                    } label: {
                        HStack {
                            Cover(url: item.cover, width: 240).frame(width: 90, height: 64).clipShape(
                                .rect(cornerRadius: 8))
                            Text(item.title)
                            Spacer()
                        }.contentShape(Rectangle())
                    }.hoverButtons(.plain)
                }
            }.automaticPaging(
                id: "\(state.kind.type)-\(state.keyword)", more: state.more, busy: state.busy, error: state.error
            ) {
                state.run(library, next: true)
            }
            .pullToRefresh(id: "\(state.kind.type)-\(state.keyword)", enabled: !state.busy) {
                if state.rows.isEmpty && state.error == nil { state.trendsRevision += 1 }
                else { state.run(library, refresh: true) }
            }
        }.padding().task(id: state.trendsRevision) {
            if state.kind == .user, !state.term.isEmpty, state.keyword.isEmpty {
                state.run(library)
                return
            }
            state.trendsError = nil
            do { state.trends = try await BiliService.shared.trending() } catch {
                if !Task.isCancelled { state.trendsError = error.localizedDescription }
            }
        }
    }

    func open(_ row: Object, title: String) {
        let name = title.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        switch state.kind {
        case .user: library.show(.author(row.int("mid")))
        case .series, .film:
            library.open(Video(id: "ss" + row.text("season_id"), title: name))
        case .live:
            library.open(Video(id: "live:" + row.text("roomid"), title: name))
        case .article:
            if row.int("id") > 0 { library.show(.article(row.int("id"))) } else { state.error = "这篇专栏缺少编号" }
        case .video: break
        }
    }
}

enum AccountLog: String, CaseIterable, Identifiable {
    case coin, exp, login
    var id: String { rawValue }
    var title: String {
        switch self {
        case .coin: "硬币记录"
        case .exp: "经验记录"
        case .login: "登录记录"
        }
    }
}

@MainActor final class AccountLogStore: ObservableObject {
    @Published var selected = AccountLog.coin
    @Published var revision = 0
    @Published var rows = [Object]()
    @Published var busy = false
    @Published var error: String?
    func load() async {
        let kind = selected
        busy = true
        rows.removeAll()
        error = nil
        defer { if !Task.isCancelled { busy = false } }
        do {
            let root = try await BiliService.shared.request(
                "/x/member/web/\(kind.rawValue)/log", ["jsonp": "jsonp", "web_location": "333.33"],
                referer: "https://account.bilibili.com/")
            try Task.checkCancellation()
            guard let list = root.object("data")["list"] as? [Object] else { throw ClientError("无法读取记录列表") }
            rows = list
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
struct AccountLogs: View {
    @StateObject var state = AccountLogStore()
    var body: some View {
        VStack {
            Picker("记录类型", selection: $state.selected) {
                ForEach(AccountLog.allCases) { kind in Text(kind.title).tag(kind) }
            }.pointerHighlight().labelsHidden().pickerStyle(.segmented).padding(.horizontal, 50)
            if state.busy {
                ProgressView().frame(maxHeight: .infinity)
            } else if let error = state.error {
                FailureView(message: error) { Task { await state.load() } }
            } else if state.rows.isEmpty {
                ContentUnavailableView("暂无记录", systemImage: "list.bullet.rectangle")
            } else {
                List(state.rows.indices, id: \.self) { index in
                    let row = state.rows[index]
                    let login = state.selected == .login
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row.text(login ? "geo" : "reason"))
                            Text(row.text(login ? "time_at" : "time")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(row.text(login ? "ip" : "delta")).monospacedDigit().privacySensitive(login)
                    }.padding(.vertical, 5).textSelection(.enabled)
                }
            }
        }
        .pullToRefresh(id: state.selected, enabled: !state.busy) { state.revision += 1 }
        .padding().task(id: "\(state.selected.rawValue)/\(state.revision)") { await state.load() }
    }
}
