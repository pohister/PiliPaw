import AppKit
import SwiftUI
import WebKit
import ScreenCaptureKit

private final class CommentImageFixture: URLProtocol {
    static var data = Data()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class EscapeFeedFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor private final class BindingState: ObservableObject {
    @Published var shown = false
    @Published var busy = true
    @Published var draft: PostModel.Editor?
    var attempts = 0
    var dismissed = 0
}

private struct BindingFixture: View {
    @ObservedObject var state: BindingState
    var body: some View {
        Color.clear
            .childWindow("辅助窗口", isPresented: $state.shown, onDismiss: { state.dismissed += 1 }) {
                Text("辅助窗口").panelCloseDisabled(state.busy) { state.attempts += 1 }
            }
            .childWindow("动态编辑器", item: $state.draft) { draft in
                Text(draft.id.uuidString)
            }
    }
}

@main @MainActor struct PanelCheck {
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw ClientError(message) }
    }

    static func wait(_ label: String, until ready: () -> Bool) async throws {
        let start = CACurrentMediaTime()
        while !ready() {
            guard CACurrentMediaTime() - start < 2 else { throw ClientError(label) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func clickBlank(_ window: NSWindow) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 24, y: 24), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
    }

    static func command(_ window: NSWindow, _ key: String) {
        window.makeKeyAndOrderFront(nil)
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "r" ? 15 : 13)!)
    }

    static func close(_ panel: ReadingPanel) async throws {
        command(panel, "w")
        try await wait("⌘W 未关闭目标窗口") { !panel.isVisible && !ReadingPanel.openWindows.contains(panel) }
    }

    static func escape(_ window: NSWindow, repeated: Bool = false) {
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: repeated, keyCode: 53)!)
    }

    private static func escapeNavigation(_ library: Library, main: NSWindow, state: BindingState) async throws {
        try await wait("主窗口未就绪") { library.presentation.main === main }
        library.section = .saved
        library.search = "示例"
        library.query = library.search
        escape(main)
        try check(main.isVisible && library.query.isEmpty && library.search.isEmpty, "Esc 未退回搜索前的页面")
        library.selecting = true
        library.selection = ["示例"]
        escape(main)
        try check(!library.selecting && library.selection.isEmpty, "Esc 未退出管理模式")
        state.shown = true
        try await wait("未挂载关闭保护") { ReadingPanel.openWindows.last?.blockedClose != nil }
        let parent = ReadingPanel.openWindows.last!
        escape(parent)
        try check(parent.isVisible && state.attempts == 1, "Esc 绕过关闭保护")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EscapeFeedFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let posts = PostModel(api: BiliService(session: session))
        posts.topic = SocialTarget(id: "123", name: "测试")
        let feed = ReadingPanel()
        library.section = .subscriptions
        feed.present(DynamicView(library: library, mid: nil, following: posts), title: "动态", kind: "esc.feed",
                     size: CGSize(width: 820, height: 550), in: main)
        try await Task.sleep(for: .milliseconds(180))
        feed.orderOut(nil)
        let nested = ReadingPanel()
        let catalog = CatalogModel()
        catalog.back = [.browse(.comics, "")]
        nested.present(SocialChild(title: "目录") { CatalogBody(library: library, model: catalog, inSpace: true) },
                       title: "子目录", kind: "esc.catalog", size: CGSize(width: 700, height: 500), in: parent)
        try await Task.sleep(for: .milliseconds(180))
        escape(nested, repeated: true)
        try check(catalog.back.count == 1 && nested.isVisible, "按键重复触发返回")
        escape(nested)
        try await wait("没有优先返回目录") { catalog.back.isEmpty && catalog.page.title == "漫画" }
        try check(nested.isVisible && parent.isVisible, "返回目录时关闭了窗口")
        try await Task.sleep(for: .milliseconds(100))
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 180, height: 100))
        text.string = "未提交内容"
        nested.contentView?.addSubview(text)
        try check(nested.makeFirstResponder(text), "没有聚焦编辑区")
        escape(nested)
        try check(nested.isVisible && nested.firstResponder !== text && text.string == "未提交内容", "Esc 误关编辑窗口")
        escape(nested)
        try await wait("顶层 Esc 没有关闭子窗口") { !nested.isVisible }
        try check(parent.isVisible && main.isVisible, "关闭子窗口连带关闭其他窗口")
        try check(posts.topic?.id == "123", "Esc 影响隐藏窗口中的动态")
        feed.makeKeyAndOrderFront(nil)
        feed.makeFirstResponder(nil)
        escape(feed)
        try await wait("动态没有返回话题上级") { posts.topic == nil && !posts.busy }
        try check(feed.isVisible && posts.error == nil, "动态返回影响窗口或刷新失败")
        try await close(feed)
        print("PASS Esc leaves hidden feed intact and returns from the visible topic")
        state.busy = false
        try await wait("未解除关闭保护") { parent.blockedClose == nil }
        try await close(parent)
        print("PASS Esc search return, batch selection, blocked close, nested back, repeat, editor and scoped dismissal")
    }

    private static func bindings(_ state: BindingState) async throws {
        state.shown = true
        try await wait("未挂载繁忙状态") { ReadingPanel.openWindows.last?.blockedClose != nil }
        let child = ReadingPanel.openWindows.last!
        command(child, "w")
        try check(state.attempts == 1 && child.isVisible && state.shown, "繁忙时未保护当前窗口")
        state.busy = false
        try await wait("未解除关闭保护") { child.blockedClose == nil }
        try await close(child)
        try check(!state.shown && state.dismissed == 1, "窗口绑定未正确复位")
        state.shown = true
        try await wait("绑定重新打开失败") { ReadingPanel.openWindows.count == 1 }
        state.shown = false
        try await wait("绑定关闭未触发单次完成回调") { ReadingPanel.openWindows.isEmpty && state.dismissed == 2 }

        state.draft = .init()
        try await wait("未创建第一份草稿") { ReadingPanel.openWindows.count == 1 }
        let first = ReadingPanel.openWindows[0]
        let next = PostModel.Editor()
        state.draft = next
        try await wait("第二份草稿覆盖第一份") { ReadingPanel.openWindows.count == 2 }
        let second = ReadingPanel.openWindows[1]
        try await close(first)
        try check(state.draft?.id == next.id && second.isVisible, "关闭旧草稿影响新草稿")
        try await close(second)
        try check(state.draft == nil && ReadingPanel.openWindows.isEmpty, "未释放草稿绑定")
        print("PASS independent editor sessions, busy close guard, binding reopen and scoped dismissal")
    }

    static func gallery(on owner: ReadingPanel, main: NSWindow) async throws {
        let sample = "https://i0.hdslb.com/bfs/sample.jpg"
        let original = try ImageStore.url(sample, width: nil)
        let preview = try ImageStore.url(sample, width: 400)
        try check(original.absoluteString == sample && preview.absoluteString == sample + "@400w_85q.webp", "原图地址有误")
        let invalid = ["file:///first", "file:///second"]
        let model = PhotoGallery(invalid, at: 1)
        await model.load()
        try check(model.image == nil && model.error != nil, "未显示加载失败")
        model.select(0)
        try check(model.index == 0 && model.error == nil, "切图没有复位")

        func openPhoto(_ index: Int) async throws -> ReadingPanel {
            let existing = ReadingPanel.openWindows
            PhotoGallery.open(invalid, at: index, in: owner)
            try await wait("没有打开独立图片窗口") {
                ReadingPanel.openWindows.contains { !existing.contains($0) && $0.isVisible }
            }
            return ReadingPanel.openWindows.first { !existing.contains($0) && $0.isVisible }!
        }
        let a = try await openPhoto(0)
        let b = try await openPhoto(1)
        try check(a.titleVisibility == .hidden && b.titleVisibility == .hidden, "评论图片仍保留查看器标题")
        clickBlank(main)
        try check(a.isVisible && b.isVisible && owner.isVisible, "点击主窗口关闭了图片或原窗口")
        try check(a.frame.origin != b.frame.origin && a.isMovable && a.styleMask.contains(.resizable), "图片窗口重叠或不能调整")
        owner.close()
        try await wait("原窗口没有关闭") { !owner.isVisible }
        try check(a.isVisible && b.isVisible, "关闭原窗口连带关闭了图片")
        try await close(b)
        try check(a.isVisible, "⌘W 连带关闭了其他图片")
        try await close(a)
        print("PASS gallery selection, independent pictures, outside click and scoped cmd+w")
    }

    // Isolated preferences and a generated silent movie. No network source or account.
    static func offlineSession(_ library: Library, path: String) async throws {
        precondition(Bundle.main.bundleIdentifier != NativeRelease.bundleID)
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let tag = UUID().uuidString
        let defaults = UserDefaults.standard
        library.identity = tag
        let old = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var prefs = old
        prefs.merge(["restoreWindows": true, "restoreQueue": true, "miniOnTop": true, "offlineResume": true,
                     "incognito": false, "autoFullScreen": false, "autoPlayEnable": true, "speed": 1.0,
                     "mediaKeys": false]) { _, new in new }
        defaults.setVolatileDomain(prefs, forName: UserDefaults.argumentDomain)
        var video = Video(id: "BV0000000012", title: "离线续播与文稿", duration: 90)
        video.cid = Int.random(in: 10_000_000...99_999_999)
        video.partIndex = 3
        var item = CachedItem(video: video, part: "C", quality: "测试", separateAudio: false, created: Date(), base: folder)
        try FileManager.default.createDirectory(at: item.directory, withIntermediateDirectories: true)
        defer {
            library.presentation.closeAll()
            library.forgetSession("windows")
            library.forgetSession("queue")
            defaults.removeObject(forKey: "offlineProgress." + item.id + library.localSuffix)
            defaults.setVolatileDomain(old, forName: UserDefaults.argumentDomain)
            do { try FileManager.default.removeItem(at: folder) } catch { preconditionFailure(error.localizedDescription) }
        }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: item.videoFile)
        let store = library.cache
        try await wait("离线索引未就绪") { !store.indexing && library.presentation.main != nil }
        store.items = [item]
        let manager = library.presentation
        library.openOffline(item, at: 11)
        guard let player = manager.recentPlayer, let window = player.window as? ReadingPanel else {
            throw ClientError("未打开离线窗口")
        }
        try await wait("离线首帧未就绪") { player.ready && player.clock.time >= 11 && !player.clock.paused }
        player.setPauseDeadline(Date().addingTimeInterval(0.24))
        try await wait("定时未暂停") { player.pauseDeadline == nil && player.clock.paused }
        let step = player.clock.time
        let note = LocalNote(player, text: "测试")
        try check(note.timedLink?.query?.hasPrefix("p=3&t=") == true && note.video.cid == video.cid, "丢失分 P")
        let primary = folder.appendingPathComponent("甲.srt")
        let second = folder.appendingPathComponent("乙.vtt")
        try "1\n00:00:01,000 --> 00:00:39,500\n第一轨\n".write(to: primary, atomically: true, encoding: .utf8)
        try "WEBVTT\n\n00:01.000 --> 00:39.500\n第二轨\n".write(to: second, atomically: true, encoding: .utf8)
        player.importTrack(primary, secondary: false)
        try await wait("第一字幕未就绪") { player.captions.first?.text == "第一轨" }
        player.importTrack(second, secondary: true)
        try await wait("第二字幕未就绪") { player.secondaryText.rows.first?.text == "第二轨" }
        try check(player.captions.first?.text == "第一轨" && player.secondaryID != player.subtitleID, "字幕被覆盖")
        library.show(.transcript, player: player)
        guard let space = manager.spaces.last, space.player === player, let panel = manager.panel(for: space.id) else {
            throw ClientError("离线文稿窗口丢失播放来源")
        }
        try await close(panel)
        player.toggleMini()
        try check(player.mini && window.level == .floating, "迷你播放未浮动")
        library.enqueue(Video(id:"BV0000000034", title: "下一条"))
        library.saveSession()
        try await close(window)
        try check(abs(item.resumePosition(suffix: library.localSuffix) - step) < 0.3, "关窗未保存离线进度")
        library.clearQueue()
        library.restoreSession()
        try await wait("会话未恢复") { manager.players.count == 1 && manager.recentPlayer?.ready == true }
        let resumed = manager.players[0]
        try check(resumed.mini && resumed.clock.paused && abs(resumed.clock.time - step) < 0.3
                    && library.queue.first?.id == "BV0000000034", "离线会话位置、队列或迷你窗口状态有误")
        resumed.toggleMini()
        try check(!resumed.mini && resumed.window?.level == .normal, "窗口未恢复")
        try await close(resumed.window as! ReadingPanel)
        print("PASS offline window, timed pause, two imported captions, transcript ownership, note part/time and paused mini + queue restore")
        item.episode = 4321
        library.openOffline(item)
        try await wait("未重新载入离线进度") { manager.recentPlayer?.ready == true }
        let episode = manager.players[0]
        let epNote = LocalNote(episode, text: "番剧")
        try check(epNote.timedLink?.path == "/bangumi/play/ep4321" && epNote.video.requestedEpisode == 4321,
                  "缓存分集笔记链接错误")
        print("PASS cached episode note links to the correct episode")
    }

    static func main() {
        _ = NSApplication.shared
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                print("FAIL", error.localizedDescription)
                exit(1)
            }
        }
        NSApp.run()
    }

    static func run() async throws {
        if CommandLine.arguments.contains("--comment-time") {
            let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
            context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 32, width: 64, height: 32))
            CommentImageFixture.data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
            ImageStore.fixture = CommentImageFixture.self
        }
        let library = Library()
        let presentation = library.presentation
        let binding = BindingState()
        let host = NSHostingView(rootView: Color.clear.frame(width: 980, height: 675)
            .background { BindingFixture(state: binding) }
            .background { WorkspacePresenter(library: library, presentation: presentation) })
        let main = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        main.contentView = host
        main.center()
        main.orderFront(nil)
        defer {
            for panel in ReadingPanel.openWindows { panel.close() }
            main.orderOut(nil)
        }

        func open(_ route: Route) async throws -> (id: UUID, panel: ReadingPanel) {
            let before = Set(presentation.spaces.map(\.id))
            let start = CACurrentMediaTime()
            library.show(route)
            guard let id = presentation.spaces.first(where: { !before.contains($0.id) })?.id else {
                throw ClientError("没有新增独立窗口")
            }
            try await wait("窗口未出现") { presentation.panel(for: id)?.isVisible == true }
            let panel = presentation.panel(for: id)!
            try check(panel.parent == nil && panel.sheetParent == nil && panel.isMovable
                      && panel.styleMask.contains([.titled, .closable, .resizable]), "窗口被锁定或依附于主窗口")
            print("PASS", route.title, "mount ms", Int((CACurrentMediaTime() - start) * 1000))
            return (id, panel)
        }

        if CommandLine.arguments.contains("--escape") {
            try await escapeNavigation(library, main: main, state: binding)
            return
        }
        if CommandLine.arguments.contains("--photo-gestures") {
            try await photoGestures(main)
            let parent = try await open(.queue)
            try await gallery(on: parent.panel, main: main)
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--offline-session") {
            try await offlineSession(library, path: CommandLine.arguments[index + 1])
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--comment-time") {
            try await commentTime(library, path: CommandLine.arguments[index + 1])
            return
        }
        if CommandLine.arguments.contains("--online-window") {
            try await onlineWindow(library, main: main)
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--fullscreen") {
            try await fullscreen(library, path: CommandLine.arguments[index + 1])
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--video-controls") {
            let path = CommandLine.arguments[index + 1]
            try await controls(library, path: path)
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--playback") {
            let paths = CommandLine.arguments.dropFirst(index + 1)
            guard paths.count == 2 else { throw ClientError("请传入两个本地无声视频文件") }
            try await playback(library, main: main, paths: Array(paths))
            return
        }
        if CommandLine.arguments.contains("--nested-taps") {
            var root = Comment(id: 1, author: "原作者", avatar: "", vip: false, text: "完整原文", likes: 1)
            root.preview = (2...3).map { id in
                Comment(id: id, author: "用户\(id)", avatar: "", vip: false, text: "第\(id)层回复的完整正文",
                        likes: 1, root: 1, parent: id - 1)
            }
            root.previewPage = 1
            var panel = try await open(.replies(42, root, type: 17)).panel
            func findScroll(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView { return scroll }
                return view.subviews.compactMap(findScroll).first
            }
            for id in 2...3 {
                try await Task.sleep(for: .milliseconds(280))
                guard let scroll = findScroll(panel.contentView!) else { throw ClientError("评论区未挂载") }
                let clip = scroll.contentView
                // First reply body in a fixed, one-line comment fixture.
                let point = clip.convert(CGPoint(x: 40, y: clip.isFlipped ? 192 : clip.bounds.height - 192), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
                }
                try await wait("第 \(id) 层正文未响应点击") { presentation.spaces.count >= id }
                guard presentation.spaces.count == id, let space = presentation.spaces.last,
                      case .replies(42, let target, 17) = space.route, target.id == id, target.threadRoot == 1,
                      let next = presentation.panel(for: space.id), next !== panel, panel.isVisible else {
                    throw ClientError("点击后所在楼层、来源类型或原窗口错误")
                }
                panel = next
            }
            try await close(panel)
            try check(presentation.spaces.count == 2 && ReadingPanel.openWindows.allSatisfy(\.isVisible),
                      "关闭第三层时影响前两层")
            print("PASS two successive comment body clicks open independent children and preserve root and type")
            return
        }

        var signedRoutes: [Route] = []
        if CommandLine.arguments.contains("--signed-in") {
            let api = BiliService.shared
            await api.useWebSession(await library.webStore.httpCookieStore.allCookies())
            guard let profile = try await api.account() else { throw ClientError("未登录") }
            library.account = profile
            let detail = try await api.detail("BV1YRxn6jE6e")
            let comments = try await api.comments(detail.aid, page: 1)
            guard let parent = comments.first(where: { $0.replies > 0 }) else { throw ClientError("缺少楼中楼") }
            signedRoutes = [.author(profile.mid), .repliesFor(1, detail.aid, "评论"), .replies(detail.aid, parent)]
            let thread = SheetState(parent: parent)
            try await thread.fetchComments(detail.aid, in: library, parent: parent)
            guard let nested = thread.comments.first(where: { $0.root == parent.id }) else {
                throw ClientError("未读取到有父级的子回复")
            }
            signedRoutes.append(.replies(detail.aid, thread.nestedComment(nested)))
            let feed = try await api.socialFeed()
            if let id = feed.items("items").first?.text("id_str"), !id.isEmpty {
                signedRoutes.append(.dynamicDetail(id))
            }
        }

        try await bindings(binding)
        var invalidations = 0
        let observer = library.objectWillChange.sink { invalidations += 1 }
        defer { observer.cancel() }
        let first = try await open(.queue)
        let second = try await open(.queue)
        try check(first.panel.isVisible && first.panel.frame.origin != second.panel.frame.origin,
                  "同类窗口覆盖了之前的窗口")
        let editor = try await open(.comment(1, nil))
        clickBlank(main)
        try check(editor.panel.isVisible && first.panel.isVisible && second.panel.isVisible, "空白点击关闭了窗口")
        try await close(editor.panel)
        try await gallery(on: first.panel, main: main)
        try await wait("窗口关闭后仍残留原会话") { presentation.spaces.map(\.id) == [second.id] }

        let panel = second.panel
        guard let screen = panel.screen else { throw ClientError("窗口没有屏幕") }
        let bounds = screen.visibleFrame
        let before = panel.frame
        let target = NSRect(x: bounds.minX + 36, y: bounds.minY + 38,
                            width: min(before.width + 80, bounds.width - 80), height: before.height - 44)
        panel.setFrame(target, display: true)
        let saved = panel.frame
        try check(saved.origin != before.origin && saved.width > before.width && saved.height < before.height,
                  "拖动或非等比缩放失败")
        presentation.close(second.id)
        try await wait("未按编号关闭窗口") { !panel.isVisible && presentation.spaces.isEmpty }
        let restored = try await open(.queue)
        let frame = restored.panel.frame
        try check(abs(frame.minX - saved.minX) < 2 && abs(frame.minY - saved.minY) < 2
                  && abs(frame.width - saved.width) < 2 && abs(frame.height - saved.height) < 2, "未恢复同类窗口位置与尺寸")
        try await close(restored.panel)
        print("PASS independent workspaces, move, free resize and frame restore")

        // The underlying detail stays open while different replies are read.
        let detail = ReadingPanel()
        detail.present(Text("原文"), title: "原文", kind: "fixture.detail",
                       size: CGSize(width: bounds.width * 0.8, height: bounds.height * 0.8), in: main)
        func commentWindow(_ id: Int) -> ReadingPanel {
            let row = Comment(id: id, author: "作者", avatar: "", vip: false, text: "回复", likes: 0)
            let route = Route.replies(42, row, type: 17)
            let child = ReadingPanel()
            child.present(Text(row.text), title: route.title, kind: route.frameKey,
                          size: CGSize(width: 735, height: 555), in: detail)
            return child
        }
        let original = commentWindow(1)
        let anchor = original.frame
        try await close(original)
        for id in 2...4 {
            let reopened = commentWindow(id)
            try check(reopened.frame == anchor, "评论窗口重复关闭再打开时发生偏移")
            try await close(reopened)
        }
        let moved = commentWindow(5)
        let offset = commentWindow(6)
        try check(offset.frame.origin != moved.frame.origin, "并存评论窗口没有避让")
        let desired = NSRect(x: bounds.minX + 28, y: bounds.minY + 32, width: 592, height: 388)
        moved.setFrame(desired, display: true)
        try await close(moved)
        try await close(offset)
        let last = commentWindow(7)
        try check(last.frame == desired, "自动错开的窗口关闭后覆盖了上次手动设置")
        try await close(last)
        try await close(detail)
        print("PASS stable comment placement across 7 windows, manual frame retained after closing offset sibling")

        var opened = [ReadingPanel]()
        for route in signedRoutes {
            let (_, current) = try await open(route)
            try check(opened.allSatisfy { $0.isVisible }, "嵌套打开时关闭了原窗口")
            opened.append(current)
            if case .dynamicDetail = route {
                try await wait("动态详情未注册刷新") { current.refresh != nil }
                let reload = current.refresh!
                var requests = 0
                current.refresh = { requests += 1; reload() }
                command(current, "r")
                try check(requests == 1 && current.isVisible, "详情未独立响应 ⌘R")
                print("PASS cmd+r delivered once to current detail")
            }
        }
        for panel in opened.reversed() { try await close(panel) }
        try await wait("关闭后残留面板") { presentation.spaces.isEmpty && ReadingPanel.openWindows.isEmpty }
        try check(main.isVisible && invalidations == 0, "关闭子窗口影响了主界面")
        print("PASS parent observation events", invalidations)
    }
}

