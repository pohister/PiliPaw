import SwiftUI
import UniformTypeIdentifiers

enum SpeedSteps {
    static let original = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 3.5, 4]
    static func parse(_ raw: String) -> [Double]? {
        let fields = raw.split { $0.isWhitespace || $0 == "," || $0 == "，" }
        let numbers = fields.compactMap { Double($0) }
        guard numbers.count == fields.count, !numbers.isEmpty, numbers.count <= 24,
              numbers.allSatisfy({ (0.5...4).contains($0) }) else { return nil }
        return Set(numbers).sorted()
    }
    static var custom: [Double]? { parse(UserDefaults.standard.string(forKey: "speedSteps") ?? "") }
    static func options(including value: Double) -> [Double] { Set((custom ?? original) + [value]).sorted() }
}

struct TimingActions: View {
    @ObservedObject var player: Playback
    @AppStorage("sleepMinutes") var minutes = 30
    var body: some View {
        if !player.video.live {
            Menu(player.loopEnd == nil ? "A–B 循环" : "A–B 循环中", systemImage: "repeat") {
                Button("标记 A" + (player.loopStart.map { " · " + clockText($0) } ?? "")) { player.markA() }
                Button("标记 B 并循环" + (player.loopEnd.map { " · " + clockText($0) } ?? "")) { player.markB() }
                    .disabled(player.loopStart == nil)
                Button("取消循环") { player.resetAB() }.disabled(player.loopStart == nil)
            }
        }
        Menu("定时暂停", systemImage: "timer") {
            if let deadline = player.pauseDeadline {
                Button("取消定时 · " + deadline.formatted(date: .omitted, time: .shortened)) { player.setPauseDeadline(nil) }
                Divider()
            }
            ForEach(Set([15, 30, 45, 60, 90, minutes]).sorted(), id: \.self) { value in
                Button("\(value) 分钟后") { player.setPauseDeadline(Date().addingTimeInterval(Double(value) * 60)) }
            }
        }
    }
}

struct SubtitlePicker: View {
    @ObservedObject var player: Playback
    let secondary: Bool

    var body: some View {
        let selection = Binding(
            get: { secondary ? player.secondaryID : player.subtitleID },
            set: { id in player.selectSubtitle(player.subtitles.first { $0.id == id }, secondary: secondary) }
        )
        Picker(secondary ? "第二字幕" : "字幕", selection: selection) {
            Text(secondary ? "关闭第二字幕" : "关闭").tag("")
            ForEach(player.subtitles) { track in
                if !secondary || track.id != player.subtitleID {
                    Text(track.title(in: player.subtitles)).tag(track.id)
                }
            }
        }.pickerStyle(.inline).labelsHidden()
    }
}

struct CaptionActions: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    var body: some View {
        Divider()
        Button("导入字幕…") { load(secondary: false) }
        if !player.subtitleID.isEmpty {
            Menu("第二字幕") {
                SubtitlePicker(player: player, secondary: true)
                Button("导入为第二字幕…") { load(secondary: true) }
            }
        }
        if !player.subtitles.isEmpty {
            Menu("导出字幕") {
                ForEach(player.subtitles) { track in
                    Menu(track.title(in: player.subtitles)) {
                        ForEach(CaptionFile.Format.allCases, id: \.rawValue) { format in
                            Button(format == .vtt ? "WebVTT" : format.rawValue.uppercased()) { save(track, format: format) }
                        }
                    }
                }
            }
        }
        Button("搜索字幕与章节…") {
            if player.local || player.theater || player.fullScreen { library.show(.transcript, player: player) }
            else { player.panel = .transcript }
        }
    }
    private func load(secondary: Bool) {
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = ["srt", "vtt", "json", "ass", "ssa"].compactMap { UTType(filenameExtension: $0) }
        dialog.message = "导入当前分集的 UTF-8 字幕。ASS 与 SSA 仅显示对话文本。"
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        player.importTrack(url, secondary: secondary)
    }
    private func save(_ track: Subtitle, format: CaptionFile.Format) {
        let dialog = NSSavePanel()
        let label = track.title(in: player.subtitles).suffix(36)
        let name = player.video.title.prefix(67 - label.count) + " · " + label
        dialog.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-") + "." + format.rawValue
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        Task {
            do {
                let rows = try await player.readTrack(track)
                try await Task.detached {
                    try CaptionFile.data(rows, format: format).write(to: url, options: .atomic)
                }.value
                library.flash("已导出 " + url.lastPathComponent)
            } catch { library.flash("字幕导出失败 · " + error.localizedDescription) }
        }
    }
}

