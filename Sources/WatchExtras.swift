import SwiftUI

private struct VideoActionLabel: View {
    let symbol: String
    let text: String
    var active = false

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            Image(systemName: symbol)
                .resizable().scaledToFit()
                .frame(width: 14, height: 14, alignment: .trailing)
                .offset(y: symbol == "square.and.arrow.up" ? -0.5 : 0)
            Text(verbatim: text)
                .font(.system(size: 12).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.84).layoutPriority(1)
        }
        .foregroundStyle(Color.reaction(active))
        .padding(.horizontal, 3)
        .frame(minWidth: 38, minHeight: 24)
        .contentShape(Rectangle())
    }
}

struct VideoActions: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    let detail: Detail
    var flags: Engagement { player.engagement }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            if player.video.season {
                Button("点评", systemImage: "star.bubble") { library.show(.reviews(player.video)) }
                    .labelStyle(.iconOnly).help("点评")
                Menu(flags.seasonFollowed ? "追番状态" : "追番", systemImage: flags.seasonFollowed ? "heart.fill" : "heart") {
                    Button(flags.seasonFollowed ? "取消追番" : "追番") { player.toggleFollow(library) }
                    if flags.seasonFollowed, let sid = Int(player.video.id.dropFirst(2)) {
                        ForEach(1...3, id: \.self) { status in
                            Button(["想看","在看","看过"][status - 1], systemImage: flags.followStatus == status ? "checkmark" : "circle") {
                                library.perform(.followStatus(sid, status), "追番状态已更新", then: player.refreshEngagement)
                            }
                        }
                    }
                }.fixedSize().labelStyle(.iconOnly).help("追番状态")
            }
            if player.aid > 0 {
                VideoActionLabel(symbol: flags.liked ? "hand.thumbsup.fill" : "hand.thumbsup",
                                 text: detail.counts.likes.map(countText) ?? "—", active: flags.liked)
                    .accessibilityHidden(true)
                    .overlay {
                        VideoLikeButton(player: player, library: library, count: detail.counts.likes, liked: flags.liked)
                    }
                    .pointerHighlight()
                Menu {
                    ForEach([1, 2], id: \.self) { count in
                        Button("投 \(count) 枚硬币") {
                            library.show(
                                .confirm(
                                    "投 \(count) 枚硬币", "将向「\(player.video.title)」投 \(count) 枚硬币，投出后无法撤回。",
                                    .coin(player.aid, count)), login: true)
                        }.disabled(flags.coins + count > 2)
                    }
                    Button("一键三连") {
                        player.confirmTriple(library)
                    }
                } label: {
                    VideoActionLabel(symbol: "centsign.circle", text: detail.counts.coins.map(countText) ?? "—",
                                     active: flags.coins > 0)
                }.tint(Color.reaction(flags.coins > 0)).accessibilityLabel("投币")
                 .help("投币 · 共 \(detail.counts.coins.map(String.init) ?? "—") 枚，已投 \(flags.coins) 枚")
                Button {
                    library.show(.favorite([player.aid], nil), login: true, player: player)
                } label: {
                    VideoActionLabel(symbol: flags.favorite ? "star.fill" : "star",
                                     text: detail.counts.favorites.map(countText) ?? "—", active: flags.favorite)
                }.hoverButtons(.plain).accessibilityLabel(flags.favorite ? "已收藏" : "收藏")
                 .help("收藏 · \(detail.counts.favorites.map(String.init) ?? "—")")
                Button {
                    library.show(.share(SharedPlayback(player)), player: player)
                } label: {
                    VideoActionLabel(symbol: "square.and.arrow.up", text: detail.counts.shares.map(countText) ?? "—")
                }.hoverButtons(.plain).accessibilityLabel("分享").help("分享 · \(detail.counts.shares.map(String.init) ?? "—")")
                if !player.video.season {
                    let later = player.inWatchLater ? "移出稍后再看" : "加入稍后再看"
                    Button {
                        player.toggleLater(library)
                    } label: {
                        VideoActionLabel(symbol: player.inWatchLater ? "clock.badge.checkmark" : "clock",
                                         text: "稍后再看", active: player.inWatchLater)
                    }.fixedSize().hoverButtons(.plain).accessibilityLabel(later).help(later)
                }
            }
            Spacer(minLength: 0)
            Menu("更多", systemImage: "ellipsis") {
                Button("本机笔记") { library.show(.notes, player: player) }
                Button("播放队列") { library.show(.queue, player: player) }
                if let mid = detail.video.mid {
                    Button("私信 UP 主") { library.show(.chat(mid, detail.video.author), login: true) }
                    Button("屏蔽 UP 主") {
                        library.show(.confirm("加入黑名单", "将屏蔽 \(detail.video.author)。", .follow(mid, 5)), login: true)
                    }
                }
                if let url = detail.video.link {
                    Button("打开视频网页 / 举报") { library.show(.web("视频详情", url)) }
                }
                if let error = player.engagementError {
                    Text(error)
                    Button("重试读取互动状态", action: player.refreshEngagement)
                }
                if let error = player.countsError {
                    Text(error)
                    Button("重试读取互动数量", action: player.readCounts)
                }
            }.fixedSize().labelStyle(.iconOnly)
        }.hoverButtons(.borderless).hoverMenus(.borderlessButton).menuIndicator(.hidden)
            .font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.82)
        if !player.tags.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(player.tags, id: \.self) { tag in
                        Button {
                            library.search = tag
                            library.submit()
                        } label: {
                            Text(verbatim: tag).font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
                                .background(.quaternary, in: .capsule)
                                .contentShape(Capsule())
                        }.buttonStyle(.plain).pointerHighlight(in: Capsule())
                    }
                }
            }.scrollIndicators(.hidden).background { VerticalScrollRelay() }
        }
    }
}

