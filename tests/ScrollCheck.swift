import AppKit
import Combine
import QuartzCore
import SwiftUI

// The display-link target is a pacing signal. Compare it with wall time and
// a separate heartbeat so scheduling gaps are not attributed to ImageIO.
enum ScrollTrace {
    private static let names = ["network", "decode", "publish", "column", "measure", "bind", "row",
                                "scroll", "layout", "heartbeat", "main", "createPost"]
    private static let lock = NSLock()
    private static var events = [(Double, String, Double)]()
    static func event(_ name: String, _ start: Double = 0) {
        let now = CACurrentMediaTime()
        lock.withLock { events.append((now, name, start == 0 ? 0 : (now - start) * 1000)) }
    }
    static func report(_ start: Double, _ end: Double, _ frames: [(Double, Double, Double, Double)]) {
        let data = lock.withLock { events.filter { $0.0 >= start && $0.0 < end } }
        for name in names {
            let rows = data.filter { $0.1 == name }.map { $0.2 }.sorted()
            guard !rows.isEmpty else { continue }
            print(
                name, "count", rows.count, "p95", String(format: "%.2f", rows[Int(Double(rows.count - 1) * 0.95)]),
                "max", String(format: "%.2f", rows.last!))
        }
        for frame in frames.sorted(by: { $0.1 > $1.1 }).prefix(3) {
            let items = data.filter { $0.0 >= frame.0 - frame.1 / 1000 && $0.0 < frame.0 }
            var parts = [String]()
            for name in names {
                let matches = items.filter { $0.1 == name }
                if let max = matches.map({ $0.2 }).max() {
                    parts.append(name + "=" + String(matches.count) + "/" + String(format: "%.2f", max))
                }
            }
            print(
                String(
                    format: "at %.3f s gap %.2f ms vs display %.2f ms y %.0f", frame.0 - start, frame.1, frame.2,
                    frame.3), parts.joined(separator: " "))
        }
    }
}

// A synthetic catalog keeps account data, network conditions and CDN cache out of this comparison.
final class ScrollFixture: URLProtocol {
    static let lock = NSLock()
    static var hits = 0
    static let bytes: Data = {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 360, bitsPerSample: 8, samplesPerPixel: 3,
            hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        var n = 0
        for index in 0..<(bitmap.bytesPerRow * 360) {
            n = (n &* 1_664_525 &+ 1_013_904_223)
            bitmap.bitmapData![index] = UInt8(truncatingIfNeeded: n >> 24)
        }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.75])!
    }()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private let state = NSLock()
    private var stopped = false
    override func startLoading() {
        if CommandLine.arguments.contains("--delay") {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.085) { [weak self] in
                guard let self, !self.state.withLock({ self.stopped }) else { return }
                self.respond()
            }
        } else {
            respond()
        }
    }
    func respond() {
        Self.lock.withLock { Self.hits += 1 }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/jpeg"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { state.withLock { stopped = true } }
}

private final class ScrollWindow: NSWindow {
    override func layoutIfNeeded() {
        let start = CACurrentMediaTime()
        super.layoutIfNeeded()
        ScrollTrace.event("layout", start)
    }
}

