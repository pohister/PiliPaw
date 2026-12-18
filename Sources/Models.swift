import Foundation

typealias Object = [String: Any]

extension String {
    // Match the input once. A literal &amp;#34; must remain &#34; after decoding.
    private static let htmlEntity = #/&(?:#([0-9]+)|#[xX]([0-9a-fA-F]+)|[a-zA-Z]{2,4});/#.matchingSemantics(.unicodeScalar)

    func decodingHTMLEntities() -> String {
        guard utf8.contains(UInt8(ascii: "&")) else { return self }
        return replacing(Self.htmlEntity) { match in
            switch match.0 {
            case "&amp;", "&AMP;": return "&"
            case "&quot;", "&QUOT;": return "\""
            case "&apos;": return "'"
            case "&lt;", "&LT;": return "<"
            case "&gt;", "&GT;": return ">"
            case "&nbsp;": return " "
            default:
                guard let digits = match.1 ?? match.2, let code = UInt32(digits, radix: match.1 == nil ? 16 : 10),
                      let scalar = Unicode.Scalar(code),
                      code == 9 || code == 10 || code == 13 || code >= 32 && !(127...159).contains(code)
                else { return String(match.0) }
                return String(scalar)
            }
        }
    }
}

extension Dictionary where Key == String, Value == Any {
    func text(_ key: String) -> String {
        if let value = self[key] as? String { return value }
        return (self[key] as? NSNumber)?.stringValue ?? ""
    }
    func int(_ key: String) -> Int { Int(text(key)) ?? 0 }
    func object(_ key: String) -> Object { self[key] as? Object ?? [:] }
    func items(_ key: String) -> [Object] { self[key] as? [Object] ?? [] }
}

// Dynamic and profile APIs publish status. Replies use vipStatus.
// A membership type can remain on the account after it has expired.
private func vipStatus(_ user: Object) -> Int {
    let vip = user.object("vip")
    return Int(vip.text("status")) ?? vip.int("vipStatus")
}

func isActiveVIP(_ user: Object) -> Bool {
    vipStatus(user) == 1
}

struct ClientError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func https(_ source: String) -> String {
    if source.hasPrefix("//") { return "https:" + source }
    if source.hasPrefix("http://") { return "https://" + source.dropFirst(7) }
    return source
}

func clockText(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds >= 0 && seconds < 1e10 else { return "00:00" }
    let n = Int(seconds)
    return n >= 3600
        ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
        : String(format: "%02d:%02d", n / 60, n % 60)
}

func countText(_ value: Int) -> String {
    switch value {
    case 100_000_000...: return String(format: "%.1f 亿", Double(value) / 1e8)
    case 10_000...: return String(format: "%.1f 万", Double(value) / 1e4)
    default: return "\(value)"
    }
}

enum SectionID: String, CaseIterable, Identifiable {
    case home = "推荐"
    case hot = "热门"
    case weekly = "每周必看"
    case precious = "入站必刷"
    case followingAnime = "我的追番"
    case followingFilms = "我的追剧"
    case cartoon = "国创"
    case documentary = "纪录片"
    case tv = "电视剧"
    case variety = "综艺"
    case ranking = "排行榜"
    case subscriptions = "关注动态"
    case live = "直播"
    case series = "番剧"
    case film = "电影"
    case downloads = "离线缓存"
    case history = "观看历史"
    case later = "稍后再看"
    case favorites = "我的收藏"
    case saved = "本机书签"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: "house"
        case .hot: "flame"
        case .weekly: "calendar"
        case .precious: "medal"
        case .followingAnime, .followingFilms: "heart"
        case .cartoon: "paintbrush"
        case .documentary: "globe"
        case .tv: "tv"
        case .variety: "theatermasks"
        case .ranking: "chart.bar"
        case .subscriptions: "person.2"
        case .live: "dot.radiowaves.left.and.right"
        case .series: "tv"
        case .film: "film"
        case .downloads: "arrow.down.circle"
        case .history: "clock.arrow.circlepath"
        case .later: "clock"
        case .favorites: "star"
        case .saved: "bookmark"
        }
    }
    var needsAccount: Bool { [.favorites, .later, .subscriptions, .followingAnime, .followingFilms].contains(self) }
}

struct SpaceVideoInfo: Codable, Hashable {
    var published: Int?
    var danmaku: Int?
    var comments: Int?
    var views: Int?
    var badge: String?
    var publishedText: String?
}

