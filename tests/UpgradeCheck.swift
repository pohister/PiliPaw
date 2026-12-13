import Foundation
import CoreSpotlight

private final class AuditFeed: URLProtocol {
    static let lock = NSLock()
    static var reads = 0
    static var historyReads = 0
    static var replies = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let u = request.url,
            request.httpMethod == "GET" || (request.httpMethod == "POST" &&
                ["/x/v2/reply/add", "/x/v2/history/toview/add", "/x/v2/history/toview/v2/dels"].contains(u.path))
        else { preconditionFailure() }
        let params = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func field(_ k: String) -> String { params.first { $0.name == k }?.value ?? "" }
        var data = Object()
        if u.path == "/x/v2/reply/add" {
            Self.lock.withLock { Self.replies += 1 }
            data = ["rpid": 901]
        } else if u.path.hasSuffix("/getRoomPlayInfo") {
            precondition(field("room_id") == "321" && field("qn") == "400")
            let routes = [["host": "https://one.invalid", "extra": "?a"], ["host": "https://two.invalid", "extra": "?b"]]
            let codec: Object = ["base_url": "/clip.flv", "codec_name": "avc", "current_qn": 400,
                                 "accept_qn": [400, 150], "url_info": routes]
            let format: Object = ["format_name": "flv", "codec": [codec]]
            let choices: [Object] = [["qn": 400, "desc": "蓝光"], ["qn": 150, "desc": "高清"], ["qn": 10000, "desc": "原画"]]
            let play: Object = ["stream": [["format": [format]]], "g_qn_desc": choices]
            data = ["live_status": 1, "playurl_info": ["playurl": play]]
        } else if u.path == "/pgc/view/web/season/user/status" {
            precondition(field("season_id") == "42")
            data = ["follow": 1, "follow_status": 2]
        } else if u.path == "/pgc/season/episode/community" {
            precondition(field("ep_id") == "81")
            data = ["like": 1, "favorite": 1, "coin_number": 2]
        } else if u.path.hasSuffix("/feed/all") {
            let offset = field("offset")
            let index = Self.lock.withLock {
                Self.reads += 1
                return Self.reads
            }
            let ids: [Int]
            let cursor: String
            if offset == "old" {
                ids = [1]
                cursor = ""
            } else if offset == "14" {
                ids = [15, 14, 13]
                cursor = "11"
            } else if offset == "11" {
                ids = [12, 11, 10]
                cursor = "8"
            } else if offset == "8" {
                ids = [9, 8, 7]
                cursor = ""
            } else if offset == "new" {
                ids = [6, 5, 4]
                cursor = "old"
            } else if index == 1 {
                ids = [4, 3, 2]
                cursor = "old"
            } else if index == 2 {
                ids = [9, 8, 7]
                cursor = "new"
            } else {
                ids = [18, 17, 16]
                cursor = "14"
            }
            print("timeline", index, offset.isEmpty ? "head" : offset, ids, "next", cursor)
            data = ["items": ids.map { ["id_str": String($0)] }, "offset": cursor, "has_more": !cursor.isEmpty]
        } else if u.path.hasSuffix("/history/cursor") {
            let pass = Self.lock.withLock {
                Self.historyReads += 1
                return Self.historyReads
            }
            let result: ([Int], Int)
            switch field("max") {
            case "": result = pass == 1 ? ([4, 3], 3) : ([10, 9], 9)
            case "3": result = ([2], 2)
            case "9": result = ([8, 7], 7)
            case "7": result = ([6, 5], 5)
            case "5": result = ([4, 3], 3)
            case "2": result = ([1], 0)
            default: preconditionFailure("history page")
            }
            data = [
                "cursor": ["max": result.1, "view_at": result.1, "business": "archive"] as Object,
                "list": result.0.map { ["bvid": String(format: "BV%010d", $0), "title": String($0)] },
            ]
        } else if u.path.hasSuffix("/fav/resource/list") {
            precondition(field("media_id") == "123" && field("order") == "view" && field("keyword") == "look")
            let ids = field("pn") == "2" ? [2, 3] : [3, 4]
            data = [
                "medias": ids.map { ["bvid": String(format: "BV%010d", $0), "title": "item \($0)"] },
                "has_more": field("pn") == "2",
            ]
        } else if u.path.hasSuffix("/popular") {
            let page = Int(field("pn"))!
            let ids = page < 3 ? [3, 2] : [1]
            data = [
                "list": ids.map { ["bvid": String(format: "BV%010d", $0), "title": "item \($0)"] },
                "no_more": page >= 3,
            ]
            print("hot", page, ids, "no_more", page >= 3)
        }
        let bytes = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
        client?.urlProtocol(
            self, didReceive: HTTPURLResponse(url: u, statusCode: 200, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}
@main @MainActor enum UpgradeCheck {
    static func main() async throws {
        precondition(Bundle.main.bundleIdentifier != "local.piliplus.native.mac")
        if CommandLine.arguments.contains("--public") {
            try await publicSources()
            return
        }
        try await localMedia()
        try await independentStorage()
        try backupAndCaption()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuditFeed.self]
        for (key, value) in ["DedeUserID": "101", "bili_jct": "mock", "SESSDATA": "mock"] {
            let cookie = HTTPCookie(properties: [.domain: ".bilibili.com", .path: "/", .name: key, .value: value])!
            config.httpCookieStorage?.setCookie(cookie)
        }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = BiliService(session: session)
        try await socialWrites(api)
        try await playerRelations(api)
        let posts = PostModel(api: api)
        await posts.load(mid: nil, reset: true)
        await posts.load(mid: nil, reset: true, incremental: true, restoring: true)
        if posts.more { await posts.load(mid: nil, reset: false) }
        print(
            "timeline visible", posts.items.map(\.id), "more", posts.more, "error",
            posts.error ?? posts.pageError ?? "-")
        let lib = Library(api: api)
        lib.select(.hot)
        func done() async throws {
            for _ in 0..<500 {
                if !lib.loading && !lib.refreshing { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw ClientError("timeout")
        }
        try await done()
        print("hot first", lib.items.map(\.title), "next", lib.next ?? "nil")
        if lib.next != nil {
            lib.loadMore()
            try await done()
        }
        print("hot second", lib.items.map(\.title), "next", lib.next ?? "nil", "error", lib.error ?? "-")
        let url = URL(string: "https://www.bilibili.com/video/BV1YRxn6jE6e?p=3&t=125")!
        let linked = PostLinks.video(url)!
        let clipboard = PostLinks.playable("【分享】 " + url.absoluteString)!
        precondition(clipboard.partIndex == linked.partIndex && clipboard.resume == 125 && linked.partIndex == 3)
        precondition(PostLinks.playable("av170001?p=2&t=3")?.resume == 3)
        precondition(PostLinks.playable("BV1YRxn6jE6e?t=0")?.explicitStart == true)
        precondition(PostLinks.playable("ep123?t=17")?.requestedEpisode == 123)
        precondition(PostLinks.playable("https://live.bilibili.com/765")?.id == "live:765")
        precondition(PostLinks.playable("https://bad.example/video/BV1YRxn6jE6e") == nil)
        precondition(posts.items.map(\.id) == (1...9).reversed().map(String.init) && !posts.more)
        precondition(lib.items.map(\.title) == ["item 3", "item 2", "item 1"] && lib.next == nil)
        print("PASS timeline gap, duplicate page and shared link resolution")
        precondition(posts.newCount == 5)
        posts.revealNewPosts()
        posts.visiblePost = "3"
        await posts.load(mid: nil, reset: true, incremental: true, restoring: true)
        precondition(posts.more && posts.cursor == "11" && posts.gapBefore == "9" && posts.newCount == 6)
        let cancelled = Task { await posts.load(mid: nil, reset: false) }
        cancelled.cancel()
        await cancelled.value
        precondition(posts.gapBefore == "9" && posts.visiblePost == "3" && posts.newCount == 6)
        await posts.load(mid: nil, reset: false)
        await posts.load(mid: nil, reset: false)
        precondition(posts.newCount == 9 && posts.gapBefore == nil && !posts.more && posts.visiblePost == "3")
        precondition(posts.items.map(\.id) == (1...18).reversed().map(String.init))
        posts.revealNewPosts()
        precondition(posts.newCount == 0 && posts.visiblePost == nil)
        print("PASS 4-page absence with cancellation, unread count and stable anchor")
        precondition(!lib.cloudHistory)
        lib.account = Profile(name: "fixture", avatar: "", mid: 101)
        precondition(lib.cloudHistory)
        lib.select(.history)
        try await done()
        lib.loadMore()
        try await done()
        lib.scrollTarget = lib.items.last?.id
        lib.scrollOffset = 60
        lib.refreshHead(restoring: true)
        try await done()
        precondition(lib.freshCount == 2 && lib.items.map(\.title) == ["10", "9", "4", "3", "2"])
        precondition(lib.scrollTarget == "BV0000000002" && lib.scrollOffset == 60)
        for _ in 0..<6 where lib.next != nil {
            lib.loadMore()
            try await done()
        }
        precondition(
            lib.items.map(\.title) == (1...10).reversed().map(String.init) && lib.next == nil && lib.freshCount == nil
                && lib.error == nil)
        print("PASS disjoint history refresh retains tail and fills intervening pages in order")
        lib.cloudHistory = false
        lib.reload()
        lib.account = Profile(name: "renamed", avatar: "", mid: 101)
        precondition(!lib.cloudHistory)
        lib.account = nil
        precondition(!lib.cloudHistory)
        lib.account = Profile(name: "next", avatar: "", mid: 102)
        precondition(lib.cloudHistory)
        print("PASS cloud history default, explicit local choice, guest and account change")
        var source = QueueSource(
            kind: .favorites, folder: 123, order: "view", keyword: "look", page: 1,
            seen: ["BV0000000002"])
        let second = try await source.next(api)
        precondition(second.map(\.title) == ["item 3"] && source.more)
        let saved = SavedQueue(pending: second, played: [], source: source, owner: nil)
        var restored = try JSONDecoder().decode(SavedQueue.self, from: JSONEncoder().encode(saved)).source!
        let last = try await restored.next(api)
        precondition(last.map(\.title) == ["item 4"] && !restored.more)
        let pgc: Object = [
            "title": "新番", "history": ["business": "pgc", "epid": 33, "cid": 122, "oid": 45] as Object, "progress": 56,
        ]
        precondition(HistoryKind.pgc.video(pgc)?.requestedEpisode == 33 && HistoryKind.archive.video(pgc) == nil)
        precondition(HistoryKind.all.video(["history": ["business": "article", "oid": 12] as Object])?.articleID == 12)
        precondition(HistoryKind.all.video(["history": ["business": "live", "oid": 99] as Object])?.id == "live:99")
        print("PASS favorite queue snapshot continues on server page 3, deduplication, PGC and article/live history")
    }

    static func socialWrites(_ api: BiliService) async throws {
        // All requests in this test are handled by the in-process AuditFeed transport.
        let d = UserDefaults.standard
        let data = Data("unreadable".utf8)
        let key = ReplyArchive.key(101)
        let old = [key, "saveReply", "incognito"].map { ($0, d.object(forKey: $0)) }
        defer { for (name, value) in old { d.set(value, forKey: name) } }
        d.set(true, forKey: "saveReply")
        d.set(false, forKey: "incognito")
        d.set(data, forKey: key)
        let extras = ReplyExtras(mentions: ["小林": 17, "小李": 21, "同学": 9], sync: true)
        let message = "你好 @小林，@同学们"
        let fields = try await extras.fields(message: message, api: api, user: 101)
        let mentions = try JSONDecoder().decode([String: Int].self, from: Data(fields["at_name_to_mid"]!.utf8))
        precondition(mentions == ["小林": 17] && fields["sync_to_dynamic"] == "1")
        let warning = try await api.submit(.comment(12, 0, 0, message), user: 101, extras: extras)
        precondition(warning?.contains("评论已提交") == true && d.data(forKey: key) == data && AuditFeed.replies == 1)
        let copy = try Interaction.transferLater([1, 2], target: 32, move: false).payload(user: 101)
        let move = try Interaction.transferLater([1, 2], target: 32, move: true).payload(user: 101)
        precondition(copy.0.hasSuffix("copy") && copy.1["mid"] == "101" && copy.1["resources"] == "1,2")
        precondition(move.0.hasSuffix("move") && move.1["mid"] == nil && move.1["tar_media_id"] == "32")
        precondition((try? Interaction.cleanLater(0).payload(user: 101)) == nil)
        let keys = try Interaction.removeHistory(["pgc_12", "live_9"]).payload(user: 101)
        precondition(keys.1["kid"] == "pgc_12,live_9")
        let pause = try Interaction.pauseHistory(true).payload(user: 101)
        precondition(pause.1["switch"] == "true")
        print("PASS mock reply sent once despite archive failure, mention IDs, transfer and history controls")
    }

    static func playerRelations(_ api: BiliService) async throws {
        let live = try await api.liveSource(Video(id: "live:321", title: "Live"), quality: 400)
        precondition(live.id == 400 && live.liveQualities.map(\.id) == [400, 150] && live.label == "蓝光")
        precondition(live.fallback(excluding: [live.video])?.video == "https://two.invalid/clip.flv?b")
        let flags = try await api.engagement(Video(id: "ss42", title: "Show"), aid: 7, episode: 81)
        precondition(flags.seasonFollowed && flags.followStatus == 2 && flags.liked && flags.favorite && flags.coins == 2)
        let follow = try Interaction.followStatus(42, 3).payload(user: 101)
        let triple = try Interaction.episodeTriple(81).payload(user: 101)
        precondition(follow.1 == ["season_id": "42", "status": "3"] && triple.1["ep_id"] == "81")

        let library = Library(api: api)
        library.account = Profile(name: "fixture", avatar: "", mid: 101)
        var video = Video(id: "BV0000000111", title: "Example")
        video.aid = 111
        let relation = try await api.engagement(video, aid: 111)
        precondition(relation.watchLater == nil && library.laterState(video.id) == nil)
        let players = [Playback(api: api), Playback(api: api)]
        for player in players {
            player.video = video
            library.presentation.open(Workspace(.playback(video, nil), player: player), library: library)
        }
        for added in [true, false] {
            library.perform(.later(video, added), "Done")
            for _ in 0..<250 {
                if library.laterState(video.id) == added { break }
                try await Task.sleep(nanoseconds: 4_000_000)
            }
            precondition(library.laterState(video.id) == added)
            precondition(players.allSatisfy { $0.laterKnown && $0.inWatchLater == added })
        }
        for space in library.presentation.spaces { library.presentation.close(space.id) }
        print("PASS simulated live choices and CDN, PGC relations, watch later unknown/add/remove in two sessions")
    }

    static func independentStorage() async throws {
        let d = UserDefaults.standard
        let userA = Int.random(in: 500_000_000..<599_999_999)
        let userB = userA + 1
        let tag = "upgrade-" + UUID().uuidString
        let a = "." + String(userA)
        let b = "." + String(userB)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(tag, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let legacy = root.appendingPathComponent("first")
        let target = root.appendingPathComponent("other")
        let keys = ["separateLibraries", "restoreQueue", "incognito", "downloadDirectory.guest"]
        let before = keys.map { ($0, d.object(forKey: $0)) }
        defer {
            for (k, raw) in before { d.set(raw, forKey: k) }
            for suffix in [a, b] {
                for key in ["downloadDirectory", "bookmarks", "history", "history.latest", "searches", "notes"] {
                    d.removeObject(forKey: key + suffix)
                }
                d.removeObject(forKey: "queue." + tag + suffix + suffix)
            }
            do { try FileManager.default.removeItem(at: root) } catch {
                preconditionFailure(error.localizedDescription)
            }
        }
        d.set(true, forKey: "separateLibraries")
        d.set(true, forKey: "restoreQueue")
        d.set(false, forKey: "incognito")
        for suffix in [a, b, ".guest"] { d.set(legacy.path, forKey: "downloadDirectory" + suffix) }
        let library = Library()
        library.identity = tag
        func settle(_ cache: OfflineCache) async throws {
            for _ in 0..<400 {
                if !cache.busy { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw ClientError("cache indexing timed out")
        }
        try await settle(library.cache)
        let first = Profile(name: "A", avatar: "", mid: userA)
        let second = Profile(name: "B", avatar: "", mid: userB)
        var clip = Video(id: "BV0000000025", title: "Clip")
        clip.cid = 18
        library.account = first
        let cache = library.cache
        try await settle(cache)
        let base = cache.root
        var item = CachedItem(video: clip, part: "讲座", quality: "1080p", separateAudio: true, created: Date())
        item.base = base
        try FileManager.default.createDirectory(at: item.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(item).write(to: item.directory.appendingPathComponent("entry.json"))
        let track = Data([0, 0, 0, 12] + Array("ftypisom".utf8))
        try track.write(to: item.videoFile)
        try track.write(to: item.audioFile!)
        var next = Video(id: "BV0000000026", title: "Next")
        next.cid = 19
        let partial = CachedItem(
            video: next, part: "下一节", quality: "4K",
            separateAudio: true, created: Date(), base: base)
        try FileManager.default.createDirectory(at: partial.stage, withIntermediateDirectories: true)
        try JSONEncoder().encode(partial).write(to: partial.stage.appendingPathComponent("entry.json"))
        cache.refreshIndex()
        try await settle(cache)
        precondition(
            cache.error == nil && cache.items.first?.byteCount == Int64(2 * track.count) && cache.paused.count == 1)
        cache.changeDirectory(target.path, copy: true)
        try await settle(cache)
        precondition(
            cache.root == OfflineCache.location(target.path, suffix: a)
                && cache.items.first?.byteCount == Int64(2 * track.count) && cache.paused.isEmpty
                && FileManager.default.fileExists(atPath: partial.stage.path))
        let copied = try Data(contentsOf: cache.items[0].videoFile)
        precondition(copied == track && FileManager.default.fileExists(atPath: item.videoFile.path))
        var changed = track
        changed[11] = 0
        try changed.write(to: item.videoFile)
        cache.changeDirectory(legacy.path, copy: true)
        try await settle(cache)
        precondition(cache.error != nil && cache.root == OfflineCache.location(target.path, suffix: a))
        print("PASS completed cache migration, external paths, partial retention, equal-size conflict")
        library.toggleBookmark(clip)
        let player = Playback()
        player.video = clip
        let note = LocalNote(player, text: "Private marker")
        try LocalNote.update(key: "notes" + a) { $0 = [note] }
        let indexed = try library.spotlightEntries()
        precondition(indexed.count == 3 && indexed.allSatisfy { $0.id.hasPrefix(a + "|") })
        let metadata = indexed.first(where: { $0.note })!.searchable()
        precondition(metadata.attributeSet.contentDescription?.contains(note.text) == true)
        precondition(metadata.domainIdentifier == IndexedEntry.domain)
        library.remember(clip)
        clip.resume = 102
        library.remember(clip)
        library.enqueue(clip)
        library.saveSession()
        library.search = "A"
        library.account = second
        try await settle(library.cache)
        library.restoreSession()
        precondition(
            library.localSuffix == b && library.queue.isEmpty && !library.bookmarked(clip) && library.search.isEmpty)
        precondition(library.cache.root != cache.root)
        let another = try library.spotlightEntries()
        precondition(another.isEmpty)
        print("PASS Spotlight bookmark, note and download metadata, separated accounts, no index writes")
        library.account = first
        try await settle(library.cache)
        library.restoreSession()
        let stored = try library.personalData([.history])
        precondition(library.localSuffix == a && library.queue.first?.id == clip.id && library.bookmarked(clip))
        precondition(stored.history?.first?.resume == 102 && library.cache.items.first?.id == item.id)
        library.clearQueue()
        d.set(true, forKey: "incognito")
        library.restoreSession()
        precondition(library.queue.isEmpty)
        library.forgetSession("queue")
        print("PASS profile isolation, queue restoration, recent progress, and private mode")
    }

    static func publicSources() async throws {
        let api = BiliService()
        var errors = [String]()
        for kind in ["web", "desktop", "app"] {
            var previous = Set<String>()
            do {
                for page in 1...2 {
                    let result = try await api.feed(
                        .home, query: "", page: page, cursor: nil, folder: nil, order: "totalrank", recommendation: kind
                    )
                    let rows = result.videos
                    guard !rows.isEmpty && rows.allSatisfy({ $0.id.hasPrefix("BV") && !$0.title.isEmpty }) else {
                        throw ClientError("未返回可播放卡片")
                    }
                    let new = rows.filter { previous.insert($0.id).inserted }
                    print(
                        "read-only", kind, page, "videos", rows.count, "new", new.count, "covers",
                        rows.filter { !$0.cover.isEmpty }.count,
                        "durations", rows.filter { $0.duration > 0 }.count, "feedback options",
                        rows.filter { $0.reasons?.isEmpty == false }.count,
                        "authors", rows.filter { !$0.author.isEmpty }.count,
                        "recommendation labels", rows.filter { $0.recommendationReason != nil }.count,
                        "followed", rows.filter { $0.followedCreator == true }.count)
                    if !rows.contains(where: { $0.duration > 0 }) { errors.append(kind + " missing durations") }
                    if rows.contains(where: { $0.cover.isEmpty }) { errors.append(kind + " missing cover") }
                }
            } catch { errors.append(kind + " " + error.localizedDescription) }
        }
        let library = Library(api: api)
        library.search = "纪录片"
        await library.updateSuggestions(enabled: true)
        print("read-only search suggestions", library.suggestions.count, library.error ?? "-")
        if library.suggestions.isEmpty { errors.append("empty suggestions") }
        if !errors.isEmpty { throw ClientError(errors.joined(separator: " · ")) }
    }

    static func backupAndCaption() throws {
        let suite = "local.piliplus.upgrade." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let chord = BrowseKey.top.preference
        d.set("⌥⌘J", forKey: chord)
        d.set("cn-test.bilivideo.com", forKey: "preferredMediaHost")
        d.set("0.5 1 1.2 3", forKey: "speedSteps")
        d.set(30251, forKey: "audioFormat")
        d.set("loop", forKey: "endMode")
        d.set(true, forKey: "preferAV1")
        d.set(false, forKey: "decodeAhead")
        d.set(false, forKey: "releasePausedVideo")
        d.set(true, forKey: "spotlight")
        d.set(true, forKey: "separateLibraries")
        let encoded = try SettingsArchive.encode(from: d)
        let copy = try JSONDecoder().decode(SettingsArchive.self, from: encoded)
        precondition(
            copy.toggles["spotlight"] == nil && copy.toggles["separateLibraries"] == nil
                && copy.toggles["preferAV1"] == true && copy.toggles["decodeAhead"] == false)
        d.removeObject(forKey: chord)
        d.removeObject(forKey: "releasePausedVideo")
        try SettingsArchive.restore(encoded, into: d)
        precondition(d.object(forKey: "releasePausedVideo") as? Bool == false)
        precondition(
            d.string(forKey: chord) == "⌥⌘J" && d.string(forKey: "preferredMediaHost") == "cn-test.bilivideo.com")
        let old = try JSONEncoder().encode(SettingsArchive(version: 1, toggles: [:], numbers: [:], strings: [:]))
        try SettingsArchive.restore(old, into: d)
        precondition(d.string(forKey: chord) == "⌥⌘J" && d.bool(forKey: "preferAV1"))
        for values in [
            ["preferredMediaHost": "https://x.invalid/"], [chord: "⌘Q"], [chord: "⌘F"], ["speedSteps": "1,banana"],
            ["speedSteps": "0.1"], [chord: "⌘J", BrowseKey.bottom.preference: "⌘J"],
        ] {
            let bad = try JSONEncoder().encode(
                SettingsArchive(version: 2, toggles: ["bullets": true], numbers: [:], strings: values))
            precondition(
                (try? SettingsArchive.restore(bad, into: d)) == nil && !d.bool(forKey: "bullets")
                    && d.string(forKey: chord) == "⌥⌘J")
        }
        let legacy = Data(
            #"{"setting":{"rcmdSource":2,"liveQuality":400},"video":{"longPressSpeedDefault":2.5,"playRepeat":3,"speedsList":[1,2.5,3]}}"#
                .utf8)
        try SettingsArchive.restore(legacy, into: d)
        precondition(
            d.string(forKey: "recommendationSource") == "desktop" && d.double(forKey: "holdSpeed") == 2.5
                && d.string(forKey: "endMode") == "loop"
                && SpeedSteps.parse(d.string(forKey: "speedSteps")!) == [1, 2.5, 3])
        let player = Playback()
        player.video = Video(id: "BV0000000001", title: "科学课程", author: "老师", duration: 1800)
        player.clock.time = 15
        let note = LocalNote(player, text: "光")
        let folder = SmartFolder(name: "课程", creator: "老师", keyword: "科学", shortest: 30)
        precondition(folder.matches(player.video))
        var data = PersonalArchive(
            scope: ".22", bookmarks: [player.video], folders: [folder], notes: [note], history: [player.video],
            searches: ["科学"])
        let all = Set(PersonalSection.allCases)
        let current = PersonalArchive(scope: ".22")
        precondition((try? data.merge(all, into: PersonalArchive(scope: ".23"), defaults: d)) == nil)
        let count = try data.merge(all, into: current, defaults: d)
        let same = try data.merge(all, into: data, defaults: d)
        let notes = try LocalNote.load(key: "notes.22", defaults: d)
        precondition(count == 5 && same == 0 && notes.first?.text == "光" && d.object(forKey: "bookmarks") == nil)
        data.bookmarks![0].id = "/tmp/local.mp4"
        precondition((try? data.merge(all, into: current, defaults: d)) == nil)
        let manifest = try Data(contentsOf: URL(fileURLWithPath: "Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: manifest, format: nil) as! Object
        let release = try NativeRelease.info(info)
        let published = try JSONDecoder().decode(NativeRelease.self, from: JSONEncoder().encode(release)).checked()
        precondition(release.label == published.label && release.build > 37)
        print("PASS native release bundle metadata and manifest", published.label)
        precondition((try? NativeRelease(bundle: "unrelated", version: "1.2", build: 38).checked()) == nil)
        precondition(!NativeRelease.webURL(URL(string: "http://example.org")!))
        precondition(!NativeRelease.webURL(URL(string: "https://user@example.org")!))
        print("PASS v1/v2 and legacy settings, shortcut and host validation, scoped personal merge and smart folders")
        let cues = [Cue(start: 1.25, end: 4.6, text: "A\nB"), Cue(start: 2.5, end: 3.5, text: "乙")]
        for format in CaptionFile.Format.allCases {
            let body = try CaptionFile.data(cues, format: format)
            let out = try CaptionFile.decode(body, ext: format.rawValue)
            let index = CaptionIndex(out)
            precondition(
                out.count == 2 && index.text(at: 0.5) == nil && index.text(at: 2.7) == "A\nB\n乙"
                    && index.text(at: 3.5) == "A\nB" && index.text(at: 4.6) == nil)
        }
        let ass = try CaptionFile.decode(
            Data(#"Dialogue: 0,0:00:01.20,0:00:03.00,Default,,0,0,0,,{\i1}第一\N行, with comma"#.utf8), ext: "ass")
        precondition(ass.first?.text == "第一\n行, with comma")
        precondition((try? CaptionFile.decode(Data("00:02 --> 00:01\nbad".utf8), ext: "vtt")) == nil)
        let outline = try VideoOutline([
            "code": 0,
            "model_result": [
                "summary": "测试",
                "outline": [
                    ["title": "第一章", "part_outline": [["timestamp": 51, "content": "内容"] as Object]] as Object
                ],
            ] as Object,
        ])
        precondition(outline.points.first?.start == 51 && outline.summary == "测试")
        print("PASS captions SRT, VTT, JSON, ASS, overlapping intervals, invalid timing and AI outline")

    }
    static func localMedia() async throws {
        let suite = "local.piliplus.tests." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let key = "notes"
        let p = Playback()
        p.video = Video(id: "BV0000000012", title: "offline sample")
        p.video.cid = 12
        p.clock.time = 90
        let bad = Data("bad JSON".utf8)
        d.set(bad, forKey: key)
        let note = LocalNote(p, text: "new note")
        do {
            try LocalNote.update(key: key, defaults: d) { $0.append(note) }
            preconditionFailure("overwrote corrupt data")
        } catch { precondition(d.data(forKey: key) == bad) }
        d.removeObject(forKey: key)
        try LocalNote.update(key: key, defaults: d) { $0.append(note) }
        let first = try LocalNote.load(key: key, defaults: d).first!
        precondition(first.markdown().contains("t=90"))
        let reply = ReplyArchive(id: 1, type: 1, oid: 2, root: 0, message: "fixture", when: Date())
        let file = try ReplyArchive.export([reply], user: 101)
        let old = try JSONEncoder().encode([reply])
        let a = try ReplyArchive.decode(file, user: 101)
        precondition(a.count == 1 && (try? ReplyArchive.decode(file, user: 202)) == nil)
        precondition((try? ReplyArchive.decode(old, user: 202)) == nil)
        let confirmed = try ReplyArchive.decode(old, user: 101) { $0 == 1 }
        precondition(confirmed.count == 1)
        let item = CachedItem(video: p.video, part: "A", quality: "4K", separateAudio: true, created: Date())
        item.rememberPosition(90, ended: false, suffix: ".101", defaults: d)
        precondition(
            item.resumePosition(suffix: ".101", defaults: d) == 90
                && item.resumePosition(suffix: ".202", defaults: d) == 0)
        d.set(true, forKey: "incognito")
        item.rememberPosition(120, ended: false, suffix: ".101", defaults: d)
        precondition(item.resumePosition(suffix: ".101", defaults: d) == 0)
        d.set(false, forKey: "incognito")
        precondition(item.resumePosition(suffix: ".101", defaults: d) == 90)
        item.rememberPosition(150, ended: true, suffix: ".101", defaults: d)
        precondition(item.resumePosition(suffix: ".101", defaults: d) == 0)
        print("PASS corrupt note protection, Markdown link, owned and legacy replies, offline progress and incognito")
        let service = BiliService()
        let video: Object = ["id": 120, "codecid": 12, "baseUrl": "https://fixture.invalid/test.mp4"]
        let other: Object = ["id": 120, "codecid": 7, "baseUrl": "https://fixture.invalid/avc.mp4"]
        let regular: Object = ["id": 30280, "bandwidth": 192000, "baseUrl": "https://fixture.invalid/regular"]
        let lossless: Object = ["id": 30251, "bandwidth": 900000, "baseUrl": "https://fixture.invalid/lossless"]
        let dolby: Object = ["id": 30250, "bandwidth": 420000, "baseUrl": "https://fixture.invalid/dolby"]
        for normal in [[regular], []] {
            let media: Object = [
                "dash": [
                    "video": [video, other], "audio": normal, "flac": ["audio": lossless], "dolby": ["audio": [dolby]],
                ] as Object
            ]
            let r = try await service.parseStreams(media, preferHEVC: true)
            let source = r.first!
            precondition(source.videoTracks.count == 2 && source.audioTracks.count == normal.count + 2)
            precondition(source.audio != nil && source.selectedVideo?.id == 12)
            let next = source.selecting(videoID: 7, audioID: 30250)
            precondition(next.video.hasSuffix("avc.mp4") && next.audio?.hasSuffix("dolby") == true)
            precondition(source.selecting(audioID: 30251).audio?.hasSuffix("lossless") == true)
        }
        let sound = MediaTrack(
            id: 30251, codec: "flac", bandwidth: 200, routes: ["https://a.test/s", "https://b.test/s"])
        let clip = Source(
            id: 120, label: "4K", video: "https://a.test/v", audio: sound.routes[0], codec: "avc",
            frameRate: "60", routes: ["https://a.test/v", "https://b.test/v"], audioTracks: [sound])
        let used = Set([clip.video, sound.routes[0]])
        let backup = clip.fallback(excluding: used)!
        precondition(backup.video == "https://b.test/v" && backup.audio == "https://b.test/s" && backup.id == clip.id)
        precondition(clip.fallback(excluding: used.union(clip.routes))?.audio == "https://b.test/s")
        precondition(backup.fallback(excluding: Set(clip.routes + sound.routes)) == nil)
        print("PASS ordinary, FLAC and Dolby with independent picture track choice and bounded route failover")
    }
}
