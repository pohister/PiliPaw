import Combine
import SwiftUI

extension Comment.Picture {
    var dimensions: CGSize { CGSize(width: width, height: height) }
    init?(inline item: Object) {
        guard let url = BiliService.catalogImageURL(item.text("src")) ?? BiliService.catalogImageURL(item.text("url"))
        else { return nil }
        self.init(url: url.absoluteString, width: item.int("width"), height: item.int("height"))
    }
}

extension BiliService {
    func postPhotos(_ id: UInt64) async throws -> [Comment.Picture] {
        let root = try await request("/x/polymer/web-dynamic/v1/detail/pic", ["id": String(id), "web_location":"333.1368"])
        let photos = root.items("data").compactMap(Comment.Picture.init(inline:))
        guard !photos.isEmpty else { throw ClientError("这条动态的图片已不可用") }
        return photos
    }
}

extension Library {
    func openPostPhotos(_ url: URL) {
        guard let id = UInt64(url.lastPathComponent), id > 0 else { return }
        let owner = NSApp.keyWindow
        Task { [weak owner] in
            do {
                let items = try await api.postPhotos(id)
                if let owner, owner.isVisible {
                    PhotoGallery.open(items.map(\.url), at: 0, in: owner, widths: items.map(\.width))
                }
            } catch { flash(error.localizedDescription) }
        }
    }
}

// Keep the two authors' media and rich links separate. The surrounding
// post still owns the discussion, actions, and searchable combined text.
final class PostSegment {
    let author: MemberHeading
    let text: String
    let captionLine: ArticleLine?
    @MainActor lazy var feedCaption = TimelineCaption(self)
    // Keep the immutable text with its post. Short links and video lookups
    // still need the asynchronous title resolver and its error UI.
    @MainActor lazy var preparedCaption: AttributedString? = {
        guard let line = captionLine, !line.hasEmoji, !line.needsTitleLookup else { return nil }
        return PostLineView.caption(line)
    }()
    let pictures: [String]
    let dimensions: [CGSize]
    var pictureWidths: [Int] { dimensions.map { Int($0.width) } }
    let videoCard: PostVideo?
    let accessCard: PostAccessCard?
    let audio: CatalogAudio?
    let attachment: SocialPostAttachment?

    init(_ content: Object, owner: Object, dynamic: String, basic: Object) {
        author = MemberHeading(dynamic: owner)
        let major = content.object("major")
        let opus = major.object("opus")
        let original = [
            content.object("desc").text("text"), opus.text("title"), opus.object("summary").text("text"),
            major.object("article").text("title"), major.object("none").text("tips"),
        ].filter { !$0.isEmpty }.joined(separator: "\n").decodingHTMLEntities()
        let runs = PostLinks.caption(content, dynamic: dynamic)
        let inline = PostLinks.pictures(content.object("desc").items("rich_text_nodes")
                                       + opus.object("summary").items("rich_text_nodes"))
        text = original.isEmpty || !inline.isEmpty ? runs.map(\.value).joined() : original
        captionLine = runs.contains { $0.link != nil || $0.media != nil } ? ArticleLine(runs: runs) : nil
        let items = opus.items("pics") + major.object("draw").items("items")
        var photos = items.compactMap { item -> Comment.Picture? in
            let raw = item.text("url").isEmpty ? item.text("src") : item.text("url")
            guard !raw.isEmpty else { return nil }
            return .init(url: https(raw), width: item.int("width"), height: item.int("height"))
        }
        for cover in major.object("article")["covers"] as? [String] ?? [] where !cover.isEmpty {
            photos.append(.init(url: https(cover)))
        }
        for image in inline where !photos.contains(where: { $0.url == image.url }) { photos.append(image) }
        pictures = photos.map(\.url)
        dimensions = photos.map(\.dimensions)
        audio = CatalogAudio(dynamic: major.object("music"), owner: owner)
        let exclusive = basic.int("is_only_fans") == 1
        let blocked = major.object("blocked")
        videoCard = blocked.isEmpty ? Post.media(major, owner: owner, exclusive: exclusive) : nil
        accessCard = videoCard == nil ? PostAccessCard(blocked, common: major.object("upower_common"), exclusive: exclusive) : nil
        attachment = SocialPostAttachment(content.object("additional"))
    }
}

