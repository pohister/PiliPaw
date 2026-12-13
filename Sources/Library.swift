import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor final class Library: ObservableObject {
    @Published var section = SectionID(rawValue: UserDefaults.standard.string(forKey: "startSection") ?? "") ?? .home
    @Published var search = ""
    @Published var query = ""
    @Published var sort = "totalrank"
    @Published var items = [Video]()
    @Published private(set) var following: PostModel?
    private var upcomingFeed: PostModel?
    @Published var loading = false
    @Published var error: String?
    @Published var next: String?
    @Published var folders = [Folder]()
    @Published var folder: Int?
    @Published var account: Profile? {
        didSet {
            if oldValue?.mid != account?.mid {
                if oldValue != nil { presentation.closeAll() }
                upcomingFeed?.discardPreview()
                upcomingFeed = nil
                if following != nil { following = nil }
                pendingVotes.removeAll()
                likedBullets.removeAll()
                preview.cancel()
                recentPages.removeAll()
                previousPages.removeAll()
                forwardPages.removeAll()
                previousStart = nil
                page = 0
            }
            idlePlayer.user = account?.mid
            for session in presentation.players { session.user = account?.mid }
        }
    }
    @Published var showLogin = false { didSet { if showLogin && oldValue { presentation.focusLogin() } } }
    @Published var accountError: String?
    @Published var showSignOut = false
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    @Published var bookmarks = [Video]() { didSet { bookmarkIDs = Set(bookmarks.map(\.id)) } }
    private var bookmarkIDs = Set<String>()
    // The scroll view owns live updates. Only navigation needs the last visible ID.
    var scrollTarget: String?
    @Published var cloudHistory = false
    let presentation = WorkspacePresentation()
    let commentsChanged = PassthroughSubject<CommentChange, Never>()
    let commentVotes = PassthroughSubject<CommentVote, Never>()
    @Published private(set) var likedBullets = Set<String>()
    private final class PendingVote {
        var desired: Int
        init(_ desired: Int) { self.desired = desired }
    }
    private var pendingVotes = [VoteTarget: PendingVote]()
    @Published var notice: String?
    @Published var category = "0"
    @Published var span = "0"
    @Published var filter = ""
    // The text field can contain a draft until the user submits or clears it.
    private var appliedFilter = ""
    @Published var issues = [Folder]()
    @Published var areas = [StreamArea]()
    @Published var queue = [Video]() {
        didSet {
            if queue.isEmpty { queueOwner = nil }
            else if oldValue.isEmpty { queueOwner = presentation.recentPlayer }
        }
    }
    @Published var selecting = false
    @Published var selection = Set<String>()
    @Published var pendingRemoval = Set<String>()

    func requestRemoval(_ ids: Set<String>) {
        guard !ids.isEmpty, query.isEmpty, [.favorites, .saved, .later, .history].contains(section) else { return }
        pendingRemoval = ids
    }
    @Published var searches = UserDefaults.standard.stringArray(forKey: "searches") ?? []
    @Published var profiles = UserDefaults.standard.dictionary(forKey: "profiles") as? [String: String] ?? [:]
    @Published var identity = UserDefaults.standard.string(forKey: "identity") ?? "main"
    @Published var switching = false
    private var progressTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    var webStore: WKWebsiteDataStore {
        if let id = UUID(uuidString: identity) { return WKWebsiteDataStore(forIdentifier: id) }
        return .default()
    }
    @Published var columns = UserDefaults.standard.integer(forKey: "cardSize") {
        didSet { UserDefaults.standard.set(columns, forKey: "cardSize") }
    }

    let idlePlayer = Playback()
    var player: Playback { presentation.recentPlayer ?? idlePlayer }
    private weak var queueOwner: Playback?
    let cache = OfflineCache()
    private var history = [Video]()
    private var page = 0
    private var recommendationOwner: (identity: String, mid: Int?)?
    private var emptyRecommendations: RecommendationRules?
    private(set) var previousStart: Int?
    private struct SectionPage {
        let videos: [Video]
        let previousStart: Int?
        let next: String?
        let page: Int
        let top: String?
        let offset: CGFloat
        let category: String
        let span: String
        let sort: String
        let filter: String
        let folder: Int?
        let rules: RecommendationRules?
        let posts: PostModel?
    }
    // One in-memory snapshot per sidebar entry, discarded on account changes.
    // Search results never replace the page behind the search.
    private var recentPages = [SectionID: SectionPage]()
    var retainedTimeline: PostModel? { following ?? recentPages[.subscriptions]?.posts }
    private var loadedRules: RecommendationRules?
    var scrollOffset: CGFloat = 0
    var homeCovers: (count: Int, width: Int)?
    @Published private(set) var refreshing = false

    var canPullRefresh: Bool {
        !refreshing && !selecting && !switching &&
            (!loading || (section == .home && query.isEmpty && page > 0)) &&
            (!section.needsAccount || account != nil || !query.isEmpty)
    }

    private func rememberPage() {
        guard query.isEmpty, section != .downloads,
            page > 0 || section == .saved || (section == .history && !cloudHistory)
                || following?.items.isEmpty == false else { return }
        recentPages[section] = SectionPage(
            videos: items, previousStart: previousStart, next: next, page: page, top: scrollTarget, offset: scrollOffset,
            category: category, span: span, sort: sort, filter: appliedFilter, folder: folder,
            rules: section == .home ? loadedRules : nil, posts: following)
    }

    private func restorePage(_ tab: SectionID) -> Bool {
        guard let cached = recentPages.removeValue(forKey: tab) else { return false }
        cancelFeed()
        category = cached.category
        span = cached.span
        sort = cached.sort
        filter = cached.filter
        appliedFilter = cached.filter
        if tab == .favorites { folder = cached.folder }
        selecting = false
        selection.removeAll()
        error = nil
        loading = false
        page = cached.page
        next = cached.next
        loadedRules = cached.rules
        previousStart = cached.previousStart
        emptyRecommendations = nil
        recommendationOwner = tab == .home ? (identity, account?.mid) : nil
        scrollTarget = cached.top
        scrollOffset = cached.offset
        following = cached.posts
        items = cached.videos
        // The recommendation endpoint returns a new selection on every read.
        // Only an explicit refresh should replace the user's current selection.
        if tab != .home { refreshHead(restoring: true) }
        return true
    }

    // Keep the visible page mounted while checking the newest batch. Page
    // numbers and opaque history cursors still belong to the cached tail.
    func refreshHead(restoring: Bool = false) {
        // Explicit pulls and the toolbar share one home refresh path. A
        // pending next page may yield to this gesture, never the reverse.
        if section == .home && query.isEmpty {
            if canPullRefresh { reload() }
            return
        }
        guard !loading, !refreshing, !switching else { return }
        if !query.isEmpty { reload(); return }
        if section == .downloads { cache.refreshIndex(); return }
        if section == .saved || (section == .history && !cloudHistory) {
            items = filtered(section == .saved ? bookmarks : history)
            return
        }
        if section.needsAccount && account == nil { return }
        if section == .subscriptions, let posts = following {
            guard !posts.busy else { return }
            refreshing = true
            feedTask = Task {
                guard !Task.isCancelled else { return }
                await posts.load(mid: nil, reset: true, incremental: true, restoring: restoring)
                if !Task.isCancelled { refreshing = false }
            }
            return
        }
        guard page > 0 else { reload(); return }
        refreshVisibleFeed()
    }

    private func refreshVisibleFeed() {
        preview.cancel()
        refreshing = true
        let current = feedRequest
        let rules = current.rules
        feedTask = Task {
            defer { if !Task.isCancelled { refreshing = false } }
            do {
                var head = current
                head.page = 0
                head.cursor = nil
                if section == .favorites, let account {
                    let updated = try await api.folders(mid: account.mid)
                    try Task.checkCancellation()
                    folders = updated
                    if !folders.contains(where: { $0.id == folder }) {
                        folder = folders.first?.id
                        reload()
                        return
                    }
                }
                if section == .weekly {
                    let updated = try await api.weeklyIssues()
                    try Task.checkCancellation()
                    if category == issues.first.map({ String($0.id) }), let latest = updated.first {
                        head.category = String(latest.id)
                    }
                    issues = updated
                }
                let previous = rules?.previous(items) ?? []
                let batch = try await head.read(api, keeping: previous, rules: rules)
                try Task.checkCancellation()
                guard current == feedRequest else { return }
                if let rules {
                    // Keep the previous grid and cursor live until the replacement is ready.
                    // Retention and deduplication are handled by RecommendationRules.fetch.
                    if let homeCovers {
                        let firstScreen = batch.result.videos.prefix(homeCovers.count)
                        await ImageStore.shared.prepareReplacement(firstScreen, width: homeCovers.width)
                        try Task.checkCancellation()
                        guard current == feedRequest else { return }
                    }
                    scrollTarget = nil
                    scrollOffset = 0
                    let added = batch.result.videos.count - previous.count
                    previousStart = !previous.isEmpty && added > 0 ? added : nil
                    error = nil
                    accept(batch, rules: rules)
                    return
                }
                if head.category != category { category = head.category }
                let incoming = batch.result.videos
                let keepTail = batch.result.next != nil && page > 1
                var updated = incoming
                if keepTail {
                    let ids = Set(incoming.map(\.id))
                    // For ordered personal lists a matching boundary also
                    // reveals removals in the refreshed part of the list.
                    let ordered = [.favorites, .later, .followingAnime, .followingFilms, .history].contains(section)
                    // A rewatched video can move from a much later page to
                    // the front. It cannot mark the end of the old first page.
                    let boundary = ordered ? items.prefix(incoming.count).lastIndex(where: { ids.contains($0.id) }) : nil
                    updated += items.dropFirst(boundary.map { $0 + 1 } ?? 0).filter { !ids.contains($0.id) }
                }
                if !keepTail {
                    page = batch.page
                    next = batch.result.next
                }
                if updated != items {
                    if (scrollTarget == items.first?.id && scrollOffset == 0) || !updated.contains(where: { $0.id == scrollTarget }) {
                        scrollTarget = nil
                        scrollOffset = 0
                    }
                    items = updated
                }
                error = nil
            } catch {
                if !Task.isCancelled { flash("更新未完成 · " + error.localizedDescription) }
            }
        }
    }
    private var feedTask: Task<Void, Never>?
    private typealias FeedResult = (page: Int, result: Page)
    private let preview = PageBuffer<FeedResult>()

    private func cancelFeed() {
        if !pendingRemoval.isEmpty { pendingRemoval.removeAll() }
        feedTask?.cancel()
        if refreshing { refreshing = false }
        preview.cancel()
        if following != nil && (section != .subscriptions || !query.isEmpty) { following = nil }
    }

    private var started = false
    private let api: BiliService
    private var accountRefresh = 0
    private let defaults = UserDefaults.standard

    init(api: BiliService = .shared) {
        self.api = api
        bookmarks = stored("bookmarks")
        bookmarkIDs = Set(bookmarks.map(\.id))
        history = stored("history")
    }

    var title: String {
        return query.isEmpty ? section.rawValue : "“\(query)” 的搜索结果"
    }

    private func stored(_ key: String) -> [Video] {
        guard let data = defaults.data(forKey: key) else { return [] }
        do { return try JSONDecoder().decode([Video].self, from: data) } catch {
            self.error = "读取本机记录失败 · \(error.localizedDescription)"
            return []
        }
    }

    private func store(_ rows: [Video], key: String) {
        do { defaults.set(try JSONEncoder().encode(rows), forKey: key) } catch {
            self.error = "保存本机记录失败 · \(error.localizedDescription)"
        }
    }

    func remember(_ video: Video) {
        guard !defaults.bool(forKey: "incognito") else { return }
        guard video.id.hasPrefix("BV") || video.season else { return }
        history.removeAll { $0.id == video.id }
        history.insert(video, at: 0)
        history = Array(history.prefix(300))
        store(history, key: "history")
    }

    func bookmarked(_ video: Video) -> Bool { bookmarkIDs.contains(video.id) }

    func toggleBookmark(_ video: Video) {
        if bookmarked(video) { bookmarks.removeAll { $0.id == video.id } } else { bookmarks.insert(video, at: 0) }
        store(bookmarks, key: "bookmarks")
        if section == .saved && query.isEmpty { items = filtered(bookmarks) }
    }

    func start() async {
        guard !started else { return }
        started = true
        await refreshAccount()
        if items.isEmpty && !loading { reload() }
    }

    func refreshAccount(fromLogin: Bool = false) async {
        accountRefresh += 1
        let request = accountRefresh
        let cookies = await webStore.httpCookieStore.allCookies()
        guard request == accountRefresh else { return }
        if !cookies.contains(where: { $0.name == "SESSDATA" && $0.domain.hasSuffix("bilibili.com") }) {
            if fromLogin { accountError = "请先在网页中完成登录" }
            return
        }
        cancelFeed()
        next = nil
        loading = false
        await api.useWebSession(cookies)
        do {
            let profile = try await api.account()
            guard request == accountRefresh else { return }
            account = profile
            if let profile {
                profiles[identity] = profile.name
                defaults.set(profiles, forKey: "profiles")
                showLogin = false
                accountError = nil
                reload()
                for session in presentation.players { session.reload() }
                return
            }
            if fromLogin { accountError = "登录尚未完成，请完成验证后重试" }
        } catch {
            guard request == accountRefresh else { return }
            accountError = error.localizedDescription
        }
        account = nil
        folder = nil
        folders = []
        cloudHistory = false
        items = []
        await api.useWebSession([])
        if request == accountRefresh && fromLogin { reload() }
    }

    func signOut() async {
        presentation.closeAll()
        queue = []
        accountRefresh += 1
        cancelFeed()
        next = nil
        CastSession.shared.close()
        BarrageCloud.shared.reset()
        NoticeAgent.shared.disableForAccountChange()
        cache.stopBatch()
        progressTask?.cancel()
        let web = webStore
        profiles.removeValue(forKey: identity)
        defaults.set(profiles, forKey: "profiles")
        await web.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        await api.useWebSession([])
        account = nil
        accountError = nil
        folders = []
        folder = nil
        cloudHistory = false
        select(.home)
    }

    // The sidebar can start the first read before the click. The prepared
    // model stays outside the visible page and is never shared across users.
    func prepareFollowing() {
        guard account != nil, !switching, following == nil else { return }
        if let cached = recentPages[.subscriptions]?.posts {
            cached.prepareFeed(mid: nil, first: true)
            return
        }
        let posts = upcomingFeed ?? PostModel(api: api)
        posts.tab = defaults.string(forKey: "defaultDynamicType") ?? "all"
        posts.prepareFeed(mid: nil, first: true)
        upcomingFeed = posts
    }

    private struct Destination {
        let section: SectionID
        let query: String
        let sort: String
        let category: String
        let span: String
    }
    private var destination: Destination {
        Destination(section: section, query: query, sort: sort, category: category, span: span)
    }
    private var previousPages = [Destination]()
    private var forwardPages = [Destination]()

    private func leavePage() {
        if previousPages.count >= 100 { previousPages.removeFirst() }
        previousPages.append(destination)
        forwardPages.removeAll()
        rememberPage()
    }
    func navigate(forward: Bool) {
        let target: Destination
        if forward {
            guard let next = forwardPages.popLast() else { return }
            target = next
            previousPages.append(destination)
        } else {
            guard let last = previousPages.popLast() else { return }
            target = last
            forwardPages.append(destination)
        }
        rememberPage()
        section = target.section
        search = target.query
        query = target.query
        category = target.category
        span = target.span
        sort = target.sort
        filter = ""
        if query.isEmpty && restorePage(section) { return }
        reload()
    }

    func select(_ tab: SectionID) {
        presentation.focusMain()
        let changing = section != tab || !query.isEmpty
        if !changing && tab == .home && (page > 0 || loading) { return }
        if !changing && (page > 0 || following != nil) { refreshHead(); return }
        if changing { leavePage() }
        category = "0"
        span = "0"
        filter = ""
        sort = "totalrank"
        section = tab
        search = ""
        query = ""
        if changing && restorePage(tab) { return }
        reload()
    }

    func submit() {
        presentation.focusMain()
        presentation.main?.makeFirstResponder(nil)
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if let route = CatalogKind.route(term) {
            search = query
            show(route)
            return
        }
        if let link = URL(string: term), link.host == "live.bilibili.com",
            let room = link.pathComponents.dropFirst().first, Int(room) != nil
        {
            search = query
            open(Video(id: "live:" + room, title: "直播间 " + room))
            return
        }
        let seconds = URLComponents(string: term)?.queryItems?.first(where: { $0.name == "t" })?.value.flatMap(
            Double.init)
        let resume = seconds.flatMap { $0.isFinite && $0 > 0 && $0 < Double(Int.max) ? $0 : nil } ?? 0
        if var pgc = Video.pgc(term) {
            pgc.resume = resume
            search = query
            open(pgc)
            return
        }
        if let id = Video.identifier(in: term) {
            search = query
            var item = Video(id: id, title: id)
            if let components = URLComponents(string: term) {
                item.partIndex = components.queryItems?.first(where: { $0.name == "p" })?.value.flatMap(Int.init)
                item.resume = resume
            }
            open(item)
            return
        }
        if term.isEmpty { select(section); return }
        if term != query { leavePage() }
        if !defaults.bool(forKey: "incognito") {
            searches = [term] + searches.filter { $0 != term }.prefix(29)
            defaults.set(searches, forKey: "searches")
        }
        category = "0"
        span = "0"
        filter = ""
        query = term
        sort = "totalrank"
        reload()
    }

    // A child window may finish its operation after the user navigated home.
    func reloadAfterChange() {
        if section != .home || !query.isEmpty { reload() }
    }

    func reload() {
        if section == .subscriptions && query.isEmpty && following?.busy == true { return }
        if section == .home && query.isEmpty && recommendationOwner != nil && refreshing { return }
        if query.isEmpty { recentPages[section] = nil }
        cancelFeed()
        appliedFilter = filter
        selection.removeAll()
        selecting = false
        loading = false
        if section == .home && query.isEmpty {
            let rules = RecommendationRules()
            let sameAccount = recommendationOwner?.identity == identity && recommendationOwner?.mid == account?.mid
            if sameAccount, page > 0, !items.isEmpty {
                refreshVisibleFeed()
                return
            }
            if sameAccount, emptyRecommendations == rules, next != nil {
                emptyRecommendations = nil
                loadMore()
                return
            }
            items = sameAccount ? rules.previous(items) : []
            recommendationOwner = (identity, account?.mid)
        } else {
            recommendationOwner = nil
            items = []
        }
        previousStart = nil
        emptyRecommendations = nil
        page = 0
        next = nil
        error = nil
        scrollTarget = nil
        scrollOffset = 0
        if query.isEmpty {
            if section == .downloads { cache.refreshIndex(); return }
            if section == .history && !cloudHistory {
                items = filtered(history)
                return
            }
            if section == .saved {
                items = filtered(bookmarks)
                return
            }
            if section.needsAccount && account == nil { return }
            if section == .subscriptions {
                // Keep the mixed feed (including the selected topic and filters) across playback.
                let posts = following ?? upcomingFeed ?? PostModel(api: api)
                upcomingFeed = nil
                if following == nil {
                    posts.tab = defaults.string(forKey: "defaultDynamicType") ?? "all"
                    following = posts
                }
                loading = true
                // A completed hover read can populate the first layout. Network
                // reads still suspend, leaving the controls available immediately.
                feedTask = Task.immediate {
                    guard !Task.isCancelled else { return }
                    await posts.load(mid: nil, reset: true)
                    guard !Task.isCancelled, following === posts else { return }
                    loading = false
                }
                return
            }
        }
        loadMore()
    }

    // A single immutable request is used for both speculation and normal reads.
    // No cursor, row or spinner changes until loadMore consumes the result.
    private struct FeedRequest: Hashable {
        let identity: String
        let user: Int?
        let section: SectionID
        let query: String
        let sort: String
        var category: String
        let span: String
        let filter: String
        let folder: Int?
        var page: Int
        var cursor: String?

        var rules: RecommendationRules? { section == .home && query.isEmpty ? RecommendationRules() : nil }

        func read(_ api: BiliService, keeping previous: [Video], rules: RecommendationRules?) async throws -> FeedResult {
            if let rules {
                return try await rules.fetch(after: page, keeping: previous) { index in
                    try await api.feed(.home, query: "", page: index, cursor: nil, folder: nil, order: sort)
                }
            }
            let response = try await api.feed(
                section, query: query, page: page + 1, cursor: cursor, folder: folder, order: sort,
                user: user, category: category, span: span, keyword: filter)
            try Task.checkCancellation()
            var ids = Set(previous.map(\.id))
            let added = response.videos.filter { ids.insert($0.id).inserted }
            let next = added.isEmpty || response.next == cursor ? nil : response.next
            return (page + 1, Page(videos: previous + added, next: next))
        }
    }

    private var feedRequest: FeedRequest {
        FeedRequest(
            identity: identity, user: account?.mid, section: section, query: query, sort: sort, category: category,
            span: span, filter: appliedFilter, folder: folder, page: page, cursor: next)
    }

    func prepareNextPage(coverCount: Int, width: Int) -> PageWarmup? {
        guard page > 0, next != nil, !loading, error == nil, !switching else { return nil }
        let source = feedRequest
        let rules = source.rules
        guard rules == loadedRules else { return nil }
        return preview.prepare(key: source) { [api, items] ticket in
            let loaded = try await source.read(api, keeping: items, rules: rules)
            try Task.checkCancellation()
            let covers = loaded.result.videos.dropFirst(items.count).prefix(coverCount)
            let tasks = ImageStore.shared.prefetch(Array(covers), width: width)
            ticket.onDiscard = { tasks.forEach { $0.cancel() } }
            return loaded
        }
    }

    func loadMore() {
        guard !loading else { return }
        if refreshing && section == .home { return }
        if refreshing { cancelFeed() }
        error = nil
        loading = true
        feedTask = Task {
            defer { if !Task.isCancelled { loading = false } }
            do {
                try Task.checkCancellation()
                if section == .favorites && query.isEmpty, let account, page == 0 {
                    let result = try await api.folders(mid: account.mid)
                    try Task.checkCancellation()
                    folders = result
                    if !folders.contains(where: { $0.id == folder }) { folder = folders.first?.id }
                }
                if section == .weekly && query.isEmpty && category == "0" {
                    let rows = try await api.weeklyIssues()
                    try Task.checkCancellation()
                    issues = rows
                    if let first = rows.first { category = String(first.id) }
                }
                let source = feedRequest
                let rules = source.rules
                if rules != loadedRules { preview.cancel() }
                let loaded = try await preview.value(key: source) { [api, items] in
                    try await source.read(api, keeping: items, rules: rules)
                }
                try Task.checkCancellation()
                guard feedRequest == source else { return }
                accept(loaded, rules: rules)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func accept(_ loaded: FeedResult, rules: RecommendationRules?) {
        loadedRules = rules
        page = loaded.page
        items = loaded.result.videos
        next = loaded.result.next
        if let rules, items.isEmpty, next != nil {
            emptyRecommendations = rules
            error = "本批推荐已被过滤。重新载入可继续查看下一批，也可在设置中调整过滤条件。"
        }
    }

    private func resuming(_ selected: Video) -> Video {
        var video = selected
        if let previous = history.first(where: {
            $0.id == selected.id && ($0.cid == selected.cid || selected.cid == 0)
        }),
            (!cloudHistory || section != .history) && selected.partIndex == nil && selected.resume == 0
        {
            video.resume = previous.resume
            video.cid = previous.cid
        }
        return video
    }

    func open(_ selected: Video) {
        openWindow(resuming(selected))
    }

    func openOffline(_ cached: CachedItem) {
        openWindow(cached.video, cached: cached)
    }

    private func openWindow(_ video: Video, cached: CachedItem? = nil, playingQueue: Bool = false,
                            collection: Bool = false) {
        let session = Playback()
        session.collectionQueue = collection
        session.user = account?.mid
        session.video = video
        session.record = { [weak self] video in self?.remember(video) }
        session.announce = { [weak self] message in self?.flash(message) }
        session.report = { [weak self] video, part, position in self?.sync(video, part, position) }
        session.advanceQueue = { [weak self, weak session] in
            guard let self, let session, self.queueOwner === session else { return }
            self.playNext(in: session)
        }
        if !queue.isEmpty && (queueOwner == nil || playingQueue) { queueOwner = session }
        presentation.open(Workspace(.playback(video, cached), player: session), library: self)
    }

    func didClosePlayer(_ session: Playback) {
        session.close()
        if queueOwner === session { queueOwner = nil }
        if section == .history && !cloudHistory && query.isEmpty { items = filtered(history) }
    }

    func localFile() {
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes =
            [.movie, .mpeg4Movie, .quickTimeMovie, .audio]
            + ["mkv", "webm", "flv", "m4v"].compactMap { UTType(filenameExtension: $0) }
        dialog.allowsMultipleSelection = false
        if dialog.runModal() == .OK, let url = dialog.url {
            open(Video(id: url.path, title: url.deletingPathExtension().lastPathComponent))
        }
    }

}

extension Library {
    func filtered(_ values: [Video]) -> [Video] {
        guard !filter.isEmpty else { return values }
        return values.filter {
            $0.title.localizedCaseInsensitiveContains(filter) || $0.author.localizedCaseInsensitiveContains(filter)
        }
    }
    func switchProfile(_ id: String, login: Bool = false) async {
        guard !switching else { return }
        presentation.closeAll()
        queue = []
        switching = true
        defer { switching = false }
        accountRefresh += 1
        cancelFeed()
        next = nil
        CastSession.shared.close()
        BarrageCloud.shared.reset()
        NoticeAgent.shared.disableForAccountChange()
        cache.stopBatch()
        progressTask?.cancel()
        await api.useWebSession([])
        account = nil
        folders = []
        folder = nil
        cloudHistory = false
        accountError = nil
        recentPages.removeAll()
        previousPages.removeAll()
        forwardPages.removeAll()
        page = 0
        identity = id
        defaults.set(id, forKey: "identity")
        section = .home
        category = "0"
        span = "0"
        sort = "totalrank"
        search = ""
        query = ""
        filter = ""
        items = []
        if !login { await refreshAccount() }
        if account == nil { select(.home) }
        showLogin = login || account == nil
    }

    func flash(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            notice = nil
        }
    }

    func sync(_ video: Video, _ part: Part, _ time: Int) {
        guard let user = account?.mid, defaults.bool(forKey: "syncProgress"),
            !defaults.bool(forKey: "incognito")
        else { return }
        let previous = progressTask
        progressTask = Task {
            await previous?.value
            guard !Task.isCancelled, self.account?.mid == user else { return }
            do { try await api.submit(.progress(video, part, time), user: user) } catch {
                if !Task.isCancelled && self.account?.mid == user { flash("进度同步失败 · " + error.localizedDescription) }
            }
        }
    }

    // The comment API's selection values are 0 (none), 1 (like) and 2 (dislike).
    // Serialize writes per target. A second click reverses even an in-flight first click.
    func vote(_ target: VoteTarget, current: Int, like: Bool = true) {
        guard let user = account?.mid else { showLogin = true; return }
        let choice = like ? 1 : 2
        if let pending = pendingVotes[target] {
            pending.desired = pending.desired == choice ? 0 : choice
            return
        }
        let pending = PendingVote(current == choice ? 0 : choice)
        pendingVotes[target] = pending
        Task {
            defer { if pendingVotes[target] === pending { pendingVotes[target] = nil } }
            var confirmed = current
            while pendingVotes[target] === pending && confirmed != pending.desired {
                let desired = pending.desired
                let on = desired != 0
                let positive = (on ? desired : confirmed) == 1
                do {
                    try await target.submit(using: api, user: user, like: positive, on: on)
                } catch {
                    if pendingVotes[target] === pending { flash(error.localizedDescription) }
                    return
                }
                guard pendingVotes[target] === pending else { return }
                confirmed = desired
                switch target {
                case .video(let aid):
                    for player in presentation.players + [idlePlayer] where player.aid == aid {
                        player.confirmLike(on)
                    }
                case .post(let id):
                    following?.applyLike(id, liked: on)
                    PostModel.likeChanges.send((self, id, on))
                case .comment(let kind, let oid, let id):
                    if kind == 1 {
                        for player in presentation.players + [idlePlayer] where player.aid == oid {
                            player.comments.applyVote(id, like: positive, on: on)
                        }
                    }
                    commentVotes.send(.init(type: kind, oid: oid, id: id, like: positive, on: on))
                case .bullet(_, let id):
                    if on { likedBullets.insert(id) } else { likedBullets.remove(id) }
                }
                if confirmed == pending.desired {
                    flash(positive ? (on ? "已点赞" : "已取消点赞") : (on ? "已点踩" : "已取消点踩"))
                }
            }
        }
    }

    func perform(_ action: Interaction, _ success: String, then: @escaping () -> Void = {}) {
        guard let user = account?.mid else {
            showLogin = true
            return
        }
        Task {
            do {
                try await api.submit(action, user: user)
                guard user == account?.mid else { return }
                then()
                flash(success)
            } catch { if user == account?.mid { flash(error.localizedDescription) } }
        }
    }

    func show(_ destination: Route, login: Bool = false, player: Playback? = nil) {
        if login && account == nil {
            showLogin = true
        } else {
            var origin = player ?? presentation.originPlayer
            if case .notes = destination, origin == nil { origin = presentation.recentPlayer }
            presentation.open(Workspace(destination, player: origin), library: self)
        }
    }
    func refreshComments(for aid: Int) {
        for session in presentation.players where session.aid == aid { session.resetComments() }
    }
    func playAll(_ videos: [Video], collection: Bool = false) {
        guard let first = videos.first else { return }
        queue = Array(videos.dropFirst())
        openWindow(resuming(first), playingQueue: true, collection: collection)
    }
    func playNext() {
        if let owner = presentation.keyPlayer ?? queueOwner {
            playNext(in: owner)
        } else if !queue.isEmpty {
            openWindow(resuming(queue.removeFirst()), playingQueue: true)
        }
    }
    func playNext(in session: Playback) {
        guard !queue.isEmpty else { return }
        queueOwner = session
        let next = resuming(queue.removeFirst())
        if session.collectionQueue, session.detail?.collection.contains(where: { $0.video.id == next.id }) != true {
            session.collectionQueue = false
        }
        session.load(next)
    }
    func removeSelected(_ selection: Set<String>) {
        guard !selection.isEmpty else { return }
        let rows = items.filter { selection.contains($0.id) }
        let aids = rows.compactMap(\.aid)
        if section == .history && !cloudHistory {
            history.removeAll { selection.contains($0.id) }
            store(history, key: "history")
            reload()
        } else if section == .saved {
            bookmarks.removeAll { selection.contains($0.id) }
            store(bookmarks, key: "bookmarks")
            reload()
        } else if !aids.isEmpty && aids.count == rows.count {
            let action: Interaction
            if section == .favorites, let folder {
                action = .favorite(aids, [], [folder])
            } else if section == .later {
                action = .deleteLater(aids)
            } else if section == .history {
                action = .clearRecords(aids)
            } else {
                return
            }
            perform(action, "已移除所选视频") { self.reload() }
        } else {
            flash("所选条目中有不支持批量管理的内容")
        }
    }
}
