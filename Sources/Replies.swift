import SwiftUI
import UniformTypeIdentifiers

struct ReplyArchive: Codable, Identifiable {
    let id: Int
    let type: Int
    let oid: Int
    let root: Int
    let message: String
    let when: Date
    static func key(_ user: Int) -> String { "myReplies.\(user)" }
    static func load(user: Int) throws -> [Self] {
        guard let raw = UserDefaults.standard.object(forKey: key(user)) else { return [] }
        guard let data = raw as? Data else { throw ClientError("本机评论记录格式无效，已保留原件") }
        return try JSONDecoder().decode([Self].self, from: data)
    }
    static func save(_ rows: [Self], user: Int) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(rows), forKey: key(user))
    }
    static func add(_ row: Self, user: Int) throws {
        guard UserDefaults.standard.bool(forKey: "saveReply"), !UserDefaults.standard.bool(forKey: "incognito") else {
            return
        }
        try save([row] + load(user: user).filter { $0.id != row.id }, user: user)
    }
    static func remove(_ id: Int, user: Int) throws {
        try save(load(user: user).filter { $0.id != id }, user: user)
    }
    struct Document: Codable {
        let version: Int
        let owner: Int
        let rows: [ReplyArchive]
    }
    static func export(_ rows: [Self], user: Int) throws -> Data {
        try JSONEncoder().encode(Document(version: 1, owner: user, rows: rows))
    }
    static func decode(_ data: Data, user: Int, confirmLegacy: ((Int) -> Bool)? = nil) throws -> [Self] {
        guard data.count < 16_000_000 else { throw ClientError("文件过大") }
        let decoder = JSONDecoder()
        if let doc = try? decoder.decode(Document.self, from: data) {
            guard doc.version == 1, doc.owner == user, user > 0 else { throw ClientError("评论备份版本不支持或账号不匹配") }
            guard doc.rows.allSatisfy({ $0.id > 0 && $0.oid > 0 && $0.type > 0 && $0.root >= 0 }) else {
                throw ClientError("评论编号无效")
            }
            return doc.rows
        }
        if let list = try? decoder.decode([Self].self, from: data) {
            guard confirmLegacy?(list.count) == true else { throw ClientError("未导入无账号信息的旧版备份") }
            guard list.allSatisfy({ $0.id > 0 && $0.oid > 0 && $0.type > 0 && $0.root >= 0 }) else {
                throw ClientError("评论编号无效")
            }
            return list
        }
        guard let list = try JSONSerialization.jsonObject(with: data) as? [Object] else {
            throw ClientError("不支持该评论备份格式")
        }
        return try list.map {
            let author = max($0.int("mid"), $0.object("member").int("mid"))
            guard author == user, $0.int("id") > 0, $0.int("oid") > 0, $0.int("type") > 0 else {
                throw ClientError("备份包含其他账号或无效评论")
            }
            return Self(
                id: $0.int("id"), type: $0.int("type"), oid: $0.int("oid"), root: $0.int("root"),
                message: $0.object("content").text("message"),
                when: Date(timeIntervalSince1970: Double($0.int("ctime"))))
        }
    }
}

@MainActor final class SavedReplies: ObservableObject {
    @Published var rows = [ReplyArchive]()
    @Published var search = ""
    @Published var problem: String?
    @Published var deleting: ReplyArchive?
    func read(_ uid: Int) {
        do { rows = try ReplyArchive.load(user: uid) } catch { problem = error.localizedDescription }
    }
    func transfer(_ uid: Int, load: Bool) {
        do {
            if load {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.json]
                guard panel.runModal() == .OK, let file = panel.url else { return }
                let incoming = try ReplyArchive.decode(Data(contentsOf: file), user: uid) { count in
                    let prompt = NSAlert()
                    prompt.messageText = "旧版备份没有账号信息"
                    prompt.informativeText = "请确认这 \(count) 条评论属于 UID \(uid)。仅合并到本机，不会重新发布。"
                    prompt.addButton(withTitle: "取消")
                    prompt.addButton(withTitle: "确认合并")
                    return prompt.runModal() == .alertSecondButtonReturn
                }
                rows = try ReplyArchive.load(user: uid)
                var ids = Set(rows.map(\.id))
                let merged = (rows + incoming.filter { ids.insert($0.id).inserted }).sorted { $0.when > $1.when }
                try ReplyArchive.save(merged, user: uid)
                rows = merged
            } else {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.json]
                panel.nameFieldStringValue = "我的评论.json"
                guard panel.runModal() == .OK, let file = panel.url else { return }
                try ReplyArchive.export(ReplyArchive.load(user: uid), user: uid).write(to: file, options: .atomic)
            }
        } catch { problem = error.localizedDescription }
    }
}