struct Post: Identifiable {
    let id: String
    let metadata: SocialPostMetadata
    let hasOpus: Bool
    let editable: Bool
    var revision: SocialDraft?
    var isPrivate: Bool
    var pinned: Bool
    var mid: Int { segment.author.authorID }
    var name: String { segment.author.author }
    let segment: PostSegment
    let original: PostSegment?
    var text: String { [segment.text, original?.text ?? ""].filter { !$0.isEmpty }.joined(separator: "\n") }
    var pictures: [String] { segment.pictures + (original?.pictures ?? []) }
    var pictureWidths: [Int] { segment.pictureWidths + (original?.pictureWidths ?? []) }
    var videoCard: PostVideo? { segment.videoCard ?? original?.videoCard }
    var video: Video? { videoCard?.video }
    var audio: CatalogAudio? { segment.audio ?? original?.audio }
    var liked: Bool
    var likeCount: Int
    let forwardCount: Int
    var commentCount: Int
    let commentType: Int
    let commentID: Int
    let topic: SocialTarget?
    let tribe: SocialTarget?
    let articleID: Int
    var attachment: SocialPostAttachment? { segment.attachment ?? original?.attachment }
    let originalID: String
    var originalAuthor: String { original?.author.author ?? "" }
    let voteID: Int
    let voteTitle: String
    let reserve: Object
    var reserved: Bool
    var reserveStatus: Int
    var total: Int

    init?(_ data: Object) {
        id = data.text("id_str")
        guard !id.isEmpty else { return nil }
        let basic = data.object("basic")
        commentType = basic.int("comment_type")
        commentID = basic.int("comment_id_str")
        originalID = data.object("orig").text("id_str")
        let modules = data.object("modules")
        let user = modules.object("module_author")
        let stats = modules.object("module_stat")
        let like = stats.object("like")
        liked = like.int("status") == 1 || like.text("status") == "STATE_LIKE"
        likeCount = max(0, like.int("count"))
        forwardCount = max(0, stats.object("forward").int("count"))
        commentCount = max(0, stats.object("comment").int("count"))
        isPrivate = user.object("icon_badge").text("text") == "仅自己可见"
        pinned = user.int("is_top") == 1 || modules.object("module_tag").text("text") == "置顶"
        let content = modules.object("module_dynamic")
        let major = content.object("major")
        articleID = major.object("article").int("id")
        let tag = content.object("topic")
        topic = tag.int("id") > 0 ? SocialTarget(id: tag.text("id"), name: tag.text("name")) : nil
        tribe = modules.object("module_tribee").items("items").first.flatMap { item in
            item.int("tribee_id") > 0 ? SocialTarget(id: item.text("tribee_id"), name: item.text("name")) : nil
        }
        let extras = content.object("additional")
        let vote = extras.object("vote")
        voteID = vote.int("vote_id")
        voteTitle = vote.text("title").isEmpty ? vote.text("desc") : vote.text("title")
        reserve = extras.object("reserve")
        let control = reserve.object("button")
        reserveStatus = control.int("status")
        reserved = reserveStatus == control.int("type")
        total = reserve.int("reserve_total")
        hasOpus = !major.object("opus").isEmpty
        let source = data.object("orig").object("modules")
        let originalUser = source.object("module_author")
        metadata = SocialPostMetadata(modules: modules, original: source, dynamic: id)
        segment = PostSegment(content, owner: user, dynamic: id, basic: basic)
        original = source.isEmpty ? nil : PostSegment(
            source.object("module_dynamic"), owner: originalUser, dynamic: originalID, basic: data.object("orig").object("basic"))
        editable = ["DYNAMIC_TYPE_WORD", "DYNAMIC_TYPE_DRAW", "DYNAMIC_TYPE_FORWARD", "DYNAMIC_TYPE_COMMON_SQUARE"]
            .contains(data.text("type"))
        revision = nil
    }

