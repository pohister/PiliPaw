import AppKit
import SwiftUI

// The same offline transport as --votes. Send events only to the fixture window.
private struct PointerFixture: View {
    let library: Library
    @ObservedObject var player: Playback
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VideoActions(library: library, player: player, detail: player.detail!)
                .frame(height: 32)
            ReplyActions(library: library, type: 1, oid: 7, entry: player.comments[0], reply: {}) {
                Button("复制评论") {}
            }.frame(height: 32)
            HStack(spacing: 20) {
                Button("原生按钮") {}.frame(width: 90)
                Button("不可点击") {}.disabled(true).frame(width: 90)
                Button("查看正文") {}.hoverButtons(.plain).frame(width: 90)
                Button("播放") {}.hoverButtons(.borderedProminent).frame(width: 90)
            }.frame(height: 32)
            HStack(alignment: .top, spacing: 16) {
                RelatedVideoRow(library: library, item: RelatedVideo(video: Video(id:"BV0000000001", title:"推荐视频", author:"UP 主")))
                    .frame(width: 320)
                let entry = Comment(id: 20, author: "评论用户", avatar: "", vip: false, text: "评论正文", likes: 0, authorID: 13)
                VStack(alignment: .leading, spacing: 8) {
                    CommentAuthor(library: library, entry: entry, original: false)
                    ReplyBody(entry: entry) { library.show(.replies(7, entry)) }
                }.frame(width: 140)
            }
        }.padding(16).frame(width: 520, height: 256, alignment: .topLeading)
        .pointerControls().tint(.bili).background(Color.white).environment(\.colorScheme, .light)
    }
}

