import SwiftUI
import UniformTypeIdentifiers

enum PersonalSection: String, Identifiable, CaseIterable {
    case bookmarks = "书签与智能分组", notes = "时间笔记与截图", history = "本机历史", searches = "搜索记录"
    var id: Self { self }
}

struct PersonalArchive: Codable {
    var version = 1
    var scope: String
    var bookmarks: [Video]?
    var folders: [SmartFolder]?
    var notes: [LocalNote]?
    var images: [String: Data]?
    var history: [Video]?
    var searches: [String]?
    static let maxSize = 256 * 1_024 * 1_024

    static func valid(_ video: Video) -> Bool {
        video.id.range(of: #"^(BV[a-zA-Z0-9]{10}|(av|ss|ep|cv|au:|live:|course:)[0-9]+)$"#, options: .regularExpression) != nil &&
            (video.cover.isEmpty || URL(string: https(video.cover))?.scheme == "https") &&
            video.resume.isFinite && (0...3_000_000).contains(video.resume) && video.cid >= 0 &&
            (0...3_000_000).contains(video.duration) && (0...1_000_000).contains(video.partIndex ?? 0)
    }
    func validate(for suffix: String) throws {
        guard version == 1, scope == suffix else { throw ClientError("备份版本或资料库不匹配，请切换到导出时的账号或共享资料库") }
        guard (bookmarks ?? []).allSatisfy(Self.valid), (history ?? []).allSatisfy(Self.valid),
              (notes ?? []).allSatisfy({ Self.valid($0.video) && $0.position >= 0 && $0.position < 31 * 86400 }),
              Set((notes ?? []).map(\.id)).count == notes?.count ?? 0
        else { throw ClientError("包含无效媒体或笔记，未合并") }
        try SmartFolder.validate(folders ?? [])
        for note in notes ?? [] where note.hasImage == true {
            guard let png = images?[note.id.uuidString], png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
                throw ClientError("笔记截图缺失或损坏")
            }
        }
    }

    func write(to file: URL) throws {
        var copy = self
        for row in notes ?? [] where row.hasImage == true {
            if copy.images == nil { copy.images = [:] }
            copy.images?[row.id.uuidString] = try Data(contentsOf: row.imageFile("notes" + scope), options: .mappedIfSafe)
        }
        try copy.validate(for: scope)
        let bytes = try JSONEncoder().encode(copy)
        guard bytes.count <= Self.maxSize else { throw ClientError("备份超过 256 MiB，请改用笔记窗口导出 Markdown 与截图") }
        try bytes.write(to: file, options: .atomic)
    }

    static func read(_ url: URL, scope: String) throws -> Self {
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard bytes.count <= maxSize else { throw ClientError("备份大于 256 MiB") }
        let backup = try JSONDecoder().decode(Self.self, from: bytes)
        try backup.validate(for: scope)
        return backup
    }
    // Prepare every value before committing any preferences. Local entries always win conflicts.
    func merge(_ selected: Set<PersonalSection>, into current: Self, defaults: UserDefaults = .standard) throws -> Int {
        try validate(for: current.scope)
        var writes = [String: Any]()
        var count = 0
        let encoder = JSONEncoder()
        func combined<T, K: Hashable>(_ local: [T], _ incoming: [T], _ id: KeyPath<T, K>, limit: Int = .max) -> [T] {
            var seen = Set(local.map { $0[keyPath: id] })
            let more = incoming.filter { seen.insert($0[keyPath: id]).inserted }.prefix(max(0, limit - local.count))
            count += more.count
            return local + more
        }
        if selected.contains(.bookmarks), let bookmarks {
            writes["bookmarks"] = try encoder.encode(combined(current.bookmarks ?? [], bookmarks, \.id))
            let local = current.folders ?? []
            let names = Set(local.map { $0.name.lowercased() })
            let additions = (folders ?? []).filter { !names.contains($0.name.lowercased()) }
            writes["smartFolders"] = try encoder.encode(combined(local, additions, \.id))
        }
        if selected.contains(.history), let history {
            writes["history"] = try encoder.encode(combined(current.history ?? [], history, \.id, limit: 300))
        }
        if selected.contains(.searches), let searches {
            writes["searches"] = combined(current.searches ?? [], searches, \.self, limit: 30)
        }
        if selected.contains(.notes), let notes {
            let local = current.notes ?? []
            let result = combined(local, notes, \.id)
            writes["notes"] = try encoder.encode(result)
            for row in result.dropFirst(local.count) where row.hasImage == true {
                guard let png = images?[row.id.uuidString] else { throw ClientError("缺少笔记图片") }
                let url = row.imageFile("notes" + scope)
                if FileManager.default.fileExists(atPath: url.path) {
                    guard try Data(contentsOf: url) == png else { throw ClientError("本机有同名的不同截图，未合并") }
                    continue
                }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try png.write(to: url, options: .withoutOverwriting)
            }
        }
        guard !writes.isEmpty else { throw ClientError("文件未包含勾选的项目") }
        for (key, value) in writes { defaults.set(value, forKey: key + scope) }
        if writes["history"] != nil { defaults.removeObject(forKey: "history.latest" + scope) }
        return count
    }
}

struct PersonalBackup: View {
    @ObservedObject var library: Library
    @ObservedObject var state: SheetState
    private var selection = State(initialValue: Set([PersonalSection.bookmarks, .notes]))
    var body: some View {
        Section("个人数据 · 仅本机文件") {
            Text(library.localSuffix.isEmpty ? "当前为所有账号共用的资料库。" : "独立资料库 · " + String(library.localSuffix.dropFirst())).id("personal")
                .foregroundStyle(.secondary)
            ForEach(PersonalSection.allCases) { kind in
                Toggle(kind.rawValue, isOn: Binding(get: { selection.wrappedValue.contains(kind) }, set: { included in
                    if included { selection.wrappedValue.insert(kind) } else { selection.wrappedValue.remove(kind) }
                }))
            }
            HStack {
                Button("导出所选…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "PiliPlus-个人数据.json"
                    panel.allowedContentTypes = [.json]
                    guard panel.runModal() == .OK, let file = panel.url else { return }
                    let chosen = selection.wrappedValue
                    state.run {
                        let archive = try library.personalData(chosen)
                        try await Task.detached(priority: .utility) { try archive.write(to: file) }.value
                        state.feedback = "个人数据已导出到 " + file.lastPathComponent
                    }
                }
                Button("从文件合并所选…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    guard panel.runModal() == .OK, let file = panel.url else { return }
                    let chosen = selection.wrappedValue
                    let scope = library.localSuffix
                    state.run {
                        let archive = try await Task.detached(priority: .utility) { try PersonalArchive.read(file, scope: scope) }.value
                        let count = try library.importPersonal(archive, chosen)
                        state.feedback = "已合并 \(count) 条新记录。重复和超过容量的条目已跳过。"
                    }
                }
            }.disabled(selection.wrappedValue.isEmpty || library.switching)
            Text("文件为明文，请妥善保管。只合并勾选的项目，重复时保留本机版本。历史最多 300 条，搜索最多 30 条。下载视频请在离线页单独导出。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