    // Opus may include the same card both in a paragraph and in the summary.
    // Keep this ordering specific to dynamic reading, leaving the editor untouched.
    func readingOrder(_ parts: [ArticlePart]) -> [ArticlePart] {
        var body = [ArticlePart]()
        var cards = [ArticlePart]()
        for part in parts {
            guard case .reference(let card) = part else {
                body.append(part)
                continue
            }
            if let target = card.destination {
                if card.kind == .vote, voteID > 0, target.lastPathComponent == String(voteID) { continue }
                if let attachment, target.absoluteString == https(attachment.url)
                    || (attachment.action != nil && SocialLink(target.absoluteString) == attachment.action) {
                    continue
                }
            } else if let attachment, !card.image.isEmpty, attachment.cover == card.image, attachment.title == card.title {
                continue
            }
            cards.append(part)
        }
        return body + cards
    }

    fileprivate static func media(_ major: Object, owner: Object, exclusive: Bool) -> PostVideo? {
        guard !major.isEmpty else { return nil }
        let name = owner.text("name")
        for key in ["archive", "ugc_season", "upower_common"] where major[key] is Object {
            var archive = major.object(key)
            let charged = exclusive || key == "upower_common" || archive.int("is_charging_arc") == 1
            if !archive.text("bvid").hasPrefix("BV") {
                // A common card ID is not an archive ID. Only follow explicit video references.
                if let target = URL(string: https(archive.text("jump_url"))).flatMap(PostLinks.video),
                   target.id.hasPrefix("BV") {
                    archive["bvid"] = target.id
                } else if case .video(let id) = SocialLink.archive(archive.int("aid")) {
                    archive["bvid"] = id
                }
            }
            archive["owner"] = owner
            guard let video = Video(archive) else { continue }
            let subtitle = key == "upower_common" ? PostAccessCard.summary(archive) : ""
            return PostVideo(video, info: archive, subtitle: subtitle, charged: charged)
        }
        let episode = major.object("pgc")
        if var item = Video.pgc("ep" + episode.text("epid")) {
            item.title = episode.text("title").decodingHTMLEntities()
            item.cover = https(episode.text("cover"))
            item.author = name
            return PostVideo(item, info: episode)
        }
        let live = SocialMessageCard.decode(major.object("live_rcmd").text("content"))?.object("live_play_info")
            ?? major.object("live")
        let room = live.int("room_id") > 0 ? live.int("room_id") : live.int("id")
        guard room > 0 else { return nil }
        return PostVideo(Video(id: "live:\(room)", title: live.text("title").decodingHTMLEntities(),
                              cover: https(live.text("cover")), author: name),
                         subtitle: "直播间")
    }
}

// Locked posts supply a notice and a site action instead of a playable archive.
struct PostAccessCard {
    let title: String
    let hint: String
    let action: String
    let destination: URL?

