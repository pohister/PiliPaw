import SwiftUI
import WebKit

/// An official chapter URL, or the compact identifier used by the catalog.
struct ComicAddress: Equatable {
    let book: Int
    let chapter: Int?
    var entry: String { "mc\(book)" + (chapter.map { "/\($0)" } ?? "") }
    init?(_ value: String) {
        let parts: [Substring]
        if value.lowercased().hasPrefix("mc") {
            parts = value.split(separator: "/", omittingEmptySubsequences: false)
        } else {
            guard let url = URL(string: https(value)), url.scheme == "https",
                url.host?.lowercased() == "manga.bilibili.com",
                url.port == nil, url.user == nil, url.password == nil
            else { return nil }
            var path = url.path.split(separator: "/")
            if path.first == "m" { path.removeFirst() }
            if path.first == "detail" { path.removeFirst() }
            parts = path
        }
        guard (1...2).contains(parts.count), parts[0].lowercased().hasPrefix("mc"),
            let number = Int(parts[0].dropFirst(2)), number > 0
        else { return nil }
        book = number
        if parts.count == 2 {
            guard let value = Int(parts[1]), value > 0 else { return nil }
            chapter = value
        } else {
            chapter = nil
        }
    }
}

struct ComicPosition: Equatable {
    let index: Int
    let total: Int
    init?(_ value: String) {
        let parts = value.components(separatedBy: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2, let index = Int(parts[0]), let total = Int(parts[1]), index > 0, index <= total else {
            return nil
        }
        self.index = index
        self.total = total
    }
    var label: String { "\(index) / \(total)" }
    func allows(forward: Bool) -> Bool { forward ? index < total : index > 1 }
}

@MainActor final class ComicReaderSession: NSObject, ObservableObject, WKNavigationDelegate {
    let bookID: Int
    let chapters: [ComicEpisode]
    @Published private(set) var chapter: ComicEpisode
    @Published private(set) var page: ComicPosition?
    @Published private(set) var problem: String?
    @Published private(set) var loading = true
    @Published private(set) var turning = false
    @Published var showList = false
    @Published var zoom: CGFloat = 1 {
        didSet {
            guard let web else { return }
            web.setMagnification(zoom, centeredAt: NSPoint(x: web.bounds.midX, y: web.bounds.midY))
        }
    }
    private weak var web: WKWebView?
    private var monitor: Task<Void, Never>?
    private var lastTurn = Date.distantPast
    var url: URL { chapter.official(bookID) }
    init(bookID: Int, chapters: [ComicEpisode], start: ComicEpisode) {
        self.bookID = bookID
        // The directory is usually newest first. Preserve the server's sequence
        // (including extras) rather than sorting chapter names as numbers.
        let first = chapters.first?.ordinal
        let last = chapters.last?.ordinal
        self.chapters = (first ?? 1) > (last ?? 0) ? Array(chapters.reversed()) : chapters
        chapter = start
    }
    func neighbor(forward: Bool) -> ComicEpisode? {
        guard let i = chapters.firstIndex(where: { $0.id == chapter.id }) else { return nil }
        let next = i + (forward ? 1 : -1)
        guard chapters.indices.contains(next), chapters[next].available else { return nil }
        return chapters[next]
    }
    func makeBrowser(store: WKWebsiteDataStore) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.navigationDelegate = self
        browser.allowsMagnification = true
        web = browser
        return browser
    }
    func stop() {
        monitor?.cancel()
        monitor = nil
        web?.stopLoading()
        web?.navigationDelegate = nil
        web = nil
    }
    func open(_ entry: ComicEpisode) {
        guard let web, let actual = chapters.first(where: { $0.id == entry.id }), actual.available else { return }
        monitor?.cancel()
        page = nil
        problem = nil
        turning = false
        loading = true
        chapter = actual
        if zoom != 1 { zoom = 1 }
        web.load(URLRequest(url: url))
    }
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard action.targetFrame?.isMainFrame != false else {
            decisionHandler(.allow)
            return
        }
        guard let url = action.request.url, url.scheme == "https", url.port == nil, url.user == nil,
            url.password == nil,
            let host = url.host?.lowercased(), host == "bilibili.com" || host.hasSuffix(".bilibili.com")
        else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        page = nil
        loading = true
        turning = false
        monitor?.cancel()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        problem = nil
        monitor?.cancel()
        monitor = Task { [weak self, weak webView] in
            while !Task.isCancelled {
                guard let webView else { return }
                if webView.window?.occlusionState.contains(.visible) == true {
                    await self?.readIndicator(webView)
                }
                do { try await Task.sleep(for: .milliseconds(self?.turning == true ? 130 : 750)) } catch { return }
            }
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error)
    {
        failed(error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failed(ClientError("站点阅读器已停止，请重新打开章节"))
    }
    private func failed(_ error: Error) {
        if (error as? URLError)?.code == .cancelled { return }
        monitor?.cancel()
        loading = false
        page = nil
        turning = false
        problem = error.localizedDescription
    }
    private func address(_ webView: WKWebView) -> Int? {
        guard let url = webView.url, let reader = ComicAddress(url.absoluteString), reader.book == bookID else {
            return nil
        }
        return reader.chapter
    }
    // Read only the website's page counter. Never request page bytes, inspect
    // canvas content, or change the reader's own permissions or presentation.
    private func readIndicator(_ webView: WKWebView) async {
        guard let id = address(webView) else {
            if page != nil { page = nil }
            return
        }
        if id != chapter.id {
            guard let entry = chapters.first(where: { $0.id == id }), entry.available else {
                if page != nil { page = nil }
                return
            }
            chapter = entry
            page = nil
        }
        do {
            let text =
                try await webView.evaluateJavaScript(
                    """
                    document.querySelector('.manga-reader .reader-body') &&
                    document.querySelector('.manga-reader .progress-indicator')?.textContent || ''
                    """) as? String
            guard !Task.isCancelled, address(webView) == id else { return }
            let value = text.flatMap(ComicPosition.init)
            if value != page {
                page = value
                turning = false
            } else if turning && Date().timeIntervalSince(lastTurn) > 1.3 {
                turning = false
            }
        } catch {
            guard !Task.isCancelled else { return }
            page = nil
            turning = false
            problem = "站点暂未提供页码，请使用画面内的阅读工具。"
        }
    }
    /// Up and down work in both right-to-left and left-to-right reading modes.
    /// Let the site's normal keyboard handler perform the turn.
    func turn(forward: Bool) {
        guard !turning, let page, page.allows(forward: forward), let web,
            address(web) == chapter.id, let window = web.window,
            let character = UnicodeScalar(forward ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)
        else { return }
        lastTurn = Date()
        turning = true
        window.makeFirstResponder(web)
        let text = String(character)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.function, .numericPad],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text, isARepeat: false,
                    keyCode: forward ? 125 : 126)
            else {
                turning = false
                return
            }
            if type == .keyDown { web.keyDown(with: event) } else { web.keyUp(with: event) }
        }
    }
}
private struct ComicBrowser: NSViewRepresentable {
    let session: ComicReaderSession
    let store: WKWebsiteDataStore
    func makeCoordinator() -> ComicReaderSession { session }
    func makeNSView(context: Context) -> WKWebView {
        let browser = session.makeBrowser(store: store)
        session.open(session.chapter)
        return browser
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    static func dismantleNSView(_ nsView: WKWebView, coordinator: ComicReaderSession) { coordinator.stop() }
}
struct ComicReaderPanel: View {
    let store: WKWebsiteDataStore
    let title: String
    @StateObject private var reader: ComicReaderSession
    @Environment(\.closePanel) private var dismiss
    init(store: WKWebsiteDataStore, bookID: Int, book: ComicCatalog, start: ComicEpisode) {
        self.store = store
        title = book.title
        _reader = StateObject(wrappedValue: ComicReaderSession(bookID: bookID, chapters: book.chapters, start: start))
    }
    var body: some View {
        let frame = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1140, height: 880)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("章节目录", systemImage: "sidebar.leading") { reader.showList.toggle() }.labelStyle(.iconOnly)
                Text(title).font(.headline).lineLimit(1)
                Text(reader.chapter.label).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if reader.loading { ProgressView().controlSize(.small) }
                Button("重新加载", systemImage: "arrow.clockwise") { reader.open(reader.chapter) }.labelStyle(.iconOnly)
                ShareLink(item: reader.url).labelStyle(.iconOnly)
                Link("浏览器打开", destination: reader.url).pointerHighlight()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(12)
            Divider()
            if let error = reader.problem { Text(error).font(.callout).foregroundStyle(.secondary).padding(6) }
            HStack(spacing: 0) {
                if reader.showList {
                    ScrollViewReader { proxy in
                        List(reader.chapters) { row in
                            Button {
                                reader.open(row)
                            } label: {
                                HStack {
                                    Image(
                                        systemName: row.available
                                            ? (row.id == reader.chapter.id ? "book.fill" : "book") : "lock")
                                    Text(row.label).lineLimit(2)
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.hoverButtons(.plain).disabled(!row.available)
                                .foregroundStyle(row.id == reader.chapter.id ? Color.bili : .primary)
                        }.onAppear { proxy.scrollTo(reader.chapter.id, anchor: .center) }
                            .onChange(of: reader.chapter.id) { _, id in proxy.scrollTo(id, anchor: .center) }
                    }.frame(width: 205)
                }
                ComicBrowser(session: reader, store: store)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                if let prev = reader.neighbor(forward: false) {
                    Button("上一话") { reader.open(prev) }.help(prev.label)
                }
                if let next = reader.neighbor(forward: true) {
                    Button("下一话") { reader.open(next) }.help(next.label)
                }
                Spacer()
                if let position = reader.page {
                    Button("上一页", systemImage: "chevron.up") { reader.turn(forward: false) }
                        .disabled(!position.allows(forward: false) || reader.turning)
                    Text(position.label).monospacedDigit().frame(minWidth: 56)
                    Button("下一页", systemImage: "chevron.down") { reader.turn(forward: true) }
                        .disabled(!position.allows(forward: true) || reader.turning)
                } else {
                    Text("可使用站点阅读工具").foregroundStyle(.secondary)
                }
                Spacer()
                Group {
                    Button("缩小", systemImage: "minus.magnifyingglass") { reader.zoom = max(1, reader.zoom - 0.25) }
                        .disabled(reader.zoom <= 1)
                    Button("\(Int(reader.zoom*100))%") { reader.zoom = 1 }.help("恢复原始比例").monospacedDigit()
                    Button("放大", systemImage: "plus.magnifyingglass") { reader.zoom = min(3, reader.zoom + 0.25) }
                        .disabled(reader.zoom >= 3)
                }.labelStyle(.iconOnly)
            }.padding(12)
        }.frame(idealWidth: min(1160, frame.width - 88), idealHeight: min(930, frame.height - 118))
    }
}
