import SwiftUI

struct WatchView: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    @FocusState private var playerFocused: Bool
    @AppStorage("wheelVolume") private var wheel = true
    @AppStorage("keyboardControl") private var keyboard = true
    @AppStorage("jumpInterval") private var interval = 10
    @AppStorage("showRelatedVideo") var showRelated = true
    @AppStorage("showVideoReply") var videoComments = true
    @AppStorage("showBangumiReply") var seasonComments = true
    @AppStorage("replyLengthLimit") private var replyLimit = ReplyPreferences.defaultLineLimit
    var replyFilter = ReplyFilter()
    var showsComments: Bool { player.video.season ? seasonComments : videoComments }

    var tabs: [Panel] {
        Panel.allCases.filter { tab in
            switch tab {
            case .collection: return player.detail?.collection.isEmpty == false
            case .transcript: return true
            case .related: return showRelated && !player.video.season
            case .comments: return showsComments
            case .parts: return player.video.season || (player.detail?.parts.count ?? 0) > 1
            }
        }
    }
    var body: some View {
        GeometryReader { proxy in
            let videoOnly = player.mini || player.theater || player.fullScreen || player.local || player.video.live
            let sideWidth = videoOnly || tabs.isEmpty ? 0 : min(425, max(280, proxy.size.width * 0.32))
            let leftWidth = max(0, proxy.size.width - (sideWidth > 0 ? sideWidth + 1 : 0))
            let height = videoOnly ? proxy.size.height : min(leftWidth * 9 / 16, proxy.size.height * 0.76)
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    stage(width: leftWidth).frame(width: leftWidth, height: height)
                    if !videoOnly {
                        ScrollView { description }.id(player.video.id)
                    }
                }.frame(width: leftWidth)
                if sideWidth > 0 {
                    Divider()
                    // The two retained scroll views trade places during a swipe.
                    // Keep one pull recognizer on the stationary sidebar.
                    PlayerSidebar(selection: $player.panel, tabs: tabs, content: panelScroll)
                        .id(player.video.id)
                        .frame(width: sideWidth)
                        .pullToRefresh(id: [player.video.id, player.panel.rawValue, String(player.commentSort)],
                                       enabled: canRefreshSidebar) {
                            if player.panel == .comments { player.resetComments() }
                            else if player.panel == .related { player.refreshRelated() }
                        }
                }
            }
        }
        .onChange(of: player.video.title, initial: true) { _, title in player.window?.title = title }
        .onChange(of: player.video.id, initial: true) { _, id in
            if let value = library.laterState(id) { player.setLater(value) }
            else if library.section == .later && library.query.isEmpty && library.items.contains(where: { $0.id == id }) { player.setLater(true) }
        }
        .confirmationDialog("向「\(player.video.title)」投币？", isPresented: $player.choosingCoins,
                            titleVisibility: .visible) {
            ForEach([1, 2], id: \.self) { count in
                if count + player.engagement.coins <= 2 {
                    Button("投 \(count) 枚硬币", role: .destructive) {
                        library.perform(.coin(player.aid, count), "投币成功", then: player.refreshEngagement)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("投出的硬币无法撤回。")
        }
        .overlay(alignment: .bottom) {
            if let text = library.notice, player.window?.isKeyWindow == true {
                Text(text).font(.callout).padding(.horizontal, 18).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule).padding(.bottom, 22).allowsHitTesting(false)
            }
        }
        .onChange(of: tabs, initial: true) { _, visible in
            if !visible.contains(player.panel), let first = visible.first { player.panel = first }
        }
        .alert(
            "画中画", isPresented: Binding(get: { player.pipError != nil }, set: { if !$0 { player.pipError = nil } })
        ) {
            Button("好") { player.pipError = nil }
        } message: {
            Text(player.pipError ?? "")
        }
        .onChange(of: player.panel == .comments ? player.aid : nil, initial: true) { _, aid in
            if aid != nil && player.comments.isEmpty && player.commentError == nil { player.loadComments() }
        }
    }

    @ViewBuilder private func panelScroll(_ panel: Panel) -> some View {
        switch panel {
        case .parts, .collection:
            EpisodePanel(library: library, player: player, collection: panel == .collection)
        case .related, .comments:
            feedScroll(panel)
        case .transcript: TranscriptPanel(library: library, player: player)
        }
    }

    private var canRefreshSidebar: Bool {
        switch player.panel {
        case .comments: showsComments && player.aid > 0 && !player.fetchingComments
        case .related: !player.fetchingRelated
        case .parts, .collection, .transcript: false
        }
    }

    private func feedScroll(_ panel: Panel) -> some View {
        let paging = showsComments && panel == .comments && player.panel == .comments
        let visible = panel == .comments ? replyFilter.apply(player.comments, intro: player.detail?.summary ?? "") : []
        return Group {
            if panel == .comments {
                ScrollView { panelBody(panel, visible: visible).id(DiscussionAnchor.top) }
            } else {
                ScrollView { panelBody(panel, visible: []) }
            }
        }
            .automaticPaging(
                id: [player.aid, player.commentSort, player.user ?? 0],
                more: paging && !player.comments.isEmpty && player.moreComments,
                busy: player.fetchingComments, error: player.commentError, prepare: player.prepareComments
            ) {
                // A pending paging callback can outlive the start of a swipe.
                if player.panel == .comments { player.loadComments() }
            }
            .overlay(alignment: .bottom) {
                if (paging && player.fetchingComments) || (panel == .related && player.fetchingRelated) {
                    ProgressView().controlSize(.small).allowsHitTesting(false)
                }
            }
    }

    private func stage(width: CGFloat) -> some View {
        ZStack {
            Color.black
            if let engine = player.engine {
                EngineSurface(engine: engine).id(ObjectIdentifier(engine)).allowsHitTesting(false)
            }
            if player.ready {
                if player.audioOnly {
                    Color.black
                    VStack(spacing: 14) {
                        Image(systemName: "waveform").font(.largeTitle)
                        Text(player.video.title).lineLimit(2)
                    }.foregroundStyle(.white).padding()
                }
                TimedOverlay(player: player, clock: player.clock, theater: player.toggleTheater, library: library)
                    .allowsHitTesting(!player.controlsLocked)
                PlayerIndicators(clock: player.clock, stats: player.statsVisible)
                if !player.questions.isEmpty { BranchOptions(player: player, clock: player.clock) }
                if player.controlsVisible {
                    if player.mini { MiniTransport(player: player, clock: player.clock, library: library) }
                    else {
                        Transport(library: library, player: player, clock: player.clock, compact: width < 635)
                            .transition(.opacity)
                    }
                }
            } else if let failure = player.failed {
                FailureView(message: failure, retry: player.reload).colorScheme(.dark)
            } else {
                ProgressView().controlSize(.large).colorScheme(.dark)
            }
        }
        .animation(.easeOut(duration: 0.12), value: player.controlsVisible)
        .focusable()
        .focusEffectDisabled()
        .focused($playerFocused)
        .background { PlayerSurfaceInput(player: player, wheel: wheel) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { note in
            guard let window = note.object as? NSWindow, window === player.engine?.view.window else { return }
            player.minimized(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { note in
            guard let window = note.object as? NSWindow, window === player.engine?.view.window else { return }
            player.minimized(false)
        }
        .onAppear { playerFocused = true }
        .onKeyPress(.space, phases: .down) { press in
            guard keyboard, press.modifiers.isEmpty else { return .ignored }
            player.toggle()
            return .handled
        }
        .onKeyPress(keys: [.leftArrow]) { press in
            guard keyboard, press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else {
                return .ignored
            }
            player.seek(player.clock.time - Double(interval))
            return .handled
        }
        .onContinuousHover { phase in
            switch phase {
            case .active: player.pointerChanged(inside: true)
            case .ended: player.pointerChanged(inside: false)
            }
        }
        .clipped()
    }

    var description: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(player.video.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                videoTools
            }
            if let detail = player.detail {
                HStack(spacing: 10) {
                    AuthorLink(library: library, mid: detail.video.mid, avatar: detail.avatar,
                               name: detail.video.author, diameter: 34).font(.headline)
                    if let mid = detail.video.mid, mid > 0, library.account?.mid != mid {
                        Button(player.engagement.following ? "已关注" : "关注") {
                            player.toggleFollow(library)
                        }.controlSize(.small)
                    }
                    Spacer()
                    HStack(spacing: 12) {
                        Label(countText(detail.video.views), systemImage: "play.rectangle")
                        Label(countText(detail.likes), systemImage: "hand.thumbsup")
                        Label(countText(detail.comments), systemImage: "bubble.right")
                    }.labelStyle(CompactLabel()).foregroundStyle(.secondary).font(.callout)
                }
                VideoActions(library: library, player: player, detail: detail)
                if !detail.summary.isEmpty {
                    DisclosureGroup(isExpanded: $player.showSummary) {
                        Text(detail.summary).foregroundStyle(.secondary).lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    } label: { Text("简介").pointerHighlight() }
                }
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var videoTools: some View {
        HStack(spacing: 12) {
            let saved = library.bookmarked(player.video)
            Button(saved ? "移除本机书签" : "加入本机书签", systemImage: saved ? "bookmark.fill" : "bookmark") {
                library.toggleBookmark(player.video)
            }.help(saved ? "移除本机书签" : "加入本机书签")
            CacheButton(library: library, player: player, cache: library.cache)
            Button("分享", systemImage: "square.and.arrow.up") {
                library.show(.share(SharedPlayback(player)))
            }.help("分享")
            Button("刷新", systemImage: "arrow.clockwise", action: player.reload).help("刷新（⌘R）")
        }
        .fixedSize().labelStyle(.iconOnly).hoverButtons(.borderless)
        .hoverMenus(.borderlessButton).menuIndicator(.hidden)
    }

    private func panelBody(_ panel: Panel, visible: [Comment]) -> some View {
        Group {
            if panel == .related {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let message = player.relatedError { Text(message).foregroundStyle(.secondary) }
                    ForEach(player.related) { item in
                        RelatedVideoRow(library: library, item: item)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Button("写评论", systemImage: "square.and.pencil") {
                            library.show(.comment(player.aid, nil), login: true)
                        }.disabled(player.aid <= 0)
                        Spacer()
                        Picker("评论顺序", selection: $player.commentSort) {
                            Text("最热").tag(2)
                            Text("最新").tag(0)
                        }.pointerHighlight()
                        .labelsHidden().frame(width: 85).onChange(of: player.commentSort) { _, _ in player.resetComments()
                        }
                    }
                    if visible.count < player.comments.count {
                        Text("已过滤 \(player.comments.count-visible.count) 条评论").font(.caption).foregroundStyle(.secondary)
                    }
                    if !visible.isEmpty {
                        CommentColumn(library: library, player: player, entries: visible, limit: replyLimit,
                                      highlights: visible.map { replyFilter.apply($0.highlights, intro: player.detail?.summary ?? "") })
                            .id(player.aid)
                    }
                    if let error = player.commentError {
                        Text(error).foregroundStyle(.secondary)
                        Button("重试", action: player.loadComments)
                    } else if !player.moreComments && player.comments.isEmpty {
                        Text("暂无评论").foregroundStyle(.secondary)
                    }
                }
            }
        }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 20)
    }
}

struct EngineSurface: NSViewRepresentable {
    let engine: VideoEngine
    func makeNSView(context: Context) -> NSView { engine.view }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct PlayerIndicators: View {
    @ObservedObject var clock: PlayClock
    let stats: Bool
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if clock.buffering { ProgressView().colorScheme(.dark).frame(maxWidth: .infinity, maxHeight: .infinity) }
            if stats {
                Text(clock.info).font(.system(size: 12, design: .monospaced)).foregroundStyle(.white)
                    .padding(10).background(.black.opacity(0.72), in: .rect(cornerRadius: 10)).padding(14)
            }
        }.overlay {
            if let target = clock.seeking {
                Text(clockText(target) + " / " + clockText(clock.duration))
                    .font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(.black.opacity(0.7), in: .capsule)
            }
        }.allowsHitTesting(false)
    }
}

struct Transport: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    @ObservedObject var clock: PlayClock
    let compact: Bool

    var body: some View {
        VStack {
            Spacer()
            if player.showBullets, let message = player.bulletError {
                Text("弹幕 · " + message).font(.callout).padding(6).background(.black.opacity(0.7), in: .capsule)
            }
            VStack(spacing: 5) {
                if !player.video.live {
                    ScrubBar(player: player, clock: clock, progress: player.progress)
                }
                HStack(spacing: compact ? 7 : 13) {
                    Button(action: player.toggle) {
                        Image(
                            systemName: clock.ended
                                ? "arrow.counterclockwise" : clock.paused ? "play.fill" : "pause.fill"
                        )
                        .frame(width: 18, height: 20)
                    }.help("播放或暂停（空格）")
                    if player.video.live {
                        Label("直播中", systemImage: "dot.radiowaves.left.and.right")
                        if let source = player.source {
                            Menu(source.label) {
                                ForEach(source.liveQualities) { quality in
                                    Button(quality.title, systemImage: quality.id == source.id ? "checkmark" : "tv") {
                                        player.switchLiveQuality(quality.id)
                                    }
                                }
                                Divider()
                                Button("将当前清晰度设为直播默认") { UserDefaults.standard.set(source.id, forKey: "liveQuality") }
                            }.fixedSize().help("直播清晰度")
                        }
                        Button("直播互动", systemImage: "bubble.left.and.bubble.right") { library.show(.liveTools) }
                            .fixedSize()
                    } else {
                        ViewThatFits(in: .horizontal) {
                            Text("\(clockText(clock.seeking ?? clock.time)) / \(clockText(clock.duration))")
                            Text(clockText(clock.seeking ?? clock.time))
                        }
                        .font(.system(size: 11, weight: .medium, design: .rounded)).monospacedDigit().lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if !player.video.live {
                        if !player.local || player.hasOfflineText {
                            Button {
                                player.showBullets.toggle()
                                player.reveal()
                            } label: {
                                Image(systemName: player.showBullets ? "text.bubble.fill" : "text.bubble")
                                    .foregroundStyle(player.showBullets ? Color.bili : Color.white)
                            }.help("弹幕")
                        }
                        SubtitleControl(library: library, player: player)
                        if let current = player.source {
                            StreamPicker(player: player, current: current)
                        }
                        Menu(clock.speed.speedLabel) {
                            Picker("播放速度", selection: $player.rate) {
                                ForEach(SpeedSteps.options(including: player.rate), id: \.self) { rate in
                                    Text(rate.speedLabel).tag(rate)
                                }
                            }.pickerStyle(.inline)
                            Toggle("仅当前窗口生效", isOn: $player.transientRate)
                        }.fixedSize().help("播放速度")
                    }
                    HStack(spacing: 5) {
                        Button(action: player.mute) {
                            Image(systemName: player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        }.help("静音")
                        if !compact {
                            Slider(value: $player.volume, in: 0...100, onEditingChanged: player.volumeEditing)
                                .controlSize(.small).frame(width: 52)
                                .accessibilityLabel("音量")
                        }
                    }
                    PlaybackOptions(library: library, player: player, compact: compact,
                                    playing: !clock.paused && !clock.ended)
                    if player.video.id.hasPrefix("au:") {
                        AudioSongActions(library: library, song: player.video)
                    } else if player.video.live {
                        Button { library.toggleBookmark(player.video) } label: {
                            Image(systemName: library.bookmarked(player.video) ? "bookmark.fill" : "bookmark")
                        }.help("切换本机书签")
                        Button("分享", systemImage: "square.and.arrow.up") {
                            library.show(.share(SharedPlayback(player)))
                        }.labelStyle(.iconOnly)
                    }
                    Button {
                        player.window?.toggleFullScreen(nil)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }.help("切换全屏（F）")
                }.buttonStyle(.plain).menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .font(.system(size: 14, weight: .medium)).padding(.horizontal, 2)
            }.padding(.horizontal, 16).padding(.vertical, 11)
                .glassEffect(.regular.tint(Color.black.opacity(0.3)), in: .rect(cornerRadius: 23))
                .padding(14)
        }.foregroundStyle(.white).environment(\.colorScheme, .dark)
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
            guard let menu = note.object as? NSMenu, menu.supermenu == nil, menu !== NSApp.mainMenu,
                  let window = player.window, NSApp.currentEvent?.window === window else { return }
            player.beginTrackingMenu(menu)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { note in
            if let menu = note.object as? NSMenu { player.endTrackingMenu(menu) }
        }
    }
}

// Keep the menu outside the clock's update cycle so a moving playhead
// doesn't interrupt track selection.
struct SubtitleControl: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback

    var body: some View {
        let selected = player.subtitles.first { $0.id == player.subtitleID }
        Menu {
            Button {
                player.selectSubtitle(nil)
            } label: {
                if selected == nil { Label("关闭", systemImage: "checkmark") }
                else { Text("关闭") }
            }
            ForEach(player.subtitles) { track in
                Button {
                    player.selectSubtitle(track)
                } label: {
                    if track.id == player.subtitleID { Label(track.name, systemImage: "checkmark") }
                    else { Text(track.name) }
                }
            }
            CaptionActions(library: library, player: player)
            if let error = player.subtitleError {
                Text(error)
            } else if player.subtitles.isEmpty {
                Text("暂无可用字幕")
            }
        } label: {
            Text("字幕").foregroundStyle(selected == nil ? Color.white : Color.bili)
        }
        .buttonStyle(.automatic).fixedSize()
        .accessibilityLabel("字幕").accessibilityValue(selected?.name ?? "关闭")
        .help(selected.map { "字幕 · " + $0.name } ?? "字幕")
    }
}

// AppKit rebuilds a tracked menu whenever the containing view updates.
// Observe the player for menu changes without following every clock tick.
private struct PlaybackOptions: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    let compact: Bool
    let playing: Bool

    var body: some View {
        Menu {
            if let pip = player.pip {
                Button("画中画", systemImage: "pip", action: pip.toggle)
            }
            Button("迷你播放器", systemImage: "macwindow.on.rectangle", action: player.toggleMini).disabled(player.fullScreen)
            Toggle("播放信息", isOn: $player.statsVisible)
            TimingActions(player: player)
            MediaMenu(library: library, player: player, playing: playing)
            if !player.local || player.hasOfflineText {
                Button(player.showBullets ? "关闭弹幕" : "开启弹幕") { player.showBullets.toggle() }
                if !player.local {
                    Button("发送弹幕") {
                        library.show(.bullet(player.video, player.part, player.clock.time), login: true, player: player)
                    }
                }
                Button("弹幕列表") { library.show(.bullets, player: player) }
            }
            if library.hasNext {
                Button("播放下一个") { library.playNext(in: player) }
                Button("播放队列") { library.show(.queue, player: player) }
            }
            if let next = player.nextPart { Button("下一集") { player.choose(next) } }
            if !player.video.live && (!player.local || player.offline != nil) {
                Button("记笔记") { library.show(.notes, player: player) }
            }
            if compact {
                Menu("音量") {
                    ForEach([0, 25, 50, 75, 100], id: \.self) { value in
                        Button("\(value)%") { player.volume = Double(value) }
                    }
                }
            }
            Button("重新载入", action: player.reload)
        } label: {
            Image(systemName: "ellipsis.circle")
        }.buttonStyle(.automatic).toggleStyle(.automatic).fixedSize().help("更多选项")
    }
}

