import SwiftUI
import UniformTypeIdentifiers

struct ReplyExtras {
    var mentions = [String: Int]()
    var files = [URL]()
    var sync = false

    private func contains(_ name: String, in text: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        return text.range(of: "@" + escaped + #"(?=\s|$|[，。、！：？,!?@])"#, options: .regularExpression) != nil
    }

    mutating func insert(_ person: SocialTarget, into text: inout String, at insertion: MentionInsertion) throws -> Int {
        guard let mid = Int(person.id), mid > 0, !person.name.isEmpty else { throw ClientError("提及用户信息无效") }
        let (before, after) = try insertion.split(text)
        if let current = mentions[person.name], current != mid,
           contains(person.name, in: before) || contains(person.name, in: after) {
            throw ClientError("评论只能为同一昵称指定一个 UID。请先移除同名提及")
        }
        let prefix = before + "@" + person.name
        text = prefix + after
        mentions[person.name] = mid
        return prefix.utf16.count + 1
    }

    func fields(message: String, api: BiliService, user: Int) async throws -> [String:String] {
        var result = [String:String]()
        let active = mentions.filter { name, uid in uid > 0 && contains(name, in: message) }
        if !active.isEmpty { result["at_name_to_mid"] = String(decoding: try JSONEncoder().encode(active), as: UTF8.self) }
        if sync { result["sync_to_dynamic"] = "1" }
        if !files.isEmpty {
            var pictures = [Object]()
            for file in files {
                try Task.checkCancellation()
                let photo = try await api.uploadSocialPhoto(file, business: "new_dyn", user: user)
                pictures.append(photo.picture)
            }
            result["pictures"] = String(decoding: try JSONSerialization.data(withJSONObject: pictures), as: UTF8.self)
        }
        return result
    }
}

extension Library {
    func checkPublicReply(_ row: ReplyArchive, uid: Int, delayed: Bool) {
        Task {
            do {
                if delayed { try await Task.sleep(for: .seconds(8)) }
                guard account?.mid == uid else { return }
                // A fresh ephemeral session has no sign-in cookies.
                let guest = BiliService()
                let data = try await guest.request("/x/v2/reply/reply", [
                    "type":String(row.type), "oid":String(row.oid), "root":String(row.root > 0 ? row.root : row.id),
                    "pn":"1", "ps":"20"
                ]).object("data")
                guard account?.mid == uid else { return }
                let found = data.object("root").int("rpid") == row.id || data.items("replies").contains { $0.int("rpid") == row.id }
                flash(found ? "未登录时可以读取这条评论" : "公开回读未找到此评论，可能仍在审核或不在首页")
            } catch {
                if account?.mid == uid { flash("暂时无法核对公开状态 · " + error.localizedDescription) }
            }
        }
    }
}

@MainActor final class ReplyAttachments: ObservableObject {
    @Published var values = ReplyExtras()
    @Published var showMentions = false
    private weak var editor: NSTextView?
    private var insertion: MentionInsertion?
    private var scratch: URL?

    func pick(_ text: String, at position: MentionInsertion? = nil) {
        guard let input = NSApp.keyWindow?.inputView(NSTextView.self, where: { $0.isEditable && !$0.isFieldEditor }),
              !input.hasMarkedText() else { return }
        editor = input
        let selected = Range(input.selectedRange(), in: text)
        insertion = position ?? MentionInsertion(text, selection: selected.map { TextSelection(range: $0) })
        showMentions = true
    }
    func choose(_ person: SocialTarget, in state: SheetState) throws {
        guard let editor, let insertion else { throw ClientError("评论编辑窗口已关闭") }
        let caret = try values.insert(person, into: &state.message, at: insertion)
        // TextEditor resets its selection when replacing the binding. Restore
        // the insertion point once the editor has committed the new string.
        DispatchQueue.main.async { [weak editor, text = state.message] in
            guard let editor, editor.string == text else { return }
            let position = NSRange(location: caret, length: 0)
            editor.setSelectedRange(position)
            editor.scrollRangeToVisible(position)
        }
    }