struct FeedbackReason: Hashable, Codable {
    let id: Int
    let name: String
    let feedback: Bool
}

struct Video: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var cover: String
    var author: String
    var views: Int
    var duration: Int
    var resume: Double = 0
    var cid: Int = 0
    var aid: Int?
    var mid: Int?
    var partIndex: Int?
    var explicitStart: Bool?
    var seasonType: Int?
    var requestedEpisode: Int?
    var recommendationViews: Int?
    var recommendationLikes: Int?
    var recommendationZone: String?
    var followedCreator: Bool?
    var recommendationReason: String?
    var spaceInfo: SpaceVideoInfo?
    var historyKey: String?
    var reasons: [FeedbackReason]?
    var articleID: Int? { id.hasPrefix("cv") ? Int(id.dropFirst(2)) : nil }
    var queueable: Bool { articleID == nil && !id.hasPrefix("/") }

    static func recommendation(_ row: Object) -> Video? {
        guard var video = Video(row) else { return nil }
        let stat = row.object("stat")
        video.recommendationViews = Int(stat.text("view"))
        video.recommendationLikes = Int(stat.text("like"))
        let names = [row.text("tname"), row.text("tname_v2"), row.object("args").text("tname")]
            .filter { !$0.isEmpty }
        if !names.isEmpty { video.recommendationZone = names.joined(separator: " ") }
        return video
    }

    // App cards return a string. Web and desktop cards carry content and
    // follow state separately, so both labels can be present at once.
    mutating func applyRecommendationLabels(_ row: Object) {
        let raw = row["rcmd_reason"] as? String ?? row.object("rcmd_reason").text("content")
        let reason = raw.decodingHTMLEntities().trimmingCharacters(in: .whitespacesAndNewlines)
        let follow = reason == "已关注" || reason == "新关注"
        let owner = row.object("owner"), upper = row.object("upper")
        let flags = [row.text("is_followed"), row.text("is_follow"), owner.text("is_followed"),
                     owner.text("is_follow"), upper.text("is_followed"), upper.text("is_follow")]
        followedCreator = follow ? true : flags.lazy.compactMap(Int.init).first.map { $0 == 1 }
        recommendationReason = follow || reason.isEmpty || reason == "竖屏" ? nil : reason
    }

    static func pgc(_ input: String) -> Video? {
        let value: String
        if let url = URL(string: input), let host = url.host {
            guard ["www.bilibili.com", "m.bilibili.com"].contains(host), url.path.hasPrefix("/bangumi/play/") else {
                return nil
            }
            value = url.lastPathComponent
        } else {
            value = input
        }
        guard let number = Int(value.dropFirst(2)), number > 0 else { return nil }
        switch value.prefix(2) {
        case "ss": return Video(id: value, title: "番剧")
        case "ep":
            var video = Video(id: value, title: "番剧分集")
            video.requestedEpisode = number
            return video
        default: return nil
        }
    }

    init(id: String, title: String, cover: String = "", author: String = "", views: Int = 0, duration: Int = 0) {
        self.id = id
        self.title = title
        self.cover = cover
        self.author = author
        self.views = views
        self.duration = duration
    }

    init?(_ data: Object) {
        if data.int("type") == 12, data["cnt_info"] is Object || data["upper"] is Object, data.int("id") > 0,
            !data.text("title").isEmpty
        {
            let upper = data.object("upper")
            self.init(
                id: "au:" + data.text("id"), title: data.text("title").decodingHTMLEntities(), cover: https(data.text("cover")),
                author: upper.text("name"), views: data.object("cnt_info").int("play"), duration: data.int("duration")
            )
            if upper.int("mid") > 0 { mid = upper.int("mid") }
            applyRecommendationLabels(data)
            return
        }
        let history = data.object("history")
        let bvid = [data.text("bvid"), data.text("bv_id"), history.text("bvid")].first { $0.hasPrefix("BV") }
        guard let bvid, !data.text("title").isEmpty else { return nil }
        let description = data.text("title")
            .replacingOccurrences(of: #"</?em[^>]*>"#, with: "", options: .regularExpression)
            .decodingHTMLEntities()
        let author =
            [
                data.object("owner").text("name"), data.text("author"),
                data.object("upper").text("name"), data.text("author_name"),
            ].first { !$0.isEmpty } ?? ""
        let duration = data.text("duration").split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
        self.init(
            id: bvid, title: description,
            cover: https(data.text("pic").isEmpty ? data.text("cover") : data.text("pic")),
            author: author,
            views: max(data.object("stat").int("view"), data.int("play"), data.object("cnt_info").int("play")),
            duration: duration)
        aid = [data.int("aid"), history.int("oid"), data.int("id")].first { $0 > 0 }
        mid = [
            data.object("owner").int("mid"), data.int("mid"), data.object("upper").int("mid"), data.int("author_mid"),
        ].first { $0 > 0 }
        resume = Double(max(0, data.int("progress")))
        cid = max(data.int("cid"), history.int("cid"))
        applyRecommendationLabels(data)
    }

    var live: Bool { id.hasPrefix("live:") }
    var season: Bool { id.hasPrefix("ss") || id.hasPrefix("ep") }
    // Season cards use the author field for progress or an episode subtitle.
    var showsUploader: Bool { !author.isEmpty && !season && !id.hasPrefix("/") }
    // Shared bookmarks, history and downloads can outlive the account
    // that originally received this card.
    var localCopy: Video {
        var copy = self
        copy.followedCreator = nil
        return copy
    }
    var link: URL? {
        if articleID != nil { return URL(string: "https://www.bilibili.com/read/" + id) }
        if id.hasPrefix("course:") { return URL(string: "https://www.bilibili.com/cheese/play/ep" + id.dropFirst(7)) }
        if live { return URL(string: "https://live.bilibili.com/" + id.dropFirst(5)) }
        if season { return URL(string: "https://www.bilibili.com/bangumi/play/" + id) }
        if id.hasPrefix("BV") { return URL(string: "https://www.bilibili.com/video/" + id + "/") }
        return nil
    }
    static func identifier(in input: String) -> String? {
        guard let r = input.range(of: #"(?i)\bBV[a-zA-Z0-9]{10}\b"#, options: .regularExpression) else { return nil }
        return "BV" + input[r].dropFirst(2)
    }
}

struct Part: Identifiable {
    let id: Int
    let name: String
    let duration: Int
    var episode: Int? = nil
    var bvid: String? = nil
    var aid: Int? = nil
    var edge: Int? = nil
    var cover = ""
    var stats = EpisodeStats()
    var page: Int?
}

struct EpisodeStats {
    var views: Int?
    var danmaku: Int?
    var scope = ""
    var published = 0
    var badge = ""
}

struct CollectionEntry {
    let video: Video
    let stats: EpisodeStats
}

struct VideoCounts: Equatable {
    var likes: Int?
    var comments: Int?
    var coins: Int?
    var favorites: Int?
    var shares: Int?
    var views: Int?

    static func read(_ stat: Object) -> Self {
        func count(_ key: String) -> Int? {
            guard let value = Int(stat.text(key)), value >= 0 else { return nil }
            return value
        }
        return Self(likes: count("like"), comments: count("reply"), coins: count("coin"),
                    favorites: count("favorite"), shares: count("share"), views: count("view"))
    }
}

struct VideoCreator: Identifiable, Equatable {
    let id: Int
    let name: String
    let role: String
    let avatar: String
    let vip: Bool
    let badge: MemberBadges.Avatar?

    static func team(_ data: Object) -> [VideoCreator] {
        let owner = data.object("owner")
        let ownerID = owner.int("mid")
        var members = data.items("staff")
        guard !members.isEmpty else { return [] }
        if !members.contains(where: { $0.int("mid") == ownerID && !$0.text("name").isEmpty }) {
            members.insert(owner, at: 0)
        }
        var seen = Set<Int>()
        let team = members.compactMap { entry -> VideoCreator? in
            let id = entry.int("mid")
            let name = entry.text("name").trimmingCharacters(in: .whitespacesAndNewlines)
            guard id > 0, !name.isEmpty, seen.insert(id).inserted else { return nil }
            let title = entry.text("title").trimmingCharacters(in: .whitespacesAndNewlines)
            let role = title.isEmpty ? (id == ownerID ? "UP 主" : "联合创作") : title
            return VideoCreator(id: id, name: name, role: role, avatar: https(entry.text("face")),
                                vip: isActiveVIP(entry) && entry.object("vip").int("type") == 2,
                                badge: MemberBadges(entry).avatar)
        }
        return team.count > 1 ? team : []
    }
}

struct Detail {
    let video: Video
    let aid: Int
    let summary: String
    let parts: [Part]
    let avatar: String
    var counts = VideoCounts()
    var published = 0
    var creators: [VideoCreator] = []
    var collection: [CollectionEntry] = []
}

struct MediaTrack: Identifiable {
    let id: Int
    let codec: String
    let bandwidth: Int
    let routes: [String]
    var frameRate = ""
    var title: String {
        let name: String
        switch id {
        case 30251: name = "FLAC 无损"
        case 30250: name = "杜比音频"
        case 12: name = "HEVC"
        case 7: name = "AVC"
        case 13: name = "AV1"
        default: name = codec.isEmpty ? "音轨 \(id)" : codec
        }
        return [name, codec.isEmpty || name == codec ? "" : codec,
                bandwidth > 0 ? "\(bandwidth / 1000) kbps" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct LiveQuality: Identifiable {
    let id: Int
    let title: String
}

struct Source: Identifiable {
    let id: Int
    let label: String
    var video: String
    var audio: String?
    var codec: String
    var frameRate: String
    var cuts: [Cue] = []
    var dubs = [Dubbing]()
    var language = ""
    var routes = [String]()
    var audioTracks = [MediaTrack]()
    var videoTracks = [MediaTrack]()
    var liveQualities = [LiveQuality]()
    var selectedAudio: MediaTrack? { audio.flatMap { url in audioTracks.first { $0.routes.contains(url) } } }
    var selectedVideo: MediaTrack? { videoTracks.first { $0.routes.contains(video) } }
    func selecting(videoID: Int? = nil, audioID: Int? = nil) -> Source {
        var result = self
        if let id = audioID, let track = audioTracks.first(where: { $0.id == id }) {
            let host = URL(string: result.video)?.host
            result.audio = track.routes.first { URL(string: $0)?.host == host } ?? track.routes.first
        }
        if let id = videoID, let track = videoTracks.first(where: { $0.id == id }), let primary = track.routes.first {
            result.routes = track.routes
            let host = URL(string: video)?.host
            result.video = track.routes.first { URL(string: $0)?.host == host } ?? primary
            result.codec = track.codec
            result.frameRate = track.frameRate
        }
        return result
    }
    func usingRoute(_ url: String) -> Source {
        var result = self
        guard routes.contains(url) else { return self }
        result.video = url
        if let host = URL(string:url)?.host,
           let audio = selectedAudio?.routes.first(where: { URL(string:$0)?.host == host }) {
            result.audio = audio
        }
        return result
    }

    func fallback(excluding used: Set<String>) -> Source? {
        let picture = routes.first { !used.contains($0) }
        let sound = selectedAudio?.routes.first { !used.contains($0) }
        guard picture != nil || sound != nil else { return nil }
        var next = picture.map(usingRoute) ?? self
        if let sound, next.audio.map(used.contains) != false { next.audio = sound }
        return next
    }
}

struct MemberBadges: Equatable {
    enum Avatar: String {
        case personal = "个人认证", organization = "机构认证", vip = "大会员"
    }
    struct Level: Hashable {
        let value: Int
        let senior: Bool
    }
    var avatar: Avatar?
    var level: Level?

    init() {}
    init(_ member: Object) {
        // Replies, opus authors and space cards use different spellings.
        let official = (member["official_verify"] ?? member["official"] ?? member["Official"]) as? Object
        switch Int(official?.text("type") ?? "") ?? -1 {
        case 0: avatar = .personal
        case 1: avatar = .organization
        case ..<0 where vipStatus(member) > 0: avatar = .vip
        default: break
        }
        let info = member.object("level_info")
        if let value = Int(info.text("current_level")) ?? Int(member.text("level")), (0...6).contains(value) {
            level = Level(value: value, senior: member.int("is_senior_member") == 1 || info.int("identity") == 2)
        }
    }
}

struct Comment: Identifiable, Equatable {
    struct Byline: Equatable {
        struct Medal: Equatable {
            let name: String
            let level: Int
            let background: Int
            let foreground: Int
        }
        var time = ""
        var exactTime = ""
        var location = ""
        var uploader = false
        var medal: Medal?
        var pendant = ""
        var card = ""
        var number = ""
        var numberColor = 0xffffff

        var hasDetails: Bool { !time.isEmpty || !location.isEmpty || !card.isEmpty || !pendant.isEmpty }
        func subtitle(original: Bool) -> String {
            let stamp = original ? exactTime : time
            if location.isEmpty { return stamp }
            return stamp.isEmpty ? location : stamp + " • " + location
        }
    }
    struct Picture: Equatable {
        let url: String
        var width = 0
        var height = 0
        var hasSize: Bool { width > 1 && height > 1 }
        var long: Bool { width > 100 && Double(height) / Double(width) > 2.6 }
    }
    struct Link: Hashable {
        var label: String
        var url: URL
        // An empty ID denotes a topic whose name still needs resolving.
        var topicID: String?
        var needsTitle = false
    }
    enum Piece: Hashable {
        case text(String)
        case link(Link)
        case timestamp(String, Int)
        case sticker(name: String, url: String, large: Bool)
    }
    let id: Int
    let author: String
    let avatar: String
    let vip: Bool
    let text: String
    var likes: Int
    var authorID = 0
    var replies = 0
    var root = 0
    var parent = 0
    var threadRoot: Int { root > 0 ? root : id }
    var action = 0
    var pictures = [Picture]()
    var mentions = [String]()
    var product = false
    var pieces = [Piece]()
    var preview = [Comment]()
    // Server previews have no cursor. Only locally opened subthreads inherit a page.
    var previewPage = 0
    var previewSort = 2
    var previewMore = false
    var badges = MemberBadges()
    var byline = Byline()
    var ownerID = 0
    var pinned = false
}

struct Folder: Identifiable, Hashable {
    let id: Int
    let title: String
    var selected = false
    var privateFolder = false
    var intro = ""
    var cover = ""
}

struct Page {
    var videos: [Video]
    var next: String?
}

struct Profile {
    let name: String
    let avatar: String
    let mid: Int
}

struct Cue: Codable {
    let start: Double
    let end: Double
    let text: String
}

struct Subtitle: Identifiable {
    let generated: Bool
    let id: String
    let name: String
    let translated: Bool

    // Web playback and imported PiliPlus downloads share these fields.
    static func parse(_ row: Object, id: String) -> Self {
        let code = row.text("lan").lowercased().replacingOccurrences(of: "_", with: "-")
        let ai = code.hasPrefix("ai-")
        return Self(generated: row.int("type") == 1 || ai, id: id, name: row.text("lan_doc"),
                    translated: row.int("ai_type") == 1, language: ai ? String(code.dropFirst(3)) : code)
    }

    init(generated: Bool = false, id: String, name: String, translated: Bool = false, language: String = "") {
        self.id = id
        self.translated = translated
        // Older offline archives already included an AI suffix in the display name.
        var name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.hasPrefix("local-"), let suffix = ["（AI）", "(AI)"].first(where: { name.hasSuffix($0) }) {
            name = name.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            self.generated = true
        } else {
            self.generated = generated || translated
        }
        if name.isEmpty || name == "中文" {
            switch language {
            case "zh-hans", "zh-cn", "zh-sg": name = "简体中文"
            case "zh-hant", "zh-tw", "zh-hk", "zh-mo": name = "繁体中文"
            case "zh": name = "中文"
            default: if name.isEmpty { name = language.isEmpty ? "字幕" : language }
            }
        }
        self.name = name
    }

    // More precise menu labels must not auto-pair two Chinese tracks.
    var languageName: String {
        switch name {
        case "简体中文", "繁体中文", "繁體中文": return "中文"
        default: return name
        }
    }

    private var source: String {
        if id.hasPrefix("local-") { return "外挂" }
        if translated { return "AI 翻译" }
        return generated ? "AI 生成" : "人工"
    }

    // Use the complete list even in the second-track menu, where one item is hidden.
    func title(in tracks: [Self]) -> String {
        let matches = tracks.filter { $0.name == name }
        let mixed = matches.contains { $0.source != source }
        let title = mixed || generated || id.hasPrefix("local-") ? name + "（" + source + "）" : name
        let peers = matches.filter { $0.source == source }
        guard peers.count > 1, let index = peers.firstIndex(where: { $0.id == id }) else { return title }
        return title + " · 轨道 \(index + 1)"
    }
}

struct Dubbing: Identifiable {
    let id: String
    let name: String
    static func choices(_ data: Object) -> [Dubbing] {
        data.object("language").items("items").compactMap { row in
            guard !row.text("lang").isEmpty else { return nil }
            return Self(
                id: row.text("lang"), name: row.text("title") + (row.int("production_type") == 2 ? "（AI）" : ""))
        }
    }
}