extension LoadingCheck {
    @MainActor private static func libraryControls(_ library: Library) async throws {
        library.section = .favorites
        library.items = [Video(id: "BV0000000001", title: "样例")]
        library.folder = 7
        library.folders = [Folder(id: 7, title: "示例收藏夹")]
        let player = library.idlePlayer
        player.tags = ["旅行摄影", "电影", "音乐"]
        let detail = Detail(video: player.video, aid: 7, summary: "", parts: [], avatar: "", likes: 0, comments: 1)
        let root = NSHostingView(rootView:
            VStack(alignment: .leading, spacing: 0) {
                FeedControls(library: library).frame(height: 52)
                VStack(alignment: .leading, spacing: 8) {
                    VideoActions(library: library, player: player, detail: detail)
                }.padding(.horizontal, 22).frame(height: 80)
            }.frame(width: 750, height: 150, alignment: .topLeading)
            .pointerControls().tint(.bili).background(Color.white).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 750, height: 150),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = root
        window.acceptsMouseMovedEvents = true
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: mouse.x - 310, y: mouse.y - 95))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 150 - y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        func move(_ x: CGFloat, _ y: CGFloat, _ name: String) async throws -> Data {
            root.mouseMoved(with: event(.mouseMoved, x, y))
            try await Task.sleep(for: .milliseconds(160))
            let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
            root.cacheDisplay(in: root.bounds, to: rep)
            let data = rep.representation(using: .png, properties: [:])!
            if !name.isEmpty, let path = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"] {
                try data.write(to: URL(fileURLWithPath: path + "/" + name + ".png"))
            }
            return data
        }
        var missing = [String]()
        for (section, controls): (SectionID, [(String, CGFloat)]) in [
            (.favorites, [("folder", 55), ("sort", 590), ("list", 661), ("batch", 688), ("more", 715)]),
            (.later, [("later", 62), ("playlist", 589), ("manage", 702)]),
            (.saved, [("bookmarks", 67)]), (.history, [("local", 103), ("kind", 192)])] {
            library.section = section
            if section == .history { library.category = "all" }
            try await Task.sleep(for: .milliseconds(220))
            let baseline = try await move(700, 137, "")
            for (name, x) in controls {
                let highlighted = try await move(x, 26, name)
                let cleared = try await move(700, 137, "")
                if highlighted == baseline || cleared != baseline { missing.append(name) }
            }
        }
        let plain = try await move(700, 137, "")
        let tag = try await move(26, 105, "tag")
        if plain == tag { missing.append("tag") }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(event(type, 26, 105), atStart: false)
        }
        try await Task.sleep(for: .milliseconds(150))
        try ContractCheck.check(missing.isEmpty, "未正确高亮或移出 \(missing)")
        try ContractCheck.check(library.query == "旅行摄影", "点击标签内边距未触发搜索")
        print("PASS library menus, search filters, independent favorite actions, tag padding click and hover exit")
    }

    @MainActor static func checkPointer(_ library: Library) async throws {
        if CommandLine.arguments.contains("--library") { try await libraryControls(library); return }
        if CommandLine.arguments.contains("--playback-menu") { try await PlaybackMenuCheck(library).run(); return }
        if CommandLine.arguments.contains("--subtitle-menu") { try await PlaybackMenuCheck(library).subtitles(); return }
        let player = library.idlePlayer
        player.detail = Detail(video: player.video, aid: 7, summary: "", parts: [], avatar: "", likes: 0, comments: 1)
        let window = ReadingPanel(contentRect: NSRect(x:0, y:0, width:520, height:256),
                                  styleMask: [.titled], backing:.buffered, defer:false)
        window.player = player
        let root = NSHostingView(rootView: PointerFixture(library: library, player: player))
        root.sizingOptions = []
        window.contentView = root
        window.acceptsMouseMovedEvents = true
        // Put the test window in the pointer's tracking area without moving the system pointer.
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: mouse.x - 310, y: mouse.y - 190))
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(260))
        func event(_ type: NSEvent.EventType, x: CGFloat, top: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with:type, location: NSPoint(x:x, y:256-top), modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                context:nil, eventNumber:1, clickCount:1, pressure:1)!
        }
        func click(_ x: CGFloat, _ y: CGFloat) {
            NSApp.postEvent(event(.leftMouseDown, x:x, top:y), atStart:false)
            NSApp.postEvent(event(.leftMouseUp, x:x, top:y), atStart:false)
        }
        func openedWindow(_ x: CGFloat, _ y: CGFloat, _ name: String) async throws -> Workspace {
            click(x, y)
            let until = Date().addingTimeInterval(2)
            while library.presentation.spaces.isEmpty && Date() < until {
                try await Task.sleep(for:.milliseconds(10))
            }
            guard let space = library.presentation.spaces.first else { throw ClientError("\(name)不可点击") }
            library.presentation.close(space.id)
            return space
        }
        var tracked: ReplyActions.Item?
        func move(_ x: CGFloat, _ y: CGFloat, _ name: String? = nil) async throws -> Data {
            let move = event(.mouseMoved, x:x, top:y)
            root.mouseMoved(with: move)
            // Sending directly to the host bypasses AppKit's tracking-area dispatcher.
            let item = root.hitTest(move.locationInWindow) as? ReplyActions.Item
            if tracked !== item {
                tracked?.mouseExited(with: move)
                item?.mouseEntered(with: move)
                tracked = item
            }
            try await Task.sleep(for:.milliseconds(155))
            let bitmap = root.bitmapImageRepForCachingDisplay(in:root.bounds)!
            root.cacheDisplay(in:root.bounds, to:bitmap)
            let png = bitmap.representation(using:.png, properties:[:])!
            if let name, let path = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"] {
                try png.write(to:URL(fileURLWithPath:path).appendingPathComponent(name+".png"))
            }
            return png
        }
        let base = try await move(488, 238)
        for (x, y, name): (CGFloat, CGFloat, String) in [(36,32,"like"),(92,32,"coin"),(26,80,"reply-like"),(62,128,"standard"),(276,128,"plain"),(391,128,"prominent"),(70,187,"cover")] {
            let over = try await move(x, y, "hover-" + name)
            try ContractCheck.check(over != base, "无悬停效果 " + name)
            let clear = try await move(488,238)
            try ContractCheck.check(clear == base, "移出仍高亮 " + name)
        }
        let videoTitle = try await move(190,187)
        try ContractCheck.check(videoTitle == base, "视频标题不应悬停高亮")
        let disabled = try await move(171,128)
        try ContractCheck.check(disabled == base, "禁用按钮误亮")
        print("PASS pointer styles, menu, recommended video, disabled control and pointer exit")
        for (x, y, name): (CGFloat, CGFloat, String) in [(366,174,"头像"),(405,174,"昵称"),(374,204,"正文")] {
            let over = try await move(x, y)
            try ContractCheck.check(over == base, "评论\(name)不应悬停高亮")
            let space = try await openedWindow(x, y, name)
            switch (space.route, name) {
            case (.author(13), "头像"), (.author(13), "昵称"), (.replies(7, _, _), "正文"): break
            default: throw ClientError("评论\(name)窗口类型错误")
            }
        }
        print("PASS comment avatar, nickname and text stay unhighlighted and clickable")
        for (x, y, video): (CGFloat, CGFloat, Bool) in [(34,32,true),(26,80,false)] {
            _ = try await move(x, y)
            for on in [true, false] {
                click(x, y)
                let until = Date().addingTimeInterval(2)
                func selected() -> Bool { video ? player.engagement.liked : player.comments[0].action == 1 }
                while selected() != on && Date() < until { try await Task.sleep(for:.milliseconds(10)) }
                try ContractCheck.check(selected() == on, "悬停下点赞切换失败 \(video) \(on)")
            }
        }
        print("PASS actual video and comment buttons accept two clicks under hover via mock service")

        // Exercise AppKit's command validation, which isn't visible in the hover image.
        // Leave the presenter unattached so the confirmation can never submit a real action.
        for coins in [0, 1] {
            player.engagement.coins = coins
            _ = try await move(92, 32)
            let count = 2 - coins
            let observer = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
            ) { note in
                guard let menu = note.object as? NSMenu else { return }
                let timer = Timer(timeInterval: 0.1, repeats: false) { _ in
                    let commands = menu.items.filter { !$0.isHidden }
                    menu.cancelTracking()
                    guard commands.map(\.isEnabled) == [true, coins == 0, true] else { return }
                    menu.performActionForItem(at: menu.index(of: commands[count - 1]))
                }
                RunLoop.main.add(timer, forMode: .common)
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            let space = try await openedWindow(92, 32, "投币菜单（已投\(coins)）")
            guard space.player === player,
                case .confirm(_, _, let action) = space.route
            else { throw ClientError("投币菜单不可用或未打开当前视频的确认页") }
            let (path, fields) = try action.payload(user:42)
            try ContractCheck.check(path == "/x/web-interface/coin/add" &&
                fields == ["aid":"7", "multiply":"\(count)", "select_like":"0"], "投币参数错误")
            if coins == 0 { try await Task.sleep(for:.seconds(NSEvent.doubleClickInterval)) }
        }
        print("PASS coin menu commands, remaining allowance, playback confirmation and web payload")
    }
}