    func add(_ files: [URL]) throws {
        guard values.files.count + files.count <= 9 else { throw ClientError("一条评论最多选择 9 张图片") }
        for file in files where !values.files.contains(file) { values.files.append(file) }
    }
    func addPNG(_ data: Data) throws {
        if scratch == nil {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PiliPlus-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
            scratch = dir
        }
        guard let scratch else { return }
        let file = scratch.appendingPathComponent(UUID().uuidString + ".png")
        try data.write(to: file, options: .atomic)
        try add([file])
    }
    func paste() throws -> Bool {
        let board = NSPasteboard.general
        guard board.string(forType: .string) == nil else { return false }
        if let data = board.data(forType: .png) { try addPNG(data); return true }
        if let raw = board.data(forType: .tiff), let image = NSBitmapImageRep(data: raw),
           let data = image.representation(using: .png, properties: [:]) {
            try addPNG(data)
            return true
        }
        return false
    }
    deinit {
        if let scratch {
            do { try FileManager.default.removeItem(at: scratch) }
            catch { NSLog("无法清除评论临时图片 %@", error.localizedDescription) }
        }
    }
}

struct ReplyEditor: View {
    @ObservedObject var library: Library
    let space: Workspace
    @ObservedObject var state: SheetState
    let aid: Int
    let parent: Comment?
    let type: Int
    @FocusState private var focused: Bool
    @StateObject private var draft = ReplyAttachments()
    @AppStorage("checkReplyVisibility") private var verify = false

    private var canSend: Bool {
        !state.busy && (!state.clean.isEmpty || !draft.values.files.isEmpty) && state.clean.count <= 1000
    }
    private func paste() -> Bool {
        do { return try draft.paste() } catch { state.error = error.localizedDescription; return true }
    }
    private func submit() {
        guard canSend, let uid = library.account?.mid else { return }
        let root = parent?.threadRoot ?? 0
        let action = Interaction.comment(aid, root, parent?.id ?? 0, state.clean)
        let attachments = draft.values
        let check = verify
        state.run {
            let warning = try await state.api.submit(action, user: uid, replyType: type, extras: attachments) { [library] row in
                if check { Task { @MainActor in library.checkPublicReply(row, uid: uid, delayed: true) } }
            }
            guard uid == library.account?.mid else { return }
            library.presentation.close(space.id)
            library.commentsChanged.send(.init(type: type, oid: aid, root: root, delta: 1))
            if type == 1 { library.refreshComments(for: aid, delta: 1) }
            library.flash(warning ?? "评论已提交")
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let parent { CommentText(library: library, entry: parent).lineLimit(2).foregroundStyle(.secondary) }
            TextEditor(text: $state.message)
                .focused($focused).pointerHighlight().font(.body).frame(minHeight: 60).padding(7)
                .background(.background, in: .rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(.separator))
                .background { if focused { SocialInput(send: submit, pasteImage: paste) } }
                .onChange(of: state.message) { old, text in
                    guard focused, !draft.showMentions, let location = MentionInsertion.typed(from: old, to: text) else { return }
                    draft.pick(text, at: location)
                }
            if !draft.values.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(draft.values.files, id: \.self) { url in
                            if let image = NSImage(contentsOf: url) {
                                Image(nsImage: image).resizable().scaledToFill().frame(width: 72, height: 60)
                                    .clipShape(.rect(cornerRadius: 7)).overlay(alignment: .topTrailing) {
                                        Button("移除", systemImage: "xmark.circle.fill") {
                                            draft.values.files.removeAll { $0 == url }
                                        }.labelStyle(.iconOnly)
                                    }
                            } else {
                                Button("移除无效图片") { draft.values.files.removeAll { $0 == url } }
                            }
                        }
                    }
                }
            }
            HStack {
                SocialEmojiButton(text: $state.message, business: "reply")
                Button("提及", systemImage: "at") {
                    draft.pick(state.message)
                }.popover(isPresented: $draft.showMentions) {
                    SocialLookup(mentions: true, api: state.api) { target in
                        do { try draft.choose(target, in: state) } catch { state.error = error.localizedDescription }
                        draft.showMentions = false
                    }.frame(width: 370, height: 320)
                    .onDisappear { focused = true }
                }
                Button("图片", systemImage: "photo") {
                    do { try draft.add(pickSocialPhoto(multiple: true)) } catch { state.error = error.localizedDescription }
                }
                Button("粘贴", systemImage: "clipboard") { if !paste() { state.error = "剪贴板中没有图片" } }
                if let player = space.player, player.aid == aid, type == 1, let engine = player.engine {
                    Button("截帧", systemImage: "camera") {
                        state.run { try await draft.addPNG(FrameCapture().collect(engine: engine, animated: false)) }
                    }
                }
                Spacer()
                Text("\(state.message.count)/1000").foregroundStyle(.secondary).font(.caption)
            }
            HStack {
                if parent == nil { Toggle("同步发动态", isOn: $draft.values.sync) }
                Toggle("检查公开可见性", isOn: $verify)
                Spacer()
                Text("公开发布").foregroundStyle(.secondary).font(.caption)
                Button(parent == nil ? "发表评论" : "发送回复", action: submit).hoverButtons(.borderedProminent).disabled(!canSend)
            }
        }.padding().disabled(state.busy)
    }
}
