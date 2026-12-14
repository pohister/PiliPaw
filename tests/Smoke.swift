import AppKit
import Foundation
import WebKit

@main struct Checks {
    @MainActor static func main() async {
        do { try await run() } catch {
            print("FAILED", error.localizedDescription)
            exit(1)
        }
    }

    @MainActor static func run() async throws {
        _ = NSApplication.shared
        if CommandLine.arguments.contains("--signed-in") {
            try await signedIn()
            return
        }
        if CommandLine.arguments.contains("--live-directory") {
            try await liveDirectory(.shared)
            return
        }
        if CommandLine.arguments.contains("--feed-channels") {
            try await feedChannels(.shared)
            return
        }
        if CommandLine.arguments.contains("--film-filters") {
            for kind in [102] + SeasonCategory.all.map(\.id) {
                let model = IndexModel(kind: kind, api: .shared)
                await model.load(refresh: true)
                let name = SeasonCategory.all.first { $0.id == kind }?.section.rawValue ?? "影视综合"
                guard let filters = model.fields, !filters.fields.isEmpty,
                      !filters.orders.isEmpty, model.selection == filters.defaults(),
                      !model.videos.isEmpty && model.videos.allSatisfy({ $0.season && !$0.title.isEmpty })
                else { throw ClientError(name + " · " + (model.error ?? "未返回筛选项或影片")) }
                print("PASS", name, "filters", filters.fields.count, "orders", filters.orders.count, "videos", model.videos.count)
            }
            return
        }
        if CommandLine.arguments.count > 1 {
            try await play(CommandLine.arguments[1], audio: nil, duration: 8)
            return
        }
        let api = BiliService.shared
        let guest = try await api.account()
        guard guest == nil else { throw ClientError("测试需要独立的访客会话") }
        var errors = [String]()
        for (tab, query) in [
            (SectionID.home, ""), (.weekly, ""), (.hot, ""), (.ranking, ""), (.home, "SwiftUI"), (.live, ""),
            (.series, ""),
            (.film, ""), (.precious, ""), (.cartoon, ""), (.documentary, ""), (.tv, ""),
            (.variety, ""),
        ] {
            do {
                let page = try await api.feed(
                    tab, query: query, page: 1, cursor: nil, folder: nil, order: "totalrank")
                print(tab.rawValue, query, page.videos.count)
                guard let first = page.videos.first else { throw ClientError("空列表") }
                if first.live {
                    print("live", try await api.liveSource(first).label)
                    print("live chat", try await api.liveLines(String(first.id.dropFirst(5))).count)
                    let areas = try await api.liveAreas()
                    print("live areas", areas.count)
                    guard let parent = areas.first, let child = parent.children.first else {
                        throw ClientError("未返回直播分区")
                    }
                    let listings = try await api.liveChannel(page: 1, parent: parent.id, area: String(child.id))
                    print("live area rooms", listings.videos.count)
                    guard !listings.videos.isEmpty else { throw ClientError("直播分区无数据") }
                }
                if tab == .series || tab == .film {
                    let detail = try await api.seriesDetail(first)
                    print("episodes", detail.parts.count)
                    if tab == .series, let target = detail.parts.dropFirst().first, let id = target.episode {
                        guard let ref = Video.pgc("https://www.bilibili.com/bangumi/play/ep\(id)?from=test") else {
                            throw ClientError("番剧链接解析失败")
                        }
                        let resolved = try await api.seriesDetail(ref)
                        guard resolved.video.cid == target.id, resolved.video.id == first.id else {
                            throw ClientError("分集解析错误")
                        }
                        print("episode deep link OK")
                    }
                    if let part = detail.parts.first, let ep = part.episode {
                        print(
                            "episode qualities",
                            try await api.episodeSources(ep, cid: part.id, preferHEVC: false).map(\.label))
                    }
                }
            } catch {
                errors.append(tab.rawValue + query + " · " + error.localizedDescription)
                print("feed issue", tab.rawValue, query, error.localizedDescription)
            }
        }
        let trends = try await api.trending()
        print("trending", trends.count)
        guard !trends.isEmpty else { throw ClientError("热搜列表为空") }
        let bv = "BV1YRxn6jE6e"
        let detail = try await api.detail(bv)
        let cid = detail.parts[0].id
        if let mid = detail.video.mid {
            do {
                print("tags", try await api.tags(detail.aid).count)
                print("card", try await api.card(mid).object("card").int("mid") == mid)
                print("space", try await api.space(mid, search: "", page: 1).count)
            } catch { print("member error", error.localizedDescription) }
        }
        do {
            try await api.submit(.like(detail.aid, true), user: 0)
            throw ClientError("访客写入保护失败")
        } catch let error as ClientError where error.message.contains("登录已失效") {
            print("guest write blocked locally")
        }
        let sources = try await api.sources(bv, cid: cid, preferHEVC: false)
        print("sources", sources.map(\.label))
        do { print("related", try await api.related(bv).count) } catch {
            print("related error", error.localizedDescription)
        }
        do { print("comments", try await api.comments(detail.aid, page: 1).count) } catch {
            print("comments error", error.localizedDescription)
        }
        do { print("danmaku", try await api.danmaku(cid).count) } catch {
            print("danmaku error", error.localizedDescription)
        }
        do { print("subtitles", try await api.subtitles(bv, cid: cid).count) } catch {
            print("subtitle error", error.localizedDescription)
        }
        try await play(sources[0].video, audio: sources[0].audio, duration: 4)
        if !errors.isEmpty { throw ClientError(errors.joined(separator: "，")) }
    }