struct MyReplies: View {
    @ObservedObject var library: Library
    @StateObject var model = SavedReplies()
    @AppStorage("saveReply") var enabled = false
    var body: some View {
        if let uid = library.account?.mid {
            VStack {
                HStack {
                    Toggle("本机保存发出的评论", isOn: $enabled)
                    Spacer()
                    Button("合并导入") { model.transfer(uid, load: true) }
                    Button("导出") { model.transfer(uid, load: false) }
                }
                LocalSearchField("搜索本机评论", text: $model.search).pointerHighlight()
                if let problem = model.problem { Text(problem).foregroundStyle(.red) }
                if model.rows.isEmpty {
                    ContentUnavailableView(
                        "暂无本机评论", systemImage: "text.bubble", description: Text("开启后保存当前账号新发表的评论，无痕模式下暂停。"))
                } else {
                    List(
                        model.rows.filter {
                            model.search.isEmpty || $0.message.localizedCaseInsensitiveContains(model.search)
                        }
                    ) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.message).textSelection(.enabled)
                            HStack {
                                Text(row.when.formatted()).foregroundStyle(.secondary)
                                Spacer()
                                Button("查看原评论区") { library.show(.repliesFor(row.type, row.oid, "评论区")) }
                                Button("检查公开可见性") { library.checkPublicReply(row, uid: uid, delayed: false) }
                                Button("移除本机记录") {
                                    do {
                                        try ReplyArchive.remove(row.id, user: uid)
                                        model.read(uid)
                                    } catch { model.problem = error.localizedDescription }
                                }
                                Button("删除公开评论", role: .destructive) { model.deleting = row }
                            }.font(.caption)
                        }.padding(.vertical, 6)
                    }
                }
            }.padding().onAppear { model.read(uid) }
                .confirmationDialog(
                    "从哔哩哔哩删除这条评论？",
                    isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }),
                    presenting: model.deleting
                ) { row in
                    Button("确认删除", role: .destructive) {
                        Task {
                            do {
                                let warning = try await BiliService.shared.submit(
                                    .deleteReply(row.oid, row.id), user: uid, replyType: row.type)
                                if row.type == 1 { library.refreshComments(for: row.oid, delta: -1) }
                                model.read(uid)
                                if let warning { model.problem = warning }
                            } catch { model.problem = error.localizedDescription }
                        }
                    }
                } message: { row in
                    Text(row.message)
                }
        }
    }
}

struct ReplyTextStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// Keep the frequently recycled action strip independent of AppKit's
// borderless button chrome. Only the hovered control needs a highlight.
struct ReplyActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minHeight: 17)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
            .modifier(ReplyActionHover())
    }
}

struct ReplyActionHover: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    private var inside = State(initialValue: false)
    func body(content: Content) -> some View {
        content.overlay {
            if inside.wrappedValue && enabled {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.bili.opacity(0.12))
                    .strokeBorder(Color.bili.opacity(0.44), lineWidth: 1)
                    .padding(-2).allowsHitTesting(false).accessibilityHidden(true)
            }
        }.onHover { inside.wrappedValue = $0 }
    }
}

// Keep the list's mouse events in the normal run loop instead of entering
// a separate tracking loop. Native keyboard and accessibility activation
// continue to use the same target and action.
class ReplyButton: NSButton {
    var pressedAlpha: CGFloat { 0.6 }
    override func mouseDown(with event: NSEvent) {
        if isEnabled { alphaValue = pressedAlpha }
    }
    override func mouseDragged(with event: NSEvent) {
        alphaValue = isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) ? pressedAlpha : 1
    }
    override func mouseUp(with event: NSEvent) {
        alphaValue = 1
        if isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
            sendAction(action, to: target)
        }
    }
}

// One fixed-height row, with standard keyboard and accessibility actions.
// Only the activated ellipsis constructs a menu.
struct ReplyActions: NSViewRepresentable {
    let library: Library
    let type: Int
    let oid: Int
    let entry: Comment
    let reply: (() -> Void)?
    let commands: () -> NSMenu

