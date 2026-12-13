import SwiftUI
import UniformTypeIdentifiers

struct MediaMenu: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    let playing: Bool
    @AppStorage("showEnergy") var showEnergy = false
    @AppStorage("seekPreview") var seekPreview = true
    var body: some View {
        if !player.local, let part = player.part {
            Toggle("进度条预览", isOn: $seekPreview)
            Toggle("高能进度条", isOn: $showEnergy)
            if let message = player.progress.issue { Text(message) }
            if let source = player.source, source.routes.count > 1 {
                Menu("播放线路") {
                    ForEach(source.routes.indices, id: \.self) { i in
                        let title = i == 0 ? "主线路" : "备用线路 \(i)"
                        Button {
                            if source.routes[i] != source.video {
                                player.switchQuality(source.usingRoute(source.routes[i]))
                            }
                        } label: {
                            if source.video == source.routes[i] {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                    Divider()
                    Button("测速与优先线路…") { library.show(.playbackRoutes) }
                }
            }
            if let source = player.source, !source.dubs.isEmpty {
                Menu("音轨与配音") {
                    ForEach(source.dubs) { item in
                        Button {
                            player.selectDubbing(item.id)
                        } label: {
                            if source.language == item.id {
                                Label(item.name, systemImage: "checkmark")
                            } else {
                                Text(item.name)
                            }
                        }
                    }
                }
            }
            if player.video.id.hasPrefix("BV") { Button("SponsorBlock 片段…") { library.show(.sponsors) } }
            Button("DLNA 投屏…") { library.show(.cast(player.video, part, player.source?.id ?? 80)) }
        }
        if !player.previousEdges.isEmpty {
            Button("回到上一段剧情") { player.backToQuestion() }
            if let first = player.previousEdges.first?.part { Button("从头开始剧情") { player.choose(first) } }
        }
        if !player.audioOnly {
            Menu("Anime4K 超分辨率") {
                Picker("处理模式", selection: $player.shaderLevel) {
                    Text("关闭").tag(0)
                    Text("高效率").tag(1)
                    Text("高质量").tag(2)
                }.pickerStyle(.inline)
                Text("1080P 及以下可放大两倍。高分辨率保留源尺寸。")
            }
            Button("保存当前帧…") { player.capture(false, library: library) }.disabled(player.recording)
            Button(player.recording ? "正在录制…" : "截取 3 秒动图…") { player.capture(true, library: library) }
                .disabled(player.recording || !playing)
        }
        if !player.video.live && player.mediaHasVideo {
            Button(player.audioOnly ? "恢复视频" : "只听音频") {
                player.audioOnly.toggle()
                player.engine?.enableVideo(!player.audioOnly)
            }
        }
        let cuts = (player.chapters + (player.source?.cuts ?? []) + player.sponsors).sorted { $0.start < $1.start }
        if !cuts.isEmpty {
            Menu("视频分段") {
                ForEach(cuts.indices, id: \.self) { i in
                    Button(clockText(cuts[i].start) + " · " + cuts[i].text) { player.seek(cuts[i].start) }
                }
            }
        }
        if let message = player.skipError { Text("SponsorBlock · " + message) }
    }
}

extension Playback {
    func capture(_ gif: Bool, library: Library) {
        guard !recording, let engine else { return }
        recording = true
        if gif { library.flash("正在截取 3 秒动图") }
        let title = video.title.replacingOccurrences(of: "/", with: "-")
        let time = Int(clock.time)
        Task {
            defer { recording = false }
            do {
                let data = try await FrameCapture().collect(engine: engine, animated: gif)
                let save = NSSavePanel()
                save.allowedContentTypes = gif ? [.gif] : [.png]
                save.nameFieldStringValue = String(title.prefix(66)) + "-\(time)s." + (gif ? "gif" : "png")
                if save.runModal() == .OK, let url = save.url {
                    try data.write(to: url, options: .atomic)
                    library.flash("已保存 \(url.lastPathComponent)")
                }
            } catch { library.flash(error.localizedDescription) }
        }
    }
}
