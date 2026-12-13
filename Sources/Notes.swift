import SwiftUI
import UniformTypeIdentifiers

struct LocalNote: Codable, Identifiable {
    var id = UUID()
    let video: Video
    let text: String
    let position: Double
    var timedLink: URL?
    var hasImage: Bool?

    static func decode(_ bytes: Data) throws -> [LocalNote] {
        let rows = try JSONDecoder().decode([LocalNote].self, from: bytes)
        guard Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ $0.position.isFinite && $0.position >= 0 && $0.position < 31 * 86400 }) else {
            throw ClientError("笔记编号重复或时间无效")
        }
        return rows
    }
    static func load(key: String = "notes", defaults: UserDefaults = .standard) throws -> [LocalNote] {
        guard let object = defaults.object(forKey: key) else { return [] }
        guard let data = object as? Data else { throw ClientError("笔记存档格式无效") }
        return try decode(data)
    }
    static func update(key: String, defaults: UserDefaults = .standard, _ edit: (inout [LocalNote]) -> Void) throws {
        var rows = try load(key: key, defaults: defaults)
        edit(&rows)
        defaults.set(try JSONEncoder().encode(rows), forKey: key)
    }
    @MainActor init(_ player: Playback, text: String, image: Bool = false) {
        let target = SharedPlayback(player)
        var item = target.video
        item.cid = player.part?.id ?? target.video.cid
        item.resume = player.clock.time
        item.partIndex = target.page
        video = item
        self.text = text
        position = item.resume
        timedLink = target.link(timed: true)
        hasImage = image
    }
    func imageFile(_ key: String) -> URL {
        URL.applicationSupportDirectory.appending(path: "PiliPlus Native/NoteImages/" + key + "/" + id.uuidString + ".png")
    }
    func markdown() -> String {
        let stamp = clockText(position)
        var url = timedLink
        if url == nil {
            url = video.link
            if let p = video.partIndex { url?.append(queryItems: [.init(name: "p", value: String(p))]) }
            url?.append(queryItems: [.init(name: "t", value: String(Int(position)))])
        }
        let link = url.flatMap { $0.scheme == "https" ? $0.absoluteString : nil }
        let time = link.map { "[\(stamp)](<\($0)>)" } ?? stamp
        return "## " + time + " · " + video.title + "\n\n" + text + "\n\n"
    }
    static func exportMarkdown(_ rows: [Self], to file: URL, key: String) throws {
        var text = "# PiliPlus · 时间笔记\n\n"
        let folder = file.deletingLastPathComponent().appendingPathComponent("Images-" + UUID().uuidString.prefix(8))
        if rows.contains(where: { $0.hasImage == true }) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        for row in rows {
            text += row.markdown()
            if row.hasImage == true {
                let name = row.id.uuidString + ".png"
                try FileManager.default.copyItem(at: row.imageFile(key), to: folder.appendingPathComponent(name))
                text += "![视频截图](\(folder.lastPathComponent)/\(name))\n\n"
            }
        }
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
}

extension Library {
    func saveComment(_ player: Playback, _ text: String) {
        do {
            let note = LocalNote(player, text: text)
            try LocalNote.update(key: localKey("notes")) { $0.insert(note, at: 0) }
            flash("已保存评论")
        } catch { flash("笔记未写入，请在笔记窗口检查原件 · " + error.localizedDescription) }
    }
}