struct EpisodePanel: View {
    let library: Library
    @ObservedObject var player: Playback
    let collection: Bool
    @StateObject private var search = SheetState()

    // Collections can contain several pages of one BV. Locate the playing
    // page before considering a single whole-video entry without a cid.
    static func current(in detail: Detail, collection: Bool, cid: Int?) -> Int? {
        if !collection { return detail.parts.firstIndex { $0.id == cid } }
        let list = detail.collection
        return list.firstIndex { $0.video.id == detail.video.id && $0.video.cid == cid }
            ?? list.firstIndex { $0.video.id == detail.video.id }
    }

    private func indices(_ detail: Detail) -> [Int] {
        if collection { return Array(detail.collection.indices) }
        let text = search.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = detail.parts.indices.filter { index in
            text.isEmpty || String(index + 1) == text || detail.parts[index].name.localizedCaseInsensitiveContains(text)
        }
        return player.reversedEpisodes ? Array(filtered.reversed()) : filtered
    }

    var body: some View {
        if let detail = player.detail {
            let matches = indices(detail)
            let current = Self.current(in: detail, collection: collection, cid: player.part?.id)
            let target = current.flatMap { matches.contains($0) ? $0 : nil }
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        if collection {
                            Button("播放全部") { library.playAll(detail.collection.map(\.video), collection: true) }
                            Button("倒序播放") { library.playAll(detail.collection.reversed().map(\.video), collection: true) }
                            Spacer(minLength: 0)
                        } else {
                            TextField("搜索集数或标题", text: $search.keyword).localSearchTarget().pointerHighlight()
                            Button(player.reversedEpisodes ? "倒序" : "正序",
                                   systemImage: player.reversedEpisodes ? "arrow.up" : "arrow.down") {
                                player.reversedEpisodes.toggle()
                            }.help("调整列表和自动连播顺序")
                        }
                        Button("定位到当前播放", systemImage: "scope") {
                            if let target { proxy.scrollTo(target, anchor: .center) }
                            else { search.keyword = "" }
                        }
                        .labelStyle(.iconOnly).help("定位到当前播放").disabled(current == nil)
                    }.controlSize(.small).padding(.horizontal, 14).padding(.vertical, 10)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if matches.isEmpty { Text("没有匹配的分集").foregroundStyle(.secondary) }
                            ForEach(matches, id: \.self) { index in
                                row(in: detail, index: index, selected: current == index)
                            }
                        }
                        .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 16)
                    }
                    .onChange(of: target, initial: true) { _, next in
                        if let next { proxy.scrollTo(next, anchor: .center) }
                    }
                    .onChange(of: player.reversedEpisodes) {
                        if let target { proxy.scrollTo(target, anchor: .center) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func row(in detail: Detail, index: Int, selected: Bool) -> some View {
        if collection {
            let item = detail.collection[index]
            Button {
                library.playAll(detail.collection.dropFirst(index).map(\.video), collection: true)
            } label: {
                EpisodeCard(number: "\(index + 1)", title: item.video.title, cover: item.video.cover,
                            duration: item.video.duration, stats: item.stats, selected: selected)
            }.buttonStyle(.plain).help(item.video.title)
        } else {
            let part = detail.parts[index]
            Button { player.choose(part) } label: {
                EpisodeCard(number: player.video.season ? "第\(index + 1)集" : "P\(index + 1)",
                            title: part.name, cover: part.cover, duration: part.duration,
                            stats: part.stats, selected: selected)
            }.buttonStyle(.plain).help(part.name)
        }
    }
}

private struct EpisodeCard: View {
    let number: String
    let title: String
    let cover: String
    let duration: Int
    let stats: EpisodeStats
    let selected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SidebarThumbnail(url: cover, duration: duration, badge: selected ? "播放中" : stats.badge.isEmpty ? nil : stats.badge)
                .pointerHighlight()
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Color.bili : .primary)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    Text(verbatim: number).monospacedDigit()
                    if stats.published > 0 {
                        Text(Date(timeIntervalSince1970: Double(stats.published)).formatted(date: .numeric, time: .omitted))
                    }
                }
                HStack(spacing: 8) {
                    if let views = stats.views {
                        Label((stats.scope.isEmpty ? "" : stats.scope + " ") + countText(views), systemImage: "play.rectangle")
                            .accessibilityLabel("\(stats.scope)播放量 \(views)")
                    }
                    if let count = stats.danmaku, count >= 0 {
                        Label(countText(count), systemImage: "text.bubble")
                            .accessibilityLabel("弹幕 \(count)")
                    }
                }.labelStyle(CompactLabel()).minimumScaleFactor(0.8)
            }
            .font(.caption).lineLimit(1).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle()).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