extension PlainComment {
    @MainActor static func actions(library: Library, player: Playback, entry: Comment) -> ReplyActions {
        let aid = player.aid
        return ReplyActions(library: library, type: 1, oid: aid, entry: entry, reply: {
            library.show(.comment(aid, entry), login: true)
        }) {
            Button("复制评论") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.text, forType: .string)
            }
            Button("保存到本机笔记") {
                library.saveComment(player, "\(entry.author) · \(entry.text)")
            }
            if entry.authorID == library.account?.mid {
                Button("删除评论", role: .destructive) {
                    library.show(
                        .confirm("删除评论", "确认删除这条评论？\n" + entry.text, .deleteReply(aid, entry.id)))
                }
            }
        }
    }
}

struct QueueView: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    var body: some View {
        VStack {
            HStack {
                Text("接下来播放 · \(library.queue.count)").font(.headline)
                Spacer()
                if library.queueLoading {
                    ProgressView().controlSize(.small)
                    Button("取消读取") { library.cancelQueueRead() }
                } else if library.queueSource != nil {
                    Button("继续读取") { library.continueQueue() }
                }
                Button("倒序已加载") { library.queue.reverse() }
                Button("清空") { library.clearQueue() }
            }.padding()
            if let error = library.queueError { Text(error).foregroundStyle(.red) }
            if library.queue.isEmpty {
                ContentUnavailableView("队列为空", systemImage: "list.bullet", description: Text("右键视频卡片，选择「添加到播放队列」。"))
            } else {
                List {
                    ForEach(Array(library.queue.enumerated()), id: \.offset) { index, item in
                        HStack {
                            Button(item.title) {
                                library.playAt(index, in: player)
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Button("移到首位") {
                                let chosen = library.queue.remove(at: index)
                                library.queue.insert(chosen, at: 0)
                            }.disabled(
                                index == 0)
                            Button("移除") { library.queue.remove(at: index) }
                        }
                    }.onMove { offsets, destination in
                        library.queue.move(fromOffsets: offsets, toOffset: destination)
                    }
                }
            }
        }
    }
}

@MainActor private final class BulletSearch: ObservableObject {
    struct Key: Equatable {
        let revision: Int
        let text: String
    }
    @Published private(set) var result: (key: Key, rows: [Bullet])?
    func update(_ key: Key, rows: [Bullet]) async {
        guard !key.text.isEmpty else {
            result = nil
            return
        }
        let work = Task.detached(priority: .userInitiated) { () -> [Bullet] in
            var found = [Bullet]()
            for item in rows {
                if Task.isCancelled { break }
                if item.text.localizedCaseInsensitiveContains(key.text) { found.append(item) }
            }
            return found
        }
        let found = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        if !Task.isCancelled { result = (key, found) }
    }
}

