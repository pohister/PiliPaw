import AppKit
import QuartzCore

/// Local-only HTTP fixture. A small second page exercises the risk that
/// growing the document while the gesture is live triggers another request.
private final class PredictiveFixture: URLProtocol {
    private static let lock = NSLock()
    private static var calls: [(Int, CFTimeInterval)] = []
    private static var firstSize = 40
    private static var nextSize = 8
    static var requests: [(Int, CFTimeInterval)] { lock.withLock { calls } }
    static func reset(firstSize: Int = 40, nextSize: Int = 8) {
        lock.withLock {
            calls.removeAll()
            self.firstSize = firstSize
            self.nextSize = nextSize
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.path == "/x/web-interface/popular",
            let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "pn" })?.value.flatMap(Int.init)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let size = Self.lock.withLock {
            Self.calls.append((page, CACurrentMediaTime()))
            return page == 1 ? Self.firstSize : Self.nextSize
        }
        let rows = (0..<size).map { row in
            ["bvid": String(format: "BV%010d", page * 100 + row), "title": "page \(page) row \(row)"]
        }
        let body = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": ["list": rows, "no_more": page >= 4]])
        Thread.sleep(forTimeInterval: 0.180)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension PagingCheck {
    static func continuous() async throws {
        let live = try await crossPages(live: true, size: 40)
        let wheel = try await crossPages(live: false, size: 40)
        let short = try await crossPages(live: true, size: 22)
        try check(live && wheel && short, "快速连续滚动未逐页提前请求、重复加载或位置偏移")
    }

    private static func crossPages(live: Bool, size: Int) async throws -> Bool {
        PredictiveFixture.reset(firstSize: size, nextSize: size)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PredictiveFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let library = Library(api: BiliService(session: session))
        library.select(.hot)
        let window = host(Feed(library: library))
        defer { window.orderOut(nil) }
        let deadline = CACurrentMediaTime() + 3
        while library.loading && CACurrentMediaTime() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(180))
        guard let scroll = find(window.contentView!), let document = scroll.documentView, library.items.count == size
        else { throw ClientError(library.error ?? "连续滚动网格未就绪") }
        let mode = live ? "continuous_live_\(size)" : "wheel_80ms"
        let lastPage = live ? 4 : 3
        var target: CGFloat = 0
        var maxShift: CGFloat = 0
        var predicted = true
        func ms(_ interval: Double) -> String { String(format: "%.1f", 1000 * interval) }
        if live { NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll) }
        for page in 2...lastPage {
            // Move through actual rows at a fixed rate, never jumping to a newly extended bottom.
            let oldHeight = document.frame.height
            let edge = oldHeight - scroll.contentView.bounds.height
            let origin = target
            let start = CACurrentMediaTime()
            var ready: CFTimeInterval?
            func sample() {
                maxShift = max(maxShift, abs(scroll.contentView.bounds.minY - target))
                if ready == nil && document.frame.height > oldHeight && library.items.count >= page * size {
                    ready = CACurrentMediaTime()
                }
            }
            repeat {
                try await Task.sleep(for: .milliseconds(8))
                sample()
                target = min(edge, origin + (CACurrentMediaTime() - start) * 4800)
                scroll.contentView.scroll(to: CGPoint(x: 0, y: target))
                scroll.reflectScrolledClipView(scroll.contentView)
            } while target < edge
            let hit = CACurrentMediaTime()
            sample()
            while ready == nil && CACurrentMediaTime() - hit < 1 {
                try await Task.sleep(for: .milliseconds(4))
                sample()
            }
            let request = PredictiveFixture.requests.first { $0.0 == page }
            print(mode, "page", page, "speed_pt_s 4800 delay_ms 180", "edge_pt", edge,
                "request_lead_ms", request.map { ms(hit - $0.1) } ?? "missing",
                "ready_lead_ms", ready.map { ms(hit - $0) } ?? "missing",
                "wait_at_edge_ms", ready.map { ms(max(0, $0 - hit)) } ?? ">=1000",
                "max_shift_pt", maxShift)
            guard ready != nil else { predicted = false; break }
            if (request?.1 ?? hit) >= hit { predicted = false }
            if !live && page < lastPage { try await Task.sleep(for: .milliseconds(80)) }
        }
        if live { NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll) }
        try await Task.sleep(for: .milliseconds(450))
        maxShift = max(maxShift, abs(scroll.contentView.bounds.minY - target))
        let pages = PredictiveFixture.requests.map(\.0)
        print(mode, "requests", pages, "duplicates", pages.count - Set(pages).count,
            "rows", library.items.count, "max_shift_pt", maxShift)
        return predicted && maxShift < 1 && pages == Array(1...lastPage) && library.items.count == lastPage * size
    }

    static func predictive() async throws {
        try await measurePage(flick: false)
        try await measurePage(flick: true)
        try await checkForecast()
        try await shrinkingComments()
    }

    // Replay the geometry correction seen while reading the third page of
    // variable-height replies. Keep the finger down throughout.
    private static func shrinkingComments() async throws {
        let gate = PageTrigger()
        var loaded = 0, prepared = 0
        func move(_ y: CGFloat, limit: CGFloat) {
            gate.update(PageViewport(y: y, content: limit + 690, height: 690), ready: true,
                        prepare: { prepared += 1; return PageWarmup() }) { loaded += 1 }
        }
        gate.phase(true, ready: true) { loaded += 1 }
        for y: CGFloat in [15400, 15500, 15582] { move(y, limit: 17174) }
        try check(prepared == 1 && loaded == 0, "估高变化前未正确预读")
        move(15582, limit: 15586)
        try await Task.sleep(for: .milliseconds(12))
        try check(loaded == 1, "评论高度估算下调后未接入已预读页")
        move(15586, limit: 15586)
        move(15586, limit: 20100)
        move(20100, limit: 20100)
        try await Task.sleep(for: .milliseconds(12))
        try check(loaded == 1 && prepared == 1, "停驻或直跳新底部引起重复续页")
        // The last visible row slid above the current offset before AppKit
        // clamped it. Replay all geometry callbacks before yielding to load.
        gate.reset()
        gate.phase(true, ready: true) { loaded += 1 }
        for y: CGFloat in [15515, 15564, 15607] { move(y, limit: 16283) }
        for y: CGFloat in [15607, 15585.75, 15586] { move(y, limit: 15586) }
        try await Task.sleep(for: .milliseconds(12))
        try check(loaded == 2 && prepared == 2, "列表底部上移越过当前偏移后未接入预读评论")
        move(15586, limit: 20500)
        move(20500, limit: 20500)
        try await Task.sleep(for: .milliseconds(12))
        try check(loaded == 2 && prepared == 2, "底部回弹后重复加载")
        print("PASS continuous comments, shrinking height estimate, one insertion, no jump cascade")
    }

    private static func checkForecast() async throws {
        var forecast = PageForecast()
        forecast.sample(20, height: 700, now: 1)
        forecast.sample(20, height: 700, now: 1.01)
        let fast = forecast.lead(height: 700, staged: true)
        forecast.observe(1.2)
        try check(fast > 1000 && forecast.lead(height: 700, staged: true) > fast, "慢请求未扩大提前量")
        forecast.sample(200, height: 700, now: 1.02)
        try check(forecast.speed > 6000 && forecast.lead(height: 700, staged: true) == 2800, "加速响应或四屏上限异常")
        try check(forecast.lead(height: 700, staged: false) == 1400, "直接续页超出两屏")
        forecast.sample(20, height: 700, now: 2)
        try check(forecast.speed == 0, "停顿后沿用旧速度")
        let buffer = PageBuffer<Int>()
        let trigger = PageTrigger()
        var loads = 0, reads = 0, discarded = 0
        func prepare() -> PageWarmup {
            buffer.prepare(key: 1) { ticket in
                reads += 1
                ticket.onDiscard = { discarded += 1 }
                return 10
            }
        }
        func move(_ y: CGFloat) {
            trigger.update(PageViewport(y: y, content: 1600, height: 600), ready: true,
                prepare: { prepare() }) { loads += 1 }
        }
        move(0)
        move(900)
        try await Task.sleep(for: .milliseconds(25))
        move(400)
        try await Task.sleep(for: .milliseconds(240))
        try check(loads == 0 && reads == 1 && discarded == 1, "反向后未撤销整页与封面预加载")
        let ticket = prepare()
        try check(ticket === prepare(), "重复创建预取任务")
        let claimed = try await buffer.value(key: 1) { -1 }
        try check(claimed == 10 && reads == 2 && ticket.elapsed != nil, "没有复用预取任务")
        _ = prepare()
        let other = try await buffer.value(key: 2) { 20 }
        try check(other == 20, "读取了其他页面的缓存")
        _ = buffer.prepare(key: 3) { _ in throw URLError(.timedOut) }
        do {
            _ = try await buffer.value(key: 3) { 30 }
            throw ClientError("预取错误未传递")
        } catch let error as URLError where error.code == .timedOut {}
        let retry = try await buffer.value(key: 3) { 30 }
        try check(retry == 30, "重试复用了失败的请求")
        print("PASS adaptive lead, cap, pause, reversal, cancellation, coalescing, identity, failure and retry")
    }

    static func measurePage(flick: Bool, online: Bool = false) async throws {
        PredictiveFixture.reset()
        let config = URLSessionConfiguration.ephemeral
        if !online { config.protocolClasses = [PredictiveFixture.self] }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let library = Library(api: BiliService(session: session))
        library.select(.hot)
        let window = host(Feed(library: library))
        defer { window.orderOut(nil) }
        let timeout = CACurrentMediaTime() + (online ? 10 : 3)
        while library.loading && CACurrentMediaTime() < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(180))
        guard let scroll = find(window.contentView!), let document = scroll.documentView else {
            throw ClientError("未显示测试网格")
        }
        let initialHeight = document.frame.height
        let bottom = initialHeight - scroll.contentView.bounds.height
        let count = library.items.count
        try check(bottom > 0 && count > 0 && library.next != nil, library.error ?? "首屏异常")
        if !online { try check(count == 40 && PredictiveFixture.requests.map(\.0) == [1], "首屏加载异常") }
        var available: CFTimeInterval?
        var target: CGFloat = 0
        var maxShift: CGFloat = 0
        func sample() {
            maxShift = max(maxShift, abs(scroll.contentView.bounds.minY - target))
            if available == nil && library.items.count > count && document.frame.height > initialHeight {
                available = CACurrentMediaTime()
            }
        }
        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let began = CACurrentMediaTime()
        // Follow the original page's coordinates, never chase the growing document.
        repeat {
            sample()
            target = flick ? bottom : min(bottom, (CACurrentMediaTime() - began) * 2000)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: target))
            scroll.reflectScrolledClipView(scroll.contentView)
            if target < bottom { try await Task.sleep(for: .milliseconds(8)) }
        } while target < bottom
        let hit = CACurrentMediaTime()
        sample()
        func covers() -> Int {
            let resolution = UserDefaults.standard.object(forKey: "coverResolution") as? Int ?? 1
            let width = resolution == 0 ? 320 : resolution == 2 ? 1280 : library.columns == 2 ? 800 : 640
            return library.items.dropFirst(count).prefix(8).filter {
                ImageStore.shared.cachedBitmap("\($0.cover)@\(width)") != nil
            }.count
        }
        let atEdge = online ? covers() : 0
        if flick {
            while CACurrentMediaTime() - hit < 0.280 {
                try await Task.sleep(for: .milliseconds(8))
                sample()
            }
            try check(library.items.count == 40 && document.frame.height == initialHeight, "甩到边界后仍按住时提前追加")
        }
        let released = CACurrentMediaTime()
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        while available == nil && CACurrentMediaTime() - released < (online ? 8 : 2) {
            try await Task.sleep(for: .milliseconds(4))
            sample()
        }
        try await Task.sleep(for: .milliseconds(450))
        sample()
        guard let available else { throw ClientError(library.error ?? "第二页未显示") }
        func ms(_ interval: Double) -> String { String(format: "%.1f", 1000 * interval) }
        if online {
            print("public hot", count, "to", library.items.count, "edge_pt", bottom, "ready_lead_ms", ms(hit - available),
                "wait_at_edge_ms", ms(max(0, available - hit)), "max_shift_pt", maxShift,
                "first_8_covers_at_edge", atEdge, "covers_after_450ms", covers())
            try check(library.items.count <= 2 * count && maxShift < 1, "热门页重复加载或位置偏移")
            return
        }
        let requests = PredictiveFixture.requests
        guard let second = requests.first(where: { $0.0 == 2 }) else { throw ClientError("没有请求第二页") }
        print(flick ? "flick" : "steady", "delay_ms 180", "requests", requests.map(\.0),
            "edge_pt", bottom, "approach_ms", ms(hit - began), "held_ms", ms(released - hit),
            "request_lead_ms", ms(hit - second.1), "ready_lead_ms", ms(hit - available),
            "wait_at_edge_ms", ms(max(0, available - hit)), "wait_after_release_ms", ms(max(0, available - released)),
            "max_shift_pt", maxShift)
        try check(requests.map(\.0) == [1, 2] && library.items.count == 48, "同一滚动段重复分页")
        try check(maxShift < 1, "续页时滚动位置偏移")
        try check(second.1 < (flick ? released : hit), "未提前发出请求")
    }
}


