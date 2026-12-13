import SwiftUI
import AppKit
import QuartzCore

enum GridCheck {
    @MainActor static func run(_ view: NSScrollView, library: Library) async throws {
        func check(_ value: Bool, _ text: String) throws {
            if !value { throw ClientError(text) }
        }
        let sample = [
            Video(id: "BV0000000001", title: "横向"), Video(id: "ss152", title: "竖向"), Video(id: "ep42", title: "第二行"),
        ]
        let mixed = VideoGridLayout(width: 600, minimum: 231, videos: sample)
        try check(mixed.columns == 2 && mixed.frame(1, true).maxY < mixed.frame(2, true).minY, "混合行重叠")
        try check(mixed.row(at: mixed.rows[1]) == 1 && mixed.row(at: -5) == 0, "首行定位有误")
        let card = library.items[0]
        guard let doc = view.documentView,
            let cell = doc.subviews.compactMap({ $0 as? NSButton }).first(where: {
                !$0.isHidden && $0.frame.minX == 22 && $0.frame.minY == 16
            })
        else { throw ClientError("缺首卡") }
        let layers = cell.layer?.sublayers ?? []
        try check(
            layers.count >= 3
                && [0, 2].allSatisfy { index in
                    layers[index].contents.map { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID } ?? false
                }, "标题或封面未显示")
        try check(
            cell.isFlipped && layers[0].frame.minY == 0 && layers[2].frame.maxY == cell.bounds.height
                && layers[0].frame.maxY - layers[2].frame.minY == 45, "封面和标题错位")
        if let out = ProcessInfo.processInfo.environment["GRID_PREVIEW"], let layer = cell.layer {
            let ctx = CGContext(
                data: nil, width: Int(cell.frame.width * 2), height: Int(cell.frame.height * 2), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: cell.frame.height * 2)
            ctx.scaleBy(x: 2, y: -2)
            layer.render(in: ctx)
            let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
            try png.write(to: URL(fileURLWithPath: out))
        }
        guard let window = view.window, let hover = doc.layer?.sublayers?.first(where: { $0.name == "VideoGrid.hover" })
        else { throw ClientError("网格高亮层未挂载") }
        let cover = layers[0].frame.offsetBy(dx: cell.frame.minX, dy: cell.frame.minY)
        let center = NSPoint(x: cover.midX, y: cover.midY)
        let pointer = doc.convert(center, to: nil)
        func move(to point: NSPoint) {
            doc.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!)
        }
        move(to: pointer)
        try check(!hover.isHidden && hover.frame.contains(cover) && hover.frame.maxY < cell.frame.maxY && !library.selecting,
                  "首张卡片未高亮或误触选择")
        let title = NSPoint(x: cell.frame.midX, y: cover.maxY + 16)
        move(to: doc.convert(title, to: nil))
        try check(hover.isHidden && doc.hitTest(view.contentView.convert(doc.convert(title, to: nil), from: nil)) === cell,
                  "标题仍高亮或失去点击范围")
        move(to: doc.convert(NSPoint(x: cell.frame.maxX + 5, y: center.y), to: nil))
        try check(hover.isHidden, "卡片间隙仍有高亮")
        move(to: pointer)
        let gap = cell.frame.maxY - center.y + 8
        view.contentView.scroll(to: NSPoint(x: 0, y: view.contentView.bounds.minY + gap))
        view.reflectScrolledClipView(view.contentView)
        try check(hover.isHidden, "小幅滚入行间距后高亮没有清除")
        view.contentView.scroll(to: NSPoint(x: 0, y: -view.contentInsets.top))
        view.reflectScrolledClipView(view.contentView)
        try check(!hover.isHidden && hover.frame.contains(cover) && hover.frame.maxY < cell.frame.maxY, "滚回首行未恢复高亮")
        library.selecting = true
        cell.performClick(nil)
        try check(library.selection.contains(card.id), "点击未选择视频")
        cell.performClick(nil)
        try check(!library.selection.contains(card.id), "二次点击未取消选择")
        library.selecting = false
        let pos = NSPoint(x: 0, y: 30 * (cover.height + 86))
        view.contentView.scroll(to: pos)
        view.reflectScrolledClipView(view.contentView)
        try await Task.sleep(for: .milliseconds(160))
        guard let target = doc.hitTest(view.contentView.convert(pointer, from: nil)) as? NSButton else {
            throw ClientError("复用后光标不在卡片上")
        }
        try check(!hover.isHidden && hover.frame.contains(doc.convert(pointer, from: nil)) && hover.frame.maxY < target.frame.maxY, "滚动复用后高亮错位")
        doc.mouseExited(with: NSEvent.enterExitEvent(with: .mouseExited, location: pointer, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 2, trackingNumber: 0, userData: nil)!)
        try check(hover.isHidden, "指针离开仍有高亮")
        print("PASS grid hover enter, gap, stationary scroll, reuse and exit")
        let top = library.scrollTarget
        try check(top != nil && top != card.id, "未记录滚动位置")
        let previousY = view.contentView.bounds.minY
        let previousHeight = doc.frame.height
        library.items += (0..<12).map { Video(id: "BV" + String(format: "%010d", 1001 + $0), title: "追加") }
        try await Task.sleep(for: .milliseconds(160))
        try check(doc.frame.height > previousHeight, "追加视频未扩展滚动范围")
        try check(abs(view.contentView.bounds.minY - previousY) < 1, "分页改变滚动位置")
        try check(doc.subviews.filter { $0 is NSButton }.count < 80, "复用失效")
        view.contentView.scroll(to: .zero)
        view.reflectScrolledClipView(view.contentView)
        try await Task.sleep(for: .milliseconds(350))
        try check(library.scrollTarget == card.id, "未回到首卡")
        print("PASS mixed aspect, text, cover, multiselect, recycling, pagination, scroll anchor")
        if let grid = view as? VideoScrollView, CommandLine.arguments.contains("--grid-input") {
            try await inputs(grid, library, window)
        }
    }
}