extension PanelCheck {
    // Feed real frames to each native engine without login, network video or watch history.
    static func playback(_ library: Library, main: NSWindow, paths: [String]) async throws {
        let manager = library.presentation
        try await wait("主窗口未就绪") { manager.main === main }
        let items = paths.enumerated().map { Video(id: $0.element, title: "本机视频 \($0.offset + 1)") }
        let initial = library.section
        library.scrollTarget = "position"
        func playing(_ item: Video) async throws -> (Playback, ReadingPanel) {
            library.open(item)
            guard let session = manager.recentPlayer, let panel = session.window as? ReadingPanel else {
                throw ClientError("播放窗口未挂载")
            }
            try await wait("视频首帧超时") { session.failed != nil || session.ready && session.clock.time > 0.1 }
            if let failure = session.failed { throw ClientError(failure) }
            try check(panel.title == item.title && panel.isVisible && panel.isMovable && panel.styleMask.contains(.resizable)
                && panel.collectionBehavior.contains(.fullScreenPrimary)
                && session.engine?.view.window === panel, "真实渲染层没有绑定正确的独立窗口")
            return (session, panel)
        }

        let (first, left) = try await playing(items[0])
        let original = first.engine
        library.queue = [items[1]]
        let (second, right) = try await playing(items[1])
        try await wait("新开视频没有暂停旧视频") { first.clock.paused }
        let held = first.clock.time
        let moving = second.clock.time
        try await wait("第二个播放器没有推进") { second.clock.time > moving + 0.15 }
        try check(first.clock.time == held && first.engine === original && first.engine !== second.engine
            && first.video.id != second.video.id && left.isVisible && left.frame.origin != right.frame.origin,
            "新窗口覆盖了旧播放器或串用了时钟")
        try check(main.isVisible && library.scrollTarget == "position" && library.section == initial,
                  "打开播放器改变了主界面")
        print("PASS two rendering windows, independent engines and clocks, first paused at", held)

        // Switch only the metadata to a deterministic online-layout fixture.
        // The rendered video continues to come from the generated local file.
        second.video = Video(id: "BV0000000000", title: "测试视频")
        second.detail = Detail(video: second.video, aid: 42, summary: "简介", parts: [], avatar: "", likes: 2, comments: 1)
        second.comments = [Comment(id: 1, author: "用户", avatar: "", vip: false, text: "测试评论", likes: 1)]
        second.moreComments = false
        second.related = [RelatedVideo(video: items[0])]
        func scrolls(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap(scrolls)
        }
        for (width, tab) in [(1060, Panel.related), (760, Panel.comments)] {
            right.setContentSize(CGSize(width: width, height: 576))
            second.panel = tab
            try await Task.sleep(for: .milliseconds(230))
            guard let surface = second.engine?.view, let view = right.contentView else {
                throw ClientError("播放画面丢失")
            }
            let video = surface.convert(surface.bounds, to: nil)
            let panels = scrolls(view).map { $0.convert($0.bounds, to: nil) }
            guard let sidebar = panels.first(where: { $0.minX >= video.maxX - 1 && $0.width > 260 }) else {
                throw ClientError("视频没有与\(tab.rawValue)并排显示 · \(video) · \(panels)")
            }
            try check(second.panel == tab && video.minX <= 1 && video.width > 400 && sidebar.maxX <= view.bounds.width + 1,
                      "缩放窗口后视频或侧栏被截断")
            print("PASS left video", video.width, "right", tab.rawValue, sidebar.width)
        }
        second.toggleTheater()
        try await wait("影院模式未铺满当前窗口") { (second.engine?.view.bounds.width ?? 0) >= 758 }
        try check(!first.theater && first.engine === original, "影院模式影响其他窗口")
        second.toggleTheater()
        second.advanceQueue?()
        try check(library.queue.count == 1, "非队列播放器误取下一项")
        try await close(right)
        try check(second.engine == nil && second.window == nil && left.isVisible && first.engine === original
                  && manager.recentPlayer === first, "关闭当前窗口影响其他播放器")
        first.toggle()
        try await wait("首个视频无法继续播放") { first.clock.time > held + 0.1 }
        first.advanceQueue?()
        try await wait("连播未在原窗口接续") { first.video.id == items[1].id && first.ready && first.window === left }
        try check(manager.players.count == 1 && library.queue.isEmpty, "连播意外创建了额外的播放器")
        try await close(left)
        try check(manager.players.isEmpty && manager.recentPlayer == nil && first.engine == nil && main.isVisible,
                  "关闭后仍有播放资源或主界面丢失")
        print("PASS scoped theater, cmd+w, resume and queue handoff, all engines released")
    }
}