extension PagingCheck {
    // Read three consecutive pages in the actual signed-in views. SwiftUI can
    // revise height estimates during layout, so use the remaining distance
    // from the last frame before the data changes.
    static func fastScroll(_ name: String, in scroll: NSScrollView, count: () -> Int, error: () -> String?) async throws {
        guard let doc = scroll.documentView else { throw ClientError("没有内容视图") }
        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        defer { center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll) }
        for page in 2...4 {
            let before = count()
            var tick = CACurrentMediaTime()
            let deadline = tick + 6
            var reached: CFTimeInterval?
            var remaining: CGFloat = 0
            while count() == before && tick < deadline {
                if let issue = error() { throw ClientError(issue) }
                try await Task.sleep(for: .milliseconds(8))
                guard count() == before else { break }
                let now = CACurrentMediaTime()
                let rect = scroll.contentView.bounds
                let end = doc.frame.height - rect.height
                let y = min(end, rect.minY + (now - tick) * 4800)
                remaining = end - y
                if remaining < 1 && reached == nil { reached = now }
                scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                tick = now
            }
            let wait = reached.map { (CACurrentMediaTime() - $0) * 1000 } ?? 0
            print(name, "page", page, "speed_pt_s 4800", "rows", before, "to", count(),
                "previous_sample_remaining_pt", Int(remaining), "wait_for_data_ms", Int(wait))
            try check(count() > before, error() ?? "连续滚动未能续页 " + name)
        }
    }
}
