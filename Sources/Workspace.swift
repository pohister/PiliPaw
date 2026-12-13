import SwiftUI
import WebKit

struct Workspace: Identifiable {
    let id = UUID()
    let route: Route
    let player: Playback?
    init(_ route: Route, player: Playback?) {
        self.route = route
        self.player = player
    }
}

enum Route {
    case playback(Video, CachedItem?)
    case confirm(String, String, Interaction)
    case comment(Int, Comment?, type: Int = 1)
    case replies(Int, Comment, type: Int = 1)
    case bullet(Video, Part?, Double)
    case favorite([Int], Int?)
    case folder(Folder?)
    case author(Int)
    case article(Int)
    case catalog(CatalogKind)
    case catalogLink(CatalogKind, String)
    case reviews(Video)
    case repliesFor(Int, Int, String)
    case dynamicDetail(String)
    case socialCenter, liveTools, myReplies, privacy, devices, sponsors, playbackRoutes
    case shelves(Int?)
    case reorder(Int?)
    case chat(Int, String)
    case dynamics(Int?)
    case community(Community)
    case web(String, URL)
    case share(SharedPlayback)
    case cast(Video, Part, Int)
    case downloads(Video, [Part], Source)
    case bullets, notes, queue, search, services, localData, logs
    var title: String {
        switch self {
        case .playback(let video, _): video.title
        case .confirm(let title, _, _): title
        case .comment(_, let parent, _): parent.map { "回复 \($0.author)" } ?? "发表评论"
        case .replies: "评论详情"
        case .bullet(let video, _, _): video.live ? "发送直播弹幕" : "发送弹幕"
        case .favorite: "管理收藏"
        case .folder(let folder): folder == nil ? "新建收藏夹" : "编辑收藏夹"
        case .shelves(let mid): mid == nil ? "我的订阅" : "空间收藏夹"
        case .reorder(let folder): folder == nil ? "收藏夹排序" : "视频排序"
        case .author: "个人空间"
        case .article: "专栏阅读"
        case .catalog(let kind), .catalogLink(let kind, _): kind.rawValue
        case .reviews: "影视点评"
        case .dynamicDetail: "动态详情"
        case .repliesFor(_, _, let title): title
        case .socialCenter: "社区管理"
        case .liveTools: "直播互动"
        case .myReplies: "我的评论"
        case .privacy: "空间隐私"
        case .devices: "登录设备"
        case .share: "分享视频"
        case .playbackRoutes: "播放线路与测速"
        case .sponsors: "SponsorBlock 片段"
        case .chat(_, let name): "与 \(name) 的私信"
        case .dynamics: "图文与视频动态"
        case .community(let page): page.rawValue
        case .web(let title, _): title + " · 哔哩哔哩网页"
        case .downloads: "选择离线分集"
        case .cast: "DLNA 投屏"
        case .bullets: "弹幕列表"
        case .notes: "本机笔记"
        case .queue: "播放队列"
        case .search: "搜索与发现"
        case .logs: "账号记录"
        case .services: "更多服务"
        case .localData: "备份与恢复"
        }
    }
}