    static func feedChannels(_ api: BiliService) async throws {
        let issues = try await api.weeklyIssues()
        guard let head = issues.first, head.matches(head.number), head.matches(head.subject),
              head.matches(String(head.id)) else { throw ClientError("周刊索引异常") }
        print("weekly index", issues.count, head.number, head.period)
        var errors = [String]()
        func check(_ label: String, _ section: SectionID, _ category: String, _ order: String = "totalrank",
                   ascending: Bool = false, season: Bool = false) async {
            do {
                let page = try await api.feed(section, query:"", page:1, cursor:nil, folder:nil, order:order,
                                              category:category, span:ascending ? "1" : "0")
                guard !page.videos.isEmpty, page.videos.allSatisfy({ !$0.title.isEmpty && $0.season == season })
                else { throw ClientError("列表为空或视频类型不匹配") }
                print("PASS", label, page.videos.count, page.videos[0].id)
            } catch {
                print("FAIL", label, error.localizedDescription)
                errors.append(label)
            }
        }
        for issue in issues.prefix(2) { await check(issue.number, .weekly, String(issue.id)) }
        let full = CommandLine.arguments.contains("--all-areas")
        for entry in FeedTab.rankings where full || ["0","1005","160","pgc:1","pgc:2"].contains(entry.id) {
            await check(entry.title + "榜", .ranking, entry.id, season:entry.id.hasPrefix("pgc:"))
        }
        for channel in SeasonCategory.all {
            let key = channel.orders.last!
            await check(channel.section.rawValue + " · " + channel.label(key), channel.section, "0", key, season:true)
        }
        await check("番剧升序", .series, "0", "2", ascending:true, season:true)
        guard errors.isEmpty else { throw ClientError("榜单或分区异常 · " + errors.joined(separator: "、")) }
    }

