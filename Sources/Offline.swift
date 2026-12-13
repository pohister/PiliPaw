import SwiftUI

struct CachedItem: Codable, Identifiable {
    let video: Video
    let part: String
    let quality: String
    let separateAudio: Bool
    let created: Date

    static let root = URL.applicationSupportDirectory.appending(
        path: "PiliPlus Native/Downloads", directoryHint: .isDirectory)
    var id: String { video.id + "-" + String(video.cid) }
    var directory: URL { Self.root.appendingPathComponent(id, isDirectory: true) }
    var videoFile: URL { directory.appendingPathComponent("video.mp4") }
    var audioFile: URL? { separateAudio ? directory.appendingPathComponent("audio.m4a") : nil }
    var episode: Int? = nil
    var qualityID: Int? = nil
    var language: String? = nil
    var hevc: Bool? = nil
}

@MainActor final class OfflineCache: ObservableObject {
    @Published var items = [CachedItem]()
    @Published var waiting = [CachedItem]()
    @Published var paused = [CachedItem]()
    @Published var progress = ""
    @Published var error: String?
    @Published var transferStatus: String?
    @Published var transferring = false
    private var attachmentTask: Task<Void, Never>?
    private var batch: Task<Void, Never>?
    private var immediate = [String: Source]()

    @Published private(set) var indexing = false
    init() { refreshIndex() }

    func refreshIndex() {
        guard !indexing, !transferring, waiting.isEmpty, attachmentTask == nil else { return }
        indexing = true
        Task {
            let result = await Task.detached(priority: .utility) { Self.indexCache() }.value
            defer { indexing = false }
            guard !transferring, waiting.isEmpty, attachmentTask == nil else { return }
            items = result.items
            paused = result.paused
            error = result.error
        }
    }
    private nonisolated static func indexCache() -> (items: [CachedItem], paused: [CachedItem], error: String?) {
        var items = [CachedItem]()
        var paused = [CachedItem]()
        var message: String?
        do {
            let files = FileManager.default
            try files.createDirectory(at: CachedItem.root, withIntermediateDirectories: true)
            for dir in try files.contentsOfDirectory(at: CachedItem.root, includingPropertiesForKeys: nil) {
                do {
                    if dir.lastPathComponent.hasPrefix(".partial-BV") {
                        paused.append(try OfflineTransfer.read(dir, partial: true))
                    } else if dir.lastPathComponent.hasPrefix("BV") {
                        items.append(try OfflineTransfer.read(dir))
                    }
                } catch { message = "无法读取本地缓存 " + dir.lastPathComponent + " · " + error.localizedDescription }
            }
            items.sort { $0.created > $1.created }
            paused.sort { $0.created < $1.created }
        } catch { message = error.localizedDescription }
        return (items, paused, message)
    }

    func contains(_ id: String) -> Bool {
        items.contains { $0.id == id } || paused.contains { $0.id == id } || waiting.contains { $0.id == id }
    }
    func enqueue(_ video: Video, parts: [Part], quality: Source) {
        add(video, parts: parts, quality: quality, immediateSource: nil)
    }
    func download(_ video: Video, part: Part, source: Source) {
        add(video, parts: [part], quality: source, immediateSource: source)
    }
    private func add(_ video: Video, parts: [Part], quality: Source, immediateSource: Source?) {
        guard !transferring else { return }
        error = nil
        for part in parts {
            var media = video
            if video.season {
                guard let bvid = part.bvid, part.episode != nil else {
                    error = "没有可用于缓存的分集信息"
                    continue
                }
                media.id = bvid
                media.aid = part.aid
            }
            media.cid = part.id
            media.duration = part.duration
            media.resume = 0
            let item = CachedItem(
                video: media, part: part.name, quality: quality.label, separateAudio: quality.audio != nil,
                created: Date(), episode: part.episode, qualityID: quality.id, language: quality.language,
                hevc: quality.codec.lowercased().hasPrefix("hev") || quality.codec.lowercased().hasPrefix("hvc"))
            guard !contains(item.id) else { continue }
            do {
                try OfflineDownload.prepare(item)
                waiting.append(item)
                if waiting.count == 1 && item.episode == nil { immediate[item.id] = immediateSource }
            } catch { self.error = part.name + " · " + error.localizedDescription }
        }
        start()
    }

    func resume(_ entries: [CachedItem]) {
        guard !transferring else { return }
        error = nil
        let selected = Set(entries.map(\.id))
        waiting += paused.filter { selected.contains($0.id) }
        paused.removeAll { selected.contains($0.id) }
        start()
    }
    func stopBatch() {
        batch?.cancel()
        attachmentTask?.cancel()
    }

