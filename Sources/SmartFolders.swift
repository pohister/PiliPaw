import SwiftUI

struct SmartFolder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var creator = ""
    var keyword = ""
    var shortest = 0
    var longest = 0

    func matches(_ video: Video) -> Bool {
        (creator.isEmpty || video.author.localizedCaseInsensitiveContains(creator) || video.mid.map(String.init) == creator)
            && (keyword.isEmpty || video.title.localizedCaseInsensitiveContains(keyword))
            && video.duration >= shortest * 60 && (longest == 0 || video.duration <= longest * 60)
    }

    static func validate(_ rows: [Self]) throws {
        guard Set(rows.map(\.id)).count == rows.count,
              Set(rows.map { $0.name.lowercased() }).count == rows.count,
              rows.allSatisfy({ row in
                  !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  (0...1440).contains(row.shortest) && (0...1440).contains(row.longest) &&
                  (row.longest == 0 || row.shortest <= row.longest)
              }) else { throw ClientError("请检查分组名称是否为空、重名或时长范围有误") }
    }
}

struct SmartFolderPicker: View {
    @ObservedObject var library: Library
    @Environment(\.openSettings) var openSettings
    var body: some View {
        Menu(library.smartFolders.first { $0.id == library.smartID }?.name ?? "全部书签") {
            Picker("智能分组", selection: Binding(
                get: { library.smartID }, set: { library.smartID = $0; library.reload() }
            )) {
                Text("全部书签").tag(UUID?.none)
                ForEach(library.smartFolders) { row in Text(row.name).tag(Optional(row.id)) }
            }
            Divider()
            Button("编辑智能分组…") { library.settingsPage = .bookmarks; openSettings() }
        }.frame(maxWidth: 158)
    }
}

struct SmartFolderSettings: View {
    @ObservedObject var library: Library
    @StateObject private var editor = Editor()
    @MainActor private final class Editor: ObservableObject {
        @Published var draft = SmartFolder()
        @Published var error: String?
        func save(_ rows: [SmartFolder], library: Library) {
            do {
                try library.updateFolders(rows)
                draft = SmartFolder()
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }
    var body: some View {
        Section("智能书签") {
            Text("在书签页按规则自动分组。一条书签可以出现在多个组里，删除分组会保留书签。")
                .font(.callout).foregroundStyle(.secondary)
            if let error = library.folderError { Text(error).foregroundStyle(.red) }
            ForEach(library.smartFolders) { row in
                HStack {
                    Text(row.name).lineLimit(1)
                    Text("\(library.bookmarks.filter(row.matches).count) 条").foregroundStyle(.secondary)
                    Spacer()
                    Button("编辑") { editor.draft = row; editor.error = nil }
                    Button("删除", role: .destructive) {
                        editor.save(library.smartFolders.filter { $0.id != row.id }, library: library)
                    }
                }
            }
        }
        Section(library.smartFolders.contains { $0.id == editor.draft.id } ? "编辑分组" : "新建分组") {
            TextField("分组名称", text: $editor.draft.name, prompt: Text("例如 课程长视频")).id("folders")
            TextField("UP 主", text: $editor.draft.creator, prompt: Text("昵称包含的文字或完整 UID"))
            TextField("标题包含", text: $editor.draft.keyword, prompt: Text("可留空"))
            Stepper("最短 \(editor.draft.shortest) 分钟", value: $editor.draft.shortest, in: 0...1440)
            Stepper(editor.draft.longest == 0 ? "最长不限" : "最长 \(editor.draft.longest) 分钟",
                    value: $editor.draft.longest, in: 0...1440)
            HStack {
                Text("\(library.bookmarks.filter(editor.draft.matches).count) 条符合所有条件").foregroundStyle(.secondary)
                Spacer()
                Button("清空") { editor.draft = SmartFolder(); editor.error = nil }
                Button("保存分组") {
                    var rows = library.smartFolders
                    if let i = rows.firstIndex(where: { $0.id == editor.draft.id }) { rows[i] = editor.draft }
                    else { rows.append(editor.draft) }
                    editor.save(rows, library: library)
                }.disabled(editor.draft.name.isEmpty || library.folderError != nil)
            }
            if let error = editor.error { Text(error).foregroundStyle(.red) }
        }
    }
}
