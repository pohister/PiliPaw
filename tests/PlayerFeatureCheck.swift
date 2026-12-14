import SwiftUI
import AVKit

extension PanelCheck {
    static func featureShot(_ number: Int, _ name: String) async throws {
        guard let shots = ProcessInfo.processInfo.environment["PILI_PLAYER_SHOTS"] else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(number)", shots + "/" + name + ".png"]
        try process.run()
        while process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try check(process.terminationStatus == 0, "无法保存 \(name) 窗口截图")
    }

    static func bulletList() async throws {
        let library = Library(), player = Playback()
        player.video = Video(id: "BV0000000000", title: "弹幕列表测试")
        player.part = Part(id: 123, name: "第一集", duration: 2000)
        player.bullets = (0..<20000).map { index in
            let body = index.isMultiple(of: 15) ? "长文本 · 这里是一条需要跨行展示的测试弹幕，带有标点和表情 👏，请完整展示弹幕内容。" : "第 \(index) 条弹幕 · 这段精彩"
            return Bullet(start: Double(index) / 10, text: body, color: 0xffffff, lane: 0,
                          mode: 1, id: String(1 + index), owner: "123")
        }
        let state = SheetState()
        let host = NSHostingView(rootView: BulletList(library: library, player: player, state: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 580),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "弹幕列表"
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        func table(_ view: NSView) -> NSTableView? {
            if let list = view as? NSTableView { return list }
            for child in view.subviews { if let result = table(child) { return result } }
            return nil
        }
        try await Task.sleep(for: .milliseconds(600))
        guard let list = table(host), let scroll = list.enclosingScrollView else { throw ClientError("未发现列表") }
        try check(list.numberOfRows == player.bullets.count, "弹幕数量异常")
        try await featureShot(window.windowNumber, "panels/bullets")
        var samples = [Double]()
        for step in 1...200 {
            let start = CACurrentMediaTime()
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: 128 * step))
            scroll.reflectScrolledClipView(clip)
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            await Task.yield()
            if step > 20 { samples.append(1000 * (CACurrentMediaTime() - start)) }
            try await Task.sleep(for: .milliseconds(3))
        }
        samples.sort()
        let index = list.rows(in: list.visibleRect).location
        print("Rows", list.numberOfRows, "first visible", index, "samples", samples.count,
              "work_ms median", samples[samples.count / 2], "p95", samples[95 * samples.count / 100],
              "max", samples.last!, "over16", samples.filter { $0 > 16.67 }.count)
        try check(index > 150, "列表没有移动")
        state.keyword = "长文本"
        try await wait("搜索结果数量错误", timeout: 5) { list.numberOfRows == 1334 }
        state.keyword = ""
        try await wait("清空搜索未还原列表") { list.numberOfRows == 20000 }
        print("PASS 20k bullet rows, scrolling, keyword search and clear")
    }

    static func bulletEditor() async throws {
        let panel = ReadingPanel()
        let host = NSWindow(contentRect: NSRect(x: 170, y: 120, width: 900, height: 630), styleMask: [.titled],
                            backing: .buffered, defer: false)
        let player = Playback(), library = Library()
        let state = SheetState()
        let video = Video(id: "BV0000000007", title: "春日航拍 · 从海岸到森林，沿途光影全记录")
        let part = Part(id: 8, name: "第一集", duration: 120)
        player.video = video
        player.part = part
        let space = Workspace(.bullet(video, part, 78.5), player: player)
        let view = WorkPanel(library: library, space: space, state: state)
        panel.present(view, title: space.route.title, kind: "bullet", size: .init(width: view.layout.0, height: view.layout.1), in: host)
        defer { panel.close(); host.orderOut(nil) }
        state.message = "逆向弹幕也可以选择颜色"
        state.mode = 6
        state.color = 0x89d5ff
        try await Task.sleep(for: .milliseconds(300))
        try await featureShot(panel.windowNumber, "panels/editor")
        let (_, fields) = try Interaction.danmaku(video.id, part.id, 78500, state.message, state.mode,
                                                 state.color, fontSize: 18).payload(user: 42)
        try check(fields["mode"] == "6" && fields["fontsize"] == "18" && fields["color"] == String(0x89d5ff)
            && fields["progress"] == "78500", "逆向小字号颜色或时间错误")
        state.mode = 5
        state.bulletSize = 18
        state.color = 0xffd302
        state.message = "顶部小弹幕"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setContentSize(.init(width: 550, height: 320))
        try await Task.sleep(for: .milliseconds(220))
        try await featureShot(panel.windowNumber, "panels/editor-dark")
        panel.setContentSize(.init(width: 390, height: 245))
        try await Task.sleep(for: .milliseconds(200))
        try await featureShot(panel.windowNumber, "panels/editor-small")
        let (_, live) = try Interaction.liveMessage("123", "测试", mode: 4, color: 0x123456).payload(user: 42)
        try check(live["mode"] == "4" && live["color"] == String(0x123456), "直播弹幕丢失位置或颜色")
        print("PASS video/live style fields, default, saved and minimum-size panel")
    }

    static func pictureInPicture(_ library: Library, path: String) async throws {
        try await wait("主窗口未就绪") { library.presentation.main != nil }
        library.open(Video(id: path, title: "画中画测试"))
        guard let player = library.presentation.recentPlayer, let panel = player.window as? ReadingPanel else {
            throw ClientError("未创建播放窗口")
        }
        player.record = nil
        player.report = nil
        try await wait("本地画面未就绪", timeout: 5) { player.ready && player.clock.time > 0 }
        // Isolate the fixture from the empty host window during system Space changes.
        if CommandLine.arguments.contains("--monitor-ratio") {
            library.presentation.main?.orderOut(nil)
            try await focusTransitionWindow(panel)
        }
        guard let surface = player.engine?.view, let pip = player.pip else { throw ClientError("未创建画中画控制器") }
        if CommandLine.arguments.contains("--split") {
            player.video = Video(id: "BV0000000007", title: "春日航拍 · 从海岸到森林", author: "旅行日记")
            player.video.mid = 13
            player.part = Part(id: 8, name: "第一集", duration: 90)
            player.detail = Detail(video: player.video, aid: 7, summary: "画中画与播放页测试", parts: [player.part!],
                                   avatar: "", counts: .init(likes: 1237, comments: 360, coins: 333, favorites: 165, shares: 162),
                                   published: 1744453800)
            player.comments = [Comment(id: 18, author: "旅行日记", avatar: "", vip: false, text: "欢迎大家分享沿途的风景。", likes: 3)]
            player.moreComments = false
            player.panel = .comments
            panel.setContentSize(.init(width: 1020, height: 670))
            try await Task.sleep(for: .milliseconds(320))
            try await featureShot(panel.windowNumber, "video/detail")
            if CommandLine.arguments.contains("--team") {
                player.detail?.creators = VideoCreator.team([
                    "owner": ["mid": 13, "name": "旅行日记"],
                    "staff": [
                        ["mid": 13, "name": "旅行日记", "title": "导演", "official": ["type": 0]],
                        ["mid": 14, "name": "蓝色海岸", "title": "摄影", "vip": ["status": 1, "type": 2]],
                        ["mid": 15, "name": "北风工作室", "title": "剪辑 · 调色", "official": ["type": 1]],
                        ["mid": 16, "name": "岛屿", "title": "原创音乐"],
                    ] as [Object]
                ])
                player.setLater(true)
                try await Task.sleep(for: .milliseconds(200))
                try await featureShot(panel.windowNumber, "team/creators")
            }
            panel.setContentSize(.init(width: 740, height: 570))
            player.detail?.counts = .init(likes: 3259001, comments: 82456, coins: 70104, favorites: 575311, shares: 40789)
            try await Task.sleep(for: .milliseconds(280))
            try await featureShot(panel.windowNumber, "video/detail-narrow")
        }
        if CommandLine.arguments.contains("--pip-full") {
            panel.toggleFullScreen(nil)
            try await wait("未进入全屏") { player.fullScreen && panel.styleMask.contains(.fullScreen) }
            try await Task.sleep(for: .milliseconds(1020))
        }
        var originalFrame = panel.frame
        func report(_ message: String) {
            print(message, "window", panel.frame, "surface", surface.bounds, "scale", surface.layer?.contentsScale ?? -1,
                  "paused", player.clock.paused, "time", player.clock.time, "active", pip.active, "error", player.pipError ?? "none")
        }
        try await Task.sleep(for: .milliseconds(500))
        let paused = CommandLine.arguments.contains("--pip-paused")
        if paused {
            player.engine?.setPaused(true)
            try await wait("未能暂停") { player.clock.paused }
        }
        report("before")
        try await featureShot(panel.windowNumber, "pip/before")
        let requested = CACurrentMediaTime()
        pip.toggle()
        try await wait("未进入画中画") { player.showingPiP || player.pipError != nil }
        let startup = CACurrentMediaTime() - requested
        print("PiP start callback after", Int(startup * 1000), "ms")
        try await Task.sleep(for: .milliseconds(700))
        report("opened")
        try check(pip.active && player.showingPiP, player.pipError ?? "未进入画中画")
        guard let engine = player.engine else { throw ClientError("画中画没有视频层") }
        let size = engine.pictureInPictureSize
        let region = AVMakeRect(aspectRatio: player.clock.videoSize, insideRect: surface.bounds)
        print("render", size, "target", engine.videoLayer.frame, "expected", region)
        try check(size.width > 0 && abs(engine.videoLayer.frame.midY - region.midY) < 0.01 &&
                  abs(engine.videoLayer.frame.width - region.width) < 0.01 && abs(engine.videoLayer.frame.height - region.height) < 0.01,
                  "收回位置偏离可见视频")
        try check(panel.contentView?.layer?.sublayers?.contains(where: { $0 is AVSampleBufferDisplayLayer }) != true,
                  "进入画中画后仍在显示过渡层")
        if paused { try check(player.clock.paused, "画中画擅自恢复播放") }
        var floating: CGWindowID?
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            guard let name = window[kCGWindowOwnerName as String] as? String,
                  name == "画中画" || name == "PIPAgent" || name == "Picture in Picture",
                  let number = window[kCGWindowNumber as String] as? Int else { continue }
            floating = CGWindowID(number)
            try await featureShot(number, "pip/floating")
            break
        }
        guard let floating else { throw ClientError("未确认系统画中画窗口") }
        let probe = CommandLine.arguments.contains("--monitor-ratio") ? AspectProbe() : nil
        try await probe?.start(panel, floating: floating)
        if CommandLine.arguments.contains("--move-source") {
            panel.setFrame(.init(x: 58, y: 95, width: 1090, height: 684), display: true)
            originalFrame = panel.frame
            try await Task.sleep(for: .milliseconds(280))
            try check(engine.pictureInPictureSize == size, "移动原窗口改变了悬浮窗渲染大小")
        }
        try await featureShot(panel.windowNumber, "pip/source")
        let destination = panel.convertToScreen(surface.convert(AVMakeRect(aspectRatio: player.clock.videoSize,
                                                                          insideRect: surface.bounds), to: nil))
        if CommandLine.arguments.contains("--minimize-source") {
            panel.miniaturize(nil)
            try await wait("未最小化原窗口") { panel.isMiniaturized }
        }
        let time = player.clock.time
        try await Task.sleep(for: .milliseconds(460))
        if !paused { try check(player.clock.time > time, "画中画中播放停滞") }
        let systemReturn = CommandLine.arguments.contains("--pip-system-return")
        if systemReturn {
            print("Waiting for macOS PiP return button", floating)
            fflush(stdout)
        } else { pip.toggle() }
        var route = [CGRect]()
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < (systemReturn ? 40 : 4) {
            let sample = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String:Any]]
            let window = sample?.first { $0[kCGWindowNumber as String] as? CGWindowID == floating }
            if let bounds = window?[kCGWindowBounds as String] as? [String:Any],
               var frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) {
                frame.origin.y = NSScreen.screens[0].frame.maxY - frame.maxY
                if frame != route.last { route.append(frame) }
            } else if !pip.active && !route.isEmpty { break }
            try await Task.sleep(for: .milliseconds(9))
        }
        print("PiP route", route.count, "from", route.first ?? .zero, "to", route.last ?? .zero, "expected", destination)
        print("centers", route.map { "\(Int($0.midX)),\(Int($0.midY))" }.joined(separator: " "))
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            guard let first = route.first, let last = route.last, route.count > 3,
                  hypot(last.midX - destination.midX, last.midY - destination.midY) < 28
            else { throw ClientError("画中画未沿正确路径回到播放区域") }
            let travel = hypot(first.midX - last.midX, first.midY - last.midY)
            let growth = destination.width - size.width
            if travel > 60 && abs(growth) > 40 {
                // A translation followed by an inline zoom has the right
                // center, but the floating panel never grows in flight.
                let simultaneous = route.contains { frame in
                    let moved = hypot(frame.midX - first.midX, frame.midY - first.midY) / travel
                    let scaled = (frame.width - first.width) / growth
                    return (0.25...0.75).contains(moved) && (0.15...0.85).contains(scaled)
                }
                try check(simultaneous, "画中画收回时没有同时移动和缩放")
            }
        }
        try await Task.sleep(for: .milliseconds(220))
        report("returned")
        try check(!pip.active && !player.showingPiP && !panel.isMiniaturized && panel.frame == originalFrame &&
                  panel.isVisible && surface.window === panel && engine.videoLayer.frame == surface.bounds,
                  "收回未恢复原播放窗口")
        if paused {
            try check(player.clock.paused && player.clock.time == time, "收回暂停的画中画时播放状态改变")
            engine.setPaused(false)
            try await wait("无法恢复播放") { player.clock.time > time }
        }
        probe?.markReturn()
        try await featureShot(panel.windowNumber, "pip/returned")
        if let probe, systemReturn {
            try await probe.stop(pip: true)
        } else if let probe {
            pip.toggle()
            try await Task.sleep(for: .milliseconds(1050))
            try check(player.showingPiP, "再次开启画中画失败")
            try await probe.stop(pip: true)
            pip.toggle()
            try await wait("再次收回画中画失败") { !pip.active }
        }
        if player.fullScreen {
            panel.toggleFullScreen(nil)
            try await wait("画中画后未能退出全屏") { !player.fullScreen && !player.changingFullScreen }
        }
        print("PASS PiP start, playback and return to original window")
    }
}