struct TranscriptPanel: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    @StateObject private var state = SheetState()
    @AppStorage("captionDelay") private var delay = 0.0
    @AppStorage("secondaryDelay") private var secondDelay = 0.0
    @AppStorage("autoOutline") private var automatic = false

    private var selection: [Cue] {
        switch state.mode {
        case 2: return player.secondaryText.rows
        case 3: return player.chapters
        case 4: return player.outline?.points ?? []
        default: return player.captions
        }
    }
    private var offset: Double { state.mode == 1 ? delay : state.mode == 2 ? delay + secondDelay : 0 }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Picker("内容", selection: $state.mode) {
                    Text("字幕").tag(1)
                    if !player.secondaryID.isEmpty { Text("第二轨").tag(2) }
                    Text("章节").tag(3)
                    if !player.local && !player.video.season { Text("总结").tag(4) }
                }.labelsHidden().pickerStyle(.segmented)
                Menu {
                    ForEach(player.subtitles) { track in
                        Button(track.title(in: player.subtitles)) { player.selectSubtitle(track); state.mode = 1 }
                    }
                    CaptionActions(library: library, player: player)
                } label: { Image(systemName: "ellipsis.circle") }.fixedSize().help("字幕选项")
            }
            LocalSearchField("查找台词或章节", text: $state.keyword).textFieldStyle(.roundedBorder)
            if state.mode == 4, player.outline == nil {
                Button("读取站点 AI 总结") { player.fetchOutline() }.disabled(player.readingOutline || player.part == nil)
                if player.readingOutline { ProgressView().controlSize(.small) }
                if let message = player.outlineMessage { Text(message).foregroundStyle(.secondary) }
            }
            if state.mode < 3, let error = player.subtitleError { Text(error).foregroundStyle(.secondary) }
            let rows = selection
            let indices = rows.indices.filter { state.keyword.isEmpty || rows[$0].text.localizedCaseInsensitiveContains(state.keyword) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if state.mode == 4, let outline = player.outline {
                        Text(outline.summary).textSelection(.enabled)
                        Divider()
                    }
                    if indices.isEmpty && state.mode != 4 {
                        Text(!state.keyword.isEmpty ? "没有匹配的内容" : state.mode == 3 ? "本集没有章节" : "在右上角选择或导入字幕")
                            .foregroundStyle(.secondary).padding(.vertical, 12)
                    }
                    ForEach(indices, id: \.self) { i in
                        let cue = rows[i]
                        Button {
                            player.seek(cue.start + offset)
                            player.window?.makeKeyAndOrderFront(nil)
                        } label: {
                            HStack(alignment: .top, spacing: 9) {
                                Text(clockText(cue.start)).font(.caption.monospacedDigit()).foregroundStyle(Color.bili)
                                Text(cue.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }.padding(.vertical, 4).contentShape(Rectangle())
                        }.buttonStyle(.plain).contextMenu {
                            Button("复制文字") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(cue.text, forType: .string)
                            }
                        }
                    }
                }
            }.id([String(state.mode), state.keyword, player.subtitleID])
        }.padding(10).onChange(of: player.secondaryID) { _, id in
            if id.isEmpty && state.mode == 2 { state.mode = 1 }
        }.onChange(of: player.part?.id, initial: true) { _, cid in
            if automatic && cid != nil && !UserDefaults.standard.bool(forKey: "incognito") && player.outline == nil {
                player.fetchOutline()
            }
        }
    }
}