    init<Commands: View>(library: Library, type: Int, oid: Int, entry: Comment, reply: (() -> Void)?,
                         @ViewBuilder commands: @escaping () -> Commands) {
        self.library = library
        self.type = type
        self.oid = oid
        self.entry = entry
        self.reply = reply
        self.commands = {
            NSHostingMenu(rootView: Group {
                commands()
                if entry.root == 0, let uid = library.account?.mid, uid == entry.ownerID {
                    Button(entry.pinned ? "取消置顶" : "置顶这条评论") {
                        library.perform(.pinReply(type, oid, entry.id, !entry.pinned), "已更新置顶状态") {
                            if type == 1 { library.refreshComments(for: oid) }
                            library.commentsChanged.send(.init(type: type, oid: oid, root: 0, delta: 0))
                        }
                    }
                }
            })
        }
    }

    func makeNSView(context: Context) -> Bar { Bar() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Bar, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 150, height: max(17, ceil(Bar.font.pointSize * 1.6)))
    }
    func updateNSView(_ bar: Bar, context: Context) {
        bar.update(self, enabled: context.environment.isEnabled)
    }

    class Item: ReplyButton {
        var showMenu: (() -> Void)?
        override init(frame: NSRect) {
            super.init(frame: frame)
            isBordered = false
            title = ""
            font = Bar.font
            wantsLayer = true
            layer?.cornerRadius = 5
            layer?.borderColor = NSColor(Color.bili).withAlphaComponent(0.44).cgColor
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
                .mouseEnteredAndExited], owner: self))
        }
        required init?(coder: NSCoder) { fatalError() }

        override func mouseEntered(with event: NSEvent) {
            guard isEnabled else { return }
            layer?.backgroundColor = NSColor(Color.bili).withAlphaComponent(0.12).cgColor
            layer?.borderWidth = 1
        }
        override func mouseExited(with event: NSEvent) {
            layer?.backgroundColor = nil
            layer?.borderWidth = 0
        }
        override func mouseDown(with event: NSEvent) {
            if let showMenu, isEnabled { showMenu() }
            else { super.mouseDown(with: event) }
        }
        override func mouseUp(with event: NSEvent) {
            if showMenu == nil { super.mouseUp(with: event) }
        }
        override func accessibilityPerformShowMenu() -> Bool {
            guard let showMenu, isEnabled else { return super.accessibilityPerformShowMenu() }
            showMenu()
            return true
        }
    }

    final class Bar: NSView {
        static let font = NSFont.preferredFont(forTextStyle: .caption1)
        private static func symbol(_ name: String) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular))
        }
        private static let thumbsUp = [symbol("hand.thumbsup"), symbol("hand.thumbsup.fill")]
        private static let thumbsDown = [symbol("hand.thumbsdown"), symbol("hand.thumbsdown.fill")]
        private static let ellipsis = symbol("ellipsis")
        private let like = Item(), dislike = Item(), reply = Item(), more = Item()
        private var actions: ReplyActions?
        private var likeWidth: CGFloat = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
            for item in [like, dislike, reply, more] {
                item.target = self
                item.action = #selector(selectItem(_:))
                addSubview(item)
            }
            like.imagePosition = .imageLeading
            dislike.imagePosition = .imageOnly
            reply.title = "回复"
            more.imagePosition = .imageOnly
            more.image = Self.ellipsis
            more.setAccessibilityLabel("更多评论操作")
            more.showMenu = { [weak self] in self?.openMenu() }
        }
        required init?(coder: NSCoder) { fatalError() }

        func update(_ next: ReplyActions, enabled: Bool) {
            let old = actions
            actions = next
            if like.isEnabled != enabled {
                for item in [like, dislike, reply, more] { item.isEnabled = enabled }
            }
            reply.isHidden = next.reply == nil
            let entry = next.entry
            guard old?.entry.action != entry.action || old?.entry.likes != entry.likes else { return }
            let up = entry.action == 1, down = entry.action == 2
            like.toolTip = up ? "取消点赞" : "点赞"
            like.setAccessibilityLabel(like.toolTip)
            dislike.toolTip = down ? "取消点踩" : "点踩"
            dislike.setAccessibilityLabel(dislike.toolTip)
            like.image = Self.thumbsUp[up ? 1 : 0]
            dislike.image = Self.thumbsDown[down ? 1 : 0]
            like.contentTintColor = up ? .systemRed : .labelColor
            dislike.contentTintColor = down ? .systemRed : .labelColor
            let count = countText(entry.likes)
            like.setAccessibilityValue(count)
            like.attributedTitle = NSAttributedString(string: count, attributes: [
                .font: Self.font, .foregroundColor: up ? NSColor.systemRed : NSColor.labelColor])
            likeWidth = ceil(like.attributedTitle.size().width) + 20
            needsLayout = true
        }

        override func layout() {
            super.layout()
            like.frame = CGRect(x: 0, y: 0, width: likeWidth, height: bounds.height)
            dislike.frame = CGRect(x: likeWidth + 2, y: 0, width: 19, height: bounds.height)
            reply.frame = CGRect(x: likeWidth + 23, y: 0, width: 30, height: bounds.height)
            more.frame = CGRect(x: bounds.width - 20, y: 0, width: 20, height: bounds.height)
        }

        private func openMenu() {
            actions?.commands().popUp(positioning: nil, at: .zero, in: more)
        }

        @objc private func selectItem(_ sender: NSButton) {
            guard let actions else { return }
            if sender === more { openMenu() }
            else if sender === reply { actions.reply?() }
            else {
                actions.library.vote(.comment(type: actions.type, oid: actions.oid, id: actions.entry.id),
                                     current: actions.entry.action, like: sender === like)
            }
        }
    }
}