extension PanelCheck {
    // Use a silent local clip longer than 70 s and seeded replies. No remote
    // comment fetches, progress reports or account writes.
    static func commentTime(_ library: Library, path: String) async throws {
        let sample = Comment.parse(["content": ["message": "片头0:00[笑]1：02：03 123:45",
            "emote": ["[笑]": ["url": "//example.org/smile"]]]])
        try check(sample.pieces == [.text("片头"), .timestamp("0:00", 0),
            .sticker(name: "[笑]", url: "https://example.org/smile", large: false),
            .timestamp("1：02：03", 3723), .text(" "), .timestamp("123:45", 7425)], "时间戳与表情分词错误")
        let invalid = "1:99 60:74:04 16:9 2:52:09:13 https://example.org/3:15 BV123:45"
        try check(Comment.parse(["content": ["message": invalid]]).pieces.isEmpty, "错误识别时间戳")
        print("PASS mixed timestamps and stickers, malformed times and URL boundaries")

        let manager = library.presentation
        try await wait("主窗口未就绪") { manager.main != nil }
        library.open(Video(id: path, title: "时间戳测试"))
        guard let player = manager.recentPlayer, let panel = player.window as? ReadingPanel else {
            throw ClientError("未创建播放窗口")
        }
        player.record = nil
        player.report = nil
        try await wait("测试样片未就绪") { player.ready && player.clock.duration > 70 }
        if !player.clock.paused { player.toggle() }
        try await wait("测试样片没有暂停") { player.clock.paused }
        var thread = Comment.parse(["rpid": 1, "rcount": 2, "member": ["uname": "原作者"],
            "content": ["message": "0:12 片头 99:10"], "replies": [
                ["rpid": 2, "root": 1, "parent": 1, "member": ["uname": "林间"], "content": ["message": "0：34 精华回复"]],
                ["rpid": 3, "root": 1, "parent": 2, "member": ["uname": "第二层"], "content": ["message": "0:01:05 第二层"]]
            ]])
        player.video.id = "BV0000000001"
        player.detail = Detail(video: player.video, aid: 42, summary: "", parts: [], avatar: "", likes: 0, comments: 3)
        player.comments = [thread]
        player.moreComments = false
        player.panel = .comments
        panel.setContentSize(NSSize(width: 1060, height: 740))
        panel.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(350))