    static func liveDirectory(_ api: BiliService) async throws {
        let areas = try await api.liveAreas()
        guard !areas.isEmpty else { throw ClientError("直播分区目录为空") }
        let all = CommandLine.arguments.contains("--all-areas")
        var errors = [String]()
        func check(_ parent: String, _ child: String, _ name: String, next: Bool = false) async {
            do {
                func rooms(_ page: Int) async throws -> Page {
                    try await api.feed(.live, query: "", page: page, cursor: nil, folder: nil, order: "totalrank",
                                       category: parent, span: child)
                }
                let first = try await rooms(1)
                guard (!first.videos.isEmpty || child != "0"),
                      first.videos.allSatisfy({ $0.live && !$0.title.isEmpty }) else { throw ClientError("直播间数据无效") }
                print(name, "rooms", first.videos.count, "next", first.next ?? "-")
                if next, let index = first.next {
                    let second = try await rooms(2)
                    guard index == "2", !Set(second.videos.map(\.id)).subtracting(first.videos.map(\.id)).isEmpty else {
                        throw ClientError("直播翻页没有新内容")
                    }
                    print(name, "page 2", second.videos.count)
                }
            } catch {
                print("FAIL", name, error.localizedDescription)
                errors.append(name)
            }
        }
        await check("0", "0", "推荐", next: true)
        for area in areas.prefix(all ? areas.count : 1) {
            await check(area.id, "0", area.title, next: area.id == areas.first?.id)
            if let child = area.children.first {
                await check(area.id, String(child.id), area.title + "/" + child.title)
            }
        }
        guard errors.isEmpty else { throw ClientError("直播分类异常 · " + errors.joined(separator: "、")) }
        print("PASS live directory")
    }

