import SwiftUI

@MainActor final class PlayClock: ObservableObject {
    @Published var videoSize = CGSize(width: 16, height: 9)
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var seeking: Double?
    @Published var paused = false
    @Published var ended = false
    @Published var buffering = false
    @Published var speed = 1.0
    @Published var info = ""
    var timeline = MediaTimeline()
}

enum Panel: String, CaseIterable, Identifiable {
    case related = "推荐"
    case comments = "评论"
    case parts = "分集"
    case collection = "合集"
    case transcript = "文稿"
    var id: String { rawValue }
}

@MainActor final class Playback: ObservableObject {
    @Published var engine: VideoEngine?
    @Published var pip: PictureInPicture?
    @Published var showingPiP = false
    @Published var pipError: String?
    @Published var video = Video(id: "", title: "")
    @Published var detail: Detail?
    @Published var part: Part?
    @Published var sources = [Source]()
    @Published var source: Source?
    @Published var failed: String?
    @Published var ready = false
    @Published var related = [RelatedVideo]()
    @Published private(set) var fetchingRelated = false
    private var relatedTask: Task<Void, Never>?
    @Published var comments = [Comment]()
    @Published var commentError: String?
    @Published var relatedError: String?
    @Published var fetchingComments = false
    @Published var moreComments = true
    @Published var panel = Panel.related
    @Published var commentSort = 2
    @Published var engagement = Engagement()
    @Published private(set) var followedCreators: Set<Int>?
    @Published private(set) var creatorsError: String?
    private var creatorsTask: Task<Void, Never>?
    @Published var tags: [String] = []
    @Published var liveLines: [RoomLine] = []
    @Published var highlights: [RoomLine] = []
    @Published var liveShield = LiveShield()
    @Published var roomConnected = false
    @Published var roomWarning: String?
    private var nextLiveLane = 0
    private var roomPrefetch: Task<Void, Never>?
    private var loadedBullets = BarrageSegments()
    private var activeSegment: Int?

    var advanceQueue: (() -> Void)?
    var report: ((Video, Part, Int) -> Void)?
    private var lastReported = Date.distantPast
    private var engagementTask: Task<Void, Never>?
    private var reactionRevision = 0
    private var countsTask: Task<Void, Never>?
    @Published var countsError: String?
    private var liveTask: Task<Void, Never>?
    var user: Int? {
        didSet {
            if user != oldValue {
                commentPreview.cancel()
                readCreatorRelations()
            }
            if user == nil { engagement = Engagement() }
        }
    }
    var aid: Int { part?.aid ?? detail?.aid ?? 0 }
    @Published var reversedEpisodes = false
    // Collection queues already contain the individual pages in playback order.
    var collectionQueue = false
    var nextPart: Part? {
        guard let parts = detail?.parts, let index = parts.firstIndex(where: { $0.id == part?.id }),
            parts.indices.contains(index + (reversedEpisodes ? -1 : 1))
        else { return nil }
        return parts[index + (reversedEpisodes ? -1 : 1)]
    }
    private(set) var bulletRevision = 0
    @Published var bullets = [Bullet]() { didSet { bulletRevision += 1 } }
    @Published var bulletError: String?
    @Published var subtitles = [Subtitle]()
    @Published var subtitleError: String?
    @Published private(set) var primaryText = CaptionIndex()
    @Published private(set) var secondaryText = CaptionIndex()
    var captions: [Cue] { primaryText.rows }
    @Published private(set) var secondaryID = ""
    private var localTracks = [String: [Cue]]()
    private var secondCaptionTask: Task<Void, Never>?
    private var importTask: Task<Void, Never>?
    @Published var outline: VideoOutline?
    @Published var outlineMessage: String?
    @Published var readingOutline = false
    private var outlineTask: Task<Void, Never>?
    @Published var loopStart: Double?
    @Published var loopEnd: Double?
    @Published var pauseDeadline: Date?
    private var timerTask: Task<Void, Never>?
    @Published var transientRate = UserDefaults.standard.bool(forKey: "temporarySpeed")
    var startRestoredPaused = false
    @Published var questions = [StoryQuestion]()
    private var storyValues = [String: Double]()
    @Published private(set) var previousEdges = [(part: Part, values: [String: Double], time: Double)]()
    func decide(_ choice: StoryChoice) {
        guard let part else { return }
        previousEdges.append((part, storyValues, max(0, clock.time - 1.5)))
        storyValues = choice.values
        choose(choice.part, continuing: true)
    }
    func backToQuestion() {
        guard let last = previousEdges.popLast() else { return }
        storyValues = last.values
        choose(last.part, start: last.time, continuing: true)
    }
    @Published var chapters = [Cue]()
    @Published var marks = [SponsorMark]()
    var sponsors: [Cue] {
        SponsorMark.selected(
            marks, categories: UserDefaults.standard.string(forKey: "sponsorCategories") ?? "sponsor")
    }
    private var segmentMuted = false
    @Published var skipError: String?
    @Published var audioOnly = false
    @Published var mediaHasVideo = false
    @Published var recording = false
    private var skipTask: Task<Void, Never>?
    private var skipped = Set<Double>()
    var announce: ((String) -> Void)?
    @Published var subtitleID = ""
    @Published private(set) var controlsVisible = false
    @Published var showingEpisodes = false {
        didSet {
            if showingEpisodes {
                hideTask?.cancel()
                hideTask = nil
            } else { reveal() }
        }
    }
    @Published var controlsLocked = false {
        didSet {
            if controlsLocked { cancelPlaybackInput(); hideControls() }
            else { reveal() }
        }
    }
    @Published var choosingCoins = false
    @Published var inWatchLater = false
    @Published var laterKnown = false
    private var laterRevision = 0
    func setLater(_ value: Bool) {
        laterRevision += 1
        if inWatchLater != value { inWatchLater = value }
        if !laterKnown { laterKnown = true }
    }
    let input = PlaybackInput()
    var canUseSurface: Bool { ready && !controlsLocked && !changingVolume && !showingEpisodes && trackedMenu == nil }
    @Published var statsVisible = false { didSet { engine?.diagnostics = statsVisible } }
    let progress = PlaybackProgress()
    func loadPreview() {
        guard !local, let part, let bv = part.bvid ?? (video.id.hasPrefix("BV") ? video.id : nil) else { return }
        progress.load(bv, aid: aid, cid: part.id)
    }
    func selectDubbing(_ language: String) {
        guard let part, let source, user != nil else {
            announce?("请先登录")
            return
        }
        let id = video.id
        streamTask?.cancel()
        streamTask = Task {
            do {
                let options = try await mediaAPI.sources(
                    id, cid: part.id, preferHEVC: UserDefaults.standard.bool(forKey: "preferHEVC"), language: language
                )
                try Task.checkCancellation()
                guard let stream = options.first(where: { $0.id == source.id }), stream.language == language else {
                    throw ClientError("此配音没有返回当前画质")
                }
                sources = options
                switchQuality(stream)
            } catch { if !Task.isCancelled { announce?(error.localizedDescription) } }
        }
    }
    @Published var shaderLevel = 0 {
        didSet {
            engine?.applyAnimeShader(shaderLevel)
            if video.season { UserDefaults.standard.set(shaderLevel, forKey: "animeShader") }
        }
    }
    @Published var showSummary = false
    @Published var showBullets = UserDefaults.standard.bool(forKey: "bullets") {
        didSet {
            UserDefaults.standard.set(showBullets, forKey: "bullets")
            if video.live {
                if showBullets && engine != nil { startLiveChat() } else { stopLiveChat() }
            } else if showBullets {
                fetchBullets()
            }
        }
    }
    @Published var rate = UserDefaults.standard.double(forKey: "speed").clampedSpeed {
        didSet {
            if !transientRate { UserDefaults.standard.set(rate, forKey: "speed") }
            if !boosting { applyRate(rate) }
        }
    }
    @Published var volume = (UserDefaults.standard.object(forKey: "volume") as? Double) ?? 65 {
        didSet {
            UserDefaults.standard.set(volume, forKey: "volume")
            engine?.setNumber(segmentMuted ? 0 : volume, forOption: "volume")
        }
    }

