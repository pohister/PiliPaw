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
                    ReplyBody(library: library, entry: entry) { library.show(.replies(7, entry)) }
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
        let detail = Detail(video: player.video, aid: 7, summary: "", parts: [], avatar: "", counts: .init(likes: 0, comments: 1))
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
        window.level = .floating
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
            (.favorites, [("folder", 55), ("sort", 547), ("list", 628), ("batch", 669), ("more", 710)]),
            (.later, [("later", 62), ("playlist", 589), ("manage", 702)]),
            (.saved, [("bookmarks", 67)]), (.history, [("local", 103), ("kind", 165)])] {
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
        let tag = try await move(26, 115, "tag")
        if plain == tag { missing.append("tag") }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(event(type, 26, 115), atStart: false)
        }
        try await Task.sleep(for: .milliseconds(150))
        try ContractCheck.check(missing.isEmpty, "未正确高亮或移出 \(missing)")
        try ContractCheck.check(library.query == "旅行摄影", "点击标签内边距未触发搜索")
        print("PASS library menus, search filters, independent favorite actions, tag padding click and hover exit")
    }

    @MainActor static func checkPointer(_ library: Library, api: BiliService) async throws {
        if CommandLine.arguments.contains("--bullet-send") { try await checkBulletSend(library); return }
        if CommandLine.arguments.contains("--library") { try await libraryControls(library); return }
        if CommandLine.arguments.contains("--playback-menu") { try await PlaybackMenuCheck(library).run(); return }
        if CommandLine.arguments.contains("--subtitle-menu") {
            try await PlaybackMenuCheck(library, media: api).subtitles()
            return
        }
        if CommandLine.arguments.contains("--transport") { try await PlaybackMenuCheck(library, media: api).transport(library); return }
        if CommandLine.arguments.contains("--chooser") { try await PlaybackMenuCheck(library, media: api).chooser(library); return }
        if CommandLine.arguments.contains("--audience") { try await checkAudience(library, api: api); return }
        let player = library.idlePlayer
        player.detail = Detail(video: player.video, aid: 7, summary: "", parts: [], avatar: "", counts: .init(likes: 0, comments: 1, views: 120003))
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
        func likeFrame(_ view: NSView) -> CGRect? {
            if view is VideoLikeButton.Control { return view.convert(view.bounds, to: root) }
            for child in view.subviews { if let rect = likeFrame(child) { return rect } }
            return nil
        }
        guard let like = likeFrame(root) else { throw ClientError("缺少点赞按钮") }
        let coinX = like.midX + 47
        let base = try await move(488, 238)
        let audience = try await move(40, like.midY)
        try ContractCheck.check(like.minX > 68 && audience == base, "播放量位置误触点赞")
        for (x, y, name): (CGFloat, CGFloat, String) in [(like.midX,like.midY,"like"),(coinX,like.midY,"coin"),(26,80,"reply-like"),(62,128,"standard"),(276,128,"plain"),(391,128,"prominent"),(70,187,"cover")] {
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
        for (x, y, video): (CGFloat, CGFloat, Bool) in [(like.midX,like.midY,true),(26,80,false)] {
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
            _ = try await move(coinX, like.midY)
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
            let space = try await openedWindow(coinX, like.midY, "投币菜单（已投\(coins)）")
            guard space.player === player,
                case .confirm(_, _, let action) = space.route
            else { throw ClientError("投币菜单不可用或未打开当前视频的确认页") }
            let (path, fields) = try action.payload(user:42)
            try ContractCheck.check(path == "/x/web-interface/coin/add" &&
                fields == ["aid":"7", "multiply":"\(count)", "select_like":"0"], "投币参数错误")
            if coins == 0 { try await Task.sleep(for:.seconds(NSEvent.doubleClickInterval)) }
        }
        print("PASS coin menu commands, remaining allowance, playback confirmation and web payload")
        player.engagement = Engagement()
        player.detail?.counts = .init(likes: 8647, comments: 360, coins: 80, favorites: 200, shares: 78)
        func hold(_ ms: Int, dragOut: Bool = false) async throws {
            NSApp.postEvent(event(.leftMouseDown, x: like.midX, top: like.midY), atStart: false)
            try await Task.sleep(for: .milliseconds(420))
            if dragOut { NSApp.postEvent(event(.leftMouseDragged, x: 250, top: 110), atStart: false) }
            try await Task.sleep(for: .milliseconds(ms - 420))
            NSApp.postEvent(event(.leftMouseUp, x: like.midX, top: like.midY), atStart: false)
            try await Task.sleep(for: .milliseconds(120))
        }
        try await hold(500)
        try await hold(1570, dragOut: true)
        try ContractCheck.check(!player.engagement.liked && player.engagement.coins == 0, "提前松开或移出仍触发操作")
        try await hold(1650)
        try ContractCheck.check(player.hasTriple && player.detail?.counts.likes == 8648 &&
            player.detail?.counts.coins == 82 && player.detail?.counts.favorites == 201 && library.presentation.spaces.isEmpty,
            "长按三连或计数不正确 \(library.notice ?? "")")
        print("PASS held like completes one triple, release early and drag-out cancel without toggling")
    }

    @MainActor private static func checkAudience(_ library: Library, api: BiliService) async throws {
        let player = Playback(api: api)
        player.video = Video(id: "BV0000000007", title: "湖边散步", author: "山野笔记")
        let parts = [Part(id: 8, name: "出发", duration: 250), Part(id: 9, name: "返程", duration: 200)]
        player.part = parts[0]
        player.ready = true
        let detail = Detail(video: player.video, aid: 7, summary: "", parts: parts, avatar: "",
                            counts: .init(likes: 3259001, comments: 306, coins: 70104, favorites: 575311, shares: 40789, views: 15891234))
        player.detail = detail
        let window = NSWindow(contentRect: .init(x: 100, y: 90, width: 690, height: 74),
                              styleMask: .titled, backing: .buffered, defer: false)
        defer { player.close(); window.orderOut(nil) }
        for width in [690, 402] {
            let compact = width == 402
            let root = NSHostingView(rootView: VideoActions(library: library, player: player, detail: detail, compact: compact)
                .frame(width: CGFloat(width), height: 74).pointerControls().tint(.bili)
                .background(compact ? Color(white: 0.12) : .white).environment(\.colorScheme, compact ? .dark : .light))
            root.sizingOptions = []
            window.contentView = root
            window.setContentSize(.init(width: width, height: 74))
            window.orderBack(nil)
            func shot(_ title: String) async throws -> Data {
                try await Task.sleep(for: .milliseconds(320))
                let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
                root.cacheDisplay(in: root.bounds, to: bitmap)
                let data = bitmap.representation(using: .png, properties: [:])!
                if let path = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"] {
                    try data.write(to: URL(fileURLWithPath: path + "/audience-\(width)-\(title).png"))
                }
                return data
            }
            player.part = parts[0]
            let first = try await shot("first")
            player.part = parts[1]
            let second = try await shot("second")
            player.part = Part(id: 10, name: "隐藏", duration: 100)
            let hidden = try await shot("hidden")
            try ContractCheck.check(first != second && first != hidden && second != hidden, "在看人数没有随分 P 刷新或未清除隐藏数据")
        }
        print("PASS current audience changes with CID and respects missing data at both widths")
    }

    @MainActor private static func checkBulletSend(_ library: Library) async throws {
        let player = library.idlePlayer
        player.video = Video(id: "BV0000000007", title: "弹幕表单")
        player.ready = true
        player.clock.time = 14.5
        let window = ReadingPanel(contentRect: .init(x: 100, y: 118, width: 550, height: 320),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        func enter() -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        }
        window.makeKeyAndOrderFront(nil)
        player.window = window
        let handled = player.handlePlaybackKey(enter(), library: library)
        guard handled, let space = library.presentation.spaces.first,
              case .bullet(_, let part, let time) = space.route, part?.id == 8, time == 14.5 else {
            throw ClientError("回车未打开当前分 P 的弹幕窗口")
        }
        let state = SheetState()
        state.mode = 6
        state.color = 0x123456
        state.bulletSize = 18
        state.message = "彩色逆向弹幕"
        let host = NSHostingView(rootView: WorkPanel(library: library, space: space, state: state))
        host.sizingOptions = []
        window.contentView = host
        try await Task.sleep(for: .milliseconds(230))
        NSApp.sendEvent(enter())
        let until = Date().addingTimeInterval(2)
        while player.bullets.isEmpty && Date() < until { try await Task.sleep(for: .milliseconds(10)) }
        try ContractCheck.check(player.bullets == [Bullet(start: 14.5, text: "彩色逆向弹幕", color: 0x123456, lane: 1,
                                                         mode: 6, fontSize: 18)] && library.presentation.spaces.isEmpty,
                                "弹幕样式、时间或表单关闭异常 " + (state.error ?? ""))
        print("PASS Return route, native editor submit and local styled bullet after mock receipt")
    }
}