        func click(_ window: NSWindow, _ x: CGFloat, _ top: CGFloat, seconds: Int? = nil) async throws {
            let count = manager.spaces.count
            let view = window.contentView!
            let point = view.convert(CGPoint(x: x, y: view.isFlipped ? top : view.bounds.height - top), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
            guard let seconds else { return }
            try await wait("点击时间戳后未跳转至 \(seconds) 秒") { abs(player.clock.time - Double(seconds)) < 0.3 }
            try check(manager.spaces.count == count && player.clock.paused, "跳转同时打开新窗口或更改暂停状态")
        }
        try await click(panel, 790, 132, seconds: 12)
        try await click(panel, 837, 191, seconds: 34)
        print("PASS sidebar and highlighted reply seek on the same paused player")

        let sticker = "https://fixture.invalid/1.png"
        var mixed = Comment.parse(["rpid": 11, "like": 26, "member": ["uname": "FF7_REMAKE",
            "official_verify": ["type": 0], "level_info": ["current_level": 6]], "content": [
            "message": "0:24 &#34;#FF7R系列# &#34;[笑]", "emote": ["[笑]": ["url": sticker]]]])
        try check(mixed.pieces == [.timestamp("0:24", 24), .text(" \"#FF7R系列# \""),
                                   .sticker(name: "[笑]", url: sticker, large: false)], "带引号的时间戳与表情分词异常")
        mixed.pictures = ["https://fixture.invalid/2.png", "https://fixture.invalid/3.png"]
        let long = Comment.parse(["rpid": 36, "member": ["uname": "折叠检查"], "content": [
            "message": String(repeating: "大图[笑]1234 演示文字1234", count: 36),
            "emote": ["[笑]": ["url": sticker, "meta": ["size": 2]]]]])
        player.comments = [mixed, long]
        try await wait("未加载表情或图片") {
            ImageStore.shared.cachedBitmap(sticker + "@96") != nil &&
                mixed.pictures.allSatisfy { ImageStore.shared.cachedBitmap($0 + "@400") != nil }
        }
        try await Task.sleep(for: .milliseconds(140))
        let v = panel.contentView!
        func capture(_ name: String) throws {
            guard let dir = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"] else { return }
            let rect = NSRect(x: 718, y: 0, width: 342, height: 700)
            let bitmap = v.bitmapImageRepForCachingDisplay(in: rect)!
            v.cacheDisplay(in: rect, to: bitmap)
            let path = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
            try bitmap.representation(using: .png, properties: [:])!.write(to: path)
        }
        try capture("rich")
        try await click(panel, 790, 132, seconds: 24)
        print("PASS native inline timestamp with sticker")
        let before = ReadingPanel.openWindows
        try await click(panel, 917, 197)
        try await wait("图片未打开") { ReadingPanel.openWindows.count > before.count }
        guard let gallery = ReadingPanel.openWindows.first(where: { !before.contains($0) }) else {
            throw ClientError("图片窗口未就绪")
        }
        gallery.close()
        print("PASS image click opens new gallery")
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        guard let show = all(v).compactMap({ $0 as? NSButton }).first(where: { $0.title == "显示更多" && !$0.isHidden }) else {
            throw ClientError("折叠控件缺失")
        }
        show.performClick(nil)
        try await Task.sleep(for: .milliseconds(250))
        try capture("rich-expanded")
        try check(show.title == "收起", "无法展开")
        print("PASS rich expansion")

        // The preview combines Latin, CJK and two sizes of inline attachments.
        // Exercise decorated → plain reuse at fixed width, without account data.
        let decorated = Comment.parse([
            "rpid": 14, "rcount": 14, "mid": 114, "like": 103, "ctime": 1763442000,
            "reply_control": ["location": "IP属地：上海"],
            "member": ["uname": "评论用户", "level_info": ["current_level": 6], "is_senior_member": 1,
                       "official_verify": ["type": 0], "pendant": ["image": "https://fixture.invalid/frame.png"],
                       "fans_detail": ["medal_name": "星光", "level": 24, "medal_color": 4652487,
                                       "medal_color_name": 2057894, "medal_color_start": 5747108, "medal_color_end": 4652487],
                       "user_sailing": ["cardbg": ["image": "https://fixture.invalid/card.png",
                                      "fan": ["is_fan": 1, "number": 128, "num_prefix": "NO.", "num_desc": "0128", "color": "#ffffff"]]]],
            "content": ["message": "这里是带有粉丝牌和装扮的主评论。"],
            "replies": [
                ["rpid": 15, "root": 14, "mid": 115, "member": ["uname": "偷国崩大人的苦茶子"],
                 "content": ["message": "毕竟英文语言太有力气了[笑][笑]", "emote": ["[笑]": ["url": sticker]]]],
                ["rpid": 16, "root": 14, "mid": 116, "member": ["uname": "小林", "vip": ["vipStatus": 1]],
                 "content": ["message": "非常赞同[笑] 0:34", "emote": ["[笑]": ["url": sticker, "meta": ["size": 2]]]]]
            ]
        ])
        player.comments = [decorated, thread]
        try await Task.sleep(for: .milliseconds(240))
        try capture("decorated")
        print("PASS decorated comment mounted, preview count", decorated.preview.count)
        thread.previewPage = 1
        player.comments = [thread]
        try await Task.sleep(for: .milliseconds(170))
        try await click(panel, 866, 132)
        func detail(_ id: Int) async throws -> ReadingPanel {
            try await Task.sleep(for: .milliseconds(280))
            guard let space = manager.spaces.last, space.player === player, case .replies(42, let entry, 1) = space.route,
                  entry.id == id, let window = manager.panel(for: space.id) else { throw ClientError("未正确打开详情 \(id)") }
            return window
        }
        let first = try await detail(1)
        // Selectable Text uses AppKit text interaction and handles links only
        // in an active application. Give this test window keyboard focus.
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        first.makeKeyAndOrderFront(nil)
        try await wait("测试窗口未激活") { NSApp.isActive && first.isKeyWindow }
        try await click(first, 65, 103, seconds: 12)
        library.open(Video(id: path, title: "其他播放窗口"))
        guard let other = manager.recentPlayer, other !== player else { throw ClientError("缺少另一播放窗口") }
        other.record = nil
        other.report = nil
        try await wait("另一播放窗口未就绪") { other.ready && other.clock.duration > 70 }
        if !other.clock.paused { other.toggle() }
        try await wait("另一播放窗口没有暂停") { other.clock.paused }
        let position = other.clock.time
        try await click(first, 82, 243, seconds: 34)
        try await click(first, 153, 243)
        let next = try await detail(2)
        try await click(next, 91, 243, seconds: 65)
        try check(abs(other.clock.time - position) < 0.3, "跳转到了另一个播放器")
        print("PASS selectable original, nested replies, plain body navigation and player isolation")
    }