@MainActor final class ScrollMeter: NSObject {
    let scroll: NSScrollView
    var last: Double = 0
    var began: Double = 0
    var values = [Double]()
    var frames = [(Double, Double, Double, Double)]()
    var displayTime: Double = 0
    private var lastCPU: UInt64 = 0
    var done: CheckedContinuation<Void, Never>?
    var extent: CGFloat = 0
    init(_ scroll: NSScrollView) { self.scroll = scroll }
    var duration = 5.0
    var speed = 5600.0
    var wheelPoint: CGPoint?
    private var requestedY = 0
    func run() async {
        let link = scroll.displayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        let beat = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        var tick = CACurrentMediaTime()
        beat.setEventHandler {
            let now = CACurrentMediaTime()
            ScrollTrace.event("heartbeat", tick)
            tick = now
            DispatchQueue.main.async { ScrollTrace.event("main", now) }
        }
        beat.schedule(deadline: .now(), repeating: .milliseconds(5))
        beat.resume()
        let stalls = ScrollStalls()
        stalls.start()
        link.add(to: .main, forMode: .common)
        await withCheckedContinuation { done = $0 }
        link.invalidate()
        beat.cancel()
        stalls.report(frames)
        let moves = zip(frames, frames.dropFirst()).filter { abs($0.0.3 - $0.1.3) >= 0.5 }.count
        print(String(format: "motion %.2f Hz gapsOver12.5ms %d vsyncGapsOver12.5ms %d",
                     Double(moves) / (last - began), values.filter { $0 > 12.5 }.count,
                     frames.filter { $0.2 > 12.5 }.count))
        ScrollTrace.report(began, last, frames)
    }
    @objc func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if last > 0, now - last > 0.025 {
            print(String(format: "gap at %.3f wall %.2f ms main CPU %.2f ms", now - began,
                         (now - last) * 1000, Double(cpu - lastCPU) / 1e6))
        }
        lastCPU = cpu
        if last == 0 {
            began = now
        } else {
            values.append((now - last) * 1000)
            frames.append(
                (now, (now - last) * 1000, (link.timestamp - displayTime) * 1000, scroll.contentView.bounds.minY))
        }
        displayTime = link.timestamp
        last = now
        let t = now - began
        let y = max(0, min(t, duration - t) * speed)
        if let point = wheelPoint, let window = scroll.window {
            let next = Int(y.rounded())
            if next != requestedY {
                NSApp.sendEvent(FixtureWheel(window, at: point, dx: 0, dy: Int32(requestedY - next)))
                requestedY = next
            }
        } else {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        ScrollTrace.event("scroll", now)
        extent = max(extent, scroll.contentView.bounds.minY)
        if t >= duration, let end = done {
            done = nil
            end.resume()
        }
    }
    var summary: String {
        let sorted = values.sorted()
        func pct(_ f: Double) -> String { String(format: "%.1f", sorted[Int(f * Double(sorted.count - 1))]) }
        return
            "rate \(String(format:"%.2f",Double(values.count)/(last-began))) ticks \(values.count) p50 \(pct(0.5)) p95 \(pct(0.95)) p99 \(pct(0.99)) max \(pct(1)) ms >16.7 \(values.filter{$0>16.7}.count) >25 \(values.filter{$0>25}.count) >50 \(values.filter{$0>50}.count) distance \(Int(extent))"
    }
}
enum ScrollRowMode: String, CaseIterable {
    case original, text, albums
    func includes(_ post: Post) -> Bool {
        switch self {
        case .original: return false
        case .text: return post.segment.pictures.isEmpty
        case .albums: return true
        }
    }
}

@main struct ScrollCheck {
    @MainActor static func find(_ view: NSView) -> [NSScrollView] {
        var result = [NSScrollView]()
        if let sc = view as? NSScrollView { result.append(sc) }
        for sub in view.subviews { result += find(sub) }
        return result
    }
    @MainActor static func main() {
        setbuf(stdout, nil)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        // Deliver WindowServer visibility events as the shipping app does.
        Task { @MainActor in
            do {
                try await check()
                exit(0)
            } catch {
                print("FAIL", error.localizedDescription)
                exit(1)
            }
        }
        NSApp.run()
    }