private final class GridGesture: NSEvent {
    let position: CGPoint
    let phaseValue: NSEvent.Phase
    let delta: CGFloat
    let scale: CGFloat
    init(_ point: CGPoint, phase: NSEvent.Phase, dx: CGFloat = 0, magnification: CGFloat = 0) {
        position = point
        phaseValue = phase
        delta = dx
        scale = magnification
        super.init()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var locationInWindow: NSPoint { position }
    override var type: NSEvent.EventType { scale == 0 ? .scrollWheel : .magnify }
    override var phase: NSEvent.Phase { phaseValue }
    override var momentumPhase: NSEvent.Phase { [] }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var scrollingDeltaX: CGFloat { delta }
    override var scrollingDeltaY: CGFloat { 0 }
    override var magnification: CGFloat { scale }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
}

extension GridCheck {
    @MainActor private static func inputs(_ grid: VideoScrollView, _ library: Library, _ window: NSWindow) async throws {
        func check(_ test: Bool, _ message: String) throws {
            guard test else { throw ClientError(message) }
        }
        func press(_ code: UInt16) -> Bool {
            grid.handleGridKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
        }
        guard let doc = grid.documentView else { throw ClientError("测试网格未挂载") }
        let point = doc.convert(CGPoint(x: 72, y: 80), to: nil)
        let saved = library.columns
        defer { library.columns = saved }
        grid.resizeCards(by: 0)
        for (value, size) in [(0.25, 2), (-0.25, 0), (-0.23, 1), (0.24, 0)] {
            grid.magnify(with: GridGesture(point, phase: .began, magnification: value))
            try check(library.columns == size, "捏合方向或档位错误")
            try await Task.sleep(for: .milliseconds(100))
        }
        print("PASS compact, normal and wide card sizes via pinch")

        library.section = .saved
        library.items = (0..<48).map { Video(id: "live:\($0)", title: "测试直播 \($0)") }
        try await Task.sleep(for: .milliseconds(180))
        for _ in 0..<24 { _ = press(123) }
        try check(press(124) && press(125), "方向键无法移动")
        let preview = { grid.subviews.contains { $0 is NSHostingView<GridQuickLook> } }
        try check(press(49) && preview() && library.presentation.spaces.isEmpty, "空格预览打开了播放会话")
        try await Task.sleep(for: .milliseconds(100))
        try check(press(53) && !preview() && !press(53), "Esc 没有优先关闭预览或拦截了第二次返回")
        try check(press(49) && press(49) && !preview(), "第二次空格没有关闭预览")
        let columns = VideoGridLayout(width: grid.contentView.bounds.width, minimum: 231, videos: library.items).columns
        guard press(36), let space = library.presentation.spaces.first, case .playback(let opened, _) = space.route else {
            throw ClientError("Return 没有打开视频")
        }
        try check(opened.id == library.items[columns + 1].id, "方向键定位或打开位置错误")
        library.presentation.close(space.id)
        print("PASS grid navigation, Return route, independent quick preview, Esc and Space")

        func swipe(_ dx: CGFloat = -70) {
            grid.scrollWheel(with: GridGesture(point, phase: .began, dx: dx))
            grid.scrollWheel(with: GridGesture(point, phase: .ended))
        }
        func actions() -> NSHostingView<GridActions>? {
            doc.subviews.flatMap(\.subviews).compactMap { $0 as? NSHostingView<GridActions> }.first
        }
        swipe(-10)
        try check(actions() == nil, "短滑误展开")
        for section in [SectionID.saved, .later, .favorites] {
            library.section = section
            swipe()
            try check(actions() != nil, "缺少卡片左滑操作")
            swipe(62)
            try check(actions() == nil, "右滑未收回卡片操作")
        }
        library.section = .saved
        swipe()
        guard let action = actions() else { throw ClientError("左滑移除操作缺失") }
        let remove = action.convert(CGPoint(x: action.bounds.width * 0.75, y: action.bounds.midY), to: nil)
        let hit = doc.hitTest(grid.contentView.convert(remove, from: nil))
        try check(hit === action || hit?.isDescendant(of: action) == true, "操作面板被视频卡片遮挡")
        action.rootView.remove()
        try check(library.pendingRemoval == [library.items[0].id] && library.items.count == 48,
                  "左滑移除跳过确认或选错条目")
        library.pendingRemoval = []
        print("PASS saved/later/favorites horizontal swipe, undo and confirmation without removal")

        if CommandLine.arguments.contains("--public-preview") {
            let filmstrip = GridFilmstrip()
            let request = Task { await filmstrip.load(Video(id: "BV1YRxn6jE6e", title: "预览验证"), api: BiliService()) }
            defer { request.cancel() }
            let deadline = Date().addingTimeInterval(18)
            while filmstrip.image == nil && Date() < deadline && filmstrip.status.hasPrefix("正在") {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let first = filmstrip.image else { throw ClientError(filmstrip.status) }
            let before = filmstrip.status
            try await Task.sleep(for: .milliseconds(900))
            try check(filmstrip.status != before, "预览帧未轮换")
            print("PASS public preview", first.width, first.height, before, filmstrip.status)
        }
    }
}

// Short pages force the first pagination merge while scrolling. Cover bytes
// use the same local fixture as the long-scroll test, with fresh URLs per reload.
private final class RefreshFeed: URLProtocol {
    static let lock = NSLock()
    static var generation = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.path == "/x/web-interface/popular",
            let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "pn" })?.value.flatMap(Int.init)
        else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let base = Self.lock.withLock {
            if page == 1 { Self.generation += 1 }
            return Self.generation * 1000 + page * 100
        }
        let rows: [Object] = (0..<22).map { i in
            ["bvid": String(format: "BV%010d", base + i), "title": "测试视频 \(i) · 推荐列表刷新与首段滚动表现",
             "duration": 921, "pic": "https://fixture.invalid/refresh\(base+i).jpg", "author": "测试频道", "play": 8164]
        }
        let data = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": ["list": rows, "no_more": page >= 4]])
        Thread.sleep(forTimeInterval: 0.090)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension GridCheck {
    @MainActor static func refresh() async throws {
        _ = ScrollFixture.bytes
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RefreshFeed.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let library = Library(api: BiliService(session: session))
        library.section = .hot
        library.reload()
        let window = NSWindow(contentRect: CGRect(x: 40, y: 70, width: 1060, height: 740),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: Feed(library: library).frame(width: 1060, height: 740))
        host.sizingOptions = []
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(600))
        for pass in 1...3 {
            let start = CACurrentMediaTime()
            library.reload()
            while library.loading && CACurrentMediaTime() - start < 3 {
                try await Task.sleep(for: .milliseconds(5))
            }
            let ready = CACurrentMediaTime()
            try await Task.sleep(for: .milliseconds(125))
            guard library.items.count == 22, let view = ScrollCheck.find(host).first(where: { $0 is VideoScrollView }),
                  let doc = view.documentView else { throw ClientError(library.error ?? "刷新后未显示短页") }
            func cells() -> Int { doc.subviews.filter { $0 is NSButton }.count }
            print("refresh", pass, "data_ms", Int((ready-start)*1000), "mount+settle")
            ScrollTrace.report(ready, CACurrentMediaTime(), [])
            for gesture in 1...2 {
                let before = cells()
                let meter = ScrollMeter(view)
                meter.duration = 0.52
                await meter.run()
                print("gesture", gesture, meter.summary, "new_cells", cells()-before, "items", library.items.count)
                guard meter.extent > 1200 && library.items.count >= 44 else {
                    throw ClientError("未跨过首个分页边界")
                }
                try await Task.sleep(for: .milliseconds(150))
                let visible = doc.subviews.compactMap { $0 as? NSButton }.filter {
                    !$0.isHidden && $0.frame.intersects(view.contentView.bounds)
                }
                let covers = visible.filter { $0.layer?.sublayers?.first?.contents != nil }
                let unique = Set(library.items.map(\.id))
                print("settled visible", visible.count, "covers", covers.count, "unique", unique.count)
                guard !visible.isEmpty, covers.count == visible.count, unique.count == library.items.count else {
                    throw ClientError("滚动后有空白封面或重复视频")
                }
            }
        }
    }
}