private struct MenuFixture: View {
    let library: Library
    @ObservedObject var player: Playback
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if player.controlsVisible {
                    Transport(library: library, player: player, clock: player.clock, width: proxy.size.width)
                }
            }
        }.pointerControls().tint(.bili).environment(\.locale, Locale(identifier: "zh_CN"))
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

    init(_ library: Library, media: BiliService? = nil) {
        player = media.map { Playback(api: $0) } ?? library.idlePlayer
        player.video = Video(id: "/fixture", title: "播放测试")
        player.window = window
        player.ready = true
        player.clock.duration = 120
        player.pointerChanged(inside: true)
        let view = NSHostingView(rootView: MenuFixture(library: library, player: player))
        view.sizingOptions = []
        window.contentView = view
    }

    private func buttons() -> [String: NSRect] {
        var items = [String: NSRect]()
        func visit(_ item: Any) {
            guard let view = item as? NSAccessibilityProtocol, let object = item as? NSObject else { return }
            // Some SwiftUI accessibility elements return attributed text for AXHelp.
            for key in [#selector(NSAccessibilityProtocol.accessibilityLabel), #selector(NSAccessibilityProtocol.accessibilityTitle),
                        #selector(NSAccessibilityProtocol.accessibilityHelp)] where object.responds(to: key) {
                guard let raw = object.perform(key)?.takeUnretainedValue(),
                      let name = (raw as? NSAttributedString)?.string ?? raw as? String, !name.isEmpty else { continue }
                items[name] = window.convertFromScreen(view.accessibilityFrame())
            }
            for child in view.accessibilityChildren() ?? [] { visit(child) }
        }
        visit(window.contentView!)
        return items
    }

    private func snapshot(_ name: String) async throws {
        guard let directory = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"] else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l\(window.windowNumber)", directory + "/" + name + ".png"]
        try task.run()
        while task.isRunning { try await Task.sleep(for: .milliseconds(15)) }
        try ContractCheck.check(task.terminationStatus == 0, "无法截取播放控件")
    }

    func chooser(_ library: Library) async throws {
        let parts = [Part(id: 8, name: "从水面出发", duration: 300), Part(id: 9, name: "穿过林间小径", duration: 180)]
        player.video = Video(id: "BV0000000007", title: "湖边散步", author: "山野笔记", views: 120003)
        var next = Video(id: "BV0000000008", title: "沿着山脊前行", duration: 230)
        next.cid = 12
        player.part = parts[0]
        player.detail = Detail(video: player.video, aid: 7, summary: "", parts: parts, avatar: "",
                               collection: [player.video, next].map { CollectionEntry(video: $0, stats: .init()) })
        window.makeKeyAndOrderFront(nil)
        defer { player.close(); window.orderOut(nil) }
        func click(_ host: NSWindow, _ point: NSPoint) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        for width in [459, 830] {
            player.fullScreen = width == 830
            player.ready = true
            player.pointerChanged(inside: true)
            window.setContentSize(NSSize(width: width, height: 420))
            try await Task.sleep(for: .milliseconds(300))
            func openChooser() async throws -> NSWindow {
                guard let more = buttons()["更多选项"] else { throw ClientError("没有更多选项") }
                try await click(window, NSPoint(x: more.minX - (width < 690 ? 16 : 33), y: more.midY))
                player.pointerChanged(inside: false)
                try ContractCheck.check(player.showingEpisodes && player.controlsVisible && !player.canUseSurface,
                                        "打开合集时未保持控制条或仍响应画面手势 \(width)")
                guard let popup = NSApp.windows.first(where: {
                    $0 !== window && $0.isVisible && (340...400).contains($0.frame.width) && $0.frame.height >= 240
                }) else { throw ClientError("没有找到合集窗口") }
                return popup
            }
            if width == 459 {
                let first = try await openChooser()
                player.clock.time = 23
                player.pointerChanged(inside: true)
                try await click(first, .init(x: 164, y: first.contentView!.bounds.height - 127))
                try ContractCheck.check(!player.showingEpisodes && player.canUseSurface && player.clock.time == 23,
                                        "点当前分 P 后未收起列表或播放进度被重置")
                try await Task.sleep(for: .seconds(3.1))
                try ContractCheck.check(!player.controlsVisible, "关闭合集后未恢复自动隐藏")
                player.pointerChanged(inside: true)
                try await Task.sleep(for: .milliseconds(300))
            }
            let popup = try await openChooser()
            let h = popup.contentView!.bounds.height
            if width > 690 { try await click(popup, .init(x: 201, y: h - 26)) }
            if let dir = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"] {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-o", "-l\(popup.windowNumber)", dir + "/chooser-\(width).png"]
                try task.run()
                task.waitUntilExit()
            }
            try await click(popup, .init(x: 164, y: h - 207))
            try ContractCheck.check(!player.showingEpisodes && library.presentation.spaces.isEmpty, "选集未关闭或打开了其他窗口")
            if width < 690 {
                try ContractCheck.check(player.part?.id == 9 && library.queue.isEmpty, "未切换到 P2")
            } else {
                try ContractCheck.check(player.video.id == next.id && player.collectionQueue, "合集没有在当前窗口切换视频")
            }
        }
        print("PASS compact and wide chooser, part selection and same-window collection playback")
    }

    func transport(_ library: Library) async throws {
        let engine = VideoEngine()
        player.pip = PictureInPicture(playback: player, engine: engine)
        player.mediaHasVideo = true
        player.video = Video(id: "BV0000000001", title: "播放控件")
        let parts = [Part(id: 8, name: "出发", duration: 300), Part(id: 9, name: "返程", duration: 180)]
        player.detail = Detail(video: player.video, aid: 7, summary: "", parts: parts, avatar: "")
        player.part = parts[0]
        player.source = Source(id: 116, label: "1080P 60", video: "1", audio: nil, codec: "", frameRate: "60",
                               dubs: [Dubbing(id: "zh", name: "国语")], routes: ["1", "2"])
        player.sources = [player.source!]
        player.clock.time = 3605
        player.clock.duration = 10240
        player.clock.speed = 1.25
        library.queue = [Video(id: "BV0000000002", title: "待播")]
        window.makeKeyAndOrderFront(nil)
        defer { player.pip?.close(); engine.close(); window.orderOut(nil) }
        for width in [459, 600, 690, 830] {
            player.pointerChanged(inside: true)
            window.setContentSize(NSSize(width: width, height: 275))
            try await Task.sleep(for: .milliseconds(200))
            try await snapshot("transport-\(width)")
            let items = buttons()
            let mandatory = ["播放队列与分集", "字幕", "1080P 60", "播放速度", "更多选项"]
            try ContractCheck.check(mandatory.allSatisfy { items[$0].map { window.contentView!.bounds.contains($0) } == true }
                && items["截图与动图"] == nil && items["迷你播放器"] == nil, "菜单缺失或超出播放区 \(width) \(items)")
            player.mute()
            try await Task.sleep(for: .milliseconds(100))
            let muted = buttons()
            try ContractCheck.check(mandatory.allSatisfy { muted[$0] == items[$0] } && items["弹幕操作"] == nil
                && items["DLNA 投屏"] == nil && items["发送弹幕"] == nil, "静音位置变化或旧按钮仍存在 \(width)")
            player.mute()
            if width == 459 || width == 830 {
                let more = try await inspect("更多选项", snapshot: "more-\(width)")
                try ContractCheck.check(more.contains("播放信息") && more.contains("进度与片段")
                    && more.contains("画中画") == (width == 459)
                    && more.contains("迷你播放器") && more.contains("保存当前帧…") && more.contains("截取 3 秒动图…")
                    && more.contains("弹幕列表") && more.contains("DLNA 投屏…")
                    && Set(["播放队列", "播放线路", "发送弹幕", "字幕", "合集"]).isDisjoint(with: more),
                    "新旧菜单重复或窄窗口没有折叠入口")
            }
        }
        let source = try await inspect("1080P 60")
        try ContractCheck.check(source.contains("音轨与配音") && source.contains("播放线路"), "清晰度菜单缺少线路或配音")
        let next = try await inspect("播放队列与分集")
        try ContractCheck.check(next.contains("播放队列"), "下一个按钮旁没有播放队列")
        for paused in [false, true] {
            player.clock.paused = paused
            try await Task.sleep(for: .milliseconds(120))
            let capture = try await inspect("更多选项")
            try ContractCheck.check(capture.contains("保存当前帧…") && capture.contains("截取 3 秒动图…") == !paused,
                                    "截图或暂停时动图录制状态错误")
        }
        player.part = nil
        player.video = Video(id: "live:1", title: "直播间")
        player.pointerChanged(inside: true)
        window.setContentSize(NSSize(width: 740, height: 270))
        try await Task.sleep(for: .milliseconds(200))
        try await snapshot("live")
        let live = try await inspect("更多选项")
        try ContractCheck.check(live.contains("弹幕列表") && !live.contains("DLNA 投屏…") &&
            !buttons().keys.contains("字幕") && buttons()["合集"] == nil, "直播操作混入点播选项")
        print("PASS compact and expanded transport, queue, live, source, capture, paused GIF, bullets")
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
        try clickMenu("更多选项")
        let deadline = Date().addingTimeInterval(7)
        while !finished && Date() < deadline { try await Task.sleep(for: .milliseconds(80)) }
        try await Task.sleep(for: .milliseconds(180))
        try ContractCheck.check(started && finished && trackedWhileIdle && trackedOnExit, "播放过程中子菜单关闭或选择失效")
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
        case 1: player.clock.paused = true
        case 3: player.clock.paused = false
        case 5...11:
            if menu.highlightedItem?.title != "Anime4K 超分辨率" { key(125, "\u{F701}") }
        case 12: key(124, "\u{F703}")
        case 15...22:
            if menu.highlightedItem?.submenu?.highlightedItem?.title != "高效率" { key(125, "\u{F701}") }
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
    private func clickMenu(_ title: String) throws {
        guard let frame = buttons()[title] else { throw ClientError("没有找到菜单 " + title) }
        let at = NSPoint(x: frame.midX, y: frame.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
        }
    }

    private static func snapshotMenu(_ filename: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"] else { return }
        // Liquid Glass draws the menu in a separate, larger backing window.
        guard let popup = NSApp.windows.filter({ $0.isVisible && $0.level == .popUpMenu })
            .max(by: { $0.frame.width < $1.frame.width }) else { throw ClientError("菜单窗口未出现") }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l\(popup.windowNumber)", directory + "/" + filename + ".png"]
        try task.run()
        task.waitUntilExit()
        try ContractCheck.check(task.terminationStatus == 0, "无法截取菜单")
    }

    @discardableResult
    private func inspect(_ name: String, select command: String? = nil, snapshot: String? = nil) async throws -> [String] {
        player.pointerChanged(inside: true)
        let center = NotificationCenter.default
        let done = AsyncThrowingStream<[String], Error>.makeStream()
        let observer = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
            let timer = Timer(timeInterval: 0.25, repeats: false) { _ in
                let titles = menu.items.filter { !$0.isHidden && $0.isEnabled && !$0.title.isEmpty }.map(\.title)
                if let snapshot {
                    do { try MainActor.assumeIsolated { try Self.snapshotMenu(snapshot) } }
                    catch {
                        menu.cancelTracking()
                        done.continuation.finish(throwing: error)
                        return
                    }
                }
                menu.cancelTracking()
                if let command, let item = menu.item(withTitle: command), item.isEnabled {
                    menu.performActionForItem(at: menu.index(of: item))
                }
                done.continuation.yield(titles)
                done.continuation.finish()
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        defer { center.removeObserver(observer) }
        try clickMenu(name)
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            done.continuation.finish()
        }
        defer { timeout.cancel() }
        var iterator = done.stream.makeAsyncIterator()
        guard let titles = try await iterator.next() else { throw ClientError("未点中菜单 " + name) }
        print(name, titles)
        if let command { try ContractCheck.check(titles.contains(command), "未启用菜单操作 " + command) }
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
        return titles
    }

    // Load distinct cues through PageFixture so the check verifies the selected track's content.
    func subtitles() async throws {
        let tracks = try await player.mediaAPI.subtitles("BV0000000001", cid: 8)
        let expected = ["中文（人工）", "中文（AI 生成）", "中文（AI 翻译）", "简体中文", "繁体中文", "English · 轨道 1", "English · 轨道 2"]
        try ContractCheck.check(tracks.map { $0.title(in: tracks) } == expected
            && Subtitle.preferred([tracks[1], tracks[0]], mode: 2, muted: false)?.id == tracks[0].id, "字幕类型或人工优先顺序错误")
        let archived = Subtitle(generated: true, id: "0", name: "中文（AI）")
        try ContractCheck.check(archived.title(in: [archived]) == expected[1]
            && tracks.first { $0.languageName != tracks[0].languageName }?.id == tracks[5].id,
            "旧字幕重复标注 AI 或自动双字幕重复选择中文")
        player.video = Video(id: "BV0000000001", title: "字幕控件")
        player.source = Source(id: 120, label: "4K", video: "", audio: nil, codec: "", frameRate: "60")
        player.sources = [player.source!]
        player.subtitles = tracks
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(330))
        let menu = try await inspect("字幕", select: expected[1])
        try ContractCheck.check(player.captions.first?.text == "ai" && Set(expected).isSubset(of: menu), "同名字幕重复或选择错误")
        let active = try await inspect("字幕", select: expected[0], snapshot: "subtitles")
        try ContractCheck.check(player.captions.first?.text == "cc" && active.contains("第二字幕"), "未切换为人工字幕")
        try await inspect("字幕", select: "关闭")
        try ContractCheck.check(player.subtitleID.isEmpty && player.captions.isEmpty, "字幕未关闭")
        print("PASS subtitle titles, type flag, same-name tracks, manual preference, switching and off")
    }
}