struct BulletList: View {
    @StateObject private var search = BulletSearch()
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    @StateObject var state = SheetState()
    var body: some View {
        VStack {
            LocalSearchField("搜索弹幕", text: $state.keyword).pointerHighlight()
            if let error = player.bulletError { Text(error).foregroundStyle(.secondary) }
            if player.video.live {
                LiveChatList(player: player, keyword: state.keyword)
            } else {
                let key = BulletSearch.Key(revision: player.bulletRevision, text: state.keyword)
                let rows =
                    state.keyword.isEmpty
                    ? player.bullets : (search.result?.key == key ? search.result?.rows ?? [] : [])
                BulletTable(player: player, library: library, state: state, rows: rows, revision: key.revision,
                            query: key.text, liked: library.likedBullets)
                    .task(id: key) { await search.update(key, rows: player.bullets) }
                if rows.isEmpty && search.result?.key == key {
                    Text("未找到匹配的弹幕").foregroundStyle(.secondary)
                }
                if let feedback = state.feedback { Text(feedback) }
            }
        }.padding().onAppear {
            if player.video.live {
                player.showBullets = true
            } else if player.bullets.isEmpty {
                player.fetchBullets()
            }
        }
    }
}

struct BranchOptions: View {
    @ObservedObject var player: Playback
    @ObservedObject var clock: PlayClock
    var body: some View {
        if let question = player.questions.first(where: {
            $0.active(time: clock.time, duration: clock.duration, ended: clock.ended)
        }) {
            GeometryReader { proxy in
                let area = proxy.size
                let coords = question.choices.compactMap { $0.location(in: area, video: clock.videoSize) }
                let anchored =
                    area.width > 340 && area.height > 260 && coords.count == question.choices.count
                    && coords.indices.allSatisfy { i in
                        let a = coords[i]
                        return a.x > 70 && a.x < area.width - 70 && a.y > 38 && a.y < area.height - 92
                            && coords.prefix(i).allSatisfy { b in abs(a.x - b.x) > 140 || abs(a.y - b.y) > 45 }
                    }
                if anchored {
                    if !question.title.isEmpty {
                        Text(question.title).lineLimit(1).shadow(radius: 2).frame(maxWidth: .infinity).padding(
                            .top, 8)
                    }
                    ForEach(Array(question.choices.enumerated()), id: \.offset) { i, option in
                        Button(option.part.name.isEmpty ? "继续" : option.part.name) { player.decide(option) }
                            .lineLimit(2).buttonStyle(.glass).frame(maxWidth: 136).help(option.part.name)
                            .position(coords[i])
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            Text(question.title.isEmpty ? "选择下一段剧情" : question.title).font(.headline)
                            ForEach(Array(question.choices.enumerated()), id: \.offset) { _, option in
                                Button(option.part.name.isEmpty ? "继续" : option.part.name) { player.decide(option) }
                                    .buttonStyle(.glass)
                            }
                            if clock.ended && question.seconds > 0 {
                                Text("\(question.seconds.formatted()) 秒后继续默认剧情").font(.caption)
                            }
                        }.padding().frame(maxWidth: .infinity)
                    }.frame(maxHeight: min(210, max(80, area.height - 96))).background(
                        .black.opacity(0.48), in: .rect(cornerRadius: 15)
                    )
                    .frame(maxWidth: min(450, area.width - 16)).position(
                        x: area.width / 2, y: max(40, (area.height - 60) / 2))
                }
            }.foregroundStyle(.white).environment(\.colorScheme, .dark)
                .task(id: question.id) {
                    guard clock.ended, question.seconds > 0, let option = question.automatic else { return }
                    do {
                        try await Task.sleep(for: .seconds(question.seconds))
                        try Task.checkCancellation()
                        if clock.ended && player.questions.contains(where: { $0.id == question.id }) {
                            player.decide(option)
                        }
                    } catch is CancellationError {} catch { player.announce?(error.localizedDescription) }
                }
        }
    }
}