extension Comment {
    // Only top-level rows carry server highlights. A nested window uses
    // preview as its paging seed and can contain the entire conversation.
    var highlights: [Comment] { id == threadRoot && previewPage == 0 ? preview : [] }

    // The detail window already renders the whole reply tree inline.
    func replyLinkTitle() -> String? {
        guard id == threadRoot else { return nil }
        if replies > 0 { return "共\(replies)条回复" }
        if !highlights.isEmpty { return "展开回复" }
        return nil
    }

    mutating func applyVote(like: Bool, on: Bool) {
        let next = on ? (like ? 1 : 2) : 0
        likes = max(0, likes + (next == 1 ? 1 : 0) - (action == 1 ? 1 : 0))
        action = next
    }
}

struct ReplyFooter: View {
    let library: Library
    let entry: Comment
    let highlights: [Comment]
    let title: String
    var timeline: CommentTimeline?
    let open: (Comment) -> Void

    var body: some View {
        if let timeline, highlights.contains(where: { reply in
            reply.pieces.contains { if case .timestamp = $0 { true } else { false } }
        }) {
            TimedPreview(footer: self, player: timeline.player, aid: timeline.aid)
        } else {
            Preview(footer: self, duration: 0)
        }
    }

    private struct TimedPreview: View {
        let footer: ReplyFooter
        @ObservedObject var player: Playback
        let aid: Int

        var body: some View {
            let active = player.ready && !player.video.live && player.window != nil && player.aid == aid
            Preview(footer: footer, duration: active ? player.clock.duration : 0)
        }
    }

    private struct Preview: NSViewRepresentable {
        let footer: ReplyFooter
        let duration: Double

        func makeNSView(context: Context) -> PlainReplyPreview { PlainReplyPreview() }

        func updateNSView(_ view: PlainReplyPreview, context: Context) {
            view.update(library: footer.library, entry: footer.entry, highlights: footer.highlights,
                        title: footer.title, player: footer.timeline?.player, duration: duration, open: footer.open)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlainReplyPreview, context: Context) -> CGSize? {
            guard let width = proposal.width, width.isFinite else { return nil }
            return CGSize(width: width, height: nsView.height(for: width))
        }
    }
}

struct ThreadReply: Identifiable {
    let comment: Comment
    let depth: Int
    var id: Int { comment.id }
}

// Use the same spacing across the whole tree so siblings align. When even
// tightly spaced guides would crowd the body, show the actual depth followed
// by the most recent guides. The work per visible row is bounded by its width.
struct ReplyIndent: Equatable {
    let budget: CGFloat
    let step: CGFloat

    init(width: CGFloat, deepest: Int) {
        budget = max(0, min(width * 0.34, width - 232))
        step = min(14, max(6, floor(budget / CGFloat(max(1, deepest)))))
    }
    func width(_ depth: Int) -> CGFloat { min(budget, step * CGFloat(depth)) }
    func guides(_ depth: Int) -> Range<Int> {
        if step * CGFloat(depth) <= budget { return 0..<depth }
        let slots = max(0, Int((budget - 58) / step))
        return depth - slots..<depth
    }
}