    let clock = PlayClock()
    var record: ((Video) -> Void)?
    weak var window: NSWindow?
    weak var mediaControls: DesktopPlayback?
    @Published var normalFrame: NSRect?
    var mini: Bool { normalFrame != nil }
    @Published var theater = false {
        didSet { if !theater && !fullScreen && controlsLocked { controlsLocked = false } }
    }
    @Published var fullScreen = false {
        didSet { if !fullScreen && !theater && controlsLocked { controlsLocked = false } }
    }
    @Published var changingFullScreen = false
    private var pauseOnStart = false

    private var releaseOnPause = false
    private var releaseTask: Task<Void, Never>?

    func yieldPlayback(forNewWindow: Bool = false) {
        pausedByWindow = false
        if let engine { engine.setPaused(true) } else { pauseOnStart = true }
        guard forNewWindow, !video.live, engine?.isResting != true, releaseTask == nil else { return }
        // The previous window can still be waiting for its stream or first
        // frame. Start the grace period only after a real pause is confirmed.
        releaseOnPause = true
        if ready && clock.paused { scheduleRelease() }
    }

    func cancelPendingRelease() {
        releaseOnPause = false
        releaseTask?.cancel()
        releaseTask = nil
    }

    private func scheduleRelease() {
        releaseOnPause = false
        releaseTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard let self else { return }
            releaseTask = nil
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: "releasePausedVideo") == nil || defaults.bool(forKey: "releasePausedVideo"),
                  ready, clock.paused, !clock.ended, clock.seeking == nil, !audioOnly, !recording,
                  !mini, pip?.active != true, window?.isKeyWindow == false else { return }
            engine?.releasePausedMedia()
        }
    }

    func toggleTheater() {
        if mini { toggleMini(); return }
        // Live and local playback already fill the whole window.
        guard !local, !video.live, !fullScreen else { return }
        theater.toggle()
    }

    func togglePresentation(inWindow: Bool) {
        guard !changingFullScreen else { return }
        if mini { toggleMini(); return }
        if fullScreen || window?.styleMask.contains(.fullScreen) == true {
            theater = false
            window?.toggleFullScreen(nil)
        } else if theater || inWindow {
            toggleTheater()
        } else {
            window?.toggleFullScreen(nil)
        }
    }

    private func applyRate(_ value: Double) {
        clock.speed = value
        engine?.setNumber(value, forOption: "speed")
    }

    // Holding the arrow is temporary. Only an explicit speed selection
    // changes the preference used when opening the next video.
    private var forwardHold: Task<Void, Never>?
    var holdingForward: Bool { forwardHold != nil }
    private(set) var boosting = false

    func pressForward() {
        guard ready, !video.live, forwardHold == nil else { return }
        forwardHold = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let self, !clock.paused, !clock.ended else { return }
            boosting = true
            applyRate((UserDefaults.standard.object(forKey: "holdSpeed") as? Double ?? 3).clampedSpeed)
        }
    }

    func releaseForward(cancelled: Bool = false) {
        guard let forwardHold else { return }
        forwardHold.cancel()
        self.forwardHold = nil
        if boosting {
            boosting = false
            applyRate(rate)
        } else if !cancelled {
            let jump = UserDefaults.standard.object(forKey: "jumpInterval") as? Int ?? 10
            seek(clock.time + Double(jump))
        }
    }

    let api: BiliService
    let mediaAPI: BiliService
    let recommendationAPI: BiliService
    init(api: BiliService = .shared, media: BiliService? = nil, recommendations: BiliService? = nil) {
        self.api = api
        mediaAPI = media ?? api
        recommendationAPI = recommendations ?? api
    }

    private var tasks = [Task<Void, Never>]()
    private var initialStream: Task<[Source], Error>?
    private var streamTask: Task<Void, Never>?
    private var captionTask: Task<Void, Never>?
    private var textTask: Task<Void, Never>?
    private var bulletTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var hideDeadline = ContinuousClock.now
    private var pointerInside = false
    private var changingVolume = false
    private weak var trackedMenu: NSMenu?
    private var commentPage = 0
    private var commentTask: Task<Void, Never>?
    private let commentPreview = PageBuffer<CommentPage>()
    var localSuffix = ""
    private(set) var offline: CachedItem?
    private var cachedText = OfflineText()
    var hasOfflineText: Bool { offline != nil && !cachedText.empty }
    private var previousVolume = 65.0
    private var activePlayback: NSObjectProtocol?

    static func beginPlaybackActivity() -> NSObjectProtocol {
        ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .userInitiatedAllowingIdleSystemSleep],
            reason: "正在播放视频")
    }

    private func setPlaying(_ playing: Bool) {
        if playing && activePlayback == nil {
            activePlayback = Self.beginPlaybackActivity()
        } else if !playing, let activity = activePlayback {
            ProcessInfo.processInfo.endActivity(activity)
            activePlayback = nil
        }
    }

    func mute() {
        if volume > 0 {
            previousVolume = volume
            volume = 0
        } else {
            volume = previousVolume
        }
    }
    private var lastSaved = Date.distantPast
    private var pauseBeforeSeek = false
    var local: Bool { video.catalogStream || video.id.hasPrefix("/") || offline != nil }

    func load(_ item: Video, cached: CachedItem? = nil) {
        reversedEpisodes = false
        pauseOnStart = startRestoredPaused
        startRestoredPaused = false
        let deadline = pauseDeadline
        close()
        if let deadline { setPauseDeadline(deadline) }
        previousEdges = []
        storyValues = [:]
        if video.id != item.id { inWatchLater = false; laterKnown = false; laterRevision += 1 }
        video = item
        shaderLevel = item.season ? UserDefaults.standard.integer(forKey: "animeShader") : 0
        engagement = Engagement()
        tags = []
        liveLines = []
        highlights = []
        nextLiveLane = 0
        liveShield = LiveShield()
        roomWarning = nil
        detail = nil
        part = nil
        panel = .related
        related = []
        comments = []
        relatedError = nil
        commentError = nil
        failed = nil
        source = nil
        sources = []
        moreComments = true
        fetchingComments = false
        commentPage = 0
        showSummary = UserDefaults.standard.bool(forKey: "alwaysExpandIntroPanel")
        resetText()
        offline = cached
        cachedText = OfflineText()
        if let cached {
            textTask = Task {
                do {
                    let (archive, entries) = try await OfflineText.load(cached)
                    try Task.checkCancellation()
                    cachedText = archive
                    subtitles = archive.options + subtitles.filter { localTracks[$0.id] != nil }
                    applySubtitlePreference()
                    chapters = archive.chapters
                    bullets = entries
                } catch {
                    if !Task.isCancelled {
                        subtitleError = error.localizedDescription
                        announce?("离线附件 · " + error.localizedDescription)
                    }
                }
            }
            play(path: cached.videoFile.path, audio: cached.audioFile?.path, start: item.resume)
            return
        }
        if item.catalogStream {
            streamTask = Task {
                do {
                    let streams = try await mediaAPI.catalogSources(
                        item, preferHEVC: UserDefaults.standard.bool(forKey: "preferHEVC"))
                    try Task.checkCancellation()
                    guard let first = streams.first else { throw ClientError("没有可用的媒体流") }
                    sources = streams
                    let quality = UserDefaults.standard.integer(forKey: "quality")
                    let chosen = streams.first { $0.id == quality } ?? streams.first { $0.id <= 120 } ?? first
                    source = chosen
                    play(path: chosen.video, audio: chosen.audio, start: item.resume)
                } catch { if !Task.isCancelled { failed = error.localizedDescription } }
            }
            return
        }
        if item.live {
            streamTask = Task {
                do {
                    let live = try await mediaAPI.liveSource(item)
                    try Task.checkCancellation()
                    source = live
                    play(path: live.video, audio: nil, start: 0)
                    if showBullets { startLiveChat() }
                } catch { if !Task.isCancelled { failed = error.localizedDescription } }
            }
            return
        }
        if local {
            play(path: item.id, audio: nil, start: item.resume)
            return
        }
        // A feed item may already identify the exact video part. Resolve its
        // URL alongside metadata, but wait for detail/part validation to play.
        let codec = UserDefaults.standard.bool(forKey: "preferHEVC")
        if item.id.hasPrefix("BV"), item.cid > 0, item.partIndex == nil {
            initialStream = Task { [mediaAPI] in try await mediaAPI.sources(item.id, cid: item.cid, preferHEVC: codec) }
        }
        if item.id.hasPrefix("BV"), let oid = item.aid { prepareInitialComments(oid) }
        tasks.append(
            Task {
                defer {
                    if !Task.isCancelled {
                        initialStream?.cancel()
                        initialStream = nil
                    }
                }
                do {
                    let result = try await item.season ? api.seriesDetail(item) : api.detail(item.id)
                    try Task.checkCancellation()
                    detail = result
                    video = result.video
                    readCreatorRelations()
                    let target = item.partIndex.flatMap {
                        $0 > 0 && $0 <= result.parts.count ? result.parts[$0 - 1] : nil
                    }
                    guard
                        let selected = target ?? result.parts.first(where: {
                            $0.id == (item.requestedEpisode == nil ? item.cid : result.video.cid)
                        })
                            ?? result.parts.first
                    else {
                        return
                    }
                    let prefs = UserDefaults.standard
                    if collectionQueue && !result.collection.isEmpty {
                        panel = .collection
                    } else if prefs.bool(forKey: "defaultShowComment")
                        && (prefs.object(forKey: item.season ? "showBangumiReply" : "showVideoReply") as? Bool ?? true)
                    {
                        panel = .comments
                    } else if item.season {
                        panel = .parts
                    } else if prefs.object(forKey: "showRelatedVideo") as? Bool == false {
                        if result.parts.count > 1 {
                            panel = .parts
                        } else if !result.collection.isEmpty {
                            panel = .collection
                        } else if prefs.object(forKey: "showVideoReply") as? Bool != false {
                            panel = .comments
                        }

                    }
                    var prepared: Task<[Source], Error>?
                    if result.video.id == item.id, selected.id == item.cid,
                        UserDefaults.standard.bool(forKey: "preferHEVC") == codec
                    {
                        prepared = initialStream
                        initialStream = nil
                    }
                    choose(selected, start: item.resume, prepared: prepared)
                    if !video.season { refreshEngagement() }
                    if !item.season {
                        do {
                            let result = try await api.tags(result.aid)
                            if !Task.isCancelled { tags = result }
                        } catch { if !Task.isCancelled { tagError = error.localizedDescription } }
                    }
                } catch { if !Task.isCancelled { failed = error.localizedDescription } }
            })
        if !item.season { refreshRelated() }
    }

    func refreshRelated() {
        guard !fetchingRelated, !video.season, !video.live, !local else { return }
        let id = video.id
        fetchingRelated = true
        relatedError = nil
        relatedTask = Task {
            defer { if !Task.isCancelled { fetchingRelated = false } }
            do {
                let result = try await recommendationAPI.related(id)
                try Task.checkCancellation()
                var ids = Set([id])
                related = result.filter { ids.insert($0.id).inserted }
            } catch { if !Task.isCancelled { relatedError = error.localizedDescription } }
        }
    }

    func reload() {
        var item = video
        if let part { item.cid = part.id }
        item.resume = clock.time
        load(item, cached: offline)
    }

    @Published var tagError: String?
    @Published var engagementError: String?

    func applyReaction(liked: Bool? = nil, coins: Int = 0, favorite: Bool? = nil) {
        reactionRevision &+= 1
        var flags = engagement
        var counts = detail?.counts ?? VideoCounts()
        if let liked, liked != flags.liked {
            counts.likes = counts.likes.map { max(0, $0 + (liked ? 1 : -1)) }
            flags.liked = liked
        }
        if let favorite, favorite != flags.favorite {
            counts.favorites = counts.favorites.map { max(0, $0 + (favorite ? 1 : -1)) }
            flags.favorite = favorite
        }
        if coins > 0 {
            counts.coins = counts.coins.map { $0 + coins }
            flags.coins += coins
        }
        if detail?.counts != counts { detail?.counts = counts }
        engagement = flags
    }

    // The season API supplies aggregate figures. Request only the playing
    // episode's archive, and discard a response after an episode change.
    func readCounts() {
        countsTask?.cancel()
        countsError = nil
        guard aid > 0, detail != nil else { return }
        let previous = detail?.counts
        countsTask = Task { [weak self, api, aid] in
            do {
                var values = try await api.videoCounts(aid)
                guard let self, !Task.isCancelled, self.aid == aid, let current = detail?.counts else { return }
                if current.likes != previous?.likes { values.likes = current.likes }
                if current.favorites != previous?.favorites { values.favorites = current.favorites }
                if current.coins != previous?.coins { values.coins = current.coins }
                if current.comments != previous?.comments { values.comments = current.comments }
                if current.shares != previous?.shares { values.shares = current.shares }
                detail?.counts = values
            } catch {
                if !Task.isCancelled, self?.aid == aid { self?.countsError = error.localizedDescription }
            }
        }
    }

    func readCreatorRelations() {
        creatorsTask?.cancel()
        followedCreators = nil
        creatorsError = nil
        guard let user, let team = detail?.creators, !team.isEmpty else { return }
        let ids = team.map(\.id).filter { $0 != user }
        guard !ids.isEmpty else { return }
        creatorsTask = Task { [weak self, api] in
            do {
                let follows = try await api.followedCreators(ids)
                if !Task.isCancelled { self?.followedCreators = follows }
            } catch { if !Task.isCancelled { self?.creatorsError = error.localizedDescription } }
        }
    }

    func setFollowing(_ mid: Int, _ followed: Bool) {
        if video.mid == mid { engagement.following = followed }
        guard detail?.creators.contains(where: { $0.id == mid }) == true else { return }
        guard followedCreators != nil else { readCreatorRelations(); return }
        if followed { followedCreators?.insert(mid) } else { followedCreators?.remove(mid) }
    }

    func refreshEngagement() {
        engagementTask?.cancel()
        engagementError = nil
        guard user != nil, aid > 0 else { return }
        let revision = reactionRevision
        let readLater = laterRevision
        engagementTask = Task {
            do {
                var flags = try await api.engagement(video, aid: aid, episode: part?.episode)
                guard !Task.isCancelled else { return }
                if revision != reactionRevision {
                    flags.liked = engagement.liked
                    flags.favorite = engagement.favorite
                    flags.coins = engagement.coins
                }
                if let later = flags.watchLater, readLater == laterRevision { setLater(later) }
                engagement = flags
            } catch { if !Task.isCancelled { engagementError = error.localizedDescription } }
        }
    }

    private func stopLiveChat() {
        liveTask?.cancel()
        liveTask = nil
        roomPrefetch?.cancel()
        roomPrefetch = nil
        roomConnected = false
    }

    func startLiveChat() {
        guard video.live, engine != nil else { return }
        stopLiveChat()
        let room = String(video.id.dropFirst(5))
        let account = user ?? 0
        bulletError = nil
        roomWarning = nil
        liveTask = Task { [weak self, api] in
            do {
                try await api.streamRoom(room, user: account) { events in
                    guard !Task.isCancelled else { return }
                    self?.acceptLive(events)
                }
            } catch {
                if !Task.isCancelled {
                    self?.roomConnected = false
                    self?.bulletError = "直播弹幕连接已中断 · " + error.localizedDescription
                }
            }
        }
        roomPrefetch = Task {
            var warnings = [String]()
            if account > 0 {
                do {
                    let shield = try await api.liveShield(room)
                    try Task.checkCancellation()
                    liveShield = shield
                } catch { warnings.append("屏蔽列表 · " + error.localizedDescription) }
            }
            guard !Task.isCancelled else { return }
            if liveLines.isEmpty {
                do {
                    let lines = try await api.liveLines(room)
                    try Task.checkCancellation()
                    if liveLines.isEmpty {
                        acceptLive(
                            lines.map {
                                .message(
                                    RoomLine(id: $0.id, uid: 0, author: $0.author, text: $0.text, color: $0.color))
                            })
                    }
                } catch { warnings.append("最近弹幕 · " + error.localizedDescription) }
            }
            guard !Task.isCancelled else { return }
            do {
                let messages = try await api.roomHighlights(room)
                try Task.checkCancellation()
                acceptLive(messages.reversed().map(RoomEvent.message))
            } catch { warnings.append("醒目留言 · " + error.localizedDescription) }
            if !Task.isCancelled { roomWarning = warnings.isEmpty ? nil : warnings.joined(separator: "，") }
        }
    }

    private func acceptLive(_ events: [RoomEvent]) {
        var known = Set(liveLines.map(\.id))
        var lines = liveLines
        var cards = highlights
        let now = Int(Date().timeIntervalSince1970)
        cards.removeAll { $0.expiry > 0 && $0.expiry <= now }
        let time = clock.timeline.value(at: CACurrentMediaTime())
        var outgoing = bullets.filter { $0.start > time - 13 }
        var count = 0
        for event in events {
            switch event {
            case .authorized:
                roomConnected = true
            case .withdrawal(let ids):
                lines.removeAll { ids.contains($0.id) }
                cards.removeAll { ids.contains($0.id) }
            case .message(let line):
                guard known.insert(line.id).inserted else { continue }
                lines.append(line)
                if line.isHighlighted {
                    if line.expiry == 0 || line.expiry > now { cards.append(line) }
                    continue
                }
                if count >= 10 { continue }
                let lane = line.mode == 5 ? 0 : nextLiveLane % 10 + 1
                outgoing.append(
                    Bullet(
                        start: time + 0.12 * Double(count), text: line.text, color: line.color,
                        lane: lane, mode: line.mode, id: line.id, owner: String(line.uid),
                        isEmoji: !line.emote.isEmpty))
                nextLiveLane += 1
                count += 1
            }
        }
        if cards != highlights { highlights = Array(cards.suffix(100)) }
        if lines != liveLines { liveLines = Array(lines.suffix(300)) }
        if count > 0 { bullets = Array(outgoing.sorted { $0.start < $1.start }.suffix(300)) }
    }

    func resetComments() {
        commentTask?.cancel()
        commentPreview.cancel()
        comments = []
        moreComments = true
        fetchingComments = false
        commentPage = 0
        commentError = nil
        if panel == .comments { loadComments() }
    }

    private var nextComments: CommentPageRequest {
        CommentPageRequest(oid: aid, type: 1, root: 0, sort: commentSort, page: commentPage + 1, user: user)
    }

    // Overlap the first page with video loading. If metadata confirms the same
    // oid, the existing page buffer reuses the completed or in-flight request.
    func prepareInitialComments(_ oid: Int) {
        guard oid > 0, commentPage == 0, moreComments, !fetchingComments, commentError == nil else { return }
        let prefs = UserDefaults.standard
        guard !prefs.bool(forKey: "incognito"),
            prefs.object(forKey: video.season ? "showBangumiReply" : "showVideoReply") as? Bool != false
        else { return }
        if aid == oid {
            loadComments()
            return
        }
        let request = CommentPageRequest(oid: oid, type: 1, root: 0, sort: commentSort, page: 1, user: user)
        _ = commentPreview.prepare(key: request) { [api] _ in try await request.read(using: api) }
    }

    func prepareComments() -> PageWarmup? {
        guard panel == .comments, aid > 0, commentPage > 0, moreComments, !fetchingComments, commentError == nil
        else { return nil }
        let request = nextComments
        return commentPreview.prepare(key: request) { [api] _ in try await request.read(using: api) }
    }

    func loadComments() {
        guard aid > 0, moreComments && !fetchingComments else { return }
        fetchingComments = true
        commentError = nil
        commentTask = Task { [request = nextComments] in
            defer { if !Task.isCancelled { fetchingComments = false } }
            do {
                try Task.checkCancellation()
                let rows = try await commentPreview.value(key: request) { [api] in try await request.read(using: api) }
                try Task.checkCancellation()
                guard request == nextComments else { return }
                moreComments = comments.appendCommentPage(rows)
                commentPage = request.page
            } catch { if !Task.isCancelled { commentError = error.localizedDescription } }
        }
    }

    func choose(_ next: Part, start: Double = 0, continuing: Bool = false, prepared: Task<[Source], Error>? = nil) {
        if !continuing {
            previousEdges = []
            storyValues = [:]
        }
        stop()
        streamTask?.cancel()
        resetText()
        failed = nil
        part = next
        loadPreview()
        if video.season {
            detail?.counts = VideoCounts()
            readCounts()
            resetComments()
            engagement = Engagement()
            laterKnown = false
            inWatchLater = false
            refreshEngagement()
        }
        prepareInitialComments(aid)
        sources = []
        source = nil
        let preferHEVC = UserDefaults.standard.bool(forKey: "preferHEVC")
        streamTask = Task {
            do {
                let result: [Source]
                if let prepared {
                    result = try await withTaskCancellationHandler {
                        try await prepared.value
                    } onCancel: {
                        prepared.cancel()
                    }
                } else if let episode = next.episode {
                    result = try await mediaAPI.episodeSources(episode, cid: next.id, preferHEVC: preferHEVC)
                } else {
                    result = try await mediaAPI.sources(video.id, cid: next.id, preferHEVC: preferHEVC)
                }
                try Task.checkCancellation()
                let host = UserDefaults.standard.string(forKey: "preferredMediaHost") ?? ""
                sources = result.map { item in
                    guard !host.isEmpty, let match = item.routes.first(where: { URL(string: $0)?.host == host })
                    else { return item }
                    return item.usingRoute(match)
                }
                let preference = UserDefaults.standard.integer(forKey: "quality")
                let selected = sources.first { $0.id == preference } ?? sources.first { $0.id <= 120 } ?? sources[0]
                source = selected
                let resume = next.duration == 0 || start < Double(next.duration - 5) ? start : 0
                play(
                    path: selected.video, audio: selected.audio, start: resume,
                    paused: !continuing && UserDefaults.standard.object(forKey: "autoPlayEnable") as? Bool == false)
            } catch { if !Task.isCancelled { failed = error.localizedDescription } }
        }
        if showBullets { fetchBullets(at: start) }
        if !video.season && UserDefaults.standard.bool(forKey: "skipSponsors")
            && !UserDefaults.standard.bool(forKey: "incognito")
        {
            let id = video.id
            skipTask = Task {
                do {
                    let points = try await SponsorAPI.load(id, cid: next.id)
                    if !Task.isCancelled { marks = points }
                } catch { if !Task.isCancelled { skipError = error.localizedDescription } }
            }
        }
        textTask = Task {
            do {
                let (rows, points, graph) = try await mediaAPI.playbackData(next.bvid ?? video.id, cid: next.id)
                try Task.checkCancellation()
                subtitles = rows + subtitles.filter { localTracks[$0.id] != nil }
                applySubtitlePreference()
                chapters = points
                if graph > 0 {
                    var params = ["bvid": video.id, "graph_version": String(graph)]
                    if let edge = next.edge { params["edge_id"] = String(edge) }
                    let data = try await api.request("/x/stein/edgeinfo_v2", params).object("data")
                    try Task.checkCancellation()
                    do {
                        questions = try StoryQuestion.parse(data, values: &storyValues)
                    } catch { announce?(error.localizedDescription) }
                }
            } catch { if !Task.isCancelled { subtitleError = error.localizedDescription } }
        }
    }

    func switchLiveQuality(_ quality: Int) {
        guard video.live, quality != source?.id else { return }
        streamTask?.cancel()
        streamTask = Task {
            do {
                let live = try await mediaAPI.liveSource(video, quality: quality)
                try Task.checkCancellation()
                guard live.id == quality else { throw ClientError("站点未提供该清晰度，已保留原直播") }
                switchQuality(live)
            } catch { if !Task.isCancelled { announce?(error.localizedDescription) } }
        }
    }

    private var bufferingSince: CFTimeInterval?
    private var attemptedRoutes = Set<String>()
    private func changeRoute() -> Bool {
        guard let stream = source, UserDefaults.standard.object(forKey: "autoSwitchRoute") as? Bool != false else { return false }
        attemptedRoutes.insert(stream.video)
        if let audio = stream.audio { attemptedRoutes.insert(audio) }
        guard let next = stream.fallback(excluding: attemptedRoutes) else { return false }
        switchQuality(next, automatic: true)
        let route = next.video != stream.video ? next.video : next.audio ?? next.video
        announce?("已切换同画质备用线路 · " + (URL(string: route)?.host ?? ""))
        return true
    }
    func switchQuality(_ next: Source, automatic: Bool = false) {
        let position = video.live ? 0 : clock.time
        let paused = clock.paused
        stop()
        source = next
        play(path: next.video, audio: next.audio, start: position, paused: paused, automatic: automatic)
        if video.live && showBullets { startLiveChat() }
    }

    private func resetText() {
        progress.reset()
        skipTask?.cancel()
        questions = []
        chapters = []
        marks = []
        skipped = []
        skipError = nil
        textTask?.cancel()
        captionTask?.cancel()
        bulletTask?.cancel()
        activeSegment = nil
        loadedBullets = BarrageSegments()
        subtitles = []
        secondCaptionTask?.cancel()
        importTask?.cancel()
        outlineTask?.cancel()
        primaryText = CaptionIndex()
        secondaryText = CaptionIndex()
        secondaryID = ""
        localTracks.removeAll()
        outline = nil
        outlineMessage = nil
        readingOutline = false
        loopStart = nil
        loopEnd = nil
        subtitleID = ""
        subtitleError = nil
        bullets = []
        bulletError = nil
    }

    private func applySubtitlePreference() {
        guard subtitleID.isEmpty else { return }
        let mode = UserDefaults.standard.integer(forKey: "subtitlePreferenceV2")
        if let chosen = Subtitle.preferred(subtitles, mode: mode, muted: volume == 0) {
            selectSubtitle(chosen)
            if UserDefaults.standard.bool(forKey: "autoDualCaptions"),
               let second = subtitles.first(where: { $0.languageName != chosen.languageName && (mode != 2 || !$0.generated) }) {
                selectSubtitle(second, secondary: true)
            }
        }
    }
    func readTrack(_ track: Subtitle) async throws -> [Cue] {
        if let rows = localTracks[track.id] { return rows }
        if offline != nil, let i = Int(track.id), cachedText.tracks.indices.contains(i) { return cachedText.tracks[i].rows }
        return try await mediaAPI.cues(track)
    }
    func selectSubtitle(_ track: Subtitle?, secondary: Bool = false) {
        if secondary {
            secondCaptionTask?.cancel()
            secondaryText = CaptionIndex()
            secondaryID = track?.id ?? ""
        } else {
            captionTask?.cancel()
            primaryText = CaptionIndex()
            subtitleID = track?.id ?? ""
            if track == nil || track?.id == secondaryID { selectSubtitle(nil, secondary: true) }
        }
        subtitleError = nil
        guard let track else { return }
        let task = Task {
            do {
                let cues = try await readTrack(track)
                try Task.checkCancellation()
                let index = await Task.detached(priority: .userInitiated) { CaptionIndex(cues) }.value
                try Task.checkCancellation()
                if secondary { secondaryText = index } else { primaryText = index }
            } catch { if !Task.isCancelled { subtitleError = error.localizedDescription } }
        }
        if secondary { secondCaptionTask = task } else { captionTask = task }
    }
    func importTrack(_ url: URL, secondary: Bool) {
        importTask?.cancel()
        importTask = Task {
            do {
                let rows = try await Task.detached(priority: .userInitiated) { try CaptionFile.read(url) }.value
                try Task.checkCancellation()
                let track = Subtitle(id: "local-" + UUID().uuidString, name: url.deletingPathExtension().lastPathComponent)
                localTracks[track.id] = rows
                subtitles.append(track)
                selectSubtitle(track, secondary: secondary && !subtitleID.isEmpty)
            } catch {
                if !Task.isCancelled {
                    subtitleError = error.localizedDescription
                    announce?(error.localizedDescription)
                }
            }
        }
    }
    func fetchOutline() {
        guard !local, !video.season, !video.live, !readingOutline, let cid = part?.id else { return }
        readingOutline = true
        outlineMessage = nil
        outlineTask = Task {
            defer { if !Task.isCancelled { readingOutline = false } }
            do {
                let result = try await api.outline(video, cid: cid)
                try Task.checkCancellation()
                outline = result
            } catch { if !Task.isCancelled { outlineMessage = error.localizedDescription } }
        }
    }
    func markA() {
        loopStart = clock.time
        loopEnd = nil
        engine?.setLoopStart(-1, end: -1)
    }
    func markB() {
        guard let a = loopStart, clock.time - a >= 0.25 else { announce?("B 点至少要晚于 A 点 0.25 秒"); return }
        loopEnd = clock.time
        engine?.setLoopStart(a, end: clock.time)
        seek(a)
    }
    func resetAB() {
        loopStart = nil
        loopEnd = nil
        engine?.setLoopStart(-1, end: -1)
    }
    func setPauseDeadline(_ date: Date?) {
        timerTask?.cancel()
        pauseDeadline = date
        guard let date else { timerTask = nil; return }
        timerTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) } catch { return }
            guard let self else { return }
            yieldPlayback()
            pauseDeadline = nil
            announce?("定时已到，播放已暂停")
        }
    }

    func fetchBullets(at position: Double? = nil) {
        guard let part, !local else { return }
        let window = SegmentWindow(at: position ?? clock.time, duration: max(Double(part.duration), clock.duration))
        activeSegment = window.index
        bulletTask?.cancel()
        bulletError = nil
        let videoID = aid
        bulletTask = Task {
            do {
                var pending = loadedBullets
                try await pending.fill(window, api: api, cid: part.id, aid: videoID)
                let combined = await pending.combined()
                try Task.checkCancellation()
                loadedBullets = pending
                bullets = combined
                if !pending.warnings.isEmpty { bulletError = pending.warnings.joined(separator: "，") }
            } catch { if !Task.isCancelled { bulletError = error.localizedDescription } }
        }
    }

    private func play(path: String, audio: String?, start: Double, paused: Bool = false, automatic: Bool = false) {
        bufferingSince = nil
        if !automatic { attemptedRoutes.removeAll() }
        failed = nil
        audioOnly = false
        clock.timeline = MediaTimeline()
        clock.speed = video.live ? 1 : rate
        let paused = paused || pauseOnStart
        pauseOnStart = false
        clock.paused = paused
        clock.duration = Double(part?.duration ?? 0)
        clock.time = start
        clock.ended = false
        clock.seeking = nil
        clock.buffering = true
        clock.info = ""
        lastSaved = .distantPast
        lastReported = .distantPast
        let renderer = VideoEngine()
        engine = renderer
        renderer.live = video.live
        renderer.diagnostics = statsVisible
        pip = PictureInPicture(playback: self, engine: renderer)
        renderer.onUpdate = { [weak self, weak renderer] state in
            guard let self, renderer === self.engine else { return }
            self.update(state)
        }
        renderer.openVideo(path, audio: audio, start: start, rate: clock.speed, volume: volume, paused: paused)
        if let a = loopStart, let b = loopEnd { renderer.setLoopStart(a, end: b) }
        if shaderLevel != 0 { renderer.applyAnimeShader(shaderLevel) }
        reveal()
    }

    private func update(_ state: Object) {
        if state["reopening"] as? Bool == true {
            if let paused = state["paused"] as? Bool { clock.paused = paused }
            clock.buffering = true
            return
        }
        if let msg = state["shaderError"] as? String {
            announce?(msg)
            return
        }
        if let error = state["error"] as? String {
            if changeRoute() { return }
            failed = error
            // A paused online URL may have expired, or a local drive may
            // have been disconnected. Retry needs the last real position.
            stop(keepingPosition: true)
            return
        }
        let size = CGSize(width: state.int("width"), height: state.int("height"))
        if size.width > 0 && size.height > 0 && clock.videoSize != size { clock.videoSize = size }
        if !ready
            && (state.int("frames") > 0
                || (local && state.int("width") == 0 && state.text("codec").isEmpty && !state.text("audio").isEmpty))
        {
            mediaHasVideo = state.int("width") > 0
            audioOnly = !mediaHasVideo
            ready = true
            if mediaHasVideo, !clock.paused, UserDefaults.standard.bool(forKey: "autoFullScreen"), let window = engine?.view.window,
                !window.styleMask.contains(.fullScreen)
            {
                window.toggleFullScreen(nil)
            }
            reveal()
        }
        let buffering = state["buffering"] as? Bool ?? false
        let paused = state["paused"] as? Bool ?? false
        let ended = state["ended"] as? Bool ?? false
        if buffering && !paused && !ended && clock.seeking == nil && state["seek"] as? Bool != true {
            let now = CACurrentMediaTime()
            if let start = bufferingSince {
                if now - start >= 8, changeRoute() { return }
            } else { bufferingSince = now }
        } else { bufferingSince = nil }
        let began = ready && !paused && !ended && activePlayback == nil
        setPlaying(ready && !paused && !ended)
        if clock.paused != paused {
            clock.paused = paused
            pip?.invalidate()
            reveal()
        }
        if releaseOnPause && ready && paused { scheduleRelease() }
        let justEnded = !clock.ended && ended
        if clock.ended != ended {
            clock.ended = ended
            reveal()
        }
        if clock.buffering != buffering { clock.buffering = buffering }
        if let duration = state["duration"] as? Double, duration > 0 && duration != clock.duration {
            clock.duration = duration
        }
        let position = state["time"] as? Double ?? 0
        let speed = state["rate"] as? Double ?? clock.speed
        clock.timeline.sample(
            position: position, at: state["host"] as? Double ?? CACurrentMediaTime(),
            speed: (paused || ended || buffering) ? 0 : speed, seek: state["seek"] as? Bool == true)
        let before = clock.time
        if position != before { clock.time = position }
        mediaControls?.update(self, began: began)
        if state["seek"] as? Bool != true, !paused || justEnded, !buffering, clock.seeking == nil, position >= before,
            let question = questions.first(where: {
                $0.active(time: before, duration: clock.duration, ended: false)
                    && !$0.active(time: position, duration: clock.duration, ended: ended)
            }), let choice = question.automatic
        {
            decide(choice)
            return
        }
        if showBullets, !video.live, !local, part != nil,
            activeSegment != SegmentWindow(at: position, duration: clock.duration).index
        {
            fetchBullets(at: position)
        }
        if statsVisible, state["sync"] != nil {
            let sync = (state["sync"] as? Double ?? 0) * 1000
            let fps = state["fps"] as? Double ?? 0
            let render = state["renderMS"] as? Double ?? 0
            let enqueue = state["enqueueMS"] as? Double ?? 0
            clock.info =
                "\(state.int("width")) × \(state.int("height"))  ·  \(String(format:"%.2f",fps)) fps\n"
                + "\(state.text("codec").uppercased())  ·  \(state.text("hw"))  ·  \(state.text("audio").uppercased())\n"
                + "音画偏差 \(String(format:"%.2f",sync)) ms  ·  已提交 \(state.int("frames")) 帧\n"
                + "解码丢帧 \(state.int("decoderDrops"))  ·  输出丢帧 \(state.int("drops"))  ·  缓冲池跳帧 \(state.int("poolSkips"))\n"
                + String(format: "渲染含等待 %.2f ms  ·  提交 %.2f ms", render, enqueue)
                + String(
                    format: "\n已缓存 %.1f 秒  ·  下载 %.1f MB/s", state["cached"] as? Double ?? 0,
                    (state["readBPS"] as? Double ?? 0) / 1e6)
        }
        if !marks.isEmpty || segmentMuted {
            let prefs = UserDefaults.standard
            let mute =
                !ended && prefs.bool(forKey: "skipSponsors") && !prefs.bool(forKey: "incognito")
                && marks.contains {
                    $0.mode == "mute" && $0.from <= position && position < $0.to
                        && (prefs.string(forKey: "sponsorCategories") ?? "sponsor").split(separator: ",").contains(
                            Substring($0.kind))
                }
            if mute != segmentMuted {
                segmentMuted = mute
                engine?.setNumber(mute ? 0 : volume, forOption: "volume")
                if mute { announce?("当前片段已静音") }
            }
        }
        if ready && !paused && !buffering && !ended && clock.seeking == nil {
            let d = UserDefaults.standard
            let cuts =
                video.season
                ? (d.bool(forKey: "skipIntros") ? source?.cuts ?? [] : [])
                : (d.bool(forKey: "skipSponsors") && !d.bool(forKey: "incognito") ? sponsors : [])
            if let cut = cuts.first(where: {
                $0.start <= position && position < $0.end - 0.2 && $0.end <= clock.duration + 1
                    && !skipped.contains($0.start)
            }) {
                skipped.insert(cut.start)
                seek(cut.end)
                announce?("已跳过" + cut.text)
            }
        }
        if justEnded {
            save(forceReport: true)
            if questions.contains(where: { $0.active(time: position, duration: clock.duration, ended: true) }) {
                return
            }
            let mode = UserDefaults.standard.string(forKey: "endMode") ?? "stop"
            if mode == "repeat" && !video.live {
                toggle()
                return
            }
            if mode == "next", !collectionQueue, let nextPart {
                choose(nextPart)
                return
            }
            if UserDefaults.standard.bool(forKey: "autoExitFullScreen"), let window = engine?.view.window,
                window.styleMask.contains(.fullScreen)
            {
                window.toggleFullScreen(nil)
            }
            advanceQueue?()
        } else if !paused && Date().timeIntervalSince(lastSaved) > 6 {
            save()
        }
    }

    private var pausedByWindow = false
    func minimized(_ minimized: Bool) {
        if minimized {
            guard pip?.active != true, UserDefaults.standard.bool(forKey: "pauseOnMinimize"), ready, !clock.ended, !clock.paused else {
                return
            }
            pausedByWindow = true
            engine?.setPaused(true)
        } else if pausedByWindow {
            pausedByWindow = false
            engine?.setPaused(false)
        }
    }

    func pointerChanged(inside: Bool) {
        pointerInside = inside
        reveal()
    }

    func volumeEditing(_ editing: Bool) {
        changingVolume = editing
        reveal()
    }

    func beginTrackingMenu(_ menu: NSMenu) {
        trackedMenu = menu
        hideTask?.cancel()
        hideTask = nil
    }

    func endTrackingMenu(_ menu: NSMenu) {
        guard trackedMenu === menu else { return }
        trackedMenu = nil
        reveal()
    }

    private func hideControls() {
        hideTask?.cancel()
        hideTask = nil
        if controlsVisible { controlsVisible = false }
    }

    func reveal() {
        guard !controlsLocked, clock.seeking == nil, !changingVolume, !showingEpisodes, trackedMenu == nil else { return }
        guard ready, pointerInside else {
            hideControls()
            return
        }
        if !controlsVisible { controlsVisible = true }
        let extended = UserDefaults.standard.bool(forKey: "enableLongShowControl")
        hideDeadline = .now + .seconds(extended ? 30 : 3)
        // Moving the pointer only extends the deadline, even at 120 Hz.
        guard hideTask == nil else { return }
        hideTask = Task { [weak self] in
            while let deadline = self?.hideDeadline, deadline > .now {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            hideTask = nil
            if clock.seeking == nil && !changingVolume { controlsVisible = false }
        }
    }

    func toggle() {
        cancelPendingRelease()
        if clock.ended { engine?.seek(to: 0) }
        engine?.setPaused(clock.ended ? false : !clock.paused)
        reveal()
    }

    func seek(_ position: Double) {
        guard !video.live else { return }
        cancelPendingRelease()
        engine?.seek(to: max(0, min(position, clock.duration)))
        reveal()
    }

    func scrub(_ editing: Bool, cancelled: Bool = false) {
        if editing {
            pauseBeforeSeek = clock.paused
            if clock.seeking == nil { clock.seeking = clock.time }
            engine?.setPaused(true)
        } else {
            if !cancelled, let seek = clock.seeking { self.seek(seek) }
            clock.seeking = nil
            engine?.setPaused(pauseBeforeSeek)
        }
        reveal()
    }

    private func save(forceReport: Bool = false) {
        guard ready, clock.time > 0 || clock.ended else { return }
        if let offline {
            lastSaved = Date()
            offline.rememberPosition(clock.time, ended: clock.ended, suffix: localSuffix)
            return
        }
        guard !local, let part else { return }
        var item = video
        item.cid = part.id
        item.resume = clock.ended ? 0 : clock.time
        item.duration = part.duration
        lastSaved = Date()
        record?(item)
        if (forceReport && lastSaved.timeIntervalSince(lastReported) > 1)
            || lastSaved.timeIntervalSince(lastReported) >= 15
        {
            lastReported = lastSaved
            report?(item, part, clock.ended ? -1 : Int(clock.time))
        }
    }

    private func stop(keepingPosition: Bool = false) {
        if engine != nil { cancelPendingRelease() }
        pausedByWindow = false
        stopLiveChat()
        save(forceReport: true)
        setPlaying(false)
        mediaControls?.release(self)
        cancelPlaybackInput()
        input.favorite?.cancel()
        controlsLocked = false
        choosingCoins = false
        changingVolume = false
        trackedMenu = nil
        if showingEpisodes { showingEpisodes = false }
        hideControls()
        pip?.close()
        pip = nil
        pipError = nil
        segmentMuted = false
        engine?.close()
        engine = nil
        ready = false
        if !keepingPosition { clock.time = 0 }
    }

    func close() {
        releaseOnPause = false
        setPauseDeadline(nil)
        initialStream?.cancel()
        initialStream = nil
        engagementTask?.cancel()
        countsTask?.cancel()
        creatorsTask?.cancel()
        countsError = nil
        relatedTask?.cancel()
        fetchingRelated = false
        tagError = nil
        engagementError = nil
        stop()
        streamTask?.cancel()
        resetText()
        commentTask?.cancel()
        commentPreview.cancel()
        for task in tasks { task.cancel() }
        tasks.removeAll()
    }
}

extension Double {
    var clampedSpeed: Double { (0.5...4).contains(self) ? self : 1 }
    var speedLabel: String { "\(String(format:"%g", self))×" }
}