    @MainActor static func check() async throws {
        if CommandLine.arguments.contains("--refresh") {
            try await GridCheck.refresh()
            return
        }
        if CommandLine.arguments.contains("--switch-feed") {
            try await FeedSwitchCheck.run()
            return
        }
        let comments = CommandLine.arguments.contains("--comments")
        let useSite = CommandLine.arguments.contains("--hot")
        let timeline = CommandLine.arguments.contains("--timeline")
        let playing = CommandLine.arguments.contains("--4k-online") || CommandLine.arguments.contains("--4k")
        if playing { ScrollPlayback.configure() }
        let library = Library()
        let posts = PostModel()
        let live = CommandLine.arguments.contains("--live-data")
        if live && timeline {
            try await ScrollPlayback.prepareFeed(library, posts: posts)
        } else if comments && live {
            guard playing else { throw ClientError("使用真实评论需要开启在线播放") }
        } else if comments {
            let mixed = CommandLine.arguments.contains("--mixed-comments")
            if mixed { _ = ScrollFixture.bytes }
            loadScrollComments(library.player, mixed: mixed)
        } else if timeline {
            _ = ScrollFixture.bytes
            library.section = .subscriptions
            library.account = Profile(name: "滚动测试", avatar: "", mid: 42)
            posts.items = (0..<100).compactMap { index in
                let author: Object = ["name": "测试作者 \(index)", "mid": 100 + index,
                                      "official_verify": ["type": index % 4 - 2], "vip": ["status": index % 2],
                                      "level": index % 7,
                                      "face": "https://fixture.invalid/avatar-\(index).jpg"]
                let pictures = (0..<(index % 10)).map { ["url": "https://fixture.invalid/\(index)-\($0).jpg"] }
                let opus: Object = ["pics": pictures, "summary": ["text": String(repeating: "图文 \(index)\n", count: 1 + index % 5)]]
                let video: Object = ["title": "视频 \(index)", "bvid": String(format: "BV%010d", index + 1),
                                    "cover": "https://fixture.invalid/clip-\(index).jpg", "duration_text": "03:42",
                                    "stat": ["play": "3.1万", "danmaku": "78"]]
                let content: Object = ["major": index.isMultiple(of: 3) ? ["archive": video] : ["opus": opus]]
                let modules: Object = ["module_author": author, "module_dynamic": content]
                let basic: Object = ["comment_type": 17, "comment_id_str": String(1001 + index)]
                return Post(["id_str": String(index + 1), "modules": modules, "basic": basic])
            }
        } else if useSite {
            library.section = .hot
            var ids = Set<String>()
            for page in 1...6 {
                let batch = try await BiliService.shared.feed(
                    .hot, query: "", page: page, cursor: nil, folder: nil, order: "totalrank")
                library.items += batch.videos.filter { ids.insert($0.id).inserted }
                if batch.next == nil { break }
            }
            print("public hot videos", library.items.count)
        } else {
            _ = ScrollFixture.bytes
            library.section = .home
            library.items = (0..<600).map { i in
                var v = Video(
                    id: "BV" + String(format: "%010d", i), title: "\(i) · 画面与文字混排的测试视频标题 4K60 桌面客户端滚动演示",
                    cover: CommandLine.arguments.contains("--blank") ? "" : "https://fixture.invalid/\(i%180).jpg",
                    author: "测试频道 \(i%17)", views: 30000 + i,
                    duration: 1542)
                if i % 3 == 0 { v.resume = 128 }
                return v
            }
        }
        let movie = playing ? try await ScrollPlayback(library: library, secondWindow: !comments) : nil
        defer { movie?.close() }
        var changes = 0
        let listener = library.objectWillChange.sink { changes += 1 }
        defer { listener.cancel() }
        let frame = NSRect(x: 100, y: 90, width: 1060, height: 740)
        let window = ScrollWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "PiliPlus · 滚动性能检查"
        defer { window.orderOut(nil) }
        let start = CACurrentMediaTime()
        let page: AnyView
        if comments {
            page = AnyView(WatchView(library: library, player: library.player).pointerControls())
        } else if timeline {
            page = AnyView(DynamicView(library: library, mid: nil, following: posts).pointerControls())
        } else {
            page = AnyView(Feed(library: library))
        }
        let host = NSHostingView(rootView: page.frame(width: frame.width, height: frame.height))
        host.sizingOptions = []
        if playing && comments { library.player.window = window }
        window.contentView = host
        window.setContentSize(frame.size)
        if timeline && playing {
            window.setFrameOrigin(NSPoint(x: NSScreen.main!.visibleFrame.minX, y: frame.minY))
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        let layout = CACurrentMediaTime() - start
        try await Task.sleep(for: .milliseconds(650))
        try await movie?.waitUntilReady()
        print("screen maximum Hz", window.screen?.maximumFramesPerSecond ?? 0,
              "visible", window.occlusionState.contains(.visible))
        guard window.occlusionState.contains(.visible) else { throw ClientError("滚动窗口被遮挡") }
        for sc in find(host) {
            print("scroll", type(of: sc), sc.frame, sc.documentView?.frame as Any, sc.contentView.bounds)
        }
        guard
            let view = find(host).max(by: {
                ($0.documentView?.bounds.height ?? 0) < ($1.documentView?.bounds.height ?? 0)
            })
        else { throw ClientError("未找到列表的滚动视图") }
        print(
            "mount ms", Int(layout * 1000), "rows", comments ? library.player.comments.count : timeline ? posts.items.count : library.items.count, "document height",
            view.documentView?.bounds.height ?? 0, "requests", ScrollFixture.hits)
        guard let height = view.documentView?.bounds.height, height > 14000 else {
            print("invalid document height")
            exit(1)
        }
        if CommandLine.arguments.contains("--validate-grid") {
            try await GridCheck.run(view, library: library)
            return
        }
        if CommandLine.arguments.contains("--stationary"), let movie {
            for pass in 1...(CommandLine.arguments.contains("--long") ? 8 : 4) {
                movie.beginPass()
                try await Task.sleep(for: .milliseconds(2500))
                try movie.endPass()
                print("stationary", pass)
            }
            return
        }
        // A single in-memory feed for the entire forward/reverse comparison.
        // Recreate the host content each pass, keeping playback and image caches warm.
        let compare = timeline && CommandLine.arguments.contains("--compare-rows")
        var order = ScrollRowMode.allCases
        if CommandLine.arguments.contains("--reverse") { order.reverse() }
        order += order.reversed()
        let count = compare ? order.count : (CommandLine.arguments.contains("--long") ? 8 : 2)
        let snapshot = posts.items
        for pass in 1...count {
            var target = view
            if compare {
                let fixed = PostModel()
                fixed.items = snapshot
                fixed.more = false
                var feed = DynamicView(library: library, mid: nil, following: fixed)
                let mode = order[pass - 1]
                feed.rowMode = mode
                let selected = snapshot.filter {
                    mode.includes($0) && TimelineCard.supports($0, owner: library.account?.mid, disputes: false)
                }
                host.rootView = AnyView(feed.pointerControls().id(pass)).frame(width: frame.width, height: frame.height)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(260))
                guard let list = find(host).max(by: {
                    ($0.documentView?.bounds.height ?? 0) < ($1.documentView?.bounds.height ?? 0)
                }), let height = list.documentView?.bounds.height, height > 15000,
                    list.contentView.bounds.minY <= 1
                else { throw ClientError("对照列表未从顶部加载完整样本") }
                target = list
                print("row mode", mode.rawValue, "native", selected.count, "height", height)
            }
            changes = 0
            let m = ScrollMeter(target)
            if (comments && !CommandLine.arguments.contains("--regular")) || CommandLine.arguments.contains("--fast") {
                m.speed = 11520
                m.duration = 2.5
            }
            if CommandLine.arguments.contains("--wheel") {
                m.wheelPoint = NSPoint(x: comments ? 866 : 510, y: 420)
            }
            movie?.beginPass()
            await m.run()
            try movie?.endPass()
            try await Task.sleep(for: .milliseconds(400))
            let hits = ScrollFixture.lock.withLock { ScrollFixture.hits }
            print(
                "pass", pass, m.summary, "global changes", changes,
                useSite ? "public covers" : "total requests \(hits)")
            guard window.occlusionState.contains(.visible), m.extent > 13000, comments || live || useSite || CommandLine.arguments.contains("--blank") || hits > 50 else {
                print("测试滚动不足或未加载封面")
                exit(1)
            }
        }
    }
}
