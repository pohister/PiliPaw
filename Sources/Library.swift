import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor final class Library: ObservableObject {
    @Published var section = SectionID(rawValue: UserDefaults.standard.string(forKey: "startSection") ?? "") ?? .home
    @Published var search = ""
    @Published private(set) var suggestions = [String]()
    @Published private(set) var hiddenVideos = [Video]()
    func hideRecommendation(_ video: Video) {
        guard section == .home && query.isEmpty else { return }
        hiddenVideos.removeAll { $0.id == video.id }
        hiddenVideos.insert(video, at: 0)
        store(hiddenVideos, key: "hiddenVideos")
        preview.cancel()
        items.removeAll { $0.id == video.id }
    }
    func unhide(_ video: Video?) {
        if let video { hiddenVideos.removeAll { $0.id == video.id } }
        else { hiddenVideos.removeAll() }
        store(hiddenVideos, key: "hiddenVideos")
        preview.cancel()
    }
    func updateSuggestions(enabled: Bool) async {
        let key = search.trimmingCharacters(in: .whitespacesAndNewlines)
        suggestions = []
        guard enabled && !key.isEmpty && key.count <= 80 && key != query && !key.contains("://") &&
            !defaults.bool(forKey: "incognito") && PostLinks.playable(key) == nil && PostLinks.shortLink(key) == nil else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let result = try await api.request("/x/web-interface/suggest", [
                "term":key, "highlight":"0", "spmid":"333.1365", "web_location":"333.1365"
            ], signed:true).object("data").object("result")
            try Task.checkCancellation()
            var seen = Set<String>()
            suggestions = Array(result.items("tag").map { $0.text("term") }.filter {
                !$0.isEmpty && seen.insert($0).inserted
            }.prefix(8))
        } catch {
            if !Task.isCancelled { NSLog("搜索联想不可用 · %@", error.localizedDescription) }
        }
    }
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
                creatorFollows = CreatorFollows(api: api, owner: account?.mid)
                if oldValue != nil || defaults.bool(forKey: "separateLibraries") {
                    presentation.closeAll()
                    clearQueue()
                    search = ""
                    query = ""
                    filter = ""
                    appliedFilter = ""
                    suggestions = []
                    selection.removeAll()
                    pendingRemoval.removeAll()
                    shortLinkTask?.cancel()
                }
                progressTask?.cancel()
                roles.removeAll()
                cloudHistory = account != nil
                roleError = nil
                loadLocalLibrary()
                upcomingFeed?.discardPreview()
                upcomingFeed = nil
                if following != nil { following = nil }
                pendingVotes.removeAll()
                laterStates.removeAll()
                historyPaused = nil
                likedBullets.removeAll()
                preview.cancel()
                recentPages.removeAll()
                previousPages.removeAll()
                forwardPages.removeAll()
                previousStart = nil
                freshCount = nil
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
    @Published var settingsPage: SettingsPage = .general
    @Published var smartID: UUID?
    @Published private(set) var smartFolders = [SmartFolder]()
    @Published private(set) var folderError: String?

    func updateFolders(_ rows: [SmartFolder]) throws {
        if let error = folderError { throw ClientError(error) }
        try SmartFolder.validate(rows)
        defaults.set(try JSONEncoder().encode(rows), forKey: localKey("smartFolders"))
        smartFolders = rows
        if !rows.contains(where: { $0.id == smartID }) { smartID = nil }
        recentPages[.saved] = nil
        if section == .saved && query.isEmpty { reload() }
    }
    // The scroll view owns live updates. Only navigation needs the last visible ID.
    var scrollTarget: String?
    @Published var cloudHistory = false
    @Published private(set) var historyPaused: Bool?
    @Published private(set) var historyStatusError: String?
    private var laterStates = [String: Bool]()
    func laterState(_ id: String) -> Bool? { laterStates[id] }
    private func markLater(_ entries: [Video], added: Bool) {
        for entry in entries { laterStates[entry.id] = added }
        for player in presentation.players {
            if let value = laterStates[player.part?.bvid ?? player.video.id] { player.setLater(value) }
        }
        if !added || section != .later { recentPages[.later] = nil }
    }
    func removeLater(_ ids: [Int]) {
        let aids = Set(ids)
        var entries = items.filter { $0.aid.map(aids.contains) == true }
        if let cached = recentPages[.later] { entries.append(contentsOf: cached.videos.filter { $0.aid.map(aids.contains) == true }) }
        entries.append(contentsOf: presentation.players.filter { aids.contains($0.aid) }.map(\.video))
        markLater(entries, added: false)
    }
    func checkCloudHistory() async {
        guard let uid = historyProfile?.mid else { return }
        historyStatusError = nil
        do {
            let value = try await historyService.request("/x/v2/history/shadow", ["jsonp":"jsonp"])["data"] as? Bool
            guard historyProfile?.mid == uid, !Task.isCancelled else { return }
            guard let value else { throw ClientError("未返回云端历史状态") }
            historyPaused = value
        } catch {
            if historyProfile?.mid == uid && !Task.isCancelled {
                historyPaused = nil
                historyStatusError = error.localizedDescription
            }
        }
    }
    let presentation = WorkspacePresentation()
    let mediaControls = DesktopPlayback()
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
    @Published var issues = [WeeklyIssue]()
    @Published var areas = [StreamArea]()
    @Published var queue = [Video]()
    @Published private(set) var queueLoading = false
    @Published private(set) var queueError: String?
    @Published private(set) var queueSource: QueueSource?
    private var queueRead: Task<Void, Never>?
    private var playedQueue = [Video]()
    private weak var waitingForQueue: Playback?
    private var nextWithoutWindow = false
    var hasNext: Bool { !queue.isEmpty || queueSource != nil }
    var canClearQueue: Bool { hasNext || !playedQueue.isEmpty || queueLoading || queueError != nil }
    @Published var selecting = false
    @Published var selection = Set<String>()
    @Published var pendingRemoval = Set<String>()

    func requestRemoval(_ ids: Set<String>) {
        guard !ids.isEmpty, query.isEmpty, [.favorites, .saved, .later, .history].contains(section) else { return }
        pendingRemoval = ids
    }
    @Published var searches = [String]()
    @Published var profiles = UserDefaults.standard.dictionary(forKey: "profiles") as? [String: String] ?? [:]
    @Published private(set) var roles = [AccountRole: RoleBinding]()
    @Published private(set) var changingRole = false
    @Published private(set) var roleError: String?
    var recommendationProfile: Profile? { roles[.recommendation]?.profile ?? account }
    private(set) var creatorFollows: CreatorFollows
    var recommendationFollows: CreatorFollows { roles[.recommendation]?.follows ?? creatorFollows }
    var feedFollows: CreatorFollows {
        if query.isEmpty && section == .home { return recommendationFollows }
        if query.isEmpty && section == .history && cloudHistory { return roles[.history]?.follows ?? creatorFollows }
        return creatorFollows
    }
    var historyProfile: Profile? { roles[.history]?.profile ?? account }
    private var historyService: BiliService { roles[.history]?.api ?? api }
    private var feedService: BiliService {
        if query.isEmpty && section == .history && cloudHistory { return historyService }
        if query.isEmpty && section == .home { return roles[.recommendation]?.api ?? api }
        return api
    }

    func assignRole(_ role: AccountRole, to id: String) async {
        guard !switching, !changingRole, let owner = account?.mid else { return }
        changingRole = true
        roleError = nil
        defer { changingRole = false }
        do {
            if id == identity { roles[role] = nil }
            else {
                guard profiles[id] != nil else { throw ClientError("未找到这个账号") }
                let store: WKWebsiteDataStore
                if id == "main" { store = .default() }
                else if let uuid = UUID(uuidString: id) { store = WKWebsiteDataStore(forIdentifier: uuid) }
                else { throw ClientError("无效的账号标识") }
                let client = BiliService()
                await client.useWebSession(store.httpCookieStore.allCookies())
                guard let profile = try await client.account() else { throw ClientError("此账号需要重新登录") }
                guard !switching, owner == account?.mid else { return }
                roles[role] = RoleBinding(identity: id, profile: profile, api: client,
                                          follows: CreatorFollows(api: client, owner: profile.mid))
            }
            if role == .history {
                progressTask?.cancel()
                historyPaused = nil
                historyStatusError = nil
                recentPages[.history] = nil
                if section == .history && cloudHistory { reload() }
            } else if role == .recommendation {
                recentPages[.home] = nil
                recommendationOwner = nil
                if section == .home && query.isEmpty { reload() }
            }
        } catch { roleError = error.localizedDescription }
    }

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
    @Published private(set) var localSuffix = ""
    @Published private(set) var cache: OfflineCache
    private var unreadable = Set<String>()
    func localKey(_ name: String) -> String { name + localSuffix }
    func changeIsolation(_ enabled: Bool) {
        presentation.closeAll()
        clearQueue()
        defaults.set(enabled, forKey: "separateLibraries")
        loadLocalLibrary()
        recentPages.removeAll()
        previousPages.removeAll()
        forwardPages.removeAll()
        search = ""
        query = ""
        filter = ""
        reload()
    }
    private func loadLocalLibrary(initial: Bool = false) {
        let suffix = defaults.bool(forKey: "separateLibraries") ? "." + (account.map { String($0.mid) } ?? "guest") : ""
        guard initial || suffix != localSuffix else { return }
        if !initial {
            cache.stopBatch()
            cache = OfflineCache(suffix: suffix)
        }
        localSuffix = suffix
        unreadable.removeAll()
        bookmarks = stored("bookmarks")
        smartFolders = []
        smartID = nil
        folderError = nil
        if let raw = defaults.object(forKey: localKey("smartFolders")) {
            do {
                guard let bytes = raw as? Data else { throw ClientError("数据格式无效") }
                let rows = try JSONDecoder().decode([SmartFolder].self, from: bytes)
                try SmartFolder.validate(rows)
                smartFolders = rows
            } catch { folderError = "无法读取智能分组，原件已保留 · " + error.localizedDescription }
        }
        hiddenVideos = stored("hiddenVideos")
        history = stored("history")
        if let latest = stored("history.latest").first, latest.id == history.first?.id {
            history[0] = latest
        }
        let storedSearches = defaults.object(forKey: localKey("searches"))
        if storedSearches != nil && !(storedSearches is [String]) {
            unreadable.insert("searches")
            error = "搜索记录格式无效，原件已保留"
        }
        searches = storedSearches as? [String] ?? []
    }
    private var history = [Video]()
    private var page = 0
    private var recommendationOwner: (identity: String, mid: Int?)?
    private var emptyRecommendations: RecommendationRules?
    private(set) var previousStart: Int?
    // If a refresh has no overlap, the old rows keep their scroll anchor.
    // Only the contiguous prefix belongs to the new server cursor.
    private(set) var freshCount: Int?
    private var currentPageItems: [Video] {
        if let freshCount { return Array(items.prefix(freshCount)) }
        return items
    }
    private struct SectionPage {
        let videos: [Video]
        let previousStart: Int?
        let freshCount: Int?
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
            (!loading || page > 0) &&
            (!section.needsAccount || account != nil || !query.isEmpty)
    }

    private func rememberPage() {
        guard query.isEmpty, section != .downloads,
            page > 0 || section == .saved || (section == .history && !cloudHistory)
                || following?.items.isEmpty == false else { return }
        recentPages[section] = SectionPage(
            videos: items, previousStart: previousStart, freshCount: freshCount, next: next, page: page, top: scrollTarget, offset: scrollOffset,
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
        freshCount = cached.freshCount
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
        guard !refreshing, !switching else { return }
        if loading {
            // The visible page owns the cursor. A manual pull can supersede a
            // pending continuation, but never the initial load.
            guard page > 0, !restoring else { return }
            cancelFeed()
            loading = false
        }
        if !query.isEmpty { reload(); return }
        if section == .downloads { cache.refreshIndex(); return }
        if section == .saved || (section == .history && !cloudHistory) {
            items = filtered(section == .saved ? bookmarks : history)
            return
        }
        if section.needsAccount && account == nil { return }
        if section == .subscriptions, let posts = following {
            if restoring && posts.busy { return }
            refreshing = true
            feedTask = Task {
                defer { if !Task.isCancelled { refreshing = false } }
                // The timeline owns its continuation. Let it release the
                // cursor before the requested head refresh uses it.
                if posts.busy {
                    for await busy in posts.$busy.values where !busy { break }
                }
                guard !Task.isCancelled, following === posts else { return }
                await posts.load(mid: nil, reset: true, incremental: true, restoring: restoring)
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
                let batch = try await head.read(feedService, keeping: previous, rules: rules)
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
                let keepTail = batch.result.next != nil && (page > 1 || freshCount != nil)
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
                    if ordered && (freshCount != nil || boundary == nil) {
                        freshCount = updated.count > incoming.count ? incoming.count : nil
                        page = batch.page
                        next = batch.result.next
                    }
                }
                if !keepTail {
                    freshCount = nil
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
                if section == .later { markLater(incoming, added: true) }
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
    @Published private(set) var libraryReady = false
    let localIndex = LocalSearchIndex()
    var pendingSpotlight: String?
    let api: BiliService
    private var accountRefresh = 0
    private let defaults = UserDefaults.standard

    init(api: BiliService = .shared) {
        self.api = api
        creatorFollows = CreatorFollows(api: api, owner: nil)
        cache = OfflineCache(suffix: UserDefaults.standard.bool(forKey: "separateLibraries") ? ".guest" : "")
        loadLocalLibrary(initial: true)
        if section == .history { category = defaults.string(forKey: "historyKind") ?? "all" }
        if section == .later {
            category = defaults.bool(forKey: "laterUnfinished") ? "2" : "0"
            sort = defaults.bool(forKey: "laterAscending") ? "asc" : "totalrank"
        }
    }

    var title: String {
        return query.isEmpty ? section.rawValue : "“\(query)” 的搜索结果"
    }

    private func stored(_ key: String) -> [Video] {
        guard let raw = defaults.object(forKey: localKey(key)) else { return [] }
        do {
            guard let data = raw as? Data else { throw ClientError("记录格式无效") }
            return try JSONDecoder().decode([Video].self, from: data).map(\.localCopy)
        } catch {
            unreadable.insert(key)
            self.error = "读取本机记录失败 · \(error.localizedDescription)"
            return []
        }
    }

    private func store(_ rows: [Video], key: String) {
        guard !unreadable.contains(key), !key.hasPrefix("history") || unreadable.isDisjoint(with: ["history", "history.latest"]) else {
            flash("本机记录损坏，已保留原件并暂停写入")
            return
        }
        do {
            defaults.set(try JSONEncoder().encode(rows), forKey: localKey(key))
            if key == "history" { defaults.removeObject(forKey: localKey("history.latest")) }
        } catch {
            self.error = "保存本机记录失败 · \(error.localizedDescription)"
        }
    }

    func personalData(_ selected: Set<PersonalSection>) throws -> PersonalArchive {
        var archive = PersonalArchive(scope: localSuffix)
        if selected.contains(.bookmarks) {
            guard !unreadable.contains("bookmarks"), folderError == nil else { throw ClientError("本机书签或分组损坏，已保留原件") }
            archive.bookmarks = bookmarks
            archive.folders = smartFolders
        }
        if selected.contains(.history) {
            guard unreadable.isDisjoint(with: ["history", "history.latest"]) else { throw ClientError("本机历史损坏，已保留原件") }
            archive.history = history
        }
        if selected.contains(.searches) {
            guard !unreadable.contains("searches") else { throw ClientError("搜索记录损坏，已保留原件") }
            archive.searches = searches
        }
        if selected.contains(.notes) { archive.notes = try LocalNote.load(key: localKey("notes")) }
        return archive
    }
    func importPersonal(_ archive: PersonalArchive, _ selected: Set<PersonalSection>) throws -> Int {
        let count = try archive.merge(selected, into: personalData(selected), defaults: defaults)
        loadLocalLibrary(initial: true)
        recentPages[.saved] = nil
        recentPages[.history] = nil
        if query.isEmpty && (section == .saved || (section == .history && !cloudHistory)) { reload() }
        return count
    }

    func remember(_ video: Video) {
        guard !defaults.bool(forKey: "incognito") else { return }
        guard video.id.hasPrefix("BV") || video.season else { return }
        let video = video.localCopy
        if history.first?.id == video.id {
            history[0] = video
            store([video], key: "history.latest")
            return
        }
        history.removeAll { $0.id == video.id }
        history.insert(video, at: 0)
        history = Array(history.prefix(300))
        store(history, key: "history")
    }

    func bookmarked(_ video: Video) -> Bool { bookmarkIDs.contains(video.id) }

    func toggleBookmark(_ video: Video) {
        guard !unreadable.contains("bookmarks") else { flash("书签损坏，已保留原件并暂停写入"); return }
        if bookmarked(video) { bookmarks.removeAll { $0.id == video.id } } else { bookmarks.insert(video.localCopy, at: 0) }
        store(bookmarks, key: "bookmarks")
        if section == .saved && query.isEmpty { items = filtered(bookmarks) }
    }

    func start() async {
        guard !started else { return }
        started = true
        await refreshAccount()
        libraryReady = true
        restoreSession()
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
        items = []
        await api.useWebSession([])
        if request == accountRefresh && fromLogin { reload() }
    }

    func signOut() async {
        saveSession()
        presentation.closeAll()
        clearQueue()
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

    func applyLibraryDefaults(_ tab: SectionID) {
        recentPages[tab] = nil
        guard section == tab, query.isEmpty else { return }
        if tab == .later {
            category = defaults.bool(forKey: "laterUnfinished") ? "2" : "0"
            sort = defaults.bool(forKey: "laterAscending") ? "asc" : "totalrank"
        } else if tab == .history { category = defaults.string(forKey: "historyKind") ?? "all" }
        reload()
    }

    func select(_ tab: SectionID) {
        presentation.focusMain()
        let changing = section != tab || !query.isEmpty
        if !changing && tab == .home && (page > 0 || loading) { return }
        if !changing && (page > 0 || following != nil) { refreshHead(); return }
        if changing { leavePage() }
        category = tab == .later && defaults.bool(forKey: "laterUnfinished") ? "2" : "0"
        if tab == .history { category = defaults.string(forKey: "historyKind") ?? "all" }
        span = "0"
        filter = ""
        sort = tab == .later && defaults.bool(forKey: "laterAscending") ? "asc" : "totalrank"
        section = tab
        search = ""
        query = ""
        if changing && restorePage(tab) { return }
        reload()
    }

    private var shortLinkTask: Task<Void, Never>?

    @discardableResult func openLink(_ input: String) -> Bool {
        shortLinkTask?.cancel()
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let route = CatalogKind.route(term) { show(route); return true }
        if let video = PostLinks.playable(term) { open(video); return true }
        guard let link = PostLinks.shortLink(term) else { return false }
        let owner = identity
        shortLinkTask = Task {
            do {
                let url = try await ShortPostLink.expand(link)
                try Task.checkCancellation()
                guard owner == identity else { return }
                if let video = PostLinks.video(url) { open(video) }
                else if let route = CatalogKind.route(url.absoluteString) { show(route) }
                else { flash("该短链接没有可在应用内打开的内容") }
            } catch { if !Task.isCancelled && owner == identity { flash(error.localizedDescription) } }
        }
        return true
    }

    func submit() {
        presentation.focusMain()
        presentation.main?.makeFirstResponder(nil)
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if openLink(term) {
            search = query
            return
        }
        if term.isEmpty { select(section); return }
        if term != query { leavePage() }
        if !defaults.bool(forKey: "incognito") {
            searches = [term] + searches.filter { $0 != term }.prefix(29)
            if unreadable.contains("searches") { flash("原搜索记录损坏，已暂停保存并保留原件") }
            else { defaults.set(searches, forKey: localKey("searches")) }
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
        freshCount = nil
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
        let hidden: Set<String>

        var rules: RecommendationRules? { section == .home && query.isEmpty ? RecommendationRules() : nil }

        func read(_ api: BiliService, keeping previous: [Video], rules: RecommendationRules?) async throws -> FeedResult {
            if let rules {
                return try await rules.fetch(after: page, keeping: previous) { index in
                    var result = try await api.feed(.home, query: "", page: index, cursor: nil, folder: nil, order: sort, recommendation: rules.source)
                    result.videos.removeAll { hidden.contains($0.id) }
                    return result
                }
            }
            var current = page
            var continuation = cursor
            var seen = Set(previous.map(\.id))
            var visited = Set<String>()
            if let cursor { visited.insert(cursor) }
            for _ in 0..<3 {
                current += 1
                let response = try await api.feed(
                    section, query: query, page: current, cursor: continuation, folder: folder, order: sort,
                    user: user, category: category, span: span, keyword: filter)
                try Task.checkCancellation()
                let added = response.videos.filter { seen.insert($0.id).inserted }
                continuation = response.next
                if let next = continuation, !visited.insert(next).inserted {
                    throw ClientError("分页位置没有前进，请刷新列表")
                }
                if !added.isEmpty || continuation == nil {
                    return (current, Page(videos: previous + added, next: continuation))
                }
            }
            return (current, Page(videos: previous, next: continuation))
        }
    }

    private var feedRequest: FeedRequest {
        FeedRequest(
            identity: identity, user: account?.mid, section: section, query: query, sort: sort, category: category,
            span: span, filter: appliedFilter, folder: folder, page: page, cursor: next,
            hidden: section == .home ? Set(hiddenVideos.map(\.id)) : [])
    }

    func prepareNextPage(coverCount: Int, width: Int) -> PageWarmup? {
        guard page > 0, next != nil, !loading, error == nil, !switching else { return nil }
        let source = feedRequest
        let rules = source.rules
        guard rules == loadedRules else { return nil }
        return preview.prepare(key: source) { [api = feedService, items = currentPageItems] ticket in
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
                let existing = currentPageItems
                let loaded = try await preview.value(key: source) { [api = feedService, items = existing] in
                    try await source.read(api, keeping: items, rules: rules)
                }
                try Task.checkCancellation()
                guard feedRequest == source else { return }
                let exhaustedBatch = rules == nil && loaded.result.videos.count == existing.count
                    && loaded.result.next != nil
                accept(loaded, rules: rules)
                if exhaustedBatch { error = "连续几页没有新内容，可继续读取下一批" }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func accept(_ loaded: FeedResult, rules: RecommendationRules?) {
        loadedRules = rules
        page = loaded.page
        var result = loaded.result.videos
        if let freshCount, loaded.result.next != nil {
            let ids = Set(result.map(\.id))
            let count = result.count
            result += items.dropFirst(freshCount).filter { !ids.contains($0.id) }
            self.freshCount = result.count == count ? nil : count
        } else {
            freshCount = nil
        }
        items = result
        next = loaded.result.next
        if section == .later && query.isEmpty { markLater(items, added: true) }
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
            (!cloudHistory || section != .history) && selected.partIndex == nil && selected.resume == 0 &&
            selected.explicitStart != true && selected.requestedEpisode == nil
        {
            video.resume = previous.resume
            video.cid = previous.cid
        }
        return video
    }

    func open(_ selected: Video) {
        if let article = selected.articleID { show(.article(article)); return }
        openWindow(resuming(selected))
    }

    func openOffline(_ cached: CachedItem, at position: Double? = nil) {
        var video = cached.video
        video.resume = position ?? cached.resumePosition(suffix: localSuffix)
        openWindow(video, cached: cached)
    }

    func openWindow(_ video: Video, cached: CachedItem? = nil, playingQueue: Bool = false,
                            collection: Bool = false, restored: SavedWindow? = nil) {
        let session = Playback(api: api, media: roles[.playback]?.api, recommendations: roles[.recommendation]?.api)
        if restored != nil { session.startRestoredPaused = true }
        session.mediaControls = mediaControls
        session.collectionQueue = collection
        session.localSuffix = localSuffix
        session.user = account?.mid
        session.video = video
        session.record = { [weak self] video in self?.remember(video) }
        session.announce = { [weak self] message in self?.flash(message) }
        session.report = { [weak self] video, part, position in self?.sync(video, part, position) }
        session.advanceQueue = { [weak self, weak session] in
            guard let self, let session else { return }
            if self.queueOwner === session, self.hasNext || (self.defaults.string(forKey: "endMode") == "loop" && !self.playedQueue.isEmpty) {
                self.playNext(in: session)
            } else if self.defaults.string(forKey: "endMode") == "related",
                      let next = session.related.first(where: { $0.id != session.video.id }) {
                session.load(self.resuming(next.video))
            }
        }
        if playingQueue || (restored == nil && hasNext && queueOwner == nil) { queueOwner = session }
        presentation.open(Workspace(.playback(video, cached), player: session), library: self)
        if let frame = restored?.frame, let window = session.window {
            let rect = NSRectFromString(frame)
            if NSScreen.screens.contains(where: { $0.visibleFrame.contains(rect) }), rect.width >= 280, rect.height >= 160 {
                window.setFrame(rect, display: true)
            }
        }
        if restored?.mini == true { session.toggleMini() }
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
        let visible: [Video]
        if section == .saved, let id = smartID, let folder = smartFolders.first(where: { $0.id == id }) {
            visible = values.filter(folder.matches)
        } else { visible = values }
        guard !filter.isEmpty else { return visible }
        return visible.filter {
            $0.title.localizedCaseInsensitiveContains(filter) || $0.author.localizedCaseInsensitiveContains(filter)
        }
    }
    func switchProfile(_ id: String, login: Bool = false) async {
        guard !switching else { return }
        saveSession()
        presentation.closeAll()
        clearQueue()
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
        if account != nil { restoreSession(windows: false) }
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

    private var canSync: Bool {
        historyPaused != true && defaults.bool(forKey: "syncProgress") && !defaults.bool(forKey: "incognito")
    }
    func sync(_ video: Video, _ part: Part, _ time: Int) {
        guard let user = historyProfile?.mid, canSync else { return }
        let previous = progressTask
        progressTask = Task {
            await previous?.value
            guard !Task.isCancelled, self.historyProfile?.mid == user, self.canSync else { return }
            do { try await historyService.submit(.progress(video, part, time), user: user) } catch {
                if !Task.isCancelled && self.historyProfile?.mid == user { flash("进度同步失败 · " + error.localizedDescription) }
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
                        player.applyReaction(liked: on)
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
        let usesHistory: Bool
        switch action {
        case .pauseHistory, .removeHistory, .clearRecords: usesHistory = true
        default: usesHistory = false
        }
        guard let user = (usesHistory ? historyProfile : account)?.mid else { showLogin = true; return }
        Task {
            do {
                guard (usesHistory ? historyProfile : account)?.mid == user else { return }
                let warning = try await usesHistory ? historyService.submit(action, user: user) : submitInteraction(action, user: user)
                guard user == (usesHistory ? historyProfile : account)?.mid else { return }
                switch action {
                case .later(let video, let on): markLater([video], added: on)
                case .deleteLater(let ids), .transferLater(let ids, _, true): removeLater(ids)
                case .cleanLater:
                    laterStates.removeAll()
                    for player in presentation.players { player.laterKnown = false }
                    recentPages[.later] = nil
                default: break
                }
                then()
                flash(warning ?? success)
            } catch { if user == (usesHistory ? historyProfile : account)?.mid { flash(error.localizedDescription) } }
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
    func refreshComments(for aid: Int, delta: Int = 0) {
        for session in presentation.players where session.aid == aid {
            if delta != 0, let count = session.detail?.counts.comments {
                session.detail?.counts.comments = max(0, count + delta)
            }
            session.resetComments()
        }
    }
    private var sessionKey: String { identity + "." + String(account?.mid ?? 0) + localSuffix }

    func saveSession() {
        guard !defaults.bool(forKey: "incognito") else { return }
        do {
            if defaults.bool(forKey: "restoreQueue") {
                let snapshot = SavedQueue(pending: queue, played: playedQueue, source: queueSource, owner: queueOwner?.video.id)
                defaults.set(try JSONEncoder().encode(snapshot), forKey: "queue." + sessionKey)
            }
            if defaults.bool(forKey: "restoreWindows") {
                let windows = presentation.players.compactMap { session -> SavedWindow? in
                    guard session.video.queueable, !session.video.live else { return nil }
                    var video = session.video
                    video.cid = session.part?.id ?? video.cid
                    video.requestedEpisode = session.part?.episode ?? video.requestedEpisode
                    video.resume = session.clock.ended ? 0 : session.clock.time
                    return SavedWindow(video: video, offline: session.offline != nil,
                                       frame: session.window.map { NSStringFromRect(session.normalFrame ?? $0.frame) },
                                       mini: session.mini, collection: session.collectionQueue, ownsQueue: queueOwner === session)
                }
                defaults.set(try JSONEncoder().encode(windows), forKey: "windows." + sessionKey)
            }
        } catch { flash("无法保存会话 · " + error.localizedDescription) }
    }
    func forgetSession(_ key: String) { defaults.removeObject(forKey: key + "." + sessionKey) }

    func restoreSession(windows: Bool = true) {
        guard !defaults.bool(forKey: "incognito") else { return }
        do {
            var owner: String?
            if defaults.bool(forKey: "restoreQueue"), let bytes = defaults.data(forKey: "queue." + sessionKey) {
                let snapshot = try JSONDecoder().decode(SavedQueue.self, from: bytes)
                queue = snapshot.pending.filter(\.queueable).map(\.localCopy)
                playedQueue = snapshot.played.filter(\.queueable)
                queueSource = snapshot.source
                owner = snapshot.owner
            }
            guard windows, defaults.bool(forKey: "restoreWindows"),
                  let bytes = defaults.data(forKey: "windows." + sessionKey) else { return }
            let snapshots = try JSONDecoder().decode([SavedWindow].self, from: bytes)
            let key = sessionKey
            Task {
                let source = cache
                while source.indexing && key == sessionKey {
                    do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                }
                guard source === cache, key == sessionKey, !switching, defaults.bool(forKey: "restoreWindows"),
                      !defaults.bool(forKey: "incognito") else { return }
                for entry in snapshots where entry.video.queueable && !entry.video.live {
                    let cached = entry.offline ? cache.items.first { $0.video.id == entry.video.id && $0.video.cid == entry.video.cid } : nil
                    if entry.offline && cached == nil { flash("未找到离线文件，已跳过 " + entry.video.title); continue }
                    let owns = entry.ownsQueue ?? (owner == entry.video.id)
                    openWindow(entry.video, cached: cached, playingQueue: owns && owner != nil,
                               collection: entry.collection == true && owner != nil, restored: entry)
                }
            }
        } catch { flash("无法恢复上次会话 · " + error.localizedDescription) }
    }

    func clearQueue() {
        cancelQueueRead()
        queueSource = nil
        playedQueue.removeAll()
        queueOwner = nil
        queueError = nil
        queue = []
    }
    func cancelQueueRead() {
        queueRead?.cancel()
        queueRead = nil
        queueLoading = false
        waitingForQueue = nil
        nextWithoutWindow = false
    }
    func enqueue(_ video: Video, first: Bool = false) {
        guard video.queueable else { return }
        if queueOwner == nil { queueOwner = presentation.recentPlayer }
        if first { queue.insert(video, at: 0) } else { queue.append(video) }
        queueSource?.seen.insert(video.id)
        flash(first ? "将在下一项播放" : "已加入播放队列")
    }

    func playFeed(reversed: Bool) {
        let items = currentPageItems
        var source: QueueSource?
        if next != nil, [.favorites, .later].contains(section) {
            source = QueueSource(kind: section == .later ? .later : .favorites, folder: folder, order: sort,
                                 category: category, keyword: appliedFilter, page: page, seen: Set(items.map(\.id)))
        }
        startList(items, source: source, reversed: reversed)
    }
    func playShelf(_ shelf: Shelf, videos: [Video], page: Int, more: Bool, reversed: Bool) {
        let source = more ? QueueSource(kind: shelf.season ? .collection : .favorites, folder: shelf.number,
                                        page: page, seen: Set(videos.map(\.id)), count: shelf.count) : nil
        startList(videos, source: source, reversed: reversed)
    }
    private func startList(_ videos: [Video], source: QueueSource?, reversed: Bool) {
        if !reversed { playAll(videos, source: source); return }
        guard var remaining = source else { playAll(Array(videos.reversed())); return }
        cancelQueueRead()
        queueLoading = true
        queueError = nil
        flash("正在读取完整列表，可在播放队列中取消")
        queueRead = Task {
            do {
                var entries = videos
                var repeated = 0
                while remaining.more {
                    let page = try await remaining.next(api)
                    repeated = page.isEmpty ? repeated + 1 : 0
                    guard repeated < 4 || !remaining.more else { throw ClientError("连续返回重复页，未替换当前播放队列") }
                    entries += page
                }
                try Task.checkCancellation()
                playAll(Array(entries.reversed()))
            } catch {
                if !Task.isCancelled {
                    queueLoading = false
                    queueError = error.localizedDescription
                    flash("倒序列表读取失败 · " + error.localizedDescription)
                }
            }
        }
    }
    func playAll(_ videos: [Video], collection: Bool = false, source: QueueSource? = nil, in session: Playback? = nil) {
        let playable = videos.filter(\.queueable)
        guard let first = playable.first else { flash("列表中没有可播放内容"); return }
        clearQueue()
        queueSource = source
        playedQueue = [first]
        queue = Array(playable.dropFirst())
        if let session {
            queueOwner = session
            session.collectionQueue = collection
            session.load(resuming(first))
        } else {
            openWindow(resuming(first), playingQueue: true, collection: collection)
        }
        if queue.count <= 3 { continueQueue() }
    }
    func continueQueue() {
        guard var source = queueSource, !queueLoading else { return }
        queueLoading = true
        queueError = nil
        queueRead = Task {
            do {
                var added = [Video]()
                for _ in 0..<3 {
                    added = try await source.next(api)
                    if !added.isEmpty || !source.more { break }
                }
                try Task.checkCancellation()
                source.seen.formUnion(queue.map(\.id))
                queueSource = source.more ? source : nil
                queue += added.filter { item in !queue.contains { $0.id == item.id } }
                queueLoading = false
                if added.isEmpty && source.more {
                    queueError = "连续重复页，可继续读取"
                } else if let session = waitingForQueue, session === queueOwner {
                    waitingForQueue = nil
                    playNext(in: session)
                } else if nextWithoutWindow {
                    nextWithoutWindow = false
                    playNext()
                }
            } catch {
                if !Task.isCancelled {
                    queueLoading = false
                    queueError = error.localizedDescription
                    flash("队列续页失败 · " + error.localizedDescription)
                }
            }
        }
    }
    func playAt(_ index: Int, in session: Playback? = nil) {
        guard queue.indices.contains(index) else { return }
        if index > 0 {
            playedQueue.append(contentsOf: queue.prefix(index))
            queue.removeFirst(index)
        }
        if let session, session.window != nil { playNext(in: session) }
        else { playNext() }
    }
    func playNext() {
        if let owner = presentation.keyPlayer ?? queueOwner {
            playNext(in: owner)
        } else if !queue.isEmpty {
            let next = queue.removeFirst()
            playedQueue.append(next)
            openWindow(resuming(next), playingQueue: true)
            if queue.count <= 3 { continueQueue() }
        } else if queueSource != nil {
            nextWithoutWindow = true
            continueQueue()
        }
    }
    func playNext(in session: Playback) {
        queueOwner = session
        if queue.isEmpty && queueSource != nil {
            waitingForQueue = session
            continueQueue()
            return
        }
        if queue.isEmpty && defaults.string(forKey: "endMode") == "loop" {
            queue = playedQueue
            playedQueue = []
        }
        guard !queue.isEmpty else { return }
        let item = queue.removeFirst()
        playedQueue.append(item)
        let next = resuming(item)
        if session.collectionQueue, session.detail?.collection.contains(where: { $0.video.id == next.id }) != true {
            session.collectionQueue = false
        }
        session.load(next)
        if queue.count <= 3 { continueQueue() }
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
        } else if section == .history {
            let keys = rows.compactMap { $0.historyKey ?? $0.aid.map { "archive_\($0)" } }
            guard keys.count == selection.count else { flash("所选记录缺少删除编号"); return }
            perform(.removeHistory(keys), "已移除所选云端记录") { self.reload() }
        } else if !aids.isEmpty && aids.count == rows.count {
            let action: Interaction
            if section == .favorites, let folder {
                action = .favorite(aids, [], [folder])
            } else if section == .later {
                action = .deleteLater(aids)
            } else {
                return
            }
            perform(action, "已移除所选视频") { self.reload() }
        } else {
            flash("所选条目中有不支持批量管理的内容")
        }
    }
}
