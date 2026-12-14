import AppKit
import SwiftUI

private final class OfflineNavigation: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if let url = request.url, url.path.hasPrefix("/pgc/season/index/"), UserDefaults.standard.bool(forKey: "feedHeaders") {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let kind = query?.first { $0.name == "season_type" }?.value ?? "102"
            let name = SeasonCategory.all.first { String($0.id) == kind }?.section.rawValue ?? "影视综合"
            let data: Object
            if url.lastPathComponent == "condition" {
                let fields = ["类型", "地区", "年份", "付费"].map { field in
                    ["name":field, "field":field, "values":[["name":"全部", "keyword":"-1"],["name":"其他", "keyword":"1"]]] as Object
                }
                data = ["filter":fields, "order":[["name":"播放数量", "field":"2", "sort":"0,1"],
                                                  ["name":"最高评分", "field":"4", "sort":"0"]]]
            } else {
                data = ["list":[["title":name + "筛选结果", "season_id":64, "index_show":"已完结"]]]
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)!,
                                cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject:["code":0,"data":data]))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
}

@main @MainActor struct NavigationCheck: App {
    @StateObject private var library: Library
    @StateObject private var palette = Palette()
    private final class Palette: ObservableObject {
        @Published var dark = false
    }
    private let layout = UserDefaults.standard.bool(forKey: "layout")

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineNavigation.self]
        let api = BiliService(session: URLSession(configuration: config))
        let model = Library(api: api)
        if layout {
            model.account = Profile(name: "测试用户", avatar: "", mid: 1)
            model.section = .favorites
            model.folders = [Folder(id: 1, title: "默认收藏夹"), Folder(id: 2, title: "城市旅行与风景")]
            model.folder = 1
            model.items = (1...8).map { i in
                var video = Video(id: "BV\(i)", title: "收藏视频 \(i)", author: "投稿人")
                video.aid = i
                return video
            }
        }
        _library = StateObject(wrappedValue: model)
    }

    var body: some Scene {
        Window("导航快捷键测试", id: "main") {
            Group {
                if layout {
                    Shell(library: library).frame(minWidth: 860, minHeight: 550)
                        .preferredColorScheme(palette.dark ? .dark : .light)
                        .environment(\.locale, Locale(identifier: "zh_CN"))
                } else {
                    Sidebar(library: library).frame(width: 240, height: 510)
                }
            }.task {
                let deadline = CACurrentMediaTime() + 3
                while NSApp.mainMenu?.item(withTitle: "导航") == nil || NSApp.windows.isEmpty {
                    if CACurrentMediaTime() >= deadline { fail("未创建导航菜单或窗口") }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                if layout {
                    do { try await verifyLayout() } catch { fail(error.localizedDescription) }
                } else {
                    await verify(NSApp.mainMenu!, window: NSApp.windows.first!)
                }
                exit(0)
            }
        }
        .commands {
            NavigationCommands(library: library)
            PlaybackCommands(library: library, presentation: library.presentation)
        }
    }

    private func verifyLayout() async throws {
        try await Task.sleep(for: .milliseconds(500))
        guard let window = library.presentation.main else { fail("主窗口未挂载") }
        window.setContentSize(NSSize(width: 1100, height: 700))
        window.makeKeyAndOrderFront(nil)
        func snapshot(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(220))
            guard let directory = ProcessInfo.processInfo.environment["PILI_NAV_SNAPSHOTS"] else { return }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l\(window.windowNumber)", directory + "/\(name).png"]
            try process.run()
            while process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
            if process.terminationStatus != 0 { fail("截图失败") }
        }
        try await snapshot("favorites")
        if UserDefaults.standard.bool(forKey: "feedHeaders") {
            try await feedHeaders(window, snapshot: snapshot)
            return
        }
        func command(_ down: Bool, code: UInt16 = 55) {
            let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? .command : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
            NSApp.sendEvent(event)
        }
        library.folders[0] = Folder(id: 1, title: "很长的收藏夹名称，测试缩小窗口后右侧操作仍然可用")
        window.setContentSize(NSSize(width: 860, height: 670))
        library.filter = "音乐"
        try await Task.sleep(for: .milliseconds(200))
        command(true)
        try await Task.sleep(for: .milliseconds(80))
        command(false)
        try await snapshot("short-press")
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
        command(true)
        try await Task.sleep(for: .milliseconds(380))
        try await snapshot("shortcuts")
        let guide = library.presentation.shortcutGuide
        guard !guide.visible else { fail("长按 ⌘ 弹出了窗口指引") }
        command(false)
        try await snapshot("released")
        func send(_ char: String, _ code: UInt16, flags: NSEvent.ModifierFlags = .command, repeated: Bool = false) {
            NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: char, charactersIgnoringModifiers: char, isARepeat: repeated, keyCode: code)!)
        }
        window.makeFirstResponder(nil)
        library.filter = "" // Exiting a nonempty filter reloads the offline fixture.
        for code: UInt16 in [55, 54] {
            command(true, code: code); command(false, code: code)
            guard !guide.visible else { fail("单按 ⌘ 弹出了窗口指引") }
            command(true, code: code); command(false, code: code)
            try await Task.sleep(for: .milliseconds(340))
            guard !guide.visible else { fail("快速双按 ⌘ 后弹出了窗口指引") }
            command(true, code: code); command(false, code: code)
            command(true, code: code)
            try await Task.sleep(for: .milliseconds(100))
            guard !guide.visible else { fail("第二下未达到长按时间就显示指引") }
            try await Task.sleep(for: .milliseconds(265))
            guard guide.visible else { fail("第二下长按 ⌘ 未弹出窗口指引") }
            if code == 55 { try await snapshot("guide") }
            send("=", 24)
            guard library.columns == 2 && guide.visible else { fail("⌘+ · \(code) 指引 \(guide.visible)，卡片 \(library.columns)，数据 \(library.items.count)，编辑 \(window.editingText)") }
            send("0", 29)
            guard library.columns == 0 && guide.visible else { fail("指引拦截了连续的 ⌘ 组合键") }
            send("f", 3)
            try await Task.sleep(for: .milliseconds(180))
            guard window.editingText && guide.visible else { fail("指引中 ⌘F 未聚焦") }
            send("f", 3)
            try await Task.sleep(for: .milliseconds(180))
            guard !window.editingText && guide.visible else { fail("指引中重复 ⌘F 不能退出") }
            command(false, code: code)
            guard !guide.visible else { fail("松开 ⌘ 未立即收起指引") }
        }
        library.filter = "音乐"
        command(true); command(false)
        command(true)
        send("=", 24)
        try await Task.sleep(for: .milliseconds(340))
        guard !guide.visible else { fail("普通组合键误触发指引") }
        command(false)
        print("PASS single tap, single hold, quick double tap, hold second left/right Command, consecutive shortcuts and release")
        guard library.columns == 2 else { fail("⌘+ 未放大卡片 · \(library.columns) 编辑 \(window.editingText)") }
        send("-", 27)
        send("-", 27)
        guard library.columns == 1 else { fail("⌘- 未缩小卡片") }
        send("0", 29)
        guard library.columns == 0 else { fail("⌘0 未重置卡片") }
        try await Task.sleep(for: .milliseconds(180))
        send("\u{f701}", 125)
        guard let grid = window.inputView(VideoScrollView.self), grid.contentView.bounds.minY > 0 else {
            fail("⌘↓ 未跳转到底部")
        }
        send("\u{f700}", 126)
        guard abs(grid.contentView.bounds.minY + grid.contentInsets.top) < 1 else { fail("⌘↑ 未回到顶部") }
        print("PASS grid keyboard zoom, reset and scroll edges")
        // The middle segment of the trailing control group opens batch selection.
        let point = NSPoint(x: window.contentLayoutRect.maxX - 81, y: window.contentLayoutRect.maxY - 24)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            NSApp.postEvent(event, atStart: false)
        }
        try await Task.sleep(for: .milliseconds(200))
        guard library.selecting else { fail("窄窗口无法点击批量选择") }
        send("a", 0)
        guard library.selection.count == library.items.count else { fail("未全选已加载内容") }
        send("\u{7f}", 51, flags: [])
        guard library.pendingRemoval == library.selection && library.items.count == 8 else { fail("删除未请求确认") }
        library.pendingRemoval.removeAll()
        print("PASS select all, delete requires confirmation")
        guard let first = library.items.first else { fail("测试收藏数据未加载") }
        library.selection = [first.id]
        try await snapshot("selection")
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        guard !library.selecting, library.selection.isEmpty else { fail("Esc 未退出收藏管理") }
        print("PASS narrow favorites batch selection and Esc")
        try await Task.sleep(for: .milliseconds(180))
        send("f", 3)
        try await Task.sleep(for: .milliseconds(180))
        guard let field = window.firstResponder as? NSTextView, field.isEditable, field.string == "音乐" else {
            fail("⌘F 未聚焦当前收藏夹搜索")
        }
        send("f", 3, repeated: true)
        guard window.editingText && library.filter == "音乐" else { fail("按键重复退出了搜索") }
        send("f", 3)
        try await Task.sleep(for: .milliseconds(180))
        guard !window.editingText, library.filter.isEmpty else { fail("再次 ⌘F 没有清除并退出收藏夹搜索") }
        send("l", 37)
        try await Task.sleep(for: .milliseconds(180))
        guard let global = window.firstResponder as? NSTextView, global.isEditable, global.string.isEmpty else {
            print("toolbar", window.toolbar?.items.map { String(describing: type(of: $0)) } ?? [], "responder", String(describing: window.firstResponder), "key", window.isKeyWindow)
            fail("⌘L 未聚焦全局搜索")
        }
        window.makeFirstResponder(nil)
        print("PASS local and global search focus")
        library.folder = nil
        library.folders = []
        library.items = []
        library.filter = ""
        try await snapshot("no-folders")
        library.select(.saved)
        library.select(.downloads)
        send("[", 33)
        guard library.section == .saved else { fail("未退回本机书签 \(library.section.rawValue) \(String(describing: window.firstResponder))") }
        send("]", 30)
        guard library.section == .downloads else { fail("未前进到离线缓存") }
        print("PASS sidebar back/forward")
        print("PASS rendered favorites, narrow window, selection and no folders")

        library.section = .history
        library.category = "all"
        let samples = (1...8).map { i in
            var video = Video(id: "BV\(i)", title: "推荐视频 \(i)", author: "示例投稿人 \(i)")
            if i == 1 || i == 3 { video.followedCreator = true }
            if i == 2 || i == 3 { video.recommendationReason = "点赞飙升" }
            if i == 4 { video.recommendationReason = "站点给出的一条很长的推荐理由" }
            return video
        }
        library.items = samples
        try await snapshot("history")
        guard library.cloudHistory else { fail("登录后历史未默认显示云端") }
        for (x, cloud): (CGFloat, Bool) in [(298, false), (245, true)] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let point = NSPoint(x: x, y: window.contentLayoutRect.maxY - 22)
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(180))
            guard library.cloudHistory == cloud else { fail("云端和本机的选中区域失效") }
        }
        print("PASS cloud left, local right, both buttons switch history")
        library.error = nil
        library.section = .home
        library.items = samples
        window.setContentSize(NSSize(width: 1040, height: 700))
        try await snapshot("home")
        send("f", 3)
        try await Task.sleep(for: .milliseconds(180))
        guard let editor = window.firstResponder as? NSTextView, window.editingText else { fail("⌘F 未进入全局搜索") }
        editor.insertText("待查", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(120))
        guard library.search == "待查" else { fail("全局搜索词未生效") }
        send("f", 3)
        try await Task.sleep(for: .milliseconds(180))
        guard !window.editingText, library.search.isEmpty, library.query.isEmpty else { fail("未退出全局输入") }
        library.search = "已提交"
        library.query = library.search
        send("f", 3)
        try await Task.sleep(for: .milliseconds(200))
        guard library.search.isEmpty, library.query.isEmpty, library.section == .home else { fail("未退出已提交的搜索") }
        print("PASS ⌘F exits local, toolbar and submitted searches without repeat")
        library.error = nil
        library.items = samples
        try await Task.sleep(for: .milliseconds(160))
        guard let home = window.inputView(VideoScrollView.self) else { fail("未显示首页") }
        home.apply(minimumWidth: 231, resolution: 640, space: nil, marker: 1)
        try await snapshot("refresh")
        library.columns = 1
        try await snapshot("home-compact")
        palette.dark = true
        try await Task.sleep(for: .milliseconds(350))
        try await snapshot("home-compact-dark")
        library.columns = 0
    }

    private func verifyBindings(in window: NSWindow) {
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        func apply(_ values: [String: Any]) {
            defaults.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
            BrowseKey.reload()
        }
        defer { apply(original) }
        let keys = BrowseKey.allCases
        guard Set(keys.map { $0.spec.1 }).count == keys.count else { fail("默认键位有冲突") }
        func event(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
        }
        let space = event(" ", 49, [])
        let replacement = event("k", 40, [.command, .option])
        var changed = original
        changed[BrowseKey.preview.preference] = "⌥⌘K"
        apply(changed)
        guard BrowseKey.preview.label == "⌥⌘K", BrowseKey.match(replacement) == .preview,
              BrowseKey.match(space) == nil, BrowseKey.preview.nativeEvent(replacement).keyCode == 49,
              BrowseKey.match(event("+", 24, [.shift, .command])) == .larger,
              BrowseKey.match(event("]", 30, [])) == nil else { fail("自定义键位、提示或播放器按键隔离失效") }
        changed[BrowseKey.preview.preference] = BrowseKey.preview.spec.1
        apply(changed)
        guard BrowseKey.match(space) == .preview, BrowseKey.match(replacement) == nil else { fail("还原键位失效") }
        print("PASS unique defaults, custom shortcut, matching hint, native event, reset and player isolation")
    }

    private func verify(_ menu: NSMenu, window: NSWindow) async {
        verifyBindings(in: window)
        let tabs: [SectionID] = [.home, .hot, .subscriptions, .live, .history, .later, .favorites, .saved, .downloads]
        let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        let navigation = menu.item(withTitle: "导航")?.submenu
        navigation?.update()
        guard navigation?.items.map(\.title) == tabs.map(\.rawValue) else { fail("导航顺序或展开项不符合要求") }
        library.query = "搜索测试"
        for (index, tab) in tabs.enumerated() {
            let digit = String(index + 1)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: digit, charactersIgnoringModifiers: digit, isARepeat: false, keyCode: codes[index])!
            guard menu.performKeyEquivalent(with: event) else { fail("⌘\(digit) 未响应") }
            await Task.yield()
            guard library.section == tab, library.query.isEmpty else { fail("⌘\(digit) 未选中\(tab.rawValue)") }
            print("PASS ⌘\(digit) \(tab.rawValue)")
        }
    }

    private func fail(_ message: String) -> Never {
        print("FAIL \(message)")
        exit(1)
    }
}