private struct MenuFixture: View {
    let library: Library
    @ObservedObject var player: Playback
    var body: some View {
        ZStack {
            Color.black
            if player.controlsVisible {
                Transport(library: library, player: player, clock: player.clock, compact: true)
            }
        }.frame(width: 600, height: 355).pointerControls()
    }
}

@MainActor private final class PlaybackMenuCheck {
    let player: Playback
    let window = NSWindow(contentRect: NSRect(x: 150, y: 200, width: 600, height: 355),
                          styleMask: [.titled], backing: .buffered, defer: false)
    var started = false
    var finished = false
    var elapsed = 0
    var timer: Timer?
    var trackedWhileIdle = false
    var trackedOnExit = false
    var captureWasEnabled = false
    var captureDisabledOnPause = false

    init(_ library: Library) {
        player = library.idlePlayer
        player.video = Video(id: "/fixture", title: "播放测试")
        player.window = window
        player.ready = true
        player.clock.duration = 120
        player.pointerChanged(inside: true)
        let view = NSHostingView(rootView: MenuFixture(library: library, player: player))
        view.sizingOptions = []
        window.contentView = view
    }

    func run() async throws {
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(290))
        let center = NotificationCenter.default
        let begin = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [self] note in
            MainActor.assumeIsolated {
                guard !started, let menu = note.object as? NSMenu else { return }
                started = true
                let clock = Timer(timeInterval: 0.1, repeats: true) { [self] _ in
                    MainActor.assumeIsolated { tick(menu) }
                }
                timer = clock
                RunLoop.main.add(clock, forMode: .common)
            }
        }
        let end = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [self] note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
                finished = true
                timer?.invalidate()
            }
        }
        defer { center.removeObserver(begin); center.removeObserver(end); timer?.invalidate() }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: 534, y: 35), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
        }
        let deadline = Date().addingTimeInterval(7)
        while !finished && Date() < deadline { try await Task.sleep(for: .milliseconds(80)) }
        try await Task.sleep(for: .milliseconds(180))
        try ContractCheck.check(started && finished && trackedWhileIdle && trackedOnExit, "播放过程中子菜单关闭或选择失效")
        try ContractCheck.check(captureWasEnabled && captureDisabledOnPause, "暂停时动图录制命令未更新")
        try ContractCheck.check(player.shaderLevel == 1 && player.controlsVisible, "二级命令未执行或控件提前消失")
        print("PASS More > Anime4K > high efficiency executed after 3s idle, clock updates and pointer exit")
        try await Task.sleep(for: .milliseconds(3100))
        try ContractCheck.check(!player.controlsVisible, "关闭菜单后未恢复自动隐藏")
        print("PASS idle timeout resumed after menu closed")
    }

    private func key(_ code: UInt16, _ value: String) {
        NSApp.postEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code)!, atStart: false)
    }

    private func tick(_ menu: NSMenu) {
        elapsed += 1
        player.clock.time += 0.1
        switch elapsed {
        case 1:
            captureWasEnabled = menu.item(withTitle: "截取 3 秒动图…")?.isEnabled == true
            player.clock.paused = true
        case 3:
            captureDisabledOnPause = menu.item(withTitle: "截取 3 秒动图…")?.isEnabled == false
            player.clock.paused = false
        case 5, 7: key(125, "\u{F701}") // Down twice, past the playback stats toggle
        case 10: key(124, "\u{F703}") // Right into Anime4K
        case 15: key(125, "\u{F701}")
        case 35:
            let selection = menu.highlightedItem?.submenu?.highlightedItem?.title
            trackedWhileIdle = player.controlsVisible && selection == "高效率"
            print("3.5s", menu.highlightedItem?.title ?? "-", selection ?? "-", "visible", player.controlsVisible)
            player.pointerChanged(inside: false)
        case 37:
            trackedOnExit = player.controlsVisible
            player.pointerChanged(inside: true)
            if trackedWhileIdle && trackedOnExit { key(36, "\r") } else { menu.cancelTracking() }
        case 45: menu.cancelTracking()
        default: break
        }
    }
}