    static func onlineWindow(_ library: Library, main: NSWindow) async throws {
        // Use a guest session and process-only overrides. Never write a local
        // viewing record or sync progress while exercising the real media URL.
        let defaults = UserDefaults.standard
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(["incognito": true, "autoFullScreen": false, "autoPlayEnable": true,
            "defaultShowComment": false, "showVideoReply": true, "showRelatedVideo": true, "volume": 0.0],
            forName: UserDefaults.argumentDomain)
        await BiliService.shared.useWebSession([])
        let manager = library.presentation
        try await wait("主窗口未就绪") { manager.main === main }
        try check(Playback().volume == 0 && defaults.bool(forKey: "incognito"), "测试隔离未启用")
        if CommandLine.arguments.contains("--collection") {
            let list = try await BiliService.shared.detail("BV1YRxn6jE6e").collection
            let pair = list.dropFirst(list.count / 2).prefix(2).map(\.video)
            try check(pair.count == 2, "合集缺少连续两条视频")
            library.playAll(pair, collection: true)
            guard let session = manager.recentPlayer, let panel = session.window as? ReadingPanel else {
                throw ClientError("合集未打开独立播放窗口")
            }
            session.record = nil
            session.report = nil
            for (i, item) in pair.enumerated() {
                if i > 0 { session.advanceQueue?() }
                let deadline = Date().addingTimeInterval(18)
                while Date() < deadline && session.failed == nil &&
                        (session.part?.id != item.cid || !session.ready || session.clock.time < 0.1) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                if let failure = session.failed { throw ClientError(failure) }
                try check(session.ready && session.clock.time > 0 && session.video.id == item.id &&
                          session.part?.id == item.cid && session.panel == .collection &&
                          session.engine?.view.window === panel && library.queue.count == 1 - i,
                          "合集切换时视频、分 P、窗口或队列未同步")
                print("PASS guest collection", i + 1, "matching clip and CID, same window, queue", library.queue.count)
            }
            try await close(panel)
            return
        }
        library.open(Video(id: "BV1YRxn6jE6e", title: "加载视频"))
        guard let session = manager.recentPlayer, let panel = session.window as? ReadingPanel else {
            throw ClientError("未独立打开在线视频")
        }
        session.record = nil
        session.report = nil
        let deadline = Date().addingTimeInterval(18)
        while Date() < deadline, session.failed == nil, session.relatedError == nil,
              !session.ready || session.related.isEmpty || session.clock.time < 0.1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        if let failure = session.failed ?? session.relatedError { throw ClientError(failure) }
        try check(session.ready && session.clock.time > 0 && session.engine?.view.window === panel &&
                  !session.related.isEmpty && session.panel == .related && session.detail?.video.title == panel.title,
                  "首帧、推荐或标题未显示")
        let engine = session.engine
        print("PASS guest playback, video size", session.clock.videoSize, "related", session.related.count)
        session.panel = .comments
        try await wait("切换到评论未加载") { !session.comments.isEmpty || session.commentError != nil }
        if let error = session.commentError { throw ClientError(error) }
        guard let entry = session.comments.first(where: { $0.replies > 0 }) else { throw ClientError("缺少有回复的评论") }
        let time = session.clock.time
        library.show(.replies(session.aid, entry))
        guard let space = manager.spaces.last, case .replies = space.route, let thread = manager.panel(for: space.id) else {
            throw ClientError("播放页未打开回复窗口")
        }
        try await wait("展开回复中断播放") { session.clock.time > time + 0.15 }
        try check(thread.isVisible && panel.isVisible && session.engine === engine, "回复窗口替换了播放器")
        try await close(thread)
        try check(panel.isVisible && session.panel == .comments && !session.comments.isEmpty, "关闭回复丢失原评论")
        print("PASS online comments", session.comments.count, "video clock progressed with reply open")
        try await close(panel)
        try check(main.isVisible && manager.players.isEmpty, "未返回原列表")
    }
}

