import SwiftUI

enum ArticlePart {
    case paragraph(String)
    case heading(String)
    case image(String)
    case code(String)
    case reference(ArticleReference)
    case clip(String, String)
    case divider
    case gallery([String])
    case styled(ArticleLine)
    case table([[String]])
}

struct CatalogArticle {
    let title: String
    let author: String
    let avatar: String
    let mid: Int
    let dynamic: String
    let collection: Int
    let views: Int
    let replies: Int
    let replyID: Int
    let replyType: Int
    let publication: Int
    var body = [ArticlePart]()
    var aspectRatios = [String: Double]()
    var pictureWidths = [String: Int]()
    static func plain(_ text: String) -> String {
        let line = text.replacingOccurrences(
            of: #"(?i)<(?:br\s*/?|/p|/div|/h[1-6])>"#, with: "\n", options: .regularExpression)
        return line.replacingOccurrences(of: #"</?[a-zA-Z][^>]*>"#, with: "", options: .regularExpression)
            .decodingHTMLEntities()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    init(_ row: Object) throws {
        title = row.text("title").decodingHTMLEntities()
        let owner = row.object("author")
        author = owner.text("name")
        mid = owner.int("mid")
        avatar = https(owner.text("face"))
        dynamic = row.text("dyn_id_str")
        collection = row.object("list").int("id")
        views = row.object("stats").int("view")
        replies = row.object("stats").int("reply")
        replyType = row.int("reply_type")
        replyID = row.int("reply_id")
        publication = row.int("publish_time")
        let opus = row.object("opus").object("content").items("paragraphs")
        if !opus.isEmpty { richParagraphs(opus) }
        if body.isEmpty && !row.items("ops").isEmpty { operations(row.items("ops")) }
        if body.isEmpty && !row.text("content").isEmpty { body = try ArticleHTML(row.text("content")).body }
        guard !body.isEmpty else { throw ClientError("当前专栏未提供可显示的正文") }
    }
}

extension BiliService {
    fileprivate func articleContent(_ opus: String) async throws -> (
        fallback: Int, article: CatalogArticle?, status: Object
    ) {
        let response = try await catalogOpus(opus)
        try Task.checkCancellation()
        let fallback = response.object("fallback").int("id")
        if fallback > 0 { return (fallback, nil, [:]) }
        let status =
            response.object("item").items("modules").first { $0["module_stat"] is Object }?.object("module_stat")
            ?? [:]
        return (0, try CatalogArticle.opus(response), status)
    }
    func catalogArticle(_ id: Int) async throws -> CatalogArticle {
        let data = try await request(
            "/x/article/view", ["id": String(id), "gaia_source": "main_web", "web_location": "333.976"], signed: true,
            referer: "https://www.bilibili.com/read/cv\(id)"
        ).object("data")
        return try CatalogArticle(data)
    }
}

struct ArticleReaction {
    let active: Bool
    init?(_ status: Object) {
        guard ["forbidden", "disabled", "hidden"].allSatisfy({ status.int($0) == 0 }),
            let value = Int(status.text("status")), value == 0 || value == 1
        else { return nil }
        active = value == 1
    }
    static func favoriteRequest(_ id: String, remove: Bool) throws -> Data {
        guard let numeric = UInt64(id), numeric > 0 else { throw ClientError("图文编号无效") }
        let entity: Object = ["object_id_str": id, "type": ["biz": 2]]
        return try JSONSerialization.data(withJSONObject: ["entity": entity, "action": remove ? 4 : 3] as Object)
    }
}

@MainActor final class ArticleModel: ObservableObject {
    @Published var article: CatalogArticle?
    @Published var artwork: CatalogDetail?
    @Published var cv = 0
    @Published var error: String?
    @Published var favorite = false
    @Published var liked = false
    @Published var updating = false
    @Published var flagsLoaded = false
    @Published var allowLike = false
    @Published var allowFavorite = false
    private let api = BiliService.shared
    func load(_ aid: Int, opus: String?, account: Int?) async {
        error = nil
        article = nil
        flagsLoaded = false
        allowLike = false
        allowFavorite = false
        cv = 0
        do {
            var id = aid
            if let opus {
                let data = try await api.articleContent(opus)
                try Task.checkCancellation()
                id = data.fallback
                if let item = data.article {
                    article = item
                    let status = data.status
                    if account != nil && !item.dynamic.isEmpty && item.dynamic == opus {
                        if let thumb = ArticleReaction(status.object("like")) {
                            allowLike = true
                            liked = thumb.active
                        }
                        if let saved = ArticleReaction(status.object("favorite")) {
                            allowFavorite = true
                            favorite = saved.active
                        }
                        flagsLoaded = true
                    }
                    return
                }
            }
            let item = try await api.catalogArticle(id)
            cv = id
            try Task.checkCancellation()
            article = item
            if account != nil {
                let stats = try await api.request(
                    "/x/article/viewinfo",
                    ["id": String(id), "mobi_app": "pc", "from": "web", "gaia_source": "main_web"], signed: true
                ).object("data")
                try Task.checkCancellation()
                allowLike = !item.dynamic.isEmpty
                allowFavorite = true
                liked = stats.int("like") == 1
                favorite = stats["favorite"] as? Bool == true || stats.int("favorite") == 1
                flagsLoaded = true
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    func act(_ aid: Int, as user: Int, bookmark: Bool) async {
        guard let article, !updating, flagsLoaded, bookmark ? allowFavorite : allowLike else { return }
        updating = true
        error = nil
        defer { updating = false }
        do {
            if bookmark {
                if aid > 0 {
                    let path = "/x/article/favorites/" + (favorite ? "del" : "add")
                    _ = try await api.request(path, form: ["id": String(aid)], user: user)
                } else {
                    let data = try ArticleReaction.favoriteRequest(article.dynamic, remove: favorite)
                    _ = try await api.request(
                        "/x/community/cosmo/interface/simple_action",
                        referer: "https://www.bilibili.com/opus/" + article.dynamic, user: user, json: data)
                }
                favorite.toggle()
            } else {
                _ = try await api.request(
                    "/x/dynamic/feed/dyn/thumb", referer: "https://t.bilibili.com/", user: user,
                    json: PostChange.likeBody(article.dynamic, !liked))
                liked.toggle()
            }
        } catch { self.error = error.localizedDescription }
    }
}
// A full Opus paragraph has no album tile. Advance just this layer, so the
// surrounding text and the scroll position stay put as its frames change.
private struct AnimatedPhoto: NSViewRepresentable {
    let poster: CGImage
    let animation: AnimatedImage
    final class Surface: NSView {
        var playback: Task<Void, Never>?
        deinit { playback?.cancel() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Surface {
        let surface = Surface()
        surface.wantsLayer = true
        surface.layer?.contentsGravity = .resizeAspect
        surface.layer?.contents = poster
        surface.playback = Task { [weak surface] in
            await animation.play(visible: { surface?.canAnimateImage == true }) { surface?.layer?.contents = $0 }
        }
        return surface
    }
    func updateNSView(_ view: Surface, context: Context) {}
}

struct CatalogPicture: View {
    let url: String
    var width = 1400
    var aspect: Double?
    var use: ImageAsset.Use = .still
    var preview: CGImage?
    @StateObject private var loader = CoverLoader()
    var body: some View {
        Group {
            if let image = loader.image {
                if let animation = loader.asset?.animation {
                    AnimatedPhoto(poster: image, animation: animation).id(ObjectIdentifier(image))
                        .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
                        .contentShape(Rectangle())
                } else {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                }
            } else if loader.unavailable {
                Button("图片加载失败，点此重试") { Task { await loader.set(url, width: width, use: use) } }
            } else if let preview {
                Image(decorative: preview, scale: 1).resizable().scaledToFit()
            } else if let aspect {
                RoundedRectangle(cornerRadius: 7).fill(.quaternary.opacity(0.5)).aspectRatio(
                    aspect, contentMode: .fit)
            } else {
                ProgressView().frame(minHeight: 75)
            }
        }.task(id: "\(url)@\(width)" + use.rawValue) { await loader.set(url, width: width, use: use) }
    }
}
struct ArticleView: View {
    @ObservedObject var library: Library
    let aid: Int
    var opusID: String? = nil
    @StateObject private var model = ArticleModel()
    @AppStorage("articleFontSize") private var size = 17.0
    var body: some View {
        VStack {
            if let item = model.article {
                HStack {
                    AuthorLink(library: library, mid: item.mid, avatar: item.avatar, name: item.author)
                    Spacer()
                    if item.collection > 0 {
                        Button("文集") { library.show(.catalogLink(.articles, "rl\(item.collection)")) }
                    }
                    if item.replyID > 0 || model.cv > 0 {
                        Button("评论 \(item.replies)") {
                            library.show(
                                .repliesFor(
                                    item.replyType > 0 ? item.replyType : 12,
                                    item.replyID > 0 ? item.replyID : model.cv, item.title))
                        }
                    }
                    if let opusID { Button("动态详情") { library.show(.dynamicDetail(opusID)) } }
                    if let account = library.account?.mid {
                        if model.allowLike {
                            Button(model.liked ? "已赞" : "点赞") {
                                Task { await model.act(model.cv, as: account, bookmark: false) }
                            }.foregroundStyle(Color.reaction(model.liked)).disabled(model.updating || !model.flagsLoaded)
                        }
                        if model.allowFavorite {
                            Button(model.favorite ? "取消收藏" : "收藏") {
                                Task { await model.act(model.cv, as: account, bookmark: true) }
                            }.foregroundStyle(Color.reaction(model.favorite)).disabled(model.updating || !model.flagsLoaded)
                        }
                    }
                    Stepper("字号", value: $size, in: 13...30, step: 1).pointerHighlight().labelsHidden().help("调节字号")
                    if let link = shareURL {
                        ShareLink(item: link).labelStyle(.iconOnly)
                    }
                }.padding(.horizontal, 16)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 15) {
                        Text(item.title).font(.title.bold())
                        HStack {
                            if item.views > 0 { Text("\(countText(item.views)) 阅读") }
                            if item.publication > 0 {
                                Text(
                                    Date(timeIntervalSince1970: Double(item.publication)).formatted(
                                        date: .long, time: .shortened))
                            }
                        }.font(.callout).foregroundStyle(.secondary)
                        ForEach(item.body.indices, id: \.self) { i in part(item.body[i]) }
                    }.padding(24).textSelection(.enabled)
                }
            } else if model.error == nil {
                ProgressView().frame(maxHeight: .infinity)
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red)
                Button("重新载入") { Task { await model.load(aid, opus: opusID, account: library.account?.mid) } }
            }
            if model.article == nil, model.error != nil, let link = shareURL {
                Button("查看站点原文") { library.show(.web("原文", link)) }
                if let opusID { Button("动态详情") { library.show(.dynamicDetail(opusID)) } }
            }
        }.padding(.vertical, 10).childWindow("专栏图片", item: $model.artwork) { detail in
            CatalogDetailView(library: library, detail: detail)
        }
        .articleNavigation(library: library, dynamic: model.article?.dynamic ?? "")
        .task(id: "\(aid)/\(opusID ?? "")/\(library.account?.mid ?? 0)") {
            await model.load(aid, opus: opusID, account: library.account?.mid)
        }
    }
    private var shareURL: URL? {
        if let opusID { return URL(string: "https://www.bilibili.com/opus/" + opusID) }
        return URL(string: "https://www.bilibili.com/read/cv" + String(aid))
    }
    private func photo(_ url: String, width: Int = 1400) -> some View {
        CatalogPicture(url: url, width: width, aspect: model.article?.aspectRatios[url],
                       use: model.article?.dynamic.isEmpty == false ? .picture : .still).frame(maxWidth: .infinity)
            .pointerHighlight().onTapGesture {
                model.artwork = .artwork(model.article?.title ?? "专栏图片", url)
            }.help("预览或保存图片")
    }
    @ViewBuilder func part(_ entry: ArticlePart) -> some View {
        switch entry {
        case .image(let url): photo(url)
        case .gallery(let urls):
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 8)], spacing: 8) {
                ForEach(urls.indices, id: \.self) { index in photo(urls[index], width: 520) }
            }
        case .styled(let line): ArticleLineView(line: line, size: size).equatable()
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(rows.indices, id: \.self) { i in
                        GridRow {
                            ForEach(rows[i].indices, id: \.self) { j in
                                Text(rows[i][j]).font(.system(size: size - 1, weight: i == 0 ? .semibold : .regular))
                                    .fixedSize().padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                    .border(.quaternary)
                            }
                        }.background(.quaternary.opacity(i == 0 ? 0.6 : 0))
                    }
                }
            }.background { VerticalScrollRelay() }
        case .paragraph(let text): Text(text).font(.system(size: size)).lineSpacing(6)
        case .heading(let text): Text(text).font(.system(size: size + 4, weight: .semibold))
        case .code(let text):
            Text(text).font(.system(size: size - 2, design: .monospaced)).padding(12).background(
                .quaternary, in: .rect(cornerRadius: 8))
        case .clip(let bv, let title):
            Button(title) {
                library.open(Video(id: bv, title: title))
            }
        case .reference(let card): ArticleReferenceView(card: card)
        case .divider: Divider()
        }
    }
}