    private func start() {
        guard batch == nil, !waiting.isEmpty else { return }
        batch = Task {
            defer {
                paused += waiting
                waiting = []
                immediate.removeAll()
                progress = ""
                batch = nil
            }
            while let item = waiting.first, !Task.isCancelled {
                progress = "正在获取播放地址"
                do {
                    let source: Source
                    if let selected = immediate.removeValue(forKey: item.id) {
                        source = selected
                    } else {
                        let options = try await BiliService.shared.offlineSources(item)
                        guard let exact = options.first(where: { $0.id == item.qualityID }) else {
                            throw ClientError("此分集没有指定的 " + item.quality + " 画质")
                        }
                        source = exact
                    }
                    try Task.checkCancellation()
                    try await OfflineDownload.save(item, source: source) { [weak self] text in
                        await self?.setProgress(text)
                    }
                    items.insert(item, at: 0)
                    let d = UserDefaults.standard
                    let comments = d.object(forKey: "cacheDanmaku") as? Bool ?? true
                    let subs = d.object(forKey: "cacheSubtitles") as? Bool ?? true
                    if comments || subs {
                        progress = "正在保存离线附件"
                        do { _ = try await OfflineText.update(item, comments: comments, subtitles: subs) } catch {
                            if !Task.isCancelled { self.error = "音画已缓存，附件未全部保存 · " + error.localizedDescription }
                        }
                    }
                } catch {
                    if Task.isCancelled { break }
                    self.error = item.part + " · " + error.localizedDescription
                    paused.append(item)
                }
                waiting.removeFirst()
            }
        }
    }
    private func setProgress(_ text: String) { progress = text }