extension NavigationCheck {
    private func feedHeaders(_ window: NSWindow, snapshot: (String) async throws -> Void) async throws {
        let videos = library.items
        func width(_ value: CGFloat) { window.setContentSize(NSSize(width: value, height: 660)) }
        func capture(_ target: NSWindow, _ name: String) async throws {
            guard let path = ProcessInfo.processInfo.environment["PILI_NAV_SNAPSHOTS"] else { return }
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
            shot.arguments = ["-x","-o","-l\(target.windowNumber)",path + "/" + name + ".png"]
            try shot.run()
            while shot.isRunning { try await Task.sleep(for:.milliseconds(10)) }
            guard shot.terminationStatus == 0 else { fail(name + "截图失败") }
        }
        func click(right: CGFloat) async throws {
            let rect = window.contentLayoutRect
            let point = NSPoint(x: rect.maxX - right, y: rect.maxY - 24)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber, context:nil,
                    eventNumber:1, clickCount:1, pressure:1)!, atStart:false)
            }
            try await Task.sleep(for: .milliseconds(180))
        }
        width(860)
        library.folders[0] = Folder(id:1, title:"很长的收藏夹名称，测试缩小窗口后右侧操作仍然可用")
        library.filter = "音乐"
        try await snapshot("favorites-compact")
        try await click(right:81)
        guard library.selecting else { fail("收藏批量选择无法点击") }
        library.selecting = false
        library.filter = ""
        print("PASS favorites selection at minimum width")
        library.section = .ranking
        width(1160)
        try await snapshot("ranking")
        library.category = FeedTab.rankings.last!.id
        width(860)
        try await snapshot("ranking-last")
        library.section = .weekly
        library.issues = [
            .init(id:403, name:"2026第403期 12.04 - 12.10", subject:"城市的另一面"),
            .init(id:402, name:"2026第402期 11.27 - 12.03", subject:"沿着江岸散步，寻找隐藏在城市街巷里的故事"),
            .init(id:400, name:"2026第400期 11.13 - 11.19", subject:"去山野看一场星空")]
        library.category = "403"
        try await snapshot("weekly")
        try await click(right: 115)
        guard library.category == "402" else { fail("上一期未切换 · " + library.category) }
        library.items = videos
        library.error = nil
        try await snapshot("weekly-compact")
        try await click(right:115)
        guard library.category == "400" else { fail("跳号期数应按实际列表定位") }
        try await snapshot("weekly-oldest")
        try await click(right:81)
        guard library.category == "402" else { fail("下一期未切换 · " + library.category) }
        try await click(right:154)
        guard library.category == "403" else { fail("未回到最新一期") }
        print("PASS weekly older, newer, gap and latest")
        library.items = videos
        library.error = nil
        try await click(right:590)
        try await Task.sleep(for: .milliseconds(200))
        guard let picker = NSApp.windows.first(where: {
            $0 !== window && $0.isVisible && $0.firstResponder is NSTextView
        }), let input = picker.firstResponder as? NSTextView else { fail("期数检索未打开或未聚焦") }
        try await capture(picker, "weekly-picker")
        input.insertText("山野", replacementRange: input.selectedRange())
        try await Task.sleep(for:.milliseconds(90))
        input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await Task.sleep(for:.milliseconds(240))
        guard library.category == "400" else { fail("按主题检索选期失败") }
        print("PASS weekly search and keyboard selection")
        library.category = "0"
        library.items = videos
        library.error = nil
        for category in SeasonCategory.all {
            library.section = category.section
            library.span = "0"
            library.sort = "totalrank"
            try await snapshot("season-\(category.id)")
            try await click(right: 50)
            guard case .catalogLink(.index, let kind)? = library.presentation.spaces.last?.route,
                  kind == String(category.id) else { fail("筛选入口分区错误 · " + category.section.rawValue) }
            if category.section == .film, let space = library.presentation.spaces.last {
                guard let panel = library.presentation.panel(for:space.id) else { fail("影视筛选窗口没有弹出") }
                try await Task.sleep(for:.milliseconds(200))
                try await capture(panel,"film-index")
            }
            library.presentation.closeAll()
        }
        try await click(right: 474)
        guard library.sort == "4" else { fail("评分标签无法选择 · " + library.sort) }
        try await click(right: 119)
        guard library.span == "0" else { fail("最高评分不应启用升序") }
        try await click(right: 551)
        guard library.sort == "0" else { fail("更新时间标签无法选择 · " + library.sort) }
        try await click(right:119)
        guard library.span == "1" else { fail("未切换升序") }
        print("PASS 6 section-specific filter routes and sort direction")
        palette.dark = true
        library.items = videos
        library.error = nil
        library.sort = "1"
        try await snapshot("season-ascending-dark")
        library.section = .live
        library.areas = [.init(id:"2", title:"网游", children:[.init(id:86,title:"英雄联盟")])]
        library.category = "2"
        library.span = "86"
        try await snapshot("live-child")
        print("PASS feed headers")
    }
}