@MainActor final class SheetState: ObservableObject {
    @Published var busy = false
    @Published var error: String?
    @Published var message = ""
    @Published var intro = ""
    @Published var hidden = true
    @Published var color = 0xffffff
    @Published var mode = 1
    @Published var folders = [Folder]()
    @Published var checked = Set<Int>()
    @Published var comments = [Comment]()
    let commentPreview = PageBuffer<[Comment]>()
    @Published var page = 0
    @Published var more = true
    @Published var sort = 2
    @Published var parent: Comment?
    @Published var detailOpen = false
    @Published var folderLoaded = false
    @Published var newFolder = ""
    @Published var keyword = ""
    @Published var feedback: String?
    @Published var confirmDelete = false
    @Published var confirmRemove = false
    @Published var selected: Int?
    let api = BiliService.shared
    var clean: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var operationTask: Task<Void, Never>?
    init(parent: Comment? = nil) {
        self.parent = parent
        sort = parent?.previewSort ?? 2
    }
    func cancelReading() {
        operationTask?.cancel()
        commentPreview.cancel()
    }
    func run(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        feedback = nil
        operationTask = Task {
            defer { busy = false; operationTask = nil }
            do { try await operation() } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

struct WorkPanel: View {
    @FocusState private var composing: Bool
    @ObservedObject var library: Library
    let space: Workspace
    @StateObject var state = SheetState()
    var api: BiliService { .shared }
    var player: Playback { space.player ?? library.idlePlayer }
    var route: Route { space.route }
    var layout: (CGFloat, CGFloat) {
        switch route {
        case .playback: (1220, 770)
        case .confirm: (450, 215)
        case .comment, .bullet: (550, 320)
        case .folder: (500, 365)
        case .favorite: (480, 500)
        case .share, .article, .catalog, .catalogLink, .reviews, .dynamicDetail, .socialCenter: (875, 645)
        case .liveTools, .sponsors, .myReplies, .repliesFor, .replies: (735, 555)
        case .localData: (680,630)
        case .web: (1050, 700)
        case .author: (970, 680)
        case .community, .services, .search, .dynamics: (775, 570)
        default: (640, 510)
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            if let error = state.error { Text(error).foregroundStyle(.red).textSelection(.enabled).padding(10) }
            if let feedback = state.feedback { Text(feedback).foregroundStyle(.secondary).padding(8) }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .topTrailing) {
            if state.busy { ProgressView().controlSize(.small).padding(8).allowsHitTesting(false) }
        }
        .tint(.bili)
    }
    func send(_ action: Interaction, replyType: Int = 1, success: String = "操作成功", after: (() -> Void)? = nil) {
        guard let user = library.account?.mid else {
            state.error = "请先登录账号"
            return
        }
        state.run {
            try await api.submit(action, user: user, replyType: replyType)
            guard user == library.account?.mid else { return }
            library.presentation.close(space.id)
            if let after { after() }
            library.flash(success)
        }
    }

    @ViewBuilder var content: some View {
        switch route {
        case .playback:
            WatchView(library: library, player: player)
                .preference(key: PanelControls.self, value: .init(refresh: player.reload))
        case .confirm(let title, let explanation, let action):
            VStack(alignment: .leading, spacing: 18) {
                Text(explanation).fixedSize(horizontal: false, vertical: true).lineLimit(3)
                HStack {
                    Spacer()
                    Button(title, role: .destructive) {
                        send(action) {
                            player.refreshEngagement()
                            if case .deleteReply(let oid, _) = action { library.refreshComments(for: oid) }
                            if space.player == nil { library.reloadAfterChange() }
                        }
                    }.disabled(state.busy)
                }
            }.padding(22)
        case .comment(let aid, let parent, let type):
            compose(aid: aid, parent: parent, type: type)
        case .bullet(let video, let part, let time):
            VStack(alignment: .leading, spacing: 14) {
                Text(video.title + (video.live ? "" : " · " + clockText(time))).lineLimit(1).foregroundStyle(
                    .secondary)
                if !video.live {
                    HStack {
                        Picker("位置", selection: $state.mode) {
                            Text("滚动").tag(1)
                            Text("顶部").tag(5)
                            Text("底部").tag(4)
                        }.pointerHighlight().pickerStyle(.segmented)
                        Picker("颜色", selection: $state.color) {
                            Text("白色").tag(0xffffff)
                            Text("粉色").tag(0xfb7299)
                            Text("黄色").tag(0xffff00)
                            Text("蓝色").tag(0x00a1d6)
                            Text("绿色").tag(0x00ff80)
                        }.pointerHighlight().frame(width: 140)
                    }
                }
                TextField("弹幕内容", text: $state.message, axis: .vertical).pointerHighlight().lineLimit(2...4).textFieldStyle(
                    .roundedBorder)
                HStack {
                    Text("将以当前账号公开发送").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("发送弹幕") {
                        if video.live {
                            send(.liveMessage(String(video.id.dropFirst(5)), state.clean), success: "已发送直播弹幕")
                        } else if let part {
                            let text = state.clean
                            send(
                                .danmaku(
                                    part.bvid ?? video.id, part.id, Int(time * 1000), text, state.mode, state.color),
                                success: "已发送弹幕"
                            ) {
                                if player.part?.id == part.id {
                                    player.bullets =
                                        (player.bullets + [
                                            Bullet(
                                                start: time, text: text, color: state.color,
                                                lane: state.mode == 5 ? 0 : 1, mode: state.mode)
                                        ]).sorted { $0.start < $1.start }
                                }
                            }
                        }
                    }.hoverButtons(.borderedProminent).disabled(
                        state.busy || state.clean.isEmpty || (!video.live && part == nil))
                }
            }.padding(20)
        case .replies(let oid, let parent, let type):
            ContentReplies(library: library, type: type, oid: oid, parent: parent, player: space.player) { EmptyView() }
        case .favorite(let ids, let from): favorites(ids, from: from)
        case .folder(let folder): folderEditor(folder)
        case .cast(let video, let part, let quality):
            CastView(player: player, video: video, part: part, quality: quality)
        case .bullets: BulletList(library: library, player: player)
        case .notes: NotesView(library: library, player: player)
        case .queue: QueueView(library: library, player: player)
        case .dynamics(let mid): DynamicView(library: library, mid: mid)
        case .community(let kind): CommunityView(library: library, kind: kind)
        case .chat(let id, let name): Dialogue(library: library, mid: id, name: name)
        case .author(let mid): AuthorView(library: library, mid: mid)
        case .web(_, let url): SiteView(library: library, url: url)
        case .logs: AccountLogs()
        case .article(let aid): ArticleView(library: library, aid: aid)
        case .catalog(let kind): CatalogView(library: library, kind: kind)
        case .catalogLink(let kind, let input): CatalogView(library: library, kind: kind, initial: input)
        case .reviews(let video): ReviewsView(library: library, video: video)
        case .dynamicDetail(let id): DynamicView(library: library, mid: nil, initialID: id)
        case .socialCenter: SocialCenter(library: library)
        case .liveTools: LiveTools(library: library, player: player)
        case .repliesFor(let type, let oid, _):
            ContentReplies(library: library, type: type, oid: oid, player: space.player) { EmptyView() }
        case .myReplies: MyReplies(library: library)
        case .privacy: PrivacyEditor(library: library)
        case .devices: DeviceList()
        case .share(let snapshot): VideoShare(library:library,target:snapshot)
        case .playbackRoutes: PlaybackRoutes(library: library, player: player)
        case .sponsors: SponsorEditor(player: player)
        case .shelves(let owner):
            if let mid = owner ?? library.account?.mid {
                ShelvesView(library: library, mid: mid, collected: owner == nil)
            }
        case .reorder(let folder): OrderEditor(library: library, folder: folder)
        case .downloads(let video, let parts, let quality):
            DownloadPicker(library: library, cache: library.cache, video: video, parts: parts, quality: quality)
        case .services: ServiceDirectory(library: library)
        case .search: SearchHub(library: library)
        case .localData: BackupView(library: library)
        }
    }

    func compose(aid: Int, parent: Comment?, type: Int) -> some View {
        func submit() {
            let root = parent?.threadRoot ?? 0
            send(.comment(aid, root, parent?.id ?? 0, state.clean), replyType: type, success: "评论已提交") {
                library.commentsChanged.send(.init(type: type, oid: aid, root: root, delta: 1))
                if type == 1 { library.refreshComments(for: aid) }
            }
        }
        return VStack(alignment: .leading, spacing: 12) {
            if let parent { CommentText(entry: parent).lineLimit(2).foregroundStyle(.secondary) }
            TextEditor(text: $state.message).focused($composing).pointerHighlight().font(.body).frame(minHeight: 50).padding(6)
                .background(.background, in: .rect(cornerRadius: 9)).overlay(
                    RoundedRectangle(cornerRadius: 9).stroke(.separator))
            HStack {
                SocialEmojiButton(text: $state.message, business: "reply")
                Text("将以当前账号公开发布").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(parent == nil ? "发表评论" : "发送回复", action: submit)
                    .hoverButtons(.borderedProminent)
                    .background { if composing { SocialInput(send: submit) } }
                    .disabled(state.busy || state.clean.isEmpty)
            }
        }.padding()
    }

    func fetchFolders(_ aid: Int?) {
        guard let user = library.account?.mid else { return }
        state.run {
            let folders = try await api.folders(mid: user, aid: aid)
            state.folders = folders
            state.checked = Set(folders.filter(\.selected).map(\.id))
            state.folderLoaded = true
        }
    }

    func favorites(_ ids: [Int], from: Int?) -> some View {
        VStack(alignment: .leading) {
            if from != nil {
                Picker("操作", selection: $state.mode) {
                    Text("复制到").tag(1)
                    Text("移动到").tag(2)
                }.pointerHighlight().pickerStyle(.segmented)
            }
            List {
                ForEach(state.folders.filter { $0.id != from }) { folder in
                    Toggle(
                        folder.title,
                        isOn: Binding(
                            get: { state.checked.contains(folder.id) },
                            set: { on in
                                if on { state.checked.insert(folder.id) } else { state.checked.remove(folder.id) }
                            }))
                }
            }
            HStack {
                TextField("新建私密收藏夹", text: $state.newFolder).pointerHighlight()
                Button("新建") {
                    guard let user = library.account?.mid else { return }
                    state.run {
                        try await api.submit(.folder(nil, state.newFolder, "", true, ""), user: user)
                        state.newFolder = ""
                        state.folders = try await api.folders(mid: user, aid: from == nil ? ids.first : nil)
                        state.folderLoaded = true
                    }
                }.disabled(state.busy || state.newFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack {
                Text("已选 \(state.checked.count) 个收藏夹").foregroundStyle(.secondary)
                Spacer()
                Button("保存") {
                    let original = Set(state.folders.filter(\.selected).map(\.id))
                    var deleted = original.subtracting(state.checked)
                    if let from { deleted = state.mode == 2 ? [from] : [] }
                    let added = state.checked.subtracting(original)
                    if deleted.isEmpty && added.isEmpty {
                        library.presentation.close(space.id)
                        return
                    }
                    send(.favorite(ids, added, deleted), success: "收藏已更新") {
                        if space.player == nil { library.reloadAfterChange() } else { player.refreshEngagement() }
                    }
                }.hoverButtons(.borderedProminent).disabled(
                    !state.folderLoaded || state.busy || (from != nil && state.checked.isEmpty))
            }
        }.padding().onAppear { fetchFolders(from == nil ? ids.first : nil) }
    }

    func folderEditor(_ folder: Folder?) -> some View {
        Form {
            TextField("名称", text: $state.message).pointerHighlight()
            TextField("简介", text: $state.intro, axis: .vertical).pointerHighlight().lineLimit(2...3)
            Toggle("私密收藏夹", isOn: $state.hidden)
            HStack {
                if let folder {
                    Button("删除收藏夹", role: .destructive) { state.confirmDelete = true }
                        .confirmationDialog("确定删除收藏夹「\(folder.title)」？", isPresented: $state.confirmDelete) {
                            Button("确认删除", role: .destructive) { send(.removeFolder(folder.id)) { library.reloadAfterChange() } }
                        }
                }
                Spacer()
                Button("保存") {
                    send(.folder(folder?.id, state.clean, state.intro, state.hidden, state.newFolder)) {
                        library.reloadAfterChange()
                    }
                }.hoverButtons(.borderedProminent).disabled(state.clean.isEmpty || state.busy || !state.folderLoaded)
            }
        }.formStyle(.grouped).onAppear {
            guard let folder else {
                state.folderLoaded = true
                return
            }
            state.run {
                let info = try await api.request("/x/v3/fav/folder/info", ["media_id": "\(folder.id)"]).object("data")
                state.message = info.text("title")
                state.intro = info.text("intro")
                state.hidden = info.int("attr") & 1 != 0
                state.newFolder = info.text("cover")
                state.folderLoaded = true
            }
        }
    }
}