private final class ScreenProbe: NSWindow {
    var requests = 0
    override func toggleFullScreen(_ sender: Any?) { requests += 1 }
}

extension PanelCheck {
    // Use a muted synthetic clip. Feed the native player events, leaving the
    // system pointer, the user's actual Spaces and the account untouched.
    static func controls(_ library: Library, path: String) async throws {
        try await wait("主窗口未就绪") { library.presentation.main != nil }
        library.open(Video(id: path, title: "播放器操作测试"))
        guard let player = library.presentation.recentPlayer, let panel = player.window as? ReadingPanel,
              let view = panel.contentView else { throw ClientError("未创建播放窗口") }
        panel.acceptsMouseMovedEvents = true
        panel.makeKeyAndOrderFront(nil)
        try await wait("播放器未就绪") { player.ready && player.clock.time > 0 }
        try check(player.rate == 1.25, "测试速度未载入")
        player.record = nil
        player.report = nil
        let speed = player.rate
        let saved = UserDefaults.standard.double(forKey: "speed")
        func key(_ type: NSEvent.EventType, arrow: Bool = false, shift: Bool = false, repeated: Bool = false) {
            let value = arrow ? "\u{F703}" : "f"
            NSApp.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: shift ? .shift : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: value, charactersIgnoringModifiers: value, isARepeat: repeated, keyCode: arrow ? 124 : 3)!)
        }
        key(.keyDown, shift: true)
        try check(!player.theater, "纯画面播放不应残留影院模式")
        key(.keyDown, arrow: true)
        try await Task.sleep(for: .milliseconds(255))
        try check(player.clock.speed == 3 && player.rate == speed, "长按没有临时加速")
        key(.keyDown, arrow: true, repeated: true)
        let start = player.clock.time
        try await Task.sleep(for: .milliseconds(450))
        let before = player.clock.time
        try check(before - start > 0.9, "按住时实际播放时钟未加速")
        key(.keyUp, arrow: true)
        try await Task.sleep(for: .milliseconds(240))
        try check(player.clock.speed == speed && player.clock.time < before + 3 &&
            UserDefaults.standard.double(forKey: "speed") == saved, "松开时发生跳转或改变了偏好")
        player.toggle()
        try await wait("未暂停") { player.clock.paused }
        let position = player.clock.time
        key(.keyDown, arrow: true)
        key(.keyUp, arrow: true)
        try await wait("短按未快进十秒") { abs(player.clock.time - position - 10) < 0.3 }
        print("PASS right arrow short seek, held 3x, no repeated seek or preference change")
        player.toggle()
        try await wait("未恢复") { !player.clock.paused }
        key(.keyDown, arrow: true)
        try await wait("再次长按未加速") { player.clock.speed == 3 }
        panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        try check(player.clock.speed == speed, "失焦未恢复倍速")
        player.toggle()
        try await wait("未暂停") { player.clock.paused }
        player.video = Video(id: "BV0000000000", title: "窗口内全屏")
        try await wait("侧栏未布局") { (player.engine?.view.bounds.width ?? .infinity) < view.bounds.width - 200 }
        let probe = ScreenProbe()
        player.window = probe
        key(.keyDown)
        key(.keyDown, repeated: true)
        player.window = panel
        try check(probe.requests == 1, "F 未调用系统全屏或触发重复")
        key(.keyDown, shift: true)
        try check(player.theater, "Shift+F 未进入窗口内全屏")
        key(.keyDown)
        try check(!player.theater, "F 未退出窗口内全屏")
        try await Task.sleep(for: .milliseconds(200))
        let mouseLocation = NSEvent.mouseLocation
        panel.setFrameOrigin(NSPoint(x: mouseLocation.x - view.bounds.width / 2,
                                     y: mouseLocation.y - view.bounds.height / 2))
        panel.level = .floating
        try await Task.sleep(for: .milliseconds(130))
        let inside = NSPoint(x: 102, y: view.bounds.maxY - 92)
        let outside = NSPoint(x: view.bounds.maxX - 60, y: 108)
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            if type == .mouseMoved { view.mouseMoved(with: event) } else { NSApp.sendEvent(event) }
        }
        mouse(.rightMouseDown, inside)
        try check(!player.theater, "右键在按下时就切换了")
        mouse(.rightMouseUp, outside)
        try check(!player.theater, "移出视频后松开不应切换")
        mouse(.rightMouseDown, inside)
        mouse(.rightMouseUp, inside)
        try check(player.theater, "在视频内松开未切换")
        key(.keyDown, shift: true)
        print("PASS lost focus restored speed, F system request, Shift+F, secondary button release and cancellation")
        try await Task.sleep(for: .milliseconds(220))
        mouse(.mouseMoved, inside)
        try await wait("移入未显示") { player.controlsVisible }
        mouse(.mouseMoved, outside)
        try await wait("移出未隐藏") { !player.controlsVisible }
        mouse(.mouseMoved, inside)
        try await wait("移回未显示") { player.controlsVisible }
        player.scrub(true)
        mouse(.mouseMoved, outside)
        try check(player.controlsVisible, "拖动时控件消失")
        player.scrub(false)
        try check(!player.controlsVisible, "结束拖动仍未隐藏")
        print("PASS window hover, exit, re-entry and scrub protection")

        // OS hover events follow the real cursor. Hide this window before
        // timing an idle interval so they cannot reset or cancel the timer.
        panel.orderOut(nil)
        try await Task.sleep(for: .milliseconds(150))
        try check(player.ready && player.clock.paused, "计时前应保持载入且暂停")
        player.pointerChanged(inside: true)
        try await Task.sleep(for: .milliseconds(1800))
        try check(player.controlsVisible, "静止不到 3 秒就隐藏了控件")
        let refreshed = CACurrentMediaTime()
        player.pointerChanged(inside: true)
        try await Task.sleep(for: .milliseconds(1550))
        try check(player.controlsVisible, "指针移动后未重置计时")
        try await wait("静止后仍显示控件") { !player.controlsVisible }
        let elapsed = CACurrentMediaTime() - refreshed
        try check((2.95...3.50).contains(elapsed), "静止隐藏控件的时间错误")
        player.pointerChanged(inside: true)
        try check(player.controlsVisible, "静止后移动无法唤起控件")
        print("PASS isolated paused player timer after second motion", elapsed, "seconds")
        try await close(panel)
    }
}