struct ReplyGuides: Equatable {
    private static let colors: [NSColor] = [.systemBlue, .systemOrange, .systemTeal, .systemPurple, .systemPink, .systemIndigo]
    let layout: ReplyIndent
    let depth: Int
    var width: CGFloat { layout.width(depth) }

    func draw(height: CGFloat) {
        let levels = layout.guides(depth)
        let start = width - layout.step * CGFloat(levels.count)
        if levels.lowerBound > 0 {
            let label = NSAttributedString(string: "第 \(depth) 层", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            label.draw(in: NSRect(x: 0, y: 5, width: start, height: 16))
        }
        for level in levels {
            let x = start + CGFloat(level - levels.lowerBound) * layout.step
            let opacity: CGFloat = level == depth - 1 ? 0.84 : level >= depth - 4 ? 0.28 : 0.13
            Self.colors[level % Self.colors.count].withAlphaComponent(opacity).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 0, width: 2, height: height), xRadius: 1, yRadius: 1).fill()
        }
    }
}

extension Array where Element == Comment {
    // The service pages a whole top-level thread. Parents can arrive after
    // their children, so resolve reachability first, then retain server order.
    func replies(below selected: Comment) -> [Comment] {
        if selected.id == selected.threadRoot { return filter { $0.id != selected.id } }
        var children = [Int: [Int]]()
        for row in self where row.root == selected.threadRoot && row.id != selected.threadRoot {
            children[row.parent, default: []].append(row.id)
        }
        var pending = [selected.id]
        var visited = Set<Int>()
        while let id = pending.popLast() {
            guard visited.insert(id).inserted else { continue }
            if let direct = children[id] { pending.append(contentsOf: direct) }
        }
        visited.remove(selected.id)
        return filter { visited.contains($0.id) }
    }

    // Order only the visible replies. Missing or filtered parents leave their
    // children at the first level until the parent becomes available.
    func threadedReplies() -> [ThreadReply] {
        let ids = Set(lazy.map(\.id))
        let children = Dictionary(grouping: indices, by: { self[$0].parent })
        var visited = Set<Int>()
        var result = [ThreadReply]()
        func appendBranch(_ first: Int) {
            var pending = [(first, 1)]
            while let (index, depth) = pending.popLast() {
                let row = self[index]
                guard visited.insert(row.id).inserted else { continue }
                result.append(ThreadReply(comment: row, depth: depth))
                // Push in reverse so siblings retain the selected server sort.
                if let direct = children[row.id] {
                    for child in direct.reversed() { pending.append((child, depth + 1)) }
                }
            }
        }
        for i in indices where !ids.contains(self[i].parent) { appendBranch(i) }
        // A cyclic group has no first-level node. Display each row once.
        for i in indices where !visited.contains(self[i].id) { appendBranch(i) }
        return result
    }

    // A successful vote changes just this row and never resets the scroll position.
    mutating func applyVote(_ id: Int, like: Bool, on: Bool) {
        if let i = firstIndex(where: { $0.id == id }) {
            self[i].applyVote(like: like, on: on)
        } else {
            for i in indices where !self[i].preview.isEmpty {
                if let j = self[i].preview.firstIndex(where: { $0.id == id }) {
                    self[i].preview[j].applyVote(like: like, on: on)
                    return
                }
            }
        }
    }

    mutating func appendCommentPage(_ page: CommentPage) -> Bool {
        var ids = Set(map(\.id))
        let fresh = page.rows.filter { ids.insert($0.id).inserted }
        append(contentsOf: fresh)
        return page.more ?? !fresh.isEmpty
    }
}

struct CommentPage {
    let rows: [Comment]
    // nil only for an unnumbered full response. Repeating it must not loop.
    let more: Bool?
}

/// A warmed page is valid only for the exact conversation, order and account.
struct CommentPageRequest: Hashable {
    let oid: Int
    let type: Int
    let root: Int
    let sort: Int
    let page: Int
    let user: Int?

    func read(using api: BiliService) async throws -> CommentPage {
        try await api.commentPage(oid, page: page, sort: sort, root: root, type: type)
    }
}

extension SheetState {
    // A child window can start from the already loaded root pages. The new
    // window owns its cursor and future changes never mutate the parent's rows.
    func nestedComment(_ row: Comment) -> Comment {
        guard row.root > 0, page > 0 else { return row }
        var target = row
        target.preview = comments
        target.previewPage = page
        target.previewSort = sort
        target.previewMore = more
        return target
    }