@MainActor private final class ArticleNavigationModel: ObservableObject {
    @Published var poll: Post?
}
private struct ArticleNavigation: ViewModifier {
    let library: Library
    let dynamic: String
    @StateObject private var model = ArticleNavigationModel()
    func body(content: Content) -> some View {
        content
            .childWindow("投票详情", item: $model.poll) { post in
                SocialChild(title: "投票详情") { SocialVote(library: library, post: post) }
            }
            .environment(
                \.openURL,
                OpenURLAction { url in
                    if url.scheme == "piliplus-photos" {
                        library.openPostPhotos(url)
                        return .handled
                    }
                    if url.scheme == "piliplus-vote", let number = Int(url.lastPathComponent), number > 0 {
                        let additional: Object = ["vote": ["vote_id": number]]
                        let dynamic: Object = ["module_dynamic": ["additional": additional]]
                        let source = self.dynamic
                        model.poll = Post(["id_str": source.isEmpty ? "0" : source, "modules": dynamic])
                        return .handled
                    }
                    if let video = Video.pgc(url.absoluteString) {
                        library.open(video)
                        return .handled
                    }
                    if let route = CatalogKind.route(url.absoluteString) {
                        library.show(route)
                        return .handled
                    }
                    if let action = SocialLink(url.absoluteString) {
                        action.open(library)
                        return .handled
                    }
                    if url.scheme == "https", url.host == "live.bilibili.com", let room = Int(url.lastPathComponent),
                        room > 0
                    {
                        library.open(Video(id: "live:\(room)", title: "直播间"))
                        return .handled
                    }
                    if url.scheme == "https", url.host == "mall.bilibili.com" {
                        library.show(.web("会员购", url))
                        return .handled
                    }
                    return url.scheme == "https" ? .systemAction : .discarded
                }
            )

    }
}
extension View {
    func articleNavigation(library: Library, dynamic: String) -> some View {
        modifier(ArticleNavigation(library: library, dynamic: dynamic))
    }
}