extension PanelCheck {
    // Play an offline clip in the normal two-column layout. Track the real
    // AppKit transition, including the interval before didEnterFullScreen.
    static func fullscreen(_ library: Library, path: String) async throws {
        try await wait("主窗口未就绪") { library.presentation.main != nil }
        library.open(Video(id: path, title: "视频全屏过渡测试"))
        guard let player = library.presentation.recentPlayer, let panel = player.window as? ReadingPanel,
              let view = panel.contentView else { throw ClientError("未创建播放窗口") }
        player.record = nil
        player.report = nil
        try await wait("本地画面未就绪") { player.ready && player.clock.time > 0 }
        guard let surface = player.engine?.view else { throw ClientError("缺少原生视频层") }
        player.video = Video(id: "BV0000000000", title: "全屏过渡")
        player.related = [RelatedVideo(video: Video(id: path, title: "推荐样例"))]
        let systemExit = CommandLine.arguments.contains("--system-exit")
        let escapeExit = CommandLine.arguments.contains("--escape-exit")
        panel.setContentSize(systemExit ? CGSize(width: 1110, height: 509) : CGSize(width: 900, height: 560))
        let originalFrame = panel.frame
        try await wait("未显示并排布局") { surface.bounds.width > 0 && surface.bounds.width + 250 < view.bounds.width }
        try await Task.sleep(for: .milliseconds(160))
        let width = surface.bounds.width
        let initial = view.bounds.size
        let start = CACurrentMediaTime()
        func report(_ name: String) {
            print(Int((CACurrentMediaTime() - start) * 1000), name,
                  "content", view.bounds.size, "video", surface.bounds.size, "videoOnly", player.fullScreen)
        }
        var entered = false, exited = false, covered = false
        let center = NotificationCenter.default
        let observers = [NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification].map { name in
            center.addObserver(forName: name, object: panel, queue: .main) { _ in
                MainActor.assumeIsolated {
                    report(name.rawValue)
                    if name == NSWindow.didEnterFullScreenNotification { entered = true }
                    if name == NSWindow.didExitFullScreenNotification { exited = true }
                }
            }
        }
        defer { for observer in observers { center.removeObserver(observer) } }
        func f() {
            NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3)!)
        }
        func fillsWindow() -> Bool {
            abs(surface.bounds.width - view.bounds.width) < 1 && abs(surface.bounds.height - view.bounds.height) < 1
        }
        report("before")
        f()
        report("F dispatched")
        var last = surface.bounds.size
        var enlargedPage = false
        while !entered && CACurrentMediaTime() - start < 4 {
            if fillsWindow() { covered = true }
            if view.bounds.width > initial.width + 5 && !player.fullScreen { enlargedPage = true }
            if last != surface.bounds.size { report("resize"); last = surface.bounds.size }
            try await Task.sleep(for: .milliseconds(4))
        }
        try check(entered, "未收到系统进入全屏通知")
        try await wait("全屏未铺满视频") { fillsWindow() }
        report("entered")
        let probe = CommandLine.arguments.contains("--monitor-ratio") ? AspectProbe() : nil
        if let probe {
            try await probe.start(panel)
            try await Task.sleep(for: .milliseconds(200))
        }
        if escapeExit { escape(panel) }
        else if systemExit { panel.toggleFullScreen(nil) }
        else { f() }
        report("exit dispatched")
        last = surface.bounds.size
        var splitBeforeExit = false
        try await wait("未收到系统退出全屏通知") {
            if exited { return true }
            if last != surface.bounds.size { report("exit resize"); last = surface.bounds.size }
            if abs(surface.bounds.width - width) < 1 && view.bounds.size == initial { splitBeforeExit = true }
            return false
        }
        try check(splitBeforeExit && abs(surface.bounds.width - width) < 1, "退出全屏动画结束前未恢复原双栏布局")
        report("restored")
        try check(panel.frame == originalFrame && !panel.styleMask.contains(.fullScreen), "退出时窗口位置或大小有误")
        if let probe {
            try await Task.sleep(for: .milliseconds(160))
            try await probe.stop()
        }
        try check(covered && !enlargedPage, "进入全屏期间仍在放大整个页面")
        try check(!player.fullScreen && surface.window === panel && player.engine?.view === surface, "全屏恢复后更换了视频层")
        if escapeExit {
            player.toggleTheater()
            try check(player.theater, "未进入窗口内全屏")
            escape(panel)
            try check(panel.isVisible && !player.theater, "Esc 没有先退出窗口内全屏")
            escape(panel)
            try await wait("未退出普通播放窗口") { !panel.isVisible }
            print("PASS Esc exits theater before dismissing the video window")
        } else { try await close(panel) }
        print("PASS F enters video directly and", escapeExit ? "Esc" : systemExit ? "system" : "F",
              "exit restores both columns before completion on the same surface")
    }
}

// Dispatch to the actual gallery responder without generating system input.
private final class PhotoGesture: NSEvent {
    let point: CGPoint
    let amount: CGFloat
    let horizontal: CGFloat
    let vertical: CGFloat
    let gesture: NSEvent.Phase
    let inertia: NSEvent.Phase