    func displayedComments(parent: Comment?) -> [Comment] {
        guard let parent else { return comments }
        let preview = page == 0 && sort == parent.previewSort && error == nil
        return (preview ? parent.preview : comments).replies(below: parent)
    }

    func prepareComments(_ oid: Int, in library: Library, type: Int = 1, parent: Comment? = nil) -> PageWarmup? {
        guard page > 0, more, !busy, error == nil else { return nil }
        let request = CommentPageRequest(
            oid: oid, type: type, root: parent?.threadRoot ?? 0, sort: sort, page: page + 1, user: library.account?.mid)
        return commentPreview.prepare(key: request) { [api] _ in try await request.read(using: api) }
    }

    func fetchComments(_ oid: Int, in library: Library, type: Int = 1, parent: Comment? = nil, reset: Bool = false)
        async throws
    {
        if reset {
            commentPreview.cancel()
            comments = []
            page = 0
            more = true
        } else if page == 0, let parent, parent.previewPage > 0, parent.previewSort == sort {
            comments = parent.preview
            page = parent.previewPage
            more = parent.previewMore
            if !displayedComments(parent: parent).isEmpty { return }
        }
        // A page of siblings may contain zero matches. Skip a bounded number
        // per scroll, retaining the raw cursor and all edges for the next page.
        let nested = parent.map { $0.threadRoot != $0.id } ?? false
        let previous = nested && page > 0 ? displayedComments(parent: parent).count : 0
        for _ in 0..<(nested ? 3 : 1) {
            guard more else { break }
            let request = CommentPageRequest(
                oid: oid, type: type, root: parent?.threadRoot ?? 0, sort: sort, page: page + 1, user: library.account?.mid)
            let rows = try await commentPreview.value(key: request) { [api] in try await request.read(using: api) }
            try Task.checkCancellation()
            guard request.user == library.account?.mid, request.sort == sort else { return }
            more = comments.appendCommentPage(rows)
            page = request.page
            if nested && displayedComments(parent: parent).count > previous { break }
        }
    }
}

struct CommentVote {
    let type: Int
    let oid: Int
    let id: Int
    let like: Bool
    let on: Bool
}

extension SheetState {
    func applyVote(_ vote: CommentVote) {
        if parent?.id == vote.id { parent?.applyVote(like: vote.like, on: vote.on) }
        if page == 0 { parent?.preview.applyVote(vote.id, like: vote.like, on: vote.on) }
        comments.applyVote(vote.id, like: vote.like, on: vote.on)
    }
}

struct CommentChange {
    let type: Int
    let oid: Int
    let root: Int
    let delta: Int
}

enum DiscussionAnchor { case top, comments }

// A thread can grow inside existing branches, not just below the last row.
// Start the next read while there is still room to scroll. If a whole batch
// has no visible descendants, leave the cursor available for manual paging.
private struct ThreadPaging: ViewModifier {
    let page: Int
    let count: Int
    let ready: Bool
    let load: () -> Void
    private var nearEnd = State(initialValue: false)
    private var requestedCount = State(initialValue: -1)

    func body(content: Content) -> some View {
        content
            .scrollBounceBehavior(.always, axes: .vertical)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                let view = PageViewport(geometry)
                return view.height > 0 && view.limit - view.y < 3 * view.height
            } action: { _, near in
                nearEnd.wrappedValue = near
            }
            .onChange(of: ready && page > 0 && (page < 3 || nearEnd.wrappedValue) ? page : 0) { _, demand in
                guard demand > 0, demand < 3 || requestedCount.wrappedValue != count else { return }
                requestedCount.wrappedValue = count
                load()
            }
    }
}

// Dynamic posts, top-level replies and deeper conversations all have one
// scroll surface. A long original scrolls away with its images and controls.
struct ContentReplies<Original: View>: View {
    @Environment(\.closePanel) private var closePanel
    @AppStorage("replyLengthLimit") private var replyLimit = ReplyPreferences.defaultLineLimit
    private var replyFilter = ReplyFilter()
    let library: Library
    let type: Int
    let oid: Int
    let revision: Int
    let refreshPost: (() -> Void)?
    private let startAtComments: Bool
    private var position: State<ScrollPosition>
    let player: Playback?
    let original: () -> Original
    @StateObject private var model: SheetState
    @StateObject private var display = CommentDisplay()

