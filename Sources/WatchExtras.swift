import SwiftUI

struct VideoActions: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    let detail: Detail
    var flags: Engagement { player.engagement }

    var body: some View {
        HStack(spacing: 12) {
            if player.video.season {
                Button("点评", systemImage: "star.bubble") { library.show(.reviews(player.video)) }
                Button(
                    flags.seasonFollowed ? "取消追番" : "追番", systemImage: flags.seasonFollowed ? "heart.fill" : "heart"
                ) {
                    library.perform(
                        .chase(player.video.id, !flags.seasonFollowed), "追番状态已更新", then: player.refreshEngagement)
                }
            } else {
                Button(flags.liked ? "已赞" : "点赞", systemImage: flags.liked ? "hand.thumbsup.fill" : "hand.thumbsup") {
                    library.vote(.video(player.aid), current: flags.liked ? 1 : 0)
                }.tint(Color.reaction(flags.liked))
                Menu(flags.coins > 0 ? "已投 \(flags.coins)" : "投币", systemImage: "centsign.circle") {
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
                }.fixedSize().tint(Color.reaction(flags.coins > 0))
                Button(flags.favorite ? "已收藏" : "收藏", systemImage: flags.favorite ? "star.fill" : "star") {
                    library.show(.favorite([player.aid], nil), login: true)
                }.tint(Color.reaction(flags.favorite))
                Button(player.inWatchLater ? "移出稍后再看" : "稍后再看", systemImage: player.inWatchLater ? "clock.badge.checkmark" : "clock.badge.plus") {
                    player.toggleLater(library)
                }
            }
            Button("发弹幕", systemImage: "text.bubble") {
                library.show(.bullet(player.video, player.part, player.clock.time), login: true)
            }
            Spacer(minLength: 0)
            Menu("更多", systemImage: "ellipsis") {
                Button("本机笔记") { library.show(.notes) }
                Button("弹幕列表") { library.show(.bullets) }
                Button("播放队列") { library.show(.queue) }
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
            }.fixedSize().labelStyle(.iconOnly)
        }.hoverButtons(.borderless).hoverMenus(.borderlessButton).menuIndicator(.hidden).font(.callout)
        if !player.tags.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(player.tags, id: \.self) { tag in
                        Button(tag) {
                            library.search = tag
                            library.submit()
                        }
                        .hoverButtons(.plain).font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.quaternary, in: .capsule)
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
                LocalNote.save(player, "\(entry.author) · \(entry.text)")
                library.flash("已保存评论")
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
                Button("倒序") { library.queue.reverse() }
                Button("清空") { library.queue.removeAll() }
            }.padding()
            if library.queue.isEmpty {
                ContentUnavailableView("队列为空", systemImage: "list.bullet", description: Text("右键视频卡片，选择「添加到播放队列」。"))
            } else {
                List {
                    ForEach(Array(library.queue.enumerated()), id: \.offset) { index, item in
                        HStack {
                            Button(item.title) {
                                library.playAll(Array(library.queue.dropFirst(index)))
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
                    }
                }
            }
        }
    }
}

struct LocalNote: Codable, Identifiable {
    var id = UUID()
    let video: Video
    let text: String
    let position: Double
    static func load() -> [LocalNote] {
        guard let bytes = UserDefaults.standard.data(forKey: "notes") else { return [] }
        do { return try JSONDecoder().decode([LocalNote].self, from: bytes) } catch {
            NSLog("无法读取笔记 %@", error.localizedDescription)
            return []
        }
    }
    static func store(_ rows: [LocalNote]) {
        do { UserDefaults.standard.set(try JSONEncoder().encode(rows), forKey: "notes") } catch {
            NSLog("无法保存笔记 %@", error.localizedDescription)
        }
    }
    @MainActor static func save(_ player: Playback, _ text: String) {
        var item = player.video
        item.cid = player.part?.id ?? 0
        item.resume = player.clock.time
        store([LocalNote(video: item, text: text, position: player.clock.time)] + load())
    }
}

struct NotesView: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    @StateObject var state = SheetState()
    @AppStorage("notes") var data = Data()
    var body: some View {
        let notes = data.isEmpty ? [] : LocalNote.load()
        VStack {
            if player.window != nil && !player.video.live && !player.local {
                HStack {
                    TextField("记录当前播放位置和想法", text: $state.message, axis: .vertical).pointerHighlight().lineLimit(1...3)
                    Button("保存笔记") {
                        LocalNote.save(player, state.clean)
                        state.message = ""
                    }.disabled(state.clean.isEmpty)
                }
            }
            TextField("搜索笔记", text: $state.keyword).localSearchTarget().pointerHighlight()
            List(
                notes.filter {
                    state.keyword.isEmpty
                        || ($0.video.title + $0.text).localizedCaseInsensitiveContains(state.keyword)
                }
            ) { note in
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Button(clockText(note.position) + " · " + note.video.title) {
                            if player.video.id == note.video.id && player.part?.id == note.video.cid
                                && player.window != nil
                            {
                                player.seek(note.position)
                                player.window?.makeKeyAndOrderFront(nil)
                            } else {
                                library.open(note.video)
                            }
                        }.hoverButtons(.borderless)
                        Text(note.text).textSelection(.enabled)
                    }
                    Spacer()
                    Button("删除", systemImage: "trash", role: .destructive) {
                        LocalNote.store(notes.filter { $0.id != note.id })
                    }.labelStyle(.iconOnly)
                }.padding(.vertical, 4)
            }
        }.padding()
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
            TextField("搜索弹幕", text: $state.keyword).localSearchTarget().pointerHighlight()
            if let error = player.bulletError { Text(error).foregroundStyle(.secondary) }
            if player.video.live {
                LiveChatList(player: player, keyword: state.keyword)
            } else {
                let key = BulletSearch.Key(revision: player.bulletRevision, text: state.keyword)
                let rows =
                    state.keyword.isEmpty
                    ? player.bullets : (search.result?.key == key ? search.result?.rows ?? [] : [])
                List {
                    ForEach(rows.indices, id: \.self) { index in
                        let bullet = rows[index]
                        HStack {
                            Button(clockText(bullet.start)) {
                                player.seek(bullet.start)
                                player.window?.makeKeyAndOrderFront(nil)
                            }.hoverButtons(.borderless)
                            let action = BarrageAction(player: player, bullet: bullet)
                            Text(bullet.text).textSelection(.enabled)
                            Spacer()
                            Menu {
                                Button("复制弹幕", action: action.copy)
                                if action.canReport { Button("举报…", action: action.report) }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }.hoverMenus(.borderlessButton).fixedSize().help("复制或举报弹幕")
                            if action.canLike {
                                let liked = library.likedBullets.contains(bullet.id)
                                Button(liked ? "取消赞" : "赞") { action.like(library) }
                                    .foregroundStyle(Color.reaction(liked))
                            }
                            if !bullet.owner.isEmpty {
                                Button("屏蔽此人") {
                                    action.block(sender: true)
                                    state.feedback = "已屏蔽这位用户"
                                }
                            }
                            Button("屏蔽") {
                                action.block(sender: false)
                                state.feedback = "已加入屏蔽词"
                            }
                        }
                    }
                }.task(id: key) { await search.update(key, rows: player.bullets) }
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