    @MainActor static func signedIn() async throws {
        let identity = UserDefaults.standard.string(forKey: "identity") ?? "main"
        let web =
            UUID(uuidString: identity).map { WKWebsiteDataStore(forIdentifier: $0) } ?? WKWebsiteDataStore.default()
        let api = BiliService.shared
        await api.useWebSession(await web.httpCookieStore.allCookies())
        guard let profile = try await api.account() else { throw ClientError("此构建没有可用的原生登录状态") }
        print("native session active")
        if CommandLine.arguments.contains("--video-labels") {
            var authors = Set<Int>()
            for section in [SectionID.home, .hot, .weekly, .ranking, .live] {
                let page = try await api.feed(section, query: "", page: 1, cursor: nil, folder: nil, order: "totalrank")
                let cards = page.videos.filter(\.showsUploader)
                guard !cards.isEmpty else { throw ClientError(section.rawValue + " 未读取到作者") }
                print("PASS", section.rawValue, "authors", cards.count, "of", page.videos.count,
                      "reasons", cards.filter { $0.recommendationReason != nil }.count,
                      "follow status present", cards.filter { $0.followedCreator != nil }.count)
                authors.formUnion(cards.filter { $0.followedCreator == nil }.compactMap(\.mid))
            }
            let batch = Array(authors.sorted().prefix(50))
            guard !batch.isEmpty else { throw ClientError("没有可验证的缺失关注标记") }
            let found = try await api.followedCreators(batch)
            print("PASS read-only creator relations", batch.count, "followed", found.count)
            return
        }
        if CommandLine.arguments.contains("--dynamic-format") {
            try await SocialRead.dynamicFormat(api)
            return
        }
        if CommandLine.arguments.contains("--feed-channels") {
            try await feedChannels(api)
            return
        }
        if CommandLine.arguments.contains("--live-directory") {
            try await liveDirectory(api)
            return
        }
        if CommandLine.arguments.contains("--comic") {
            let volume = try await api.catalogComic(26009)
            let unlocked = volume.chapters.filter(\.available)
            print("comic index", volume.chapters.count, "unlocked", unlocked.count)
            guard let chapter = unlocked.last else { throw ClientError("未找到可公开读取的章节") }
            let address = ComicAddress(chapter.official(26009).absoluteString)
            guard address?.book == 26009, address?.chapter == chapter.id else { throw ClientError("章节链接无效") }
            print("PASS official chapter address")
            return
        }
        if CommandLine.arguments.contains("--covers") {
            let page = try await api.feed(.hot, query: "", page: 1, cursor: nil, folder: nil, order: "totalrank")
            let urls = page.videos.prefix(16).map(\.cover)
            guard !urls.isEmpty else { throw ClientError("未找到封面") }
            for pass in 1...2 {
                let begin = ProcessInfo.processInfo.systemUptime
                let loads = urls.map { url in Task { try await ImageStore.shared.load(url, width: 640) } }
                var ok = 0
                for load in loads {
                    do {
                        _ = try await load.value
                        ok += 1
                    } catch { print("cover error", CatalogRead.failure(error)) }
                }
                let elapsed = (ProcessInfo.processInfo.systemUptime - begin) * 1000
                print("covers", pass, ok, "/", urls.count, String(format: "%.1f", elapsed), "ms")
                if ok < urls.count { throw ClientError("部分图片加载失败") }
            }
            return
        }
        if CommandLine.arguments.contains("--pages") {
            let library = Library(api: api)
            library.account = profile
            var failures = 0
            for tab in SectionID.allCases + [.hot] {
                let begin = ProcessInfo.processInfo.systemUptime
                library.select(tab)
                let requested = library.loading
                while library.loading || (tab == .downloads && library.cache.indexing) {
                    if ProcessInfo.processInfo.systemUptime - begin > 45 { throw ClientError("页面超时") }
                    try await Task.sleep(for: .milliseconds(5))
                }
                let duration = (ProcessInfo.processInfo.systemUptime - begin) * 1000
                if library.error != nil { failures += 1 }
                print(
                    tab.rawValue, library.error == nil ? "OK" : "FAILED", requested ? "fetch" : "local",
                    String(format: "%.1f", duration), "ms")
                try await Task.sleep(for: .milliseconds(150))
            }
            if failures != 0 { throw ClientError("页面加载失败 \(failures) 项") }
            return
        }
        if CommandLine.arguments.contains("--cloud") {
            do { print("cloud-bullets OK", (try await api.cloudBullets()).count) } catch {
                print("cloud-bullets FAILED")
                throw ClientError("无法读取弹幕云屏蔽规则")
            }
            return
        }
        if CommandLine.arguments.contains("--services") {
            await CatalogRead.run(api, mid: profile.mid)
            await SocialRead.run(api, mid: profile.mid)
            return
        }
        for (item, path, host, params) in [
            ("weekly", "/x/web-interface/popular/series/list", "api.bilibili.com", [:]),
            ("privacy", "/x/space/setting/app", "api.bilibili.com", ["mid": String(profile.mid)]),

            ("groups", "/x/relation/tags", "api.bilibili.com", [:]),
            ("saved", "/x/v3/fav/folder/created/list-all", "api.bilibili.com", ["up_mid": String(profile.mid)]),
            (
                "subscriptions", "/x/v3/fav/folder/collected/list", "api.bilibili.com",
                ["up_mid": String(profile.mid), "ps": "20", "pn": "1", "platform": "web"]
            ),
        ] {
            do {
                let data = try await api.request(path, params, host: host)
                let valid =
                    item == "devices"
                    ? data.object("data")["devices"] is [Object]
                    : item == "privacy" ? !data.object("data").object("privacy").isEmpty : data["data"] != nil
                print(item, valid ? "OK" : "shape mismatch")
            } catch { print(item, "unavailable", (error as? ClientError)?.message.suffix(12) ?? "network") }
        }
        do {
            _ = try await api.devices()
            print("devices OK")
        } catch { print("devices failed", (error as? ClientError)?.message.suffix(10) ?? "connection") }
        let bv = "BV1YRxn6jE6e"
        let detail = try await api.detail(bv)
        let cid = detail.parts[0].id
        let sources = try await api.sources(bv, cid: cid, preferHEVC: false)
        guard var source = sources.first(where: { $0.id == 120 }) else { throw ClientError("账号没有返回 4K") }
        print("4K source", source.frameRate, source.codec, "routes", source.routes.count)
        if CommandLine.arguments.contains("--routes") {
            for (i, route) in source.routes.enumerated() {
                let sample = try await LineSample().run(route)
                print("line", i, "MB/s", sample)
            }
            return
        }
        if CommandLine.arguments.contains("--alternate") {
            let index = CommandLine.arguments.contains("--second") ? 2 : 1
            guard source.routes.indices.contains(index) else { throw ClientError("该片源只提供主线路") }
            source = source.usingRoute(source.routes[index])
            print("switched to alternate", index)
        }
        do { print("sprite", try await api.preview(bv, cid) != nil) } catch { print("sprite unavailable") }
        do { print("energy points", try await api.energy(bv, aid: detail.aid, cid: cid).count) } catch {
            print("energy unavailable")
        }
        var batch = BarrageSegments()
        try await batch.fill(
            SegmentWindow(at: 0, duration: Double(detail.parts[0].duration)), api: api, cid: cid, aid: detail.aid)
        let text = await batch.combined()
        print("actual overlay entries", text.count)
        try await play(source.video, audio: source.audio, duration: 36, entries: text)
    }