    init(library: Library, type: Int, oid: Int, parent: Comment? = nil, player: Playback? = nil, revision: Int = 0,
         refreshPost: (() -> Void)? = nil, startAtComments: Bool = false, @ViewBuilder original: @escaping () -> Original) {
        self.library = library
        self.type = type
        self.oid = oid
        self.revision = revision
        self.refreshPost = refreshPost
        self.startAtComments = startAtComments && type > 0 && oid > 0
        self.position = State(initialValue: self.startAtComments
            ? ScrollPosition(id: DiscussionAnchor.comments, anchor: .top)
            : ScrollPosition())
        self.player = player
        self.original = original
        _model = StateObject(wrappedValue: SheetState(parent: parent, api: library.api))
    }

    private var enabled: Bool { type > 0 && oid > 0 }

    private func fetch(reset: Bool = false) {
        guard enabled else { return }
        model.run {
            try await model.fetchComments(oid, in: library, type: type, parent: model.parent, reset: reset)
        }
    }
    private func delete(_ id: Int) {
        guard let uid = library.account?.mid else {
            library.showLogin = true
            return
        }
        model.run {
            let warning = try await model.api.submit(.deleteReply(oid, id), user: uid, replyType: type)
            guard uid == library.account?.mid else { return }
            if let warning { library.flash(warning) }
            model.comments.removeAll { $0.id == id }
            library.commentsChanged.send(.init(type: type, oid: oid, root: model.parent?.threadRoot ?? 0, delta: -1))
            if type == 1 { library.refreshComments(for: oid, delta: -1) }
        }
    }

    private func write(_ parent: Comment?) {
        library.show(.comment(oid, parent, type: type), login: true)
    }
    private func open(_ entry: Comment) {
        let target = model.parent == nil ? entry : model.nestedComment(entry)
        library.show(.replies(oid, target, type: type), player: player)
    }

    private var tools: some View {
        HStack(spacing: 10) {
            if enabled {
                Button(model.parent == nil ? "写评论" : "回复", systemImage: "square.and.pencil") {
                    write(model.parent)
                }
                .help(model.parent.map { "回复 " + $0.author } ?? "写评论")
            }
            Spacer()
            if model.busy { ProgressView().controlSize(.small) }
            if enabled {
                Picker("评论顺序", selection: $model.sort) {
                    Text("热门").tag(2)
                    Text("最新").tag(0)
                }.pointerHighlight().labelsHidden().frame(width: 85).disabled(model.busy)
            }
            Button("关闭", action: closePanel).keyboardShortcut(.cancelAction)
        }.padding(.horizontal, 16).padding(.vertical, 9)
    }