    func refreshText(_ item: CachedItem) {
        guard !transferring, waiting.isEmpty else { return }
        transferring = true
        transferStatus = "正在更新弹幕和字幕"
        error = nil
        attachmentTask = Task {
            defer {
                transferring = false
                attachmentTask = nil
            }
            do { transferStatus = try await OfflineText.update(item, comments: true, subtitles: true) } catch {
                transferStatus = nil
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
    func remove(_ item: CachedItem, partial: Bool = false) {
        do {
            try FileManager.default.trashItem(at: partial ? item.stage : item.directory, resultingItemURL: nil)
            if partial { paused.removeAll { $0.id == item.id } } else { items.removeAll { $0.id == item.id } }
        } catch { self.error = error.localizedDescription }
    }

    func transfer(export entries: [CachedItem]? = nil, merge: Bool = false) {
        guard !transferring else { return }
        let dialog = NSOpenPanel()
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.canCreateDirectories = entries != nil
        dialog.message =
            entries == nil
            ? "选择原生缓存文件夹、原版 download 文件夹或单个分集。已有项目只补入缺失的附件包。" : "选择导出位置。每集保留原始视频、独立音轨（如有）、弹幕、字幕和缓存信息，可在另一台 Mac 上导入。"
        if merge { dialog.message = "选择存放 MP4 文件的目录。系统会按原画质封装视频与音频，跳过同名文件。" }
        guard dialog.runModal() == .OK, let folder = dialog.url else { return }
        transferring = true
        error = nil
        transferStatus = nil
        Task {
            defer { transferring = false }
            do {
                let result = try await Task.detached(priority: .utility) {
                    if let entries, merge { return await OfflineTransfer.movies(entries, to: folder) }
                    if let entries { return try OfflineTransfer.export(entries, to: folder) }
                    return try OfflineTransfer.restore(folder, to: CachedItem.root)
                }.value
                if entries == nil {
                    items += result.items
                    items.sort { $0.created > $1.created }
                }
                transferStatus = result.message
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct CacheButton: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    @ObservedObject var cache: OfflineCache
    @AppStorage("cacheDanmaku") var comments = true
    @AppStorage("cacheSubtitles") var subs = true
    @ViewBuilder var body: some View {
        if !cache.indexing, let part = player.part, let stream = player.source, !player.local {
            let id = (player.video.season ? (part.bvid ?? "") : player.video.id) + "-" + String(part.id)
            Menu {
                if player.video.season { Text("仅支持站点明确允许下载的无保护分集") }
                if let item = cache.paused.first(where: { $0.id == id }) {
                    Button("继续缓存 · " + item.quality) { cache.resume([item]) }
                } else if !cache.contains(id) {
                    Button("缓存当前分集 · " + stream.label) { cache.download(player.video, part: part, source: stream) }
                } else if cache.waiting.contains(where: { $0.id == id }) {
                    Button("暂停下载队列") { cache.stopBatch() }
                } else {
                    Text("当前分集已缓存")
                }
                if let parts = player.detail?.parts, parts.count > 1 {
                    Button("选择多个分集…") { library.show(.downloads(player.video, parts, stream)) }
                }
                Divider()
                Toggle("同时缓存弹幕", isOn: $comments)
                Toggle("同时缓存字幕和章节", isOn: $subs)
                if let error = cache.error { Text(error) }
            } label: {
                Label("离线缓存", systemImage: "arrow.down.circle")
            }.disabled(cache.transferring)
        }
    }
}

struct OfflineView: View {
    @ObservedObject var cache: OfflineCache
    @ObservedObject var library: Library
    private func exportMenu(_ rows: [CachedItem], title: String) -> some View {
        Menu {
            Button("原始音画与缓存信息…") { cache.transfer(export: rows) }
            Button("合并导出 MP4…") { cache.transfer(export: rows, merge: true) }
        } label: {
            Label(title, systemImage: "square.and.arrow.up")
        }
        .fixedSize().disabled(cache.transferring || rows.isEmpty)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("导入缓存…", systemImage: "square.and.arrow.down") { cache.transfer() }
                exportMenu(cache.items, title: "导出全部")
                if cache.transferring { ProgressView().controlSize(.small) }
                Spacer()
                if !cache.paused.isEmpty {
                    Button("继续全部") { cache.resume(cache.paused) }
                }
            }.disabled(cache.transferring || cache.indexing)
            if let status = cache.transferStatus { Text(status).textSelection(.enabled) }
            if let error = cache.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if cache.indexing && cache.items.isEmpty && cache.paused.isEmpty {
                ProgressView("正在读取离线缓存…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if cache.items.isEmpty && cache.waiting.isEmpty && cache.paused.isEmpty {
                ContentUnavailableView(
                    "暂无离线视频", systemImage: "arrow.down.circle",
                    description: Text("可从工具栏缓存普通视频和获准下载的番剧分集。也可导入原生版缓存或原版 download 文件夹中的完整音视频。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if let item = cache.waiting.first {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("\(item.video.title) · \(item.part) · \(item.quality)").lineLimit(1)
                            Spacer()
                            Text(cache.progress)
                            Text("剩余 \(cache.waiting.count) 集").foregroundStyle(.secondary)
                            Button("暂停队列") { cache.stopBatch() }
                        }
                    }
                    ForEach(cache.paused) { item in
                        HStack {
                            Image(systemName: "pause.circle").foregroundStyle(.secondary)
                            Text("\(item.video.title) · \(item.part) · \(item.quality)").lineLimit(1)
                            Spacer()
                            Button("继续") { cache.resume([item]) }
                            Button("移到废纸篓", systemImage: "trash") { cache.remove(item, partial: true) }.labelStyle(
                                .iconOnly)
                        }.disabled(cache.transferring)
                    }
                    ForEach(cache.items) { item in
                        HStack(spacing: 14) {
                            Button {
                                library.openOffline(item)
                            } label: {
                                HStack(spacing: 14) {
                                    Cover(url: item.video.cover, width: 320).frame(width: 144, height: 81).clipShape(
                                        .rect(cornerRadius: 9)).pointerHighlight()
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(item.video.title).font(.headline).lineLimit(2)
                                        Text(item.part + " · " + item.quality).lineLimit(1).foregroundStyle(
                                            .secondary)
                                    }
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button("更新弹幕与字幕", systemImage: "text.bubble") { cache.refreshText(item) }
                                .hoverButtons(.borderless).disabled(cache.transferring || !cache.waiting.isEmpty)
                            exportMenu([item], title: "导出").labelStyle(.iconOnly).hoverMenus(.borderlessButton)
                            Button("移到废纸篓", systemImage: "trash") { cache.remove(item) }
                                .labelStyle(.iconOnly).hoverButtons(.borderless).disabled(cache.transferring)
                        }.padding(.vertical, 7)
                    }
                }
            }
        }.padding()
    }
}

struct DownloadPicker: View {
    @Environment(\.closePanel) private var closePanel
    @ObservedObject var library: Library
    @ObservedObject var cache: OfflineCache
    let video: Video
    let parts: [Part]
    let quality: Source
    @StateObject var state = SheetState()
    var available: [Part] {
        parts.filter { !cache.contains((video.season ? ($0.bvid ?? "") : video.id) + "-" + String($0.id)) }
    }
    var body: some View {
        VStack(alignment: .leading) {
            Text(video.title).font(.headline).lineLimit(1)
            Text("按 \(quality.label) 依次下载，不可用的分集会显示错误。暂停或退出后，可在离线缓存中继续。").font(.callout).foregroundStyle(.secondary)
            if let message = state.error { Text(message).foregroundStyle(.red) }
            let rows = available
            if rows.isEmpty {
                ContentUnavailableView("已全部加入缓存", systemImage: "checkmark.circle")
            } else {
                List(rows) { part in
                    Toggle(
                        part.name,
                        isOn: Binding(
                            get: { state.checked.contains(part.id) },
                            set: { value in
                                if value { state.checked.insert(part.id) } else { state.checked.remove(part.id) }
                            }))
                }
                HStack {
                    Button("全选") { state.checked = Set(rows.map(\.id)) }
                    Button("清空选择") { state.checked.removeAll() }
                    Spacer()
                    let chosen = rows.filter { state.checked.contains($0.id) }
                    Button("缓存 \(chosen.count) 集") {
                        cache.enqueue(video, parts: chosen, quality: quality)
                        if let message = cache.error {
                            state.error = message
                            return
                        }
                        closePanel()
                        library.flash("已加入离线缓存队列")
                    }.hoverButtons(.borderedProminent).disabled(chosen.isEmpty || cache.transferring)
                }
            }
        }.padding()
    }
}