    @MainActor static func play(_ path: String, audio: String?, duration: Double, entries: [Bullet]? = nil)
        async throws
    {
        let activity = Playback.beginPlaybackActivity()
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let engine = VideoEngine()
        engine.diagnostics = true
        var state = [String: Any]()
        var failure: String?
        var started: Date?
        var changed: Date?
        var previousFrames = 0
        var stable: (time: Double, frames: Int, drops: Int)?
        var maxOffset = 0.0
        var maxRender = 0.0
        var maxEnqueue = 0.0
        var lastSecond = -1
        var bufferingSeconds = 0.0
        var lastHost: Double?
        var stalled = false
        let deadline = Date().addingTimeInterval(40 + duration)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 420), styleMask: [.titled], backing: .buffered,
            defer: false)
        let overlay = CommandLine.arguments.contains("--overlay") ? MotionProbe(entries) : nil
        if let overlay {
            let holder = NSView(frame: NSRect(x: 0, y: 0, width: 740, height: 420))
            window.contentView = holder
            engine.view.frame = holder.bounds
            holder.addSubview(engine.view)
            overlay.view.frame = holder.bounds
            holder.addSubview(overlay.view)
        } else {
            window.contentView = engine.view
        }
        window.title = "PiliPlus Native · 播放检查"
        window.orderFront(nil)
        engine.onUpdate = { incoming in
            if let error = incoming["shaderError"] as? String { failure = error }
            if let error = incoming["error"] as? String { failure = error }
            if let host = incoming["host"] as? Double {
                if let lastHost, stalled { bufferingSeconds += host - lastHost }
                let stopped = incoming["buffering"] as? Bool == true
                if stopped != stalled {
                    print(
                        "buffering", stopped, "at", incoming.text("time"), "cached seconds", incoming.text("cached"))
                }
                lastHost = host
                stalled = stopped
            }
            if stable != nil {
                let offset = abs(incoming["sync"] as? Double ?? 99)
                let render = incoming["renderMS"] as? Double ?? 0
                let enqueue = incoming["enqueueMS"] as? Double ?? 0
                maxOffset = max(maxOffset, offset)
                maxRender = max(maxRender, render)
                maxEnqueue = max(maxEnqueue, enqueue)
                if incoming.int("drops") > state.int("drops") || offset > 0.05 || render > 50 || enqueue > 50 {
                    print(
                        "at", incoming.text("time"), "AV ms", offset * 1000, "render ms", render,
                        "enqueue ms", enqueue, "drops", incoming.int("drops"), "pool skips", incoming.int("poolSkips")
                    )
                }
            }
            overlay?.apply(incoming)
            state = incoming
        }
        engine.openVideo(path, audio: audio, start: 0, rate: 1, volume: 0, paused: false)
        if CommandLine.arguments.contains("--shader") { engine.applyAnimeShader(1) }
        defer {
            engine.close()
            window.orderOut(nil)
        }
        while Date() < deadline {
            try await Task.sleep(nanoseconds: overlay == nil ? 100_000_000 : 10_000_000)
            if stable != nil && !stalled { overlay?.sample() }
            if let failure { throw ClientError(failure) }
            guard let pos = state["time"] as? Double, let frames = state["frames"] as? Int else { continue }
            if frames > 2 && pos > 0.1 && started == nil { started = Date() }
            if Int(pos) != lastSecond {
                print(
                    String(format: "t=%.3f", pos), "frames", frames, "speed", state.text("rate"), "avsync",
                    state.text("sync"), "drops", state.text("drops"), state.text("hw"), state.text("audio"),
                    state.text("width"), state.text("height"), "cached", state.text("cached"), "Bps",
                    state.text("readBPS"), "host", state.text("host"))
                lastSecond = Int(pos)
            }
            if let started, Date().timeIntervalSince(started) > 1, changed == nil {
                engine.setNumber(3, forOption: "speed")
                changed = Date()
                previousFrames = frames
            }
            if let changed, Date().timeIntervalSince(changed) >= 1, state["rate"] as? Double == 3 {
                if stable == nil { stable = (pos, frames, state.int("drops")) }
            }
            if let changed, Date().timeIntervalSince(changed) - bufferingSeconds >= duration && !stalled {
                guard let stable, let fps = state["fps"] as? Double, fps > 0, pos > stable.time else {
                    throw ClientError("未进入持续三倍速播放")
                }
                let submitted = frames - stable.frames
                let expected = (pos - stable.time) * fps
                print(
                    "decoder drops", state.int("decoderDrops"), "pool skips", state.int("poolSkips"),
                    "peak render ms including pacing", maxRender, "peak enqueue ms", maxEnqueue)
                print(
                    state.text("codec"), "fps", fps, "steady media seconds", pos - stable.time,
                    "submitted", submitted, "expected", expected, "mpv drops", state.int("drops") - stable.drops,
                    "peak sampled AV ms", maxOffset * 1000)
                print(
                    "measured buffering seconds", bufferingSeconds, "wall seconds", Date().timeIntervalSince(changed))
                try overlay?.verify()
                guard frames > previousFrames + 15, pos > duration * 2.6, state.text("hw") == "videotoolbox",
                    !state.text("audio").isEmpty, maxOffset < 0.2, Double(submitted) > expected * 0.95
                else {
                    throw ClientError("解码、音轨或同步未通过")
                }
                if CommandLine.arguments.contains("--shader") {
                    guard let extent = engine.currentImage()?.extent, Int(extent.width) == state.int("width") * 2,
                        state.int("shader") == 1
                    else { throw ClientError("超分尺寸异常") }
                    print("Anime4K output", Int(extent.width), Int(extent.height))
                    engine.applyAnimeShader(0)
                }
                engine.setPaused(true)
                engine.seek(to: 4)
                let until = Date().addingTimeInterval(8)
                while Date() < until
                    && !(state["paused"] as? Bool == true && abs((state["time"] as? Double ?? 99) - 4) < 0.3)
                {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard state["paused"] as? Bool == true, abs((state["time"] as? Double ?? 99) - 4) < 0.3 else {
                    throw ClientError("暂停跳转失败")
                }
                if CommandLine.arguments.contains("--capture") {
                    let capture = FrameCapture()
                    let png = try await capture.collect(engine: engine, animated: false)
                    guard let bitmap = NSBitmapImageRep(data: png), bitmap.pixelsWide == state.int("width"),
                        bitmap.pixelsHigh == state.int("height")
                    else { throw ClientError("截图分辨率不匹配") }
                    engine.setNumber(1, forOption: "speed")
                    engine.setPaused(false)
                    let gif = try await capture.collect(engine: engine, animated: true)
                    guard let file = CGImageSourceCreateWithData(gif as CFData, nil),
                        CGImageSourceGetCount(file) == 30,
                        let a = CGImageSourceCreateImageAtIndex(file, 0, nil),
                        let b = CGImageSourceCreateImageAtIndex(file, 29, nil),
                        let d1 = a.dataProvider?.data, let d2 = b.dataProvider?.data, !CFEqual(d1, d2)
                    else { throw ClientError("动图没有正确录制") }
                    print(
                        "PNG", bitmap.pixelsWide, bitmap.pixelsHigh, "GIF", a.width, a.height, "frames",
                        CGImageSourceGetCount(file))
                    engine.enableVideo(false)
                    try await Task.sleep(for: .seconds(0.6))
                    let old = state.int("frames")
                    let start = state["time"] as? Double ?? 0
                    try await Task.sleep(for: .seconds(0.6))
                    guard state.int("frames") == old, (state["time"] as? Double ?? 0) > start else {
                        throw ClientError("音频模式失败")
                    }
                    engine.enableVideo(true)
                    try await Task.sleep(for: .seconds(1))
                    guard state.int("frames") > old else { throw ClientError("画面未恢复") }
                    print("audio only and video resume OK")
                }
                print("PASS")
                return
            }
        }
        throw ClientError("没有在限定时间内开始播放")
    }
}