struct NotesView: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    @StateObject var state = SheetState()
    @AppStorage("noteScreenshots") private var capture = false
    @AppStorage var data: Data?
    let key: String
    init(library: Library, player: Playback) {
        self.library = library
        self.player = player
        key = library.localKey("notes")
        _data = AppStorage(key)
    }
    private var result: Result<[LocalNote], Error> {
        Result { try data.map { try LocalNote.decode($0) } ?? LocalNote.load(key: key) }
    }
    var body: some View {
        VStack {
            if let message = state.error { Text(message).foregroundStyle(.red).textSelection(.enabled) }
            switch result {
            case .failure(let error):
                ContentUnavailableView {
                    Label("笔记无法读取", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("已暂停写入，保留原始存档。恢复前会先保存原件。\n" + error.localizedDescription)
                } actions: {
                    Button("导出原件…") { _ = exportRaw() }
                    Button("从 JSON 恢复…") { restore() }
                }
            case .success(let notes):
                if player.window != nil && !player.video.live && (!player.local || player.offline != nil) {
                    HStack {
                        TextField("记录当前播放位置和想法", text: $state.message, axis: .vertical).pointerHighlight().lineLimit(1...3)
                        Toggle("附截图", isOn: $capture)
                        Button("保存笔记") { save() }.disabled((state.clean.isEmpty && !capture) || state.busy)
                    }
                }
                HStack {
                    TextField("搜索笔记", text: $state.keyword).localSearchTarget().pointerHighlight()
                    Menu("导出") {
                        Button("Markdown 与截图…") { export(filtered(notes)) }
                        Button("全部笔记 JSON…") { _ = exportRaw() }
                    }.fixedSize().disabled(notes.isEmpty)
                }
                List(filtered(notes)) { note in
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Button(clockText(note.position) + " · " + note.video.title) {
                                if player.video.id == note.video.id && (player.part?.id ?? player.video.cid) == note.video.cid && player.window != nil {
                                    player.seek(note.position)
                                    player.window?.makeKeyAndOrderFront(nil)
                                } else { library.openNote(note) }
                            }.hoverButtons(.borderless)
                            Text(note.text).textSelection(.enabled)
                        }
                        Spacer()
                        if note.hasImage == true {
                            Button("查看截图", systemImage: "photo") { NSWorkspace.shared.open(note.imageFile(key)) }.labelStyle(.iconOnly)
                        }
                        Button("删除", systemImage: "trash", role: .destructive) {
                            do {
                                try LocalNote.update(key: key) { rows in rows.removeAll { $0.id == note.id } }
                                if note.hasImage == true { try FileManager.default.trashItem(at: note.imageFile(key), resultingItemURL: nil) }
                            } catch { state.error = error.localizedDescription }
                        }.labelStyle(.iconOnly)
                    }.padding(.vertical, 4)
                }
            }
        }.padding()
    }
    private func filtered(_ rows: [LocalNote]) -> [LocalNote] {
        rows.filter { state.keyword.isEmpty || ($0.video.title + $0.text).localizedCaseInsensitiveContains(state.keyword) }
    }
    private func save() {
        let note = LocalNote(player, text: state.clean, image: capture)
        let engine = player.engine
        state.run {
            _ = try LocalNote.load(key: key)
            if note.hasImage == true {
                guard let engine else { throw ClientError("画面尚未就绪") }
                let bytes = try await FrameCapture().collect(engine: engine, animated: false)
                let url = note.imageFile(key)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: url, options: .atomic)
            }
            try LocalNote.update(key: key) { $0.insert(note, at: 0) }
            state.message = ""
        }
    }
    private func export(_ rows: [LocalNote]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "时间笔记.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.run { try await Task.detached { [key] in try LocalNote.exportMarkdown(rows, to: url, key: key) }.value }
    }
    private func exportRaw() -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "PiliPlus-笔记原件.json"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            if let bytes = UserDefaults.standard.data(forKey: key) { try bytes.write(to: url, options: .atomic) }
            else if let raw = UserDefaults.standard.object(forKey: key) {
                let bytes = try PropertyListSerialization.data(fromPropertyList: raw, format: .binary, options: 0)
                try bytes.write(to: url, options: .atomic)
            } else { throw ClientError("未找到笔记原件") }
            return true
        } catch { state.error = error.localizedDescription; return false }
    }
    private func restore() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            guard bytes.count <= PersonalArchive.maxSize else { throw ClientError("笔记文件大于 256 MB") }
            let rows = try LocalNote.decode(bytes)
            guard rows.allSatisfy({ PersonalArchive.valid($0.video) && ($0.timedLink == nil || $0.timedLink?.scheme == "https") })
            else { throw ClientError("笔记含有无效媒体或链接，未替换原件") }
            guard exportRaw() else { return }
            data = bytes
            state.error = nil
        } catch { state.error = error.localizedDescription }
    }
}