    static func summary(_ common: Object) -> String {
        [common.text("desc"), common.text("desc1"), common.text("desc2")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    init?(_ blocked: Object, common: Object, exclusive: Bool) {
        guard !blocked.isEmpty || !common.isEmpty else { return nil }
        let info = blocked.isEmpty ? common : blocked
        let button = blocked.isEmpty ? common : blocked.object("button")
        let label = info.text("title")
        title = label.isEmpty ? (exclusive || blocked.isEmpty ? "充电专属" : "内容暂不可见") : label
        hint = blocked.isEmpty ? Self.summary(common) : blocked.text("hint_message")
        action = button.text("text").isEmpty ? "在哔哩哔哩查看" : button.text("text")
        if let url = CatalogProduct.url(button.text("jump_url")), let host = url.host,
           host == "bilibili.com" || host.hasSuffix(".bilibili.com") {
            destination = url
        } else {
            destination = nil
        }
    }
}

// Dynamic responses include compact display strings such as "1.2万".
// Never convert a missing or hidden count to zero, or expand a rounded count.
struct PostVideo {
    let video: Video
    let plays: String?
    let danmaku: String?
    let badge: String?
    let subtitle: String

    init(_ source: Video, info: Object = [:], subtitle: String = "", charged: Bool = false) {
        var video = source
        let stat = info.object("stat")
        let hidden = info.int("stat_hidden") != 0
        func count(_ raw: String) -> String? {
            guard !hidden, !raw.isEmpty, raw != "--" else { return nil }
            if let value = Int(raw) { return value < 0 ? nil : countText(value) }
            return raw
        }
        let play = stat.text("play").isEmpty ? stat.text("view") : stat.text("play")
        plays = count(play)
        danmaku = count(stat.text("danmaku"))
        if hidden { video.views = 0 }
        else if let value = Int(play), value >= 0 { video.views = value }
        let label = info.object("badge").text("text")
        badge = label.isEmpty || label == "投稿视频" ? (charged ? "充电专属" : nil) : label
        let duration = info.text("duration_text").isEmpty
            ? info.object("video_ts").text("duration_text") : info.text("duration_text")
        if !duration.isEmpty {
            video.duration = duration.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
        }
        if let target = URL(string: https(info.text("jump_url"))).flatMap(PostLinks.video),
           target.id == video.id {
            video.partIndex = target.partIndex
            video.resume = target.resume
        }
        self.video = video
        self.subtitle = hidden || plays != nil || danmaku != nil ? "" : subtitle
    }
}

enum PostChange {
    case publish(String, String?)
    case delete(String)

    static func likeBody(_ id: String, _ positive: Bool) throws -> Data {
        let payload: Object = ["dyn_id_str": id, "up": positive ? 1 : 2, "spmid": "333.1365.0.0"]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    func body(_ user: Int) throws -> (String, Data) {
        let path: String
        let payload: Object
        switch self {
        case .publish(let content, let original):
            var draft = SocialDraft()
            draft.text = content
            return (
                "/x/dynamic/feed/create/dyn",
                try draft.payload(user: user, original: original, pictures: [], card: nil)
            )
        case .delete(let id):
            path = "/x/dynamic/feed/operate/remove"
            payload = ["dyn_id_str": id]
        }
        return (path, try JSONSerialization.data(withJSONObject: payload))
    }
}

@MainActor final class PostModel: ObservableObject {
    static let likeChanges = PassthroughSubject<(library: Library, id: String, liked: Bool), Never>()
    private let api: BiliService
    init(api: BiliService = .shared) {
        self.api = api
    }

    private(set) var version = 0
    var visiblePost: String?
    private(set) var topRevision = 0
    @Published private(set) var newCount = 0
    @Published private(set) var searchTerm = ""
    private var searchPage = 0
    private var newIDs = Set<String>()
    func revealNewPosts() {
        newIDs.removeAll()
        newCount = 0
        visiblePost = nil
        topRevision &+= 1
        objectWillChange.send()
    }
    func findPosts(_ term: String, mid: Int?) async {
        guard !busy, mid != nil || selectedCreator != nil else { return }
        searchTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        keyword = ""
        items = []
        cursor = ""
        searchPage = 0
        await load(mid: mid, reset: true)
    }
    func endSearch() { searchTerm = ""; searchPage = 0 }
    func checkNew() async {
        guard !busy, topic == nil, initialID == nil, searchTerm.isEmpty, !items.isEmpty else { return }
        let origin = version
        do {
            let data = try await api.socialFeed(tab: tab, creator: selectedCreator?.mid)
            guard !Task.isCancelled, origin == version else { return }
            let known = Set(items.map(\.id))
            let fresh = data.items("items").map { $0.text("id_str") }.filter { !$0.isEmpty && !known.contains($0) }
            newIDs.formUnion(fresh)
            newCount = newIDs.count
        } catch { if !Task.isCancelled { self.error = "检查新动态失败 · " + error.localizedDescription } }
    }
    func openLatest(mid: Int?) async {
        if !newIDs.isSubset(of: Set(items.map(\.id))) {
            await load(mid: mid, reset: true, incremental: true, restoring: true)
            if error != nil || Task.isCancelled { return }
        }
        revealNewPosts()
    }
    @Published var items = [Post]() { didSet { version &+= 1 } }
    @Published var more = false
    @Published var pageError: String?
    @Published var cursor = ""
    // A cached tail owns its own continuation until a newly fetched page overlaps it.
    private struct Tail {
        var ids: Set<String>
        var next: String
        var more: Bool
        var countNew: Bool
    }
    private var tails = [Tail]()
    private var retainedTail: Tail? { tails.last }
    var gapBefore: String? { gapBefore(in: items) }
    func gapBefore(in rows: [Post]) -> String? {
        guard let tail = retainedTail else { return nil }
        return rows.first { tail.ids.contains($0.id) }?.id
    }
    @Published var busy = false
    @Published var error: String?
    @Published var keyword = ""
    @Published var commentRevision = 0
    @Published var fullBody: PostReading?
    @Published var fullError: String?
    struct Editor: Identifiable {
        let id = UUID()
        var original: Post?
        var editing: Post?
    }
    @Published var editor: Editor?
    @Published var layoutDraft: SocialLayoutDraft?
    @Published var change: PostControl?
    @Published var confirmChange = false
    @Published var removal: Post?
    @Published var confirm = false
    @Published var lookup = false
    lazy var creators = SocialPeoplePage(api: api)
    @Published private(set) var selectedCreator: CommunityRow?
    func selectCreator(_ creator: CommunityRow?) async {
        // A second click may arrive while the first creator page is loading.
        if busy {
            for await loading in $busy.values where !loading { break }
        }
        guard !Task.isCancelled, !busy, creator?.mid != selectedCreator?.mid else { return }
        selectedCreator = creator
        endSearch()
        keyword = ""
        cursor = ""
        items = []
        await load(mid: nil, reset: true)
    }
    @Published var filters = false
    @Published var readingTopic: SocialTarget?
    @Published var tribe: SocialTarget?
    @Published var poll: Post?
    @Published var topic: SocialTarget?
    @Published var sorts = [Object]()
    @Published var sort = 0
    @Published var foldedTopic: String?
    @Published var header: Object = [:]
    @Published var tab = "all"
    var initialID: String?
    func unfoldTopic() async {
        guard !busy, let topic, foldedTopic != nil else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let result = try await BiliService.shared.request(
                "/x/topic/web/details/fold", ["topic_id": topic.id, "sort_by": String(sort)]
            ).object("data").object("topic_card_list")
            try Task.checkCancellation()
            var ids = Set(items.map(\.id))
            items += result.items("items").compactMap { Post($0.object("dynamic_card_item")) }.filter {
                ids.insert($0.id).inserted
            }
            foldedTopic = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private struct FeedRequest: Hashable {
        let mid: Int?
        let tab: String
        let creator: Int?
        let offset: String
        var term = ""
        var page = 1

        func read(_ api: BiliService) async throws -> (Object, [Post]) {
            let data: Object
            if !term.isEmpty, let owner = mid ?? creator {
                data = try await api.request("/x/polymer/web-dynamic/v1/feed/space/search",
                    ["host_mid":String(owner), "offset":offset, "page":String(page), "keyword":term,
                     "features":SocialFeed.features, "web_location":"333.1387"],
                    referer:"https://space.bilibili.com/\(owner)/dynamic").object("data")
            } else { data = try await api.socialFeed(mid: mid, tab: tab, cursor: offset, creator: creator) }
            return (data, try await SocialDecode.posts(data.items("items")))
        }
    }
    private let preview = PageBuffer<(Object, [Post])>()
    func discardPreview() { preview.cancel() }
    private func request(_ mid: Int?, reset: Bool) -> FeedRequest {
        FeedRequest(mid: mid, tab: tab, creator: selectedCreator?.mid, offset: reset ? "" : cursor, term: searchTerm, page: reset ? 1 : searchPage + 1)
    }

    // Only the scrolling feed uses a cursor. Topics and full posts have
    // separate requests, and cannot consume a feed preview.
    @discardableResult func prepareFeed(mid: Int?, first: Bool = false) -> PageWarmup? {
        guard !busy, initialID == nil, topic == nil, first || more else { return nil }
        let input = request(mid, reset: first)
        return preview.prepare(key: input) { [api] _ in try await input.read(api) }
    }

    func load(mid: Int?, reset: Bool, incremental: Bool = false, restoring: Bool = false) async {
        guard !busy, reset || more else { return }
        busy = true
        error = nil
        pageError = nil
        defer { busy = false }
        do {
            if reset && !incremental {
                more = false
                foldedTopic = nil
            }
            var params = ["features": SocialFeed.features]
            if !reset && !cursor.isEmpty { params["offset"] = cursor }
            let data: Object
            let decoded: [Post]
            if let id = initialID {
                data = try await api.socialDetail(id)
                decoded = try await SocialDecode.posts([data.object("item")])
            } else if let topic {
                if reset {
                    header = [:]
                    do {
                        header = try await api.request(
                            "/x/topic/web/details/top", ["topic_id": topic.id, "source": "Web"],
                            host: "app.bilibili.com"
                        ).object("data").object("top_details").object("topic_item")
                    } catch { if !Task.isCancelled { self.error = "话题资料 · " + error.localizedDescription } }
                }
                params["topic_id"] = topic.id
                params["sort_by"] = String(sort)
                params["page_size"] = "20"
                params["source"] = "Web"
                data = try await api.request("/x/polymer/web-dynamic/v1/feed/topic", params).object("data").object(
                    "topic_card_list")
                let raw = data.items("items").map { $0.object("dynamic_card_item") }
                decoded = try await SocialDecode.posts(raw)
                try Task.checkCancellation()
                if let card = data.items("items").first(where: { !$0.object("fold_card_item").isEmpty }) {
                    let label = card.object("fold_card_item").text("fold_desc")
                    foldedTopic = label.isEmpty ? "展开折叠的讨论" : label
                }
                if reset {
                    let config = data.object("topic_sort_by_conf")
                    sorts = config.items("all_sort_by")
                    sort = config.int("show_sort_by")
                }
            } else {
                if reset, mid == nil, creators.items.isEmpty || !items.isEmpty {
                    // Loading the people strip must not delay the first post.
                    Task { [creators] in await creators.load(nil, reset: true, preserveTail: true) }
                }
                let input = request(mid, reset: reset)
                (data, decoded) = try await preview.value(key: input) { try await input.read(api) }
            }
            try Task.checkCancellation()
            if let id = initialID {
                guard let post = decoded.first, post.id == id else { throw ClientError("动态不存在或不可见") }
                // The summary uses feed thumbnails. Resolve the reading layout
                // before publishing the post so its first frame uses the final grid.
                do {
                    var article = try await api.socialArticle(post, source: data.object("item"))
                    try await article?.sizeOpeningPicture()
                    try Task.checkCancellation()
                    fullBody = article
                    fullError = nil
                } catch {
                    try Task.checkCancellation()
                    fullBody = nil
                    fullError = "以下为摘要，完整图文暂时不可用 · " + error.localizedDescription
                }
            }
            var ids = reset ? Set<String>() : Set(items.map(\.id))
            let added = decoded.filter { ids.insert($0.id).inserted }
            func commitHead(_ batch: [Post]) {
                guard reset else { return }
                if !restoring {
                    visiblePost = nil
                    topRevision &+= 1
                    newIDs.removeAll()
                } else if incremental && searchTerm.isEmpty {
                    newIDs.formUnion(Set(batch.map(\.id)).subtracting(items.map(\.id)))
                }
                newCount = newIDs.count
            }
            if !searchTerm.isEmpty { searchPage = reset ? 1 : searchPage + 1 }
            if incremental, searchTerm.isEmpty, !items.isEmpty, topic == nil, initialID == nil, data.int("has_more") == 1 {
                let tail = Tail(ids: Set(items.map(\.id)), next: cursor, more: more, countNew: restoring)
                var batch = added
                var next = data.text("offset")
                var visited = Set<String>()
                var reached = !tail.ids.isDisjoint(with: ids)
                // Bridge a normal missed page during refresh. For long absences,
                // continue from the visible gap rather than blocking first paint.
                if !reached, !next.isEmpty, visited.insert(next).inserted {
                    let extra = FeedRequest(mid: mid, tab: tab, creator: selectedCreator?.mid, offset: next)
                    let (page, rows) = try await extra.read(api)
                    try Task.checkCancellation()
                    batch += rows.filter { ids.insert($0.id).inserted }
                    reached = !tail.ids.isDisjoint(with: ids)
                    next = page.int("has_more") == 1 ? page.text("offset") : ""
                    if !reached, visited.contains(next) { throw ClientError("动态分页位置没有前进，请重新刷新") }
                }
                commitHead(batch)
                let end = items.prefix(batch.count).lastIndex { ids.contains($0.id) }
                let old = items.dropFirst(end.map { $0 + 1 } ?? 0).filter { !ids.contains($0.id) }
                if reached {
                    items = batch + old
                } else if next.isEmpty {
                    items = batch
                    cursor = ""
                    more = false
                    tails.removeAll()
                } else {
                    items = batch + old
                    tails.append(tail)
                    cursor = next
                    more = true
                }
                return
            }
            if !reset, let tail = retainedTail {
                let reached = decoded.contains { tail.ids.contains($0.id) }
                let boundary = items.firstIndex { tail.ids.contains($0.id) } ?? items.endIndex
                if !reached && data.int("has_more") == 1 && (data.text("offset").isEmpty || data.text("offset") == cursor) {
                    throw ClientError("动态分页位置没有前进")
                }
                if tail.countNew && !newIDs.isEmpty {
                    newIDs.formUnion(added.map(\.id))
                    newCount = newIDs.count
                }
                items.insert(contentsOf: added, at: boundary)
                if reached {
                    cursor = tail.next
                    more = tail.more
                    tails.removeLast()
                } else {
                    let next = data.text("offset")
                    if data.int("has_more") == 1, !next.isEmpty {
                        cursor = next
                    } else {
                        items.removeAll { tail.ids.contains($0.id) }
                        tails.removeAll()
                        more = false
                        cursor = ""
                    }
                }
                return
            }
            let continuation = data.text("offset")
            if !reset && data.int("has_more") == 1 && (continuation.isEmpty || continuation == cursor) {
                throw ClientError("动态分页位置没有前进，请刷新列表")
            }
            if reset {
                commitHead(added)
                tails.removeAll()
                items = added
                cursor = ""
            } else {
                items += added
            }
            more = data.int("has_more") == 1 && !continuation.isEmpty
            cursor = continuation
        } catch {
            guard !Task.isCancelled else { return }
            if reset { self.error = error.localizedDescription } else { pageError = error.localizedDescription }
        }
    }

    func applyLike(_ id: String, liked: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].liked != liked else { return }
        var post = items[index]
        post.liked = liked
        post.likeCount = max(0, post.likeCount + (liked ? 1 : -1))
        items[index] = post
    }

    func submit(_ change: PostChange, library: Library, mid: Int?) {
        guard let user = library.account?.mid else {
            library.showLogin = true
            return
        }
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let (path, data) = try change.body(user)
                _ = try await BiliService.shared.request(
                    path, ["platform": "web"], referer: "https://t.bilibili.com/", user: user, json: data)
                guard user == library.account?.mid else { return }
                switch change {
                case .publish:
                    busy = false
                    await load(mid: mid, reset: true)
                case .delete(let id): items.removeAll { $0.id == id }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