extension PlaybackMenuCheck {
    // Local IDs exercise the player's selection and URL validation without
    // fetching any subtitle file or sending a request to the service.
    func subtitles() async throws {
        player.video = Video(id: "BV0000000001", title: "字幕控件")
        player.source = Source(id: 120, label: "4K", video: "", audio: nil, codec: "", frameRate: "60")
        player.sources = [player.source!]
        player.subtitles = [Subtitle(id: "test-zh", name: "中文"), Subtitle(id: "test-en", name: "English")]
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(330))
        func select(_ command: String?, x: CGFloat, perform: Bool = true) async throws {
            player.pointerChanged(inside: true)
            let center = NotificationCenter.default
            let done = AsyncStream<[String]>.makeStream()
            let observer = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
                guard let menu = note.object as? NSMenu else { return }
                let timer = Timer(timeInterval: 0.12, repeats: false) { _ in
                    let titles = menu.items.filter { !$0.isHidden && $0.isEnabled }.map(\.title)
                    menu.cancelTracking()
                    if perform, let command, let item = menu.item(withTitle: command), item.isEnabled {
                        menu.performActionForItem(at: menu.index(of: item))
                    }
                    done.continuation.yield(titles)
                    done.continuation.finish()
                }
                RunLoop.main.add(timer, forMode: .common)
            }
            defer { center.removeObserver(observer) }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 35), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                done.continuation.finish()
            }
            defer { timeout.cancel() }
            var iterator = done.stream.makeAsyncIterator()
            guard let titles = await iterator.next() else { throw ClientError("未点中菜单 \(x)") }
            print("menu", x, titles)
            try ContractCheck.check(command.map { titles.contains($0) } ??
                (titles.contains("播放信息") && !titles.contains("字幕")), "播放器菜单位置或可用操作错误")
            try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
        }
        let x: CGFloat = 413
        try await select("English", x: x)
        try ContractCheck.check(player.subtitleID == "test-en", "未切换到指定字幕")
        try await select("关闭", x: x)
        try ContractCheck.check(player.subtitleID.isEmpty && player.captions.isEmpty, "字幕未关闭")
        try await select("4K", x: 447, perform: false)
        try await select(nil, x: 534)
        print("PASS direct subtitle selection and off, no duplicate in More")
    }
}
