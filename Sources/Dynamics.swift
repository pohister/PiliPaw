import SwiftUI

extension PostModel {
    func setTopic(_ target: SocialTarget?, mid: Int?) {
        topic = target
        endSearch()
        keyword = ""
        sort = 0
        sorts = []
        items = []
        more = false
        Task { await load(mid: mid, reset: true) }
    }
    func changeTopic(like: Bool, user: Int) {
        guard let topic, !busy else { return }
        let key = like ? "is_like" : "is_fav"
        let previous = header.int(key) == 1
        let path = like ? "/x/topic/like" : "/x/topic/fav/sub/" + (previous ? "cancel" : "add")
        var fields = ["topic_id": topic.id]
        if like {
            fields["up_mid"] = "\(user)"
            fields["business"] = "topic"
            fields["action"] = previous ? "cancel_like" : "like"
        }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                _ = try await BiliService.shared.request(path, form: fields, user: user)
                header[key] = previous ? 0 : 1
            } catch { self.error = error.localizedDescription }
        }
    }
    func toggleReserve(_ post: Post, user: Int) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let payload: Object = [
                    "reserve_id": post.reserve.int("rid"), "cur_btn_status": post.reserveStatus,
                    "dynamic_id_str": post.id, "reserve_total": post.total,
                ]
                let data = try await BiliService.shared.request(
                    "/x/dynamic/feed/reserve/click", user: user, json: JSONSerialization.data(withJSONObject: payload)
                ).object("data")
                if let index = items.firstIndex(where: { $0.id == post.id }) {
                    items[index].reserveStatus = data.int("final_btn_status")
                    items[index].total = data.int("reserve_update")
                    items[index].reserved = data.int("final_btn_status") == post.reserve.object("button").int("type")
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct DynamicView: View {
    @ObservedObject var library: Library
    let mid: Int?
    let initialID: String?
    let startAtComments: Bool
    let initialTopic: SocialTarget?
    let isFollowingFeed: Bool
    @StateObject var model: PostModel

    init(
        library: Library, mid: Int?, initialID: String? = nil, initialTopic: SocialTarget? = nil,
        following: PostModel? = nil, startAtComments: Bool = false
    ) {
        self.library = library
        self.mid = mid
        self.initialID = initialID
        self.startAtComments = startAtComments
        self.initialTopic = initialTopic
        isFollowingFeed = following != nil
        _model = StateObject(wrappedValue: following ?? PostModel(api: library.api))
    }
    @AppStorage("regex.banWordForDyn") private var useRegex = false
    @AppStorage("banWordForDyn") private var words = ""
    @AppStorage("antiGoodsDyn") private var hideGoods = false
    @AppStorage("showDynDispute") private var disputes = false
    @AppStorage("showDynInteraction") private var interactions = true
    @AppStorage("defaultDynamicType") private var defaultType = "all"
    @AppStorage("dynamicUnread") private var unread = true
    @AppStorage("dynamicCheckMinutes") private var checkMinutes = 0
    @AppStorage("incognito") private var privateMode = false

    private static let categories = [("all", "全部"), ("video", "视频"), ("article", "专栏"), ("pgc", "番剧")]
    private func selectCategory(_ kind: String) {
        guard !model.busy, model.tab != kind else { return }
        model.tab = kind
        model.items = []
        Task { await model.load(mid: mid, reset: true) }
    }

    @StateObject private var projection = SocialProjection<Post>()
    var criteria: SocialProjectionKey {
        if initialID != nil { return SocialProjectionKey(version: model.version) }
        return SocialProjectionKey(
            version: model.version, words: words, search: model.keyword, regex: useRegex, hideGoods: hideGoods)
    }

    @ViewBuilder var toolbar: some View {
        HStack {
            if let topic = model.topic {
                if initialTopic == nil {
                    Button("返回") { model.setTopic(nil, mid: mid) }.keyboardShortcut(.cancelAction)
                }
                Text("#" + topic.name).font(.headline).lineLimit(1)
                if !model.sorts.isEmpty {
                    Picker(
                        "排序",
                        selection: Binding(
                            get: { model.sort },
                            set: { value in
                                model.sort = value
                                Task { await model.load(mid: mid, reset: true) }
                            })
                    ) {
                        ForEach(model.sorts.indices, id: \.self) { i in
                            Text(model.sorts[i].text("sort_name")).tag(model.sorts[i].int("sort_by"))
                        }
                    }.pointerHighlight().labelsHidden().frame(width: 100)
                }
                if let user = library.account?.mid, !model.header.isEmpty {
                    let favorite = model.header.int("is_fav") == 1
                    let liked = model.header.int("is_like") == 1
                    Button(favorite ? "取消收藏" : "收藏话题") {
                        model.changeTopic(like: false, user: user)
                    }.foregroundStyle(Color.reaction(favorite))
                    Button(liked ? "取消赞" : "赞话题") {
                        model.changeTopic(like: true, user: user)
                    }.foregroundStyle(Color.reaction(liked))
                }
            } else if let creator = model.selectedCreator {
                Button { Task { await model.selectCreator(nil) } } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: creator.title).lineLimit(1)
                        Image(systemName: "xmark.circle.fill")
                    }
                }.frame(maxWidth: 148, alignment: .leading).help("返回全部关注")
                    .keyboardShortcut(.cancelAction)
            } else if mid == nil {
                Picker(
                    "分类",
                    selection: Binding(
                        get: { model.tab },
                        set: selectCategory)
                ) {
                    ForEach(Self.categories, id: \.0) { option in Text(option.1).tag(option.0) }
                }.pointerHighlight().labelsHidden().frame(width: 95)
            }
            if model.topic == nil && (mid != nil || model.selectedCreator != nil) {
                if !model.searchTerm.isEmpty {
                    Button(model.searchTerm, systemImage: "xmark.circle") { Task { await model.findPosts("", mid: mid) } }
                        .lineLimit(1).frame(maxWidth: 140).help("退出搜索 · " + model.searchTerm)
                }
                LocalSearchField("搜索此 UP 的动态", text: $model.keyword) {
                    model.keyword = ""
                    if !model.searchTerm.isEmpty { Task { await model.findPosts("", mid: mid) } }
                }.pointerHighlight()
                    .onSubmit { Task { await model.findPosts(model.keyword, mid: mid) } }
                Button("搜索全部动态", systemImage: "magnifyingglass") { Task { await model.findPosts(model.keyword, mid: mid) } }
                    .labelStyle(.iconOnly)
            } else {
                LocalSearchField("筛选已加载的动态", text: $model.keyword).pointerHighlight()
            }
            if isFollowingFeed && unread && model.newCount > 0 {
                Button("\(model.newCount) 条新动态", systemImage: "arrow.up") {
                    Task { await model.openLatest(mid: mid) }
                }.fixedSize().tint(.bili)
            }
            Button("话题") { model.lookup = true }
            Button("动态设置", systemImage: "line.3.horizontal.decrease.circle") { model.filters = true }.labelStyle(
                .iconOnly
            ).help("动态过滤和显示设置")
                .popover(isPresented: $model.filters) { SocialFeedPreferences().padding().frame(width: 340) }
            if library.account != nil && (mid == nil || library.account?.mid == mid) {
                Button("发动态", systemImage: "square.and.pencil") {
                    model.editor = .init()
                }.hoverButtons(.borderedProminent)
            }
            if !isFollowingFeed {
                Button("刷新", systemImage: "arrow.clockwise") { Task { await model.load(mid: mid, reset: true) } }
                    .labelStyle(.iconOnly)
            }
        }.disabled(model.busy)
        if model.topic != nil && !model.header.text("description").isEmpty {
            Text(model.header.text("description")).foregroundStyle(.secondary).lineLimit(2)
        }
    }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Keep the large, conditional picker and topic controls out of
            // the scroll view's concrete layout type on the first visit.
            AnyView(toolbar)
            if isFollowingFeed, model.topic == nil, let owner = library.account?.mid {
                FollowingCreators(library: library, model: model, people: model.creators, owner: owner)
            }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if model.busy && model.items.isEmpty { ProgressView().controlSize(.small) }
        }
    }
    @ViewBuilder private var detailPage: some View {
        if let post = model.items.first {
            ScrollViewReader { reader in
                ContentReplies(library: library, type: post.commentType, oid: post.commentID,
                               revision: model.commentRevision, refreshPost: refreshDetail,
                               startAtComments: startAtComments) {
                    if let error = model.error { Text(error).foregroundStyle(.red) }
                    postHeader(post)
                    postBody(post)
                    postFooter(post) { reader.scrollTo(DiscussionAnchor.comments, anchor: .top) }
                }
                .onChange(of: model.topRevision) { reader.scrollTo(DiscussionAnchor.top, anchor: .top) }
            }
        } else if let error = model.error {
            FailureView(message: error, retry: refreshDetail)
        } else if model.busy || model.initialID == nil {
            ProgressView(startAtComments ? "正在读取评论…" : "正在读取动态…")
        } else {
            Text("暂无动态").foregroundStyle(.secondary)
        }
    }

    @StateObject private var toolbarVisibility = FeedToolbarMaterial.Visibility()
    private var restoredPosition = State(initialValue: false)

    private var prepareNext: PageTrigger.Prepare? {
        guard model.topic == nil else { return nil }
        return { model.prepareFeed(mid: mid) }
    }

    #if SCROLL_CHECK
        var rowMode: ScrollRowMode = CommandLine.arguments.contains("--original-rows") ? .original : .albums
    #endif

    private func useNative(_ row: Post) -> Bool {
        #if SCROLL_CHECK
            if !rowMode.includes(row) { return false }
        #endif
        return TimelineCard.supports(row, owner: library.account?.mid, disputes: disputes)
    }

    private var postList: some View {
        ScrollView {
            // One stable, nonselectable row per post. A List can recalculate
            // estimated heights when the window gains focus or a row is clicked.
            LazyVStack(alignment: .leading, spacing: 12) {
                let entries = projection.visible(model.items, criteria)
                if !model.items.isEmpty && entries.isEmpty && projection.ready(criteria) {
                    Text("已加载的动态均被筛选隐藏").foregroundStyle(.secondary)
                }
                let gap = model.gapBefore(in: entries)
                ForEach(entries) { post in
                    VStack(alignment: .leading, spacing: 0) {
                        if isFollowingFeed && post.id != gap && useNative(post) {
                            TimelineCard(library: library, post: post, busy: model.busy, interactions: interactions,
                                         repost: { forward(post) }, openTopic: { model.readingTopic = $0 })
                        } else {
                            feedRow(post, beforeGap: gap == post.id)
                        }
                    }
                    .background {
                        // Only unclaimed space belongs to the post. A gesture on
                        // the row itself would also run for links and buttons.
                        Button { library.show(.dynamicDetail(post.id)) } label: {
                            Color.clear.contentShape(Rectangle())
                        }.buttonStyle(ReplyTextStyle()).accessibilityLabel("查看动态详情")
                    }
                }
                if let error = model.pageError {
                    SocialPageFailure(message: error) { Task { await model.load(mid: mid, reset: false) } }
                }
                if !model.busy, let label = model.foldedTopic {
                    Button(label) { Task { await model.unfoldTopic() } }
                }
                if !model.busy && model.items.isEmpty && model.error == nil && model.foldedTopic == nil {
                    Text("暂无动态").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .padding(.horizontal, isFollowingFeed ? 16 : 0)
            .scrollTargetLayout(isEnabled: isFollowingFeed)
            .id(DiscussionAnchor.top)
        }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { ids in
            if isFollowingFeed, let first = ids.first { model.visiblePost = first }
        }
        .automaticPaging(
            id: "\(library.account?.mid ?? 0)/\(mid ?? model.selectedCreator?.mid ?? 0)/\(model.topic?.id ?? "")/\(model.tab)/\(model.sort)",
            more: model.more, busy: model.busy || !projection.ready(criteria),
            error: model.pageError,
            prepare: prepareNext
        ) { Task { await model.load(mid: mid, reset: false) } }
    }

    @ViewBuilder private var feed: some View {
        if isFollowingFeed {
            GeometryReader { viewport in
                postList
                    .overlay {
                        if model.topic == nil, model.selectedCreator == nil {
                            SocialTabSwipe { direction in
                                let categories = Self.categories
                                guard let index = categories.firstIndex(where: { $0.0 == model.tab }),
                                      categories.indices.contains(index + direction) else { return }
                                selectCategory(categories[index + direction].0)
                            }
                        }
                    }
                    .onScrollGeometryChange(for: CGFloat.self) {
                        min(12, max(0, $0.contentOffset.y + $0.contentInsets.top))
                    } action: { _, distance in
                        toolbarVisibility.scrolled(to: distance)
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        controls.padding(.horizontal).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background { VerticalScrollRelay() }
                            .background {
                                GeometryReader { header in
                                    let top = viewport.safeAreaInsets.top
                                    FeedToolbarMaterial(visibility: toolbarVisibility)
                                        .frame(height: top + header.size.height + FeedToolbarMaterial.reach)
                                        .offset(y: -top)
                                        .allowsHitTesting(false).accessibilityHidden(true)
                                }
                            }
                    }
            }
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .scrollEdgeEffectHidden(true, for: .top)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                controls
                postList
                    .pullToRefresh(id: [String(mid ?? 0), model.topic?.id ?? "", model.tab, String(model.sort)],
                                   enabled: !model.busy, action: refreshFeed)
            }.padding()
        }
    }

    var body: some View {
        Group {
            // Don't instantiate a detail window's generic reply tree on a feed visit.
            if initialID != nil { AnyView(detailPage) }
            else {
                ScrollViewReader { reader in
                    feed
                        .onAppear {
                            // An attached timeline already has its exact within-row offset.
                            guard isFollowingFeed, !restoredPosition.wrappedValue else { return }
                            restoredPosition.wrappedValue = true
                            if let id = model.visiblePost { reader.scrollTo(id, anchor: .top) }
                        }
                        .onChange(of: model.topRevision) { reader.scrollTo(DiscussionAnchor.top, anchor: .top) }
                }
            }
        }.task {
            guard !isFollowingFeed else { return }
            if model.items.isEmpty { model.tab = defaultType }
            model.initialID = initialID
            if model.topic == nil { model.topic = initialTopic }
            await model.load(mid: mid, reset: true)
        }
        .preference(key: PanelControls.self, value: .init(refresh: isFollowingFeed ? nil : refreshFeed))
        .articleNavigation(library: library, dynamic: initialID ?? "")
        .task(id: criteria) { await projection.refresh(model.items, criteria) }
        .task(id: [String(checkMinutes), String(unread), String(privateMode), library.section.rawValue]) {
            guard isFollowingFeed && unread && checkMinutes > 0 && !privateMode else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(Double(checkMinutes) * 60)) } catch { return }
                if library.following === model && library.section == .subscriptions && NSApplication.shared.isActive {
                    await model.checkNew()
                }
            }
        }
        .onReceive(library.commentsChanged) { change in
            if let i = model.items.firstIndex(where: { $0.commentType == change.type && $0.commentID == change.oid }) {
                model.items[i].commentCount = max(0, model.items[i].commentCount + change.delta)
            }
        }
        .onReceive(PostModel.likeChanges) { change in
            if change.library === library && model !== library.following {
                model.applyLike(change.id, liked: change.liked)
            }
        }
        .confirmationDialog("确定删除这条动态？", isPresented: $model.confirm, presenting: model.removal) { post in
            Button("删除动态", role: .destructive) { model.submit(.delete(post.id), library: library, mid: mid) }
        } message: { post in
            Text(post.text).lineLimit(3)
        }
        .confirmationDialog("确认修改动态？", isPresented: $model.confirmChange, presenting: model.removal) { post in
            if let action = model.change {
                Button(action.title) { model.apply(action, post: post, library: library) }
            }
        } message: { post in
            Text(post.text).lineLimit(3)
        }
        .onChange(of: library.account?.mid) { _, _ in
            model.layoutDraft = nil
            model.editor = nil
        }
        .childWindow("修订动态", item: $model.layoutDraft) { draft in
            if library.account?.mid == draft.owner {
                SocialLayoutEditor(library: library, draft: draft, refreshed: {
                    Task { await model.load(mid: mid, reset: true) }
                }) {
                    library.flash("新动态已提交，原动态保持不变")
                    Task { await model.load(mid: mid, reset: true) }
                }
            }
        }
        .childWindow("动态编辑器", item: $model.editor) { draft in
            RichPostEditor(library: library, original: draft.original, topic: model.topic, editing: draft.editing) {
                library.flash("动态已提交")
                Task { await model.load(mid: mid, reset: true) }
            }
        }
        .childWindow("推荐与搜索话题", isPresented: $model.lookup) {
            SocialChild(title: "推荐与搜索话题") {
                SocialLookup(mentions: false) { tag in
                    model.lookup = false
                    model.setTopic(tag, mid: mid)
                }
            }
        }
        .childWindow("话题动态", item: $model.readingTopic) { topic in
            SocialChild(title: topic.name) { DynamicView(library: library, mid: nil, initialTopic: topic) }
        }
        .childWindow("投票详情", item: $model.poll) { post in SocialChild(title: "投票详情") { SocialVote(library: library, post: post) } }
        .childWindow("小站", item: $model.tribe) { tribe in
            SocialChild(title: tribe.name + "小站") { SocialTribe(library: library, initialID: tribe.id) }
        }
    }
    private func refreshFeed() {
        if initialID != nil { refreshDetail() }
        else { Task { await model.load(mid: mid, reset: true) } }
    }
    private func refreshDetail() {
        guard !model.busy else { return }
        model.commentRevision &+= 1
        Task { await model.load(mid: mid, reset: true) }
    }

    private func feedRow(_ post: Post, beforeGap: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if beforeGap {
                Button("载入这段时间的动态") { Task { await model.load(mid: mid, reset: false) } }
                    .disabled(model.busy)
                    .task(id: model.cursor) {
                        if model.pageError == nil { await model.load(mid: mid, reset: false) }
                    }
            }
            // Keep the row itself concrete so LazyVStack still knows that
            // each post has one child. Resolve the variable sections separately.
            AnyView(postHeader(post))
            AnyView(postBody(post))
            AnyView(postFooter(post))
            Divider().padding(.top, 3).allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func caption(_ text: String, post: Post) -> some View {
        if initialID == nil {
            Button {
                library.show(.dynamicDetail(post.id))
            } label: {
                Text(verbatim: text).multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(ReplyTextStyle()).accessibilityHint("查看动态详情")
        } else {
            Text(verbatim: text).textSelection(.enabled)
        }
    }

    private func postHeader(_ post: Post) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                PostAuthor(library: library, member: post.segment.author).frame(maxWidth: .infinity)
                if post.original != nil {
                    Label("转发", systemImage: "arrowshape.turn.up.right").allowsHitTesting(false)
                        .font(.callout).foregroundStyle(.secondary)
                }
                if post.pinned { Image(systemName: "pin.fill").allowsHitTesting(false).help("置顶") }
                if post.isPrivate { Image(systemName: "lock.fill").allowsHitTesting(false).help("仅自己可见") }
                if let tag = post.topic, tag.id != model.topic?.id {
                    Button("#" + tag.name + "#") { model.readingTopic = tag }
                        .buttonStyle(.plain).foregroundStyle(.blue).lineLimit(1)
                }
                if let tribe = post.tribe {
                    if initialID == nil { caption(tribe.name + "小站", post: post).foregroundStyle(.secondary) }
                    else { Button(tribe.name + "小站") { model.tribe = tribe } }
                }
            }
            if disputes && !post.metadata.dispute.isEmpty {
                Label(post.metadata.dispute, systemImage: "exclamationmark.triangle").font(.callout)
                    .foregroundStyle(.orange).allowsHitTesting(false)
            }
            if let error = model.fullError { Text(error).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func postBody(_ post: Post) -> some View {
        segmentBody(post.segment, post: post, original: false)
        if let original = post.original {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    if !post.originalAuthor.isEmpty {
                        PostAuthor(library: library, member: original.author).frame(maxWidth: .infinity)
                    } else { Spacer() }
                    Label("原动态", systemImage: "quote.opening").font(.caption).foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
                segmentBody(original, post: post, original: true)
                media(original, post: post)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .postCardBackground(Color.primary.opacity(0.05), radius: 12)
        }
        media(post.segment, post: post)
    }

    @ViewBuilder private func segmentBody(_ segment: PostSegment, post: Post, original: Bool) -> some View {
        if let article = model.fullBody, article.dynamic == post.id, !original || article.originalStart != nil {
            let split = article.originalStart ?? article.body.count
            let range = original ? split..<article.body.count : 0..<split
            if !original && !article.title.isEmpty {
                Text(article.title).font(.title3.bold()).textSelection(.enabled)
            }
            ForEach(range, id: \.self) { i in
                SocialReadingPart(library: library, part: article.body[i], aspectRatios: article.aspectRatios,
                                  pictureWidths: article.pictureWidths,
                                  openPhoto: { article.openPhoto(in: i, offset: $0) },
                                  openTopic: { model.readingTopic = $0 })
            }
        } else {
            if let line = segment.captionLine {
                PostLineView(library: library, line: line, openTopic: { model.readingTopic = $0 },
                             detail: initialID == nil ? post.id : nil,
                             prepared: initialID == nil ? segment.preparedCaption : nil)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !segment.text.isEmpty {
                caption(segment.text, post: post).fixedSize(horizontal: false, vertical: true)
            }
            if !segment.pictures.isEmpty {
                TimelineAlbum(sources: segment.pictures, dimensions: segment.dimensions, openDetail: initialID == nil ? {
                    library.show(.dynamicDetail(post.id))
                } : nil) { index in
                    PhotoGallery.open(post.pictures, at: index + (original ? post.segment.pictures.count : 0),
                                      widths: post.pictureWidths)
                }
            }
        }
    }

    private func audioCard(_ video: Video, post: Post, audioLabel: String) -> some View {
        let cover = Cover(url: video.cover, width: 144)
            .frame(width: 54, height: 54)
            .clipShape(.rect(cornerRadius: 8))
            .overlay {
                Image(systemName: "play.fill").font(.callout).foregroundStyle(.white)
                    .padding(8).background(.black.opacity(0.5), in: Circle())
            }
        let title = VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: video.title).font(.headline)
            Text(audioLabel.isEmpty ? "音频" : audioLabel).font(.caption).foregroundStyle(.secondary)
        }.multilineTextAlignment(.leading)
        return HStack {
            Button { library.open(video) } label: { cover.contentShape(Rectangle()) }
                .hoverButtons(.plain).accessibilityLabel("播放" + video.title)
            if initialID == nil {
                Button { library.show(.dynamicDetail(post.id)) } label: { title.contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityHint("查看动态详情")
            } else {
                Button { library.open(video) } label: { title.contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityHint("播放音频")
            }
        }
        .contextMenu {
            GridCardActions(video: video, library: library, bookmarked: library.bookmarked(video), inWatchLater: false)
        }
    }

    @ViewBuilder private func media(_ segment: PostSegment, post: Post) -> some View {
        if let audio = segment.audio {
            HStack(spacing: 12) {
                audioCard(audio.song, post: post, audioLabel: audio.label)
                Spacer()
                Button("音频详情") { library.show(.catalogLink(.music, "au\(audio.id)")) }
            }.padding(10).postCardBackground(.quaternary.opacity(0.6), radius: 12)
        }
        if let card = segment.videoCard { PostVideoCard(library: library, card: card) }
        if let access = segment.accessCard {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill").foregroundStyle(Color.bili).allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 4) {
                    caption(access.title, post: post).font(.headline)
                    if !access.hint.isEmpty && access.hint != access.title {
                        Text(verbatim: access.hint).font(.callout).foregroundStyle(.secondary).allowsHitTesting(false)
                    }
                }
                Spacer(minLength: 0)
                if let destination = access.destination {
                    Link(access.action, destination: destination).foregroundStyle(Color.bili)
                }
            }.padding(12).postCardBackground(Color.bili.opacity(0.06), radius: 10)
        }
        if let attachment = segment.attachment {
            if let card = attachment.videoCard {
                if card.video.id != segment.videoCard?.video.id { PostVideoCard(library: library, card: card) }
            } else {
                SocialAttachmentView(library: library, card: attachment, postID: initialID == nil ? post.id : nil)
            }
        }
    }

    private func postFooter(_ post: Post, showComments: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if initialID != nil && model.fullError != nil && post.articleID > 0 {
                Button("阅读全文") { library.show(.article(post.articleID)) }
            }
            if post.voteID > 0 {
                Button { model.poll = post } label: {
                    Label(post.voteTitle, systemImage: "chart.bar")
                }.hoverButtons(.plain)
            }
            if post.reserve.int("rid") > 0 {
                HStack {
                    caption(post.reserve.text("title"), post: post)
                    Text("\(post.total) 人预约").foregroundStyle(.secondary).allowsHitTesting(false)
                    let status = post.reserve.object("button")
                    if initialID != nil, let user = library.account?.mid, !status.isEmpty, status.text("jump_url").isEmpty {
                        Button(post.reserved ? "取消预约" : "预约") { model.toggleReserve(post, user: user) }.disabled(
                            model.busy || status.object("uncheck").int("disable") == 1)
                    }
                }
            }
            if interactions && !post.metadata.interactions.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(post.metadata.interactions.indices, id: \.self) { index in
                        let row = post.metadata.interactions[index]
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            if !row.author.isEmpty {
                                Button { library.show(.author(row.mid)) } label: {
                                    Text(verbatim: row.author + "：").foregroundStyle(row.vip ? Color.red : Color.primary)
                                        .fontWeight(.medium).lineLimit(1)
                                }.buttonStyle(ReplyTextStyle()).disabled(row.mid <= 0)
                            }
                            if let line = row.captionLine {
                                PostLineView(library: library, line: line, openTopic: { model.readingTopic = $0 },
                                             detail: initialID == nil ? post.id : nil)
                                    .foregroundStyle(.secondary).lineLimit(3)
                            } else {
                                caption(row.text, post: post).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        if !row.pictures.isEmpty {
                            let sources = row.pictures.map(\.url)
                            TimelineAlbum(sources: sources, dimensions: row.pictures.map(\.dimensions),
                                          openDetail: initialID == nil ? { library.show(.dynamicDetail(post.id)) } : nil) {
                                PhotoGallery.open(sources, at: $0, widths: row.pictures.map(\.width))
                            }
                        }
                    }
                }.font(.callout).padding(.leading, 10)
                    .overlay(alignment: .leading) { Capsule().fill(.quaternary).frame(width: 2).allowsHitTesting(false) }
            }
            postActions(post, showComments: showComments)
        }
    }

    private func forward(_ post: Post) {
        if library.account == nil { library.showLogin = true }
        else { model.editor = .init(original: post) }
    }
    private func postActions(_ post: Post, showComments: (() -> Void)?) -> some View {
        HStack(spacing: 16) {
            action(post.liked ? "取消赞" : "赞", icon: post.liked ? "hand.thumbsup.fill" : "hand.thumbsup",
                   count: post.likeCount, color: .reaction(post.liked)) {
                library.vote(.post(post.id), current: post.liked ? 1 : 0)
            }
            action("转发", icon: "arrowshape.turn.up.right", count: post.forwardCount) {
                forward(post)
            }
            if post.commentType > 0 && post.commentID > 0 {
                action("评论", icon: "bubble.left", count: post.commentCount) {
                    if let showComments { showComments() } else { library.show(.dynamicDetail(post.id, comments: true)) }
                }
            }
            if initialID != nil && !post.originalID.isEmpty {
                Button("原动态") { library.show(.dynamicDetail(post.originalID)) }
            }
            if post.mid == library.account?.mid { management(post) }
        }.hoverButtons(.borderless).disabled(model.busy)
    }

    private func action(_ label: String, icon: String, count: Int, color: Color = .secondary,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(nsImage: Self.counter(icon, count)).renderingMode(.template)
                .fixedSize().contentShape(Rectangle())
        }.buttonStyle(ReplyActionStyle()).foregroundStyle(color)
            .accessibilityLabel(label).accessibilityValue(String(count)).help("\(label) · \(count)")
    }

    // The SwiftUI buttons remain independent and accessible. Reuse the template
    // across rows and appearances, so moving a row on screen doesn't typeset
    // the same three counts and SF Symbols again.
    private static let counterCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 512
        return cache
    }()

    static func counter(_ icon: String, _ count: Int) -> NSImage {
        let text = countText(count)
        let key = "\(icon)-\(text)" as NSString
        if let image = counterCache.object(forKey: key) { return image }
        let symbol = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.black])
        let size = label.size()
        let image = NSImage(size: .init(width: max(30, 22 + ceil(size.width)), height: 28), flipped: false) { rect in
            if let symbol {
                let bounds = symbol.size
                symbol.draw(at: .init(x: round((17 - bounds.width) / 2), y: round(rect.midY - bounds.height / 2)),
                            from: .zero, operation: .sourceOver, fraction: 1)
            }
            label.draw(at: .init(x: 22, y: round(rect.midY - size.height / 2)))
            return true
        }
        image.isTemplate = true
        counterCache.setObject(image, forKey: key)
        return image
    }
}
