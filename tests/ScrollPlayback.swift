import AppKit
import CryptoKit
import QuartzCore
import SwiftUI
import WebKit

// Use the shipping engine, clock and WatchView. Keep the media independent
// of the fixed comments so both builds scroll the same content.
@MainActor final class ScrollPlayback {
    private let player: Playback
    private var videoWindow: NSWindow?
    private var last = Object()
    private var initial = Object()
    private var peakSync = 0.0
    private var interrupted = false
    private var samples = [Object]()

    static func configure() {
        let defaults = UserDefaults.standard
        var args = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        args["speed"] = CommandLine.arguments.contains("--triple") ? 3.0 : 1.0
        if CommandLine.arguments.contains("--live-data") { args["bullets"] = true }
        if CommandLine.arguments.contains("--prebuffer") { args["cacheLimit"] = 512 }
        args["preferAV1"] = false
        args["audioFormat"] = 30280
        args["volume"] = 0.0
        args["incognito"] = true
        args["autoFullScreen"] = false
        args["showVideoReply"] = true
        defaults.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
    }

    static func prepareFeed(_ library: Library, posts: PostModel) async throws {
        let api = BiliService.shared
        await api.useWebSession(await library.webStore.httpCookieStore.allCookies())
        guard let profile = try await api.account() else { throw ClientError("关注动态测试需要登录") }
        library.section = .subscriptions
        library.account = profile
        for index in 0..<8 {
            await posts.load(mid: nil, reset: index == 0)
            if let error = posts.error ?? posts.pageError { throw ClientError(error) }
            if posts.items.count >= 80 || !posts.more { break }
        }
        let cards = posts.items.filter { TimelineCard.supports($0, owner: profile.mid, disputes: false) }
        let rows = posts.items.map { post in
            [post.id, post.segment.text, post.original?.text ?? "", post.video?.title ?? "",
             post.metadata.interactions.map(\.text).joined()].joined(separator: "\n")
        }.joined(separator: "\n")
        let sample = SHA256.hash(data: Data(rows.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        print("native feed rows", cards.count, "albums", cards.filter { !$0.pictures.isEmpty }.count, "sample", sample)
        print("online posts", posts.items.count, "albums", posts.items.filter { !$0.pictures.isEmpty }.count,
              "linked", posts.items.filter { $0.segment.captionLine != nil || $0.original?.captionLine != nil }.count,
              "reposts", posts.items.filter { $0.original != nil }.count,
              "interactions", posts.items.reduce(0) { $0 + $1.metadata.interactions.count })
    }

    init(library: Library, secondWindow: Bool) async throws {
        player = library.player
        let source: Source
        if CommandLine.arguments.contains("--4k-online") {
            let api = BiliService.shared
            await api.useWebSession(await library.webStore.httpCookieStore.allCookies())
            let bv = "BV1YRxn6jE6e"
            let detail = try await api.detail(bv)
            let hevc = CommandLine.arguments.contains("--hevc")
            guard let part = detail.parts.first,
                  let stream = try await api.sources(bv, cid: part.id, preferHEVC: hevc).first(where: { $0.id == 120 })
            else { throw ClientError("未取得测试视频的 4K 片源") }
            if hevc && !(stream.codec.hasPrefix("hev1") || stream.codec.hasPrefix("hvc1")) {
                throw ClientError("未取得 4K HEVC 片源")
            }
            let route = UserDefaults.standard.integer(forKey: "route")
            guard stream.routes.indices.contains(route) else { throw ClientError("测试线路不存在") }
            source = stream.usingRoute(stream.routes[route])
            print("routes", stream.routes.count, "selected", route, "audio", stream.selectedAudio?.id ?? 0,
                  "bitrate", stream.selectedVideo?.bandwidth ?? 0)
            if CommandLine.arguments.contains("--live-data") {
                player.report = nil
                player.record = nil
                player.video = detail.video
                player.detail = detail
                player.part = part
                if !secondWindow {
                    var ids = Set<Int>()
                    var rows = [Comment]()
                    for page in 1...7 {
                        let batch = try await api.comments(detail.aid, page: page)
                        rows += batch.filter { ids.insert($0.id).inserted }
                        if batch.count < 20 { break }
                    }
                    print("comment metadata", "time", rows.filter { !$0.byline.time.isEmpty }.count,
                          "ip", rows.filter { !$0.byline.location.isEmpty }.count, "medal", rows.filter { $0.byline.medal != nil }.count,
                          "card", rows.filter { !$0.byline.card.isEmpty }.count, "pendant", rows.filter { !$0.byline.pendant.isEmpty }.count,
                          "number", rows.filter { !$0.byline.number.isEmpty }.count)
                    player.comments = rows
                    player.moreComments = false
                    player.panel = .comments
                    print("online comments", rows.count, "rich", rows.filter { !$0.pieces.isEmpty }.count,
                          "photos", rows.filter { !$0.pictures.isEmpty }.count, "replies", rows.filter { !$0.preview.isEmpty }.count)
                }
            }
            print("online", bv, "4K", source.codec, source.frameRate)
        } else {
            guard let path = ProcessInfo.processInfo.environment["PILI_SCROLL_VIDEO"],
                  FileManager.default.isReadableFile(atPath: path) else { throw ClientError("请设置 PILI_SCROLL_VIDEO") }
            source = Source(id: 120, label: "4K", video: path, audio: nil, codec: "avc", frameRate: "60")
        }
        guard player.volume == 0 else { throw ClientError("测试音量未设置为零") }
        if secondWindow {
            if player.detail == nil { player.video = Video(id: "BV0000000001", title: "4K 同时播放") }
            player.theater = true
        }
        if CommandLine.arguments.contains("--prebuffer") { player.clock.paused = true }
        player.switchQuality(source)
        if player.part != nil { player.fetchBullets(at: 0) }
        guard let engine = player.engine else { throw ClientError("未创建播放器") }
        engine.diagnostics = true
        let handler = engine.onUpdate
        engine.onUpdate = { [weak self] state in
            handler?(state)
            guard let self, state["host"] != nil else { return }
            self.last = state
            if !self.initial.isEmpty { self.samples.append(state) }
            self.peakSync = max(self.peakSync, abs(state["sync"] as? Double ?? 0))
            if ["paused", "ended", "buffering"].contains(where: { state[$0] as? Bool == true }) {
                self.interrupted = true
            }
        }
        if secondWindow {
            let screen = NSScreen.main!.visibleFrame
            let width = min(600, max(320, screen.width - 1080))
            let frame = CGRect(x: screen.maxX - width, y: screen.maxY - width * 9 / 16 - 40,
                               width: width, height: width * 9 / 16)
            let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: WatchView(library: library, player: player))
            window.orderFrontRegardless()
            videoWindow = window
        }
    }

    func waitUntilReady() async throws {
        if CommandLine.arguments.contains("--prebuffer") {
            let target = Double(UserDefaults.standard.string(forKey: "reserve") ?? "") ?? 80.0
            let begin = CACurrentMediaTime()
            var next = 0.0
            while true {
                let elapsed = CACurrentMediaTime() - begin
                if let error = player.failed { throw ClientError(error) }
                let cached = last["cached"] as? Double ?? 0
                if elapsed >= next || cached >= target {
                    print(String(format:"reserve wall %.1f s buffer %.2f s, current read %.1f MiB/s", elapsed, cached,
                                 (last["readBPS"] as? Double ?? 0) / 1048576))
                    next += 5
                }
                if cached >= target && player.ready { break }
                guard elapsed < 150 else { throw ClientError("未达到目标缓存量") }
                try await Task.sleep(for: .milliseconds(100))
            }
            player.engine?.setPaused(false)
        }
        let deadline = CACurrentMediaTime() + 32
        while !player.ready || player.clock.buffering || player.clock.time < 1.5 || last.int("frames") < 30 {
            if let error = player.failed { throw ClientError(error) }
            if CACurrentMediaTime() > deadline { throw ClientError("等待视频稳定播放超时") }
            try await Task.sleep(for: .milliseconds(100))
        }
        if player.part != nil {
            print("danmaku enabled", player.showBullets, "loaded", player.bullets.count, "error", player.bulletError != nil)
        }
        print("video", last.int("width"), "x", last.int("height"), "fps", last.text("fps"),
              "decoder", last.text("hw"), last.text("codec"), last.text("audio"), "rate", last.text("rate"),
              "mounted", player.engine?.view.window != nil, "visible", player.engine?.view.window?.occlusionState.contains(.visible) == true)
        guard last.int("width") >= 3840, last.int("height") >= 2160, (last["fps"] as? Double ?? 0) >= 59,
              (last["rate"] as? Double) == player.rate, !last.text("audio").isEmpty,
              player.engine?.view.window?.occlusionState.contains(.visible) == true
        else { throw ClientError("4K60 播放前置条件不满足") }
    }

    func beginPass() {
        samples.removeAll(keepingCapacity: true)
        initial = last
        peakSync = 0
        interrupted = false
    }

    func endPass() throws {
        func seconds(_ key: String) -> Double {
            (last[key] as? Double ?? 0) - (initial[key] as? Double ?? 0)
        }
        func delta(_ key: String) -> Int { last.int(key) - initial.int(key) }
        let wall = seconds("host")
        guard player.engine?.view.window?.occlusionState.contains(.visible) == true else { throw ClientError("播放窗口被遮挡") }
        var previous = initial
        let keys = ["callbackGapMS", "queueMS", "callbackEndMS", "renderMS", "enqueueMS", "gapMS", "startLateMS", "setupMS", "mpvMS", "flushMS", "cpuMS", "deliveryMS"]
        func number(_ row: Object, _ key: String) -> Double { row[key] as? Double ?? 0 }
        func values(_ row: Object) -> String {
            keys.compactMap { key in row[key] == nil ? nil : key + "=" + String(format: "%.2f", number(row, key)) }.joined(separator: " ")
        }
        var burst = 0, maximum = 0
        var firstDrop: Double?
        var recovery = 0.0
        for row in samples {
            let dropped = row.int("drops") - previous.int("drops")
            if dropped > 0 {
                burst += dropped
                maximum = max(maximum, burst)
                if firstDrop == nil { firstDrop = number(row, "host") }
            } else {
                burst = 0
                if let began = firstDrop, abs(number(row, "sync")) < 0.020 {
                    recovery = max(recovery, number(row, "host") - began)
                    firstDrop = nil
                }
            }
            if dropped > 0 || number(row, "gapMS") > 16 {
                print(String(format: "clock sample audioPTS=%.4f audioStep=%.4f mediaStep=%.4f hostStep=%.4f",
                             number(row, "audioPTS"), number(row,"audioPTS") - number(previous,"audioPTS"),
                             number(row,"time") - number(previous,"time"), number(row,"host") - number(previous,"host")))
                print(String(format: "video gap t=%.3f drops=%d frames=%d avMS=%.2f cacheSec=%.2f",
                      number(row, "time"), dropped, row.int("frames") - previous.int("frames"),
                      number(row, "sync") * 1000, number(row, "cached")), values(row))
            }
            previous = row
        }
        var peaks = Object()
        for key in keys where last[key] != nil {
            peaks[key] = samples.map { number($0, key) }.max()
        }
        if last["mpvUS"] != nil {
            print("mpv window", initial.int("mpvUS"), last.int("mpvUS"))
        }
        if last["energyNJ"] != nil && initial["energyNJ"] != nil {
            print(String(format: "process joules %.3f, peak footprint %.1f MiB",
                         Double(delta("energyNJ")) / 1e9, Double(samples.map { $0.int("footprint") }.max() ?? 0) / 1048576))
        }
        print("video peaks", values(peaks), "bullets", player.bullets.count)
        print(String(format:"cache minimum %.2f seconds", samples.map { number($0, "cached") }.min() ?? 0))
        print(String(format:"sampled burst %d recoveryTo20ms %.1f ms", maximum, recovery * 1000), "pending", firstDrop != nil)
        print(String(format: "play wall %.3f time %.3f frames %d submitHz %.2f drops %d decoderDrops %d poolSkips %d peakAVms %.2f",
                     wall, seconds("time"), delta("frames"), Double(delta("frames")) / wall,
                     delta("drops"), delta("decoderDrops"), delta("poolSkips"), 1000 * peakSync), "interrupted", interrupted)
        guard !interrupted, player.failed == nil, wall > 1, delta("frames") > 0,
              abs(seconds("time") / wall - player.rate) < 0.15 else { throw ClientError("播放中断或速度偏差过大") }
    }

    func close() {
        player.close()
        videoWindow?.orderOut(nil)
    }
}

