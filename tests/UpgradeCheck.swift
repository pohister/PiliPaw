import Foundation

private final class AuditFeed: URLProtocol {
    static let lock = NSLock()
    static var reads = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let u = request.url, request.httpMethod == "GET" else { preconditionFailure() }
        let params = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func field(_ k: String) -> String { params.first { $0.name == k }?.value ?? "" }
        var data = Object()
        if u.path.hasSuffix("/feed/all") {
            let offset = field("offset")
            let index = Self.lock.withLock { Self.reads += 1; return Self.reads }
            let ids: [Int]
            let cursor: String
            if offset == "old" { ids = [1]; cursor = "" }
            else if offset == "new" { ids = [6,5,4]; cursor = "old" }
            else if index == 1 { ids = [4,3,2]; cursor = "old" }
            else { ids = [9,8,7]; cursor = "new" }
            print("timeline", index, offset.isEmpty ? "head" : offset, ids, "next",cursor)
            data = ["items":ids.map { ["id_str": String($0)] }, "offset":cursor, "has_more": !cursor.isEmpty]
        } else if u.path.hasSuffix("/fav/resource/list") {
            precondition(field("media_id") == "123" && field("order") == "view" && field("keyword") == "look")
            let ids = field("pn") == "2" ? [2, 3] : [3, 4]
            data = ["medias":ids.map { ["bvid":String(format:"BV%010d",$0), "title": "item \($0)"] },
                    "has_more": field("pn") == "2"]
        } else if u.path.hasSuffix("/popular") {
            let page = Int(field("pn"))!
            let ids = page < 3 ? [3,2] : [1]
            data = ["list":ids.map { ["bvid":String(format:"BV%010d",$0), "title": "item \($0)"] }, "no_more":page >= 3]
            print("hot", page, ids, "no_more",page >= 3)
        }
        let bytes = try! JSONSerialization.data(withJSONObject:["code":0,"data":data])
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:u,statusCode:200,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}
@main @MainActor enum UpgradeCheck {
    static func main() async throws {
        precondition(Bundle.main.bundleIdentifier != "local.piliplus.native.mac")
        if CommandLine.arguments.contains("--public") { try await publicSources(); return }
        try await localMedia()
        try backupAndCaption()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuditFeed.self]
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        let api = BiliService(session:session)
        let posts = PostModel(api:api)
        await posts.load(mid:nil,reset:true)
        await posts.load(mid:nil,reset:true,incremental:true,restoring:true)
        if posts.more { await posts.load(mid:nil,reset:false) }
        print("timeline visible",posts.items.map(\.id),"more", posts.more, "error",posts.error ?? posts.pageError ?? "-")
        let lib = Library(api:api)
        lib.select(.hot)
        func done() async throws {
            for _ in 0..<500 {
                if !lib.loading { return }
                try await Task.sleep(for:.milliseconds(10))
            }
            throw ClientError("timeout")
        }
        try await done()
        print("hot first",lib.items.map(\.title),"next",lib.next ?? "nil")
        if lib.next != nil { lib.loadMore(); try await done() }
        print("hot second",lib.items.map(\.title),"next",lib.next ?? "nil","error",lib.error ?? "-")
        let url = URL(string:"https://www.bilibili.com/video/BV1YRxn6jE6e?p=3&t=125")!
        let linked = PostLinks.video(url)!
        let clipboard = PostLinks.playable("【分享】 " + url.absoluteString)!
        precondition(clipboard.partIndex == linked.partIndex && clipboard.resume == 125 && linked.partIndex == 3)
        precondition(PostLinks.playable("av170001?p=2&t=3")?.resume == 3)
        precondition(PostLinks.playable("ep123?t=17")?.requestedEpisode == 123)
        precondition(PostLinks.playable("https://live.bilibili.com/765")?.id == "live:765")
        precondition(PostLinks.playable("https://bad.example/video/BV1YRxn6jE6e") == nil)
        precondition(posts.items.map(\.id) == (1...9).reversed().map(String.init) && !posts.more)
        precondition(lib.items.map(\.title) == ["item 3", "item 2", "item 1"] && lib.next == nil)
        print("PASS timeline gap, duplicate page and shared link resolution")
        var source = QueueSource(kind: .favorites, folder: 123, order: "view", keyword: "look", page: 1,
                                 seen: ["BV0000000002"])
        let second = try await source.next(api)
        precondition(second.map(\.title) == ["item 3"] && source.more)
        let saved = SavedQueue(pending: second, played: [], source: source, owner: nil)
        var restored = try JSONDecoder().decode(SavedQueue.self, from: JSONEncoder().encode(saved)).source!
        let last = try await restored.next(api)
        precondition(last.map(\.title) == ["item 4"] && !restored.more)
        let pgc: Object = ["title":"新番", "history":["business":"pgc","epid":33, "cid":122, "oid":45] as Object, "progress":56]
        precondition(HistoryKind.pgc.video(pgc)?.requestedEpisode == 33 && HistoryKind.archive.video(pgc) == nil)
        precondition(HistoryKind.all.video(["history":["business":"article","oid":12] as Object])?.articleID == 12)
        precondition(HistoryKind.all.video(["history":["business":"live","oid":99] as Object])?.id == "live:99")
        print("PASS favorite queue snapshot continues on server page 3, deduplication, PGC and article/live history")
    }

    static func publicSources() async throws {
        let api = BiliService()
        var errors = [String]()
        for kind in ["web","desktop","app"] {
            var previous = Set<String>()
            do {
                for page in 1...2 {
                    let result = try await api.feed(.home, query:"",page:page,cursor:nil,folder:nil,order:"totalrank",recommendation:kind)
                    let rows = result.videos
                    guard !rows.isEmpty && rows.allSatisfy({ $0.id.hasPrefix("BV") && !$0.title.isEmpty }) else {
                        throw ClientError("未返回可播放卡片")
                    }
                    let new = rows.filter { previous.insert($0.id).inserted }
                    print("read-only",kind,page,"videos",rows.count,"new",new.count,"covers",rows.filter { !$0.cover.isEmpty }.count,
                          "durations",rows.filter { $0.duration > 0 }.count,"reasons",rows.filter { $0.reasons?.isEmpty == false }.count)
                    if !rows.contains(where: { $0.duration > 0 }) { errors.append(kind + " missing durations") }
                    if rows.contains(where: { $0.cover.isEmpty }) { errors.append(kind + " missing cover") }
                }
            } catch { errors.append(kind + " " + error.localizedDescription) }
        }
        let library = Library(api:api)
        library.search = "纪录片"
        await library.updateSuggestions(enabled:true)
        print("read-only search suggestions",library.suggestions.count, library.error ?? "-")
        if library.suggestions.isEmpty { errors.append("empty suggestions") }
        if !errors.isEmpty { throw ClientError(errors.joined(separator: " · ")) }
    }

    static func backupAndCaption() throws {
        let suite = "local.piliplus.upgrade." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let chord = BrowseKey.top.preference
        d.set("⌥⌘J", forKey: chord)
        d.set("cn-test.bilivideo.com", forKey:"preferredMediaHost")
        d.set("0.5 1 1.2 3", forKey:"speedSteps")
        d.set(30251, forKey:"audioFormat")
        d.set("loop", forKey:"endMode")
        d.set(true, forKey:"preferAV1")
        d.set(true, forKey:"spotlight")
        d.set(true, forKey:"separateLibraries")
        let encoded = try SettingsArchive.encode(from:d)
        let copy = try JSONDecoder().decode(SettingsArchive.self, from:encoded)
        precondition(copy.toggles["spotlight"] == nil && copy.toggles["separateLibraries"] == nil && copy.toggles["preferAV1"] == true)
        d.removeObject(forKey:chord)
        try SettingsArchive.restore(encoded,into:d)
        precondition(d.string(forKey:chord) == "⌥⌘J" && d.string(forKey:"preferredMediaHost") == "cn-test.bilivideo.com")
        let old = try JSONEncoder().encode(SettingsArchive(version:1,toggles:[:],numbers:[:],strings:[:]))
        try SettingsArchive.restore(old,into:d)
        precondition(d.string(forKey:chord) == "⌥⌘J" && d.bool(forKey:"preferAV1"))
        for values in [["preferredMediaHost":"https://x.invalid/"], [chord:"⌘Q"], [chord:"⌘F"], ["speedSteps":"1,banana"],
                       ["speedSteps":"0.1"], [chord:"⌘J", BrowseKey.bottom.preference:"⌘J"]] {
            let bad = try JSONEncoder().encode(SettingsArchive(version:2,toggles:["bullets":true],numbers:[:],strings:values))
            precondition((try? SettingsArchive.restore(bad,into:d)) == nil && !d.bool(forKey:"bullets") && d.string(forKey:chord) == "⌥⌘J")
        }
        let legacy = Data(#"{"setting":{"rcmdSource":2,"liveQuality":400},"video":{"longPressSpeedDefault":2.5,"playRepeat":3,"speedsList":[1,2.5,3]}}"#.utf8)
        try SettingsArchive.restore(legacy,into:d)
        precondition(d.string(forKey:"recommendationSource") == "desktop" && d.double(forKey:"holdSpeed") == 2.5 &&
                     d.string(forKey:"endMode") == "loop" && SpeedSteps.parse(d.string(forKey:"speedSteps")!) == [1,2.5,3])
        let player = Playback()
        player.video = Video(id:"BV0000000001",title:"科学课程",author:"老师",duration:1800)
        player.clock.time = 15
        let note = LocalNote(player,text:"光")
        let folder = SmartFolder(name:"课程",creator:"老师",keyword:"科学",shortest:30)
        precondition(folder.matches(player.video))
        var data = PersonalArchive(scope:".22",bookmarks:[player.video],folders:[folder],notes:[note],history:[player.video],searches:["科学"])
        let all = Set(PersonalSection.allCases)
        let current = PersonalArchive(scope:".22")
        precondition((try? data.merge(all,into:PersonalArchive(scope:".23"),defaults:d)) == nil)
        let count = try data.merge(all, into:current, defaults:d)
        let same = try data.merge(all, into:data, defaults:d)
        let notes = try LocalNote.load(key:"notes.22",defaults:d)
        precondition(count == 5 && same == 0 && notes.first?.text == "光" && d.object(forKey:"bookmarks") == nil)
        data.bookmarks![0].id = "/tmp/local.mp4"
        precondition((try? data.merge(all,into:current,defaults:d)) == nil)
        precondition((try? NativeRelease(bundle:"unrelated",version:"1.2",build:38).checked()) == nil)
        precondition(!NativeRelease.webURL(URL(string:"http://example.org")!))
        precondition(!NativeRelease.webURL(URL(string:"https://user@example.org")!))
        print("PASS v1/v2 and legacy settings, shortcut and host validation, scoped personal merge and smart folders")
        let cues = [Cue(start:1.25,end:4.6,text:"A\nB"),Cue(start:2.5,end:3.5,text:"乙")]
        for format in CaptionFile.Format.allCases {
            let body = try CaptionFile.data(cues,format:format)
            let out = try CaptionFile.decode(body,ext:format.rawValue)
            let index = CaptionIndex(out)
            precondition(out.count == 2 && index.text(at:0.5) == nil && index.text(at:2.7) == "A\nB\n乙" && index.text(at:3.5) == "A\nB" && index.text(at:4.6) == nil)
        }
        let ass = try CaptionFile.decode(Data(#"Dialogue: 0,0:00:01.20,0:00:03.00,Default,,0,0,0,,{\i1}第一\N行, with comma"#.utf8),ext:"ass")
        precondition(ass.first?.text == "第一\n行, with comma")
        precondition((try? CaptionFile.decode(Data("00:02 --> 00:01\nbad".utf8),ext:"vtt")) == nil)
        let outline = try VideoOutline(["code":0,"model_result":["summary":"测试","outline":[["title":"第一章","part_outline":[["timestamp":51,"content":"内容"] as Object]] as Object]] as Object])
        precondition(outline.points.first?.start == 51 && outline.summary == "测试")
        print("PASS captions SRT, VTT, JSON, ASS, overlapping intervals, invalid timing and AI outline")

    }
    static func localMedia() async throws {
        let suite = "local.piliplus.tests." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let key = "notes"
        let p = Playback()
        p.video = Video(id:"BV0000000012",title:"offline sample")
        p.video.cid = 12
        p.clock.time = 90
        let bad = Data("bad JSON".utf8)
        d.set(bad, forKey:key)
        let note = LocalNote(p, text:"new note")
        do {
            try LocalNote.update(key:key, defaults:d) { $0.append(note) }
            preconditionFailure("overwrote corrupt data")
        } catch { precondition(d.data(forKey: key) == bad) }
        d.removeObject(forKey: key)
        try LocalNote.update(key:key, defaults:d) { $0.append(note) }
        let first = try LocalNote.load(key:key, defaults:d).first!
        precondition(first.markdown().contains("t=90"))
        let reply = ReplyArchive(id:1,type:1,oid:2,root:0,message:"fixture",when:Date())
        let file = try ReplyArchive.export([reply], user:101)
        let old = try JSONEncoder().encode([reply])
        let a = try ReplyArchive.decode(file,user:101)
        precondition(a.count == 1 && (try? ReplyArchive.decode(file,user:202)) == nil)
        precondition((try? ReplyArchive.decode(old,user:202)) == nil)
        let confirmed = try ReplyArchive.decode(old, user:101) { $0 == 1 }
        precondition(confirmed.count == 1)
        let item = CachedItem(video: p.video, part:"A", quality:"4K", separateAudio:true, created:Date())
        item.rememberPosition(90, ended:false, suffix:".101", defaults:d)
        precondition(item.resumePosition(suffix:".101", defaults:d) == 90 && item.resumePosition(suffix:".202", defaults:d) == 0)
        d.set(true, forKey:"incognito")
        item.rememberPosition(120, ended:false, suffix:".101", defaults:d)
        precondition(item.resumePosition(suffix:".101", defaults:d) == 0)
        d.set(false, forKey:"incognito")
        precondition(item.resumePosition(suffix:".101", defaults:d) == 90)
        item.rememberPosition(150, ended:true, suffix:".101", defaults:d)
        precondition(item.resumePosition(suffix:".101", defaults:d) == 0)
        print("PASS corrupt note protection, Markdown link, owned and legacy replies, offline progress and incognito")
        let service = BiliService()
        let video: Object = ["id":120,"codecid":12,"baseUrl":"https://fixture.invalid/test.mp4"]
        let other: Object = ["id":120,"codecid":7,"baseUrl":"https://fixture.invalid/avc.mp4"]
        let regular: Object = ["id":30280,"bandwidth":192000,"baseUrl":"https://fixture.invalid/regular"]
        let lossless: Object = ["id":30251,"bandwidth":900000,"baseUrl":"https://fixture.invalid/lossless"]
        let dolby: Object = ["id":30250,"bandwidth":420000,"baseUrl":"https://fixture.invalid/dolby"]
        for normal in [[regular],[]] {
            let media: Object = ["dash":["video":[video,other],"audio":normal,"flac":["audio":lossless],"dolby":["audio":[dolby]]] as Object]
            let r = try await service.parseStreams(media,preferHEVC:true)
            let source = r.first!
            precondition(source.videoTracks.count == 2 && source.audioTracks.count == normal.count + 2)
            precondition(source.audio != nil && source.selectedVideo?.id == 12)
            let next = source.selecting(videoID:7, audioID:30250)
            precondition(next.video.hasSuffix("avc.mp4") && next.audio?.hasSuffix("dolby") == true)
            precondition(source.selecting(audioID:30251).audio?.hasSuffix("lossless") == true)
        }
        print("PASS ordinary, FLAC and Dolby with independent picture track choice")
    }
}