@MainActor final class MotionProbe {
    let view = BulletView(frame: .zero)
    private let lines: [Bullet]
    init(_ entries: [Bullet]?) {
        lines =
            entries
            ?? (0..<96).map {
                Bullet(
                    start: Double($0) * 0.30, text: "原生弹幕 • 运动测试 \($0)", color: 0xffffff, lane: $0 % 10 + 1, mode: 1)
            }
    }
    private let style = BulletStyle(size: 19, duration: 7, coverage: 1, hiddenModes: [], merge: false, blocked: [])
    private var clock = MediaTimeline()
    private var last = [CATextLayer: CGFloat]()
    private var samples = 0, comparisons = 0, backwards = 0, stationary = 0
    func apply(_ state: Object) {
        guard let time = state["time"] as? Double, let host = state["host"] as? Double,
            let speed = state["rate"] as? Double
        else { return }
        let stopped = ["paused", "ended", "buffering"].contains { state[$0] as? Bool == true }
        clock.sample(position: time, at: host, speed: stopped ? 0 : speed, seek: state["seek"] as? Bool == true)
        view.apply(BulletSurface(entries: lines, timeline: clock, preview: nil, opacity: 0.85, style: style))
    }
    func sample() {
        guard let items = view.layer?.sublayers?.first?.sublayers else { return }
        var positions = [CATextLayer: CGFloat]()
        for item in items {
            guard let animation = item.animation(forKey: "scroll") as? CABasicAnimation,
                let from = animation.fromValue as? CGFloat, let to = animation.toValue as? CGFloat, from > to
            else { continue }
            guard let glyph = item as? CATextLayer, let text = (glyph.string as? NSAttributedString)?.string,
                let current = item.presentation(), current.opacity > 0.5
            else { continue }
            let x = current.position.x
            let key = glyph
            guard !text.isEmpty else { continue }
            if let previous = last[key] {
                comparisons += 1
                if x > previous + 0.05 { backwards += 1 }
                if abs(x - previous) < 0.05 { stationary += 1 }
            }
            positions[key] = x
        }
        samples += 1
        last = positions
    }
    func verify() throws {
        print(
            "3x overlay samples", samples, "paired positions", comparisons, "backwards", backwards, "stationary",
            stationary)
        guard samples > 100, comparisons > 1000, backwards == 0, stationary < comparisons / 20 else {
            throw ClientError("三倍速弹幕运动异常")
        }
    }
}