    init(at point: CGPoint = .zero, magnify: CGFloat = 0, dx: CGFloat = 0, dy: CGFloat = 0,
         phase: NSEvent.Phase = .changed, momentum: NSEvent.Phase = []) {
        self.point = point
        amount = magnify
        horizontal = dx
        vertical = dy
        gesture = phase
        inertia = momentum
        super.init()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var locationInWindow: NSPoint { point }
    override var magnification: CGFloat { amount }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var scrollingDeltaX: CGFloat { horizontal }
    override var scrollingDeltaY: CGFloat { vertical }
    override var phase: NSEvent.Phase { gesture }
    override var momentumPhase: NSEvent.Phase { inertia }
}

extension PanelCheck {
    static func photoGestures(_ main: NSWindow) async throws {
        let names = ["wide", "tall", "square"]
        let urls = names.map { "https://photos.invalid/" + $0 }
        for (i, url) in urls.enumerated() {
            let w = i == 0 ? 600 : 300, h = i == 1 ? 600 : 300
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: i == 1 ? 0.67 : 0.15, green: 0.32, blue: 0.52, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ImageStore.shared.seedOriginal(ctx.makeImage()!, source: url)
        }
        PhotoGallery.open(urls, at: 0, in: main)
        guard let panel = ReadingPanel.openWindows.last, let root = panel.contentView else {
            throw ClientError("动态图片未打开")
        }
        panel.setContentSize(NSSize(width: 800, height: 600))
        try await Task.sleep(for: .milliseconds(260))
        let center = CGPoint(x: 400, y: 300)
        guard let view = root.hitTest(center) as? PhotoCanvas, let strip = view.layer?.sublayers?.first,
              let image = strip.sublayers?.first, let neighbor = strip.sublayers?.last else {
            throw ClientError("图片未接收手势")
        }
        try await wait("未载入横图") { image.contents != nil && image.frame.width == 800 }
        let fit = image.frame
        print("initial", fit, "canvas", view.bounds)
        try check(fit == CGRect(x: 0, y: 100, width: 800, height: 400), "适应窗口模式变形")
        let pivot = CGPoint(x: 300, y: 300)
        view.magnify(with: PhotoGesture(at: pivot, magnify: 1))
        try check(image.frame.width == 1600 && image.frame.minX == -300, "缩放锚点漂移")
        func mouse(_ kind: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) {
            NSApp.sendEvent(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!)
        }
        mouse(.leftMouseDown, center)
        mouse(.leftMouseDragged, CGPoint(x: 450, y: 400))
        mouse(.leftMouseUp, CGPoint(x: 450, y: 400))
        try check(image.frame.minX == -250 && image.frame.minY == 0, "放大后不能拖动")
        mouse(.leftMouseDown, center, clicks: 2)
        mouse(.leftMouseUp, center, clicks: 2)
        try check(image.frame == fit, "双击未适应窗口")
        func snapshot(_ name: String) throws {
            guard let dir = ProcessInfo.processInfo.environment["PILI_PHOTO_SNAPSHOTS"] else { return }
            let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
            root.cacheDisplay(in: root.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        view.magnify(with: PhotoGesture(at: center, magnify: 1))
        view.scrollWheel(with: PhotoGesture(dx: -100, dy: 12, phase: .began))
        try check(image.frame.minX == -500 && image.frame.minY == -112 && strip.position.x == 0,
                  "放大后水平手势未优先移动原图")
        view.scrollWheel(with: PhotoGesture(dx: -300))
        try check(image.frame.maxX == 800 && strip.position.x == 0, "到边缘前误切换")
        view.scrollWheel(with: PhotoGesture(dx: -88))
        try check(image.frame.width == 1600 && strip.position.x == -88, "未按越界距离跟手翻页")
        view.scrollWheel(with: PhotoGesture(dx: 120))
        try check(image.frame.minX == -768 && strip.position.x == 0, "反向移动没有先消除翻页距离")
        view.scrollWheel(with: PhotoGesture(phase: .ended))
        try check(image.frame.width == 1600, "划回后错误切换")
        view.scrollWheel(with: PhotoGesture(dx: -432, phase: .began))
        try check(strip.position.x == -400 && neighbor.contents != nil && neighbor.frame.width == 300,
                  "边缘剩余位移错误或缺失相邻预览")
        try await Task.sleep(for: .milliseconds(60))
        try snapshot("photos-drag")
        view.scrollWheel(with: PhotoGesture(phase: .cancelled))
        try check(image.frame.width == 1600 && strip.position.x == 0, "触控取消时没有保留原图缩放")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let rebound = strip.animation(forKey: "page") as? CABasicAnimation
            try check((rebound?.fromValue as? NSNumber)?.doubleValue == -400,
                      "取消后未从当前距离回弹")
        }
        print("PASS zoomed pan, edge handoff, reversal, dual image tracking and cancellation")
        mouse(.leftMouseDown, center, clicks: 2)
        mouse(.leftMouseUp, center, clicks: 2)
        view.magnify(with: PhotoGesture(at: center, magnify: -0.5))
        try check(image.frame.width == 400, "捏合缩小无效")
        print("PASS pinch in/out, pointer anchor, drag, double click fit")
        view.scrollWheel(with: PhotoGesture(dx: -4, dy: -50, phase: .began))
        view.scrollWheel(with: PhotoGesture(dx: -90))
        view.scrollWheel(with: PhotoGesture(dx: -12, phase: .began))
        view.scrollWheel(with: PhotoGesture(phase: .ended))
        try await Task.sleep(for: .milliseconds(80))
        try check(image.frame.width == 400, "竖向或短手势误切换")
        func swipe(_ dx: CGFloat) {
            view.scrollWheel(with: PhotoGesture(dx: dx / 4, phase: .began))
            view.scrollWheel(with: PhotoGesture(dx: dx))
            view.scrollWheel(with: PhotoGesture(dx: dx * 2))
            view.scrollWheel(with: PhotoGesture(phase: .ended))
            view.scrollWheel(with: PhotoGesture(dx: dx * 3, phase: [], momentum: .began))
            view.scrollWheel(with: PhotoGesture(phase: [], momentum: .ended))
        }
        mouse(.leftMouseDown, center, clicks: 2)
        mouse(.leftMouseUp, center, clicks: 2)
        view.magnify(with: PhotoGesture(at: center, magnify: 1))
        view.scrollWheel(with: PhotoGesture(dx: -260, phase: .began))
        view.scrollWheel(with: PhotoGesture(dx: -440))
        try check(strip.position.x == -300 && image.frame.width == 1600, "松手前切换或未消费平移距离")
        view.scrollWheel(with: PhotoGesture(phase: .ended))
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let release = strip.animation(forKey: "page") as? CABasicAnimation
            try check((release?.fromValue as? NSNumber)?.doubleValue == 500 && neighbor.frame.width == 1600,
                      "释放后动画没有保留原图位置和缩放")
        }
        view.scrollWheel(with: PhotoGesture(dx: -800, phase: [], momentum: .began))
        view.scrollWheel(with: PhotoGesture(phase: [], momentum: .ended))
        try await wait("未切到竖图或惯性重复切换") { image.contents != nil && image.frame.width == 300 }
        try await Task.sleep(for: .milliseconds(52))
        let transition = strip.presentation()?.position.x ?? -1
        try await Task.sleep(for: .milliseconds(235))
        let final = strip.presentation()?.position.x ?? -1
        print("slide animation", transition, final, strip.animation(forKey: "page")?.duration as Any, strip.isHidden)
        try check(final == 0, "翻页后位置错误")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try check(transition > 0 && transition < 500, "没有实际触发跟手过渡")
        }
        try snapshot("photos-settled")
        print("PASS zoomed edge commit, animation continuity, fit on next image, one page per gesture")
        swipe(-60)
        try await wait("未切到方图") { image.contents != nil && image.frame.width == 600 }
        swipe(-50)
        try await Task.sleep(for: .milliseconds(100))
        try check(image.frame.width == 600, "最后一张越界")
        swipe(50)
        try await wait("反向滑动未切回竖图") { image.contents != nil && image.frame.width == 300 }
        panel.setContentSize(NSSize(width: 500, height: 800))
        try await wait("改变窗口尺寸后未重新适应") { image.frame.width == 400 && image.frame.height == 800 }
        func galleryKey(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
        }
        galleryKey("=", 24, .command)
        try check(abs(image.frame.width - 500) < 0.1, "⌘+ 未放大图片 · \(image.frame.width)")
        galleryKey("-", 27, .command)
        try check(image.frame.width == 400, "⌘- 未缩小图片")
        galleryKey("-", 27, .command)
        galleryKey("0", 29, .command)
        try check(image.frame.width == 400, "⌘0 未适应窗口")
        galleryKey("\u{f703}", 124)
        try await wait("键盘未切到方图") { image.contents != nil && image.frame.width == 500 }
        galleryKey("\u{f702}", 123)
        try await wait("键盘未返回竖图") { image.contents != nil && image.frame.width == 400 }
        print("PASS gallery left/right, keyboard zoom in/out and fit")
        var edge = EdgeReturn()
        let start = NSPoint(x: 8, y: 80)
        _ = edge.finished(PhotoGesture(at: start, dx: 20, phase: .began))
        _ = edge.finished(PhotoGesture(dx: 80))
        try check(edge.finished(PhotoGesture(phase: .ended)) &&
                  !edge.finished(PhotoGesture(dx: 120, phase: [], momentum: .began)), "左边缘返回重复或丢失")
        for event in [PhotoGesture(at: center, dx: 125, phase: .began),
                      PhotoGesture(at: start, dx: 7, dy: -35, phase: .began),
                      PhotoGesture(at: start, dx: -30, phase: .began)] {
            _ = edge.finished(event)
            _ = edge.finished(PhotoGesture(dx: 145))
            try check(!edge.finished(PhotoGesture(phase: .ended)), "普通滚动触发了边缘返回")
        }
        print("PASS edge return direction, interior, vertical lock and momentum")
        try await close(panel)
        print("PASS vertical and short gesture isolation, consecutive swipes, inertia, bounds, resize, cmd+w")
    }
}

// Optional --monitor-ratio uses a solid #26E7B9, 1280×720 offline clip.
// Inspect only the test application's displayed pixels. Store dimensions,
// never the screen image. View bounds alone miss AppKit's snapshot stretch.
private final class AspectProbe: NSObject, SCStreamOutput {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "aspect-probe")
    private var samples = [CGSize]()
    @MainActor func start(_ window: NSWindow) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw ClientError("测量过渡画幅需屏幕录制权限") }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let app = content.applications.first(where: { $0.processID == getpid() }),
              let display = content.displays.first(where: { $0.displayID == window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 })
        else { throw ClientError("未找到可供测量的窗口") }
        let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = display.width
        config.height = display.height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        config.showsCursor = false
        let s = SCStream(filter: filter, configuration: config, delegate: nil)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }
    func stop() async throws {
        try await stream?.stopCapture()
        let frames = queue.sync { samples }
        guard let first = frames.first, let last = frames.last, first.width > last.width + 200 else {
            throw ClientError("未采到退出前后的测试画面")
        }
        let ratios = frames.map { $0.width / $0.height }
        let worst = ratios.map { abs($0 * 9 / 16 - 1) }.max()!
        print("visible frames", frames.count, "from", first, "to", last,
              "aspect", ratios.min()!, ratios.max()!, "max deviation", worst)
        guard worst < 0.02 else { throw ClientError("退出全屏时可见视频宽高比偏差超过 2%") }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let img = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(img, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(img, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(img) else { return }
        let w = CVPixelBufferGetWidth(img), h = CVPixelBufferGetHeight(img)
        let step = CVPixelBufferGetBytesPerRow(img)
        var left = w, top = h, right = 0, bottom = 0
        for y in stride(from: 0, to: h, by: 3) {
            let row = base.advanced(by: y * step).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: w, by: 3) {
                let g = row[4*x+1]
                if g > 140 && row[4*x+2] < 92 && row[4*x] > 103 && row[4*x] < g {
                    left = min(x, left)
                    top = min(y, top)
                    right = max(x,right)
                    bottom = max(y,bottom)
                }
            }
        }
        let width = right-left+3, height = bottom-top+3
        if width > 0, height > 0 { samples.append(CGSize(width: width, height: height)) }
    }
}