    private func actions(_ row: Comment, original: Bool) -> ReplyActions {
        ReplyActions(library: library, type: type, oid: oid, entry: row,
                     reply: original ? nil : { write(row) }) {
            Button("复制评论") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.text, forType: .string)
            }
            if type == 1, let player, player.window != nil, oid == player.aid {
                Button("保存到本机笔记") {
                    library.saveComment(player, "\(row.author) · \(row.text)")
                }
            }
            if !original && row.authorID == library.account?.mid {
                Button("删除评论", role: .destructive) {
                    model.selected = row.id
                    model.confirmDelete = true
                }.disabled(model.busy)
            }
        }
    }

    private func comment(_ source: Comment, original: Bool = false) -> some View {
        let row = display.display(source)
        let highlights = model.parent == nil ? replyFilter.apply(source.highlights) : []
        let timeline = type == 1 ? player.map { CommentTimeline(player: $0, aid: oid) } : nil
        return VStack(alignment: .leading, spacing: 7) {
            CommentAuthor(library: library, entry: row, original: original)
            VStack(alignment: .leading, spacing: 7) {
                if original {
                    CommentText(library: library, entry: row, timeline: timeline).lineLimit(nil).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ReplyBody(library: library, entry: row, timeline: timeline, limit: replyLimit) { open(row) }
                }
                if !row.pictures.isEmpty {
                    CommentGrid(pictures: row.pictures, display: display, openDetail: original ? nil : { open(row) })
                }
                actions(row, original: original).padding(.top, 6)
                if model.parent == nil, let title = row.replyLinkTitle() {
                    ReplyFooter(library: library, entry: row, highlights: highlights.map(display.display),
                                title: title, timeline: timeline, open: open)
                }
            }.padding(.leading, CommentHeader.indent)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            display.prepare(source)
            for reply in highlights { display.prepare(reply) }
        }
        .background {
            if model.parent == nil {
                Button { open(row) } label: { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(ReplyTextStyle()).accessibilityLabel("查看\(row.author)的评论详情")
            }
        }
    }

    @ViewBuilder private func replies(_ rows: [Comment], threaded: [ThreadReply]) -> some View {
        Divider().id(DiscussionAnchor.comments)
        Text(model.parent == nil ? "评论" : "回复").font(.headline)
        if model.parent != nil {
            if !threaded.isEmpty {
                CommentColumn(thread: threaded, player: type == 1 ? player : nil, limit: replyLimit,
                              actions: { actions($0, original: false) }, open: open)
            }
        } else {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 12) {
                    comment(row)
                    Divider()
                }
            }
        }
        if let error = model.error {
            SocialPageFailure(message: error) { fetch(reset: model.page == 0) }
        } else if model.more && model.page > 0 && (model.parent != nil || rows.isEmpty) {
            Button(model.parent == nil ? "继续加载评论" : "继续加载回复") { fetch() }
                .disabled(model.busy).frame(maxWidth: .infinity)
        } else if rows.isEmpty && model.page > 0 && !model.busy {
            Text(model.parent == nil ? "暂无评论" : "暂无回复")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func discussion(_ rows: [Comment]) -> some View {
        if let parent = model.parent {
            // A thread has one measured, recycling column. Keep the selectable
            // original and all of its descendants on the same scroll surface.
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    original()
                    comment(parent, original: true)
                    if enabled { replies(rows, threaded: rows.threadedReplies()) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            .modifier(ThreadPaging(page: model.page, count: rows.count,
                ready: enabled && model.more && !model.busy && model.error == nil, load: { fetch() }))
        } else {
            GeometryReader { viewport in
                ScrollView {
                    if startAtComments {
                        // Measure the actual post, not an estimated lazy height.
                        // Reserve a viewport for the target even before page one.
                        VStack(alignment: .leading, spacing: 14) {
                            original()
                            LazyVStack(alignment: .leading, spacing: 14) {
                                replies(rows, threaded: [])
                            }.scrollTargetLayout()
                                .frame(minHeight: max(0, viewport.size.height - 16), alignment: .topLeading)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).id(DiscussionAnchor.top)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            original()
                            if enabled { replies(rows, threaded: []) }
                        }.scrollTargetLayout().frame(maxWidth: .infinity, alignment: .leading).padding(16).id(DiscussionAnchor.top)
                    }
                }
                .defaultScrollAnchor(startAtComments ? .bottom : nil, for: .initialOffset)
                .scrollPosition(position.projectedValue, anchor: .top)
                .automaticPaging(id: [type, oid, model.sort, library.account?.mid ?? 0],
                    more: enabled && model.page > 0 && model.more, busy: model.busy, error: model.error,
                    prepare: { model.prepareComments(oid, in: library, type: type) }
                ) { fetch() }
                .modifier(CommentSteps(entries: rows))
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            tools
            Divider()
            let rows = replyFilter.apply(model.displayedComments(parent: model.parent))
            discussion(rows)
            .pullToRefresh(id: [type, oid, model.parent?.id ?? 0, model.sort],
                           enabled: !model.busy && (enabled || refreshPost != nil)) {
                if let refreshPost { refreshPost() } else { fetch(reset: true) }
            }
        }
        .onAppear { if model.page == 0 && model.error == nil { fetch() } }
        .onChange(of: model.sort) { _, _ in fetch(reset: true) }
        .onChange(of: revision) { _, _ in fetch(reset: true) }
        .onReceive(library.commentVotes) { vote in
            if vote.type == type && vote.oid == oid { model.applyVote(vote) }
        }
        .onReceive(library.commentsChanged) { change in
            guard change.type == type && change.oid == oid else { return }
            if let parent = model.parent, change.root != parent.threadRoot { return }
            fetch(reset: true)
        }
        .onDisappear { model.cancelReading() }
        .confirmationDialog("从哔哩哔哩删除这条评论？", isPresented: $model.confirmDelete) {
            Button("确认删除", role: .destructive) {
                if let id = model.selected { delete(id) }
            }
        }
    }
}
