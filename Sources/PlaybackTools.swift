import SwiftUI

struct NextControl: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback

    var body: some View {
        if library.hasNext {
            HStack(spacing: 1) {
                Button("播放下一个", systemImage: "forward.end.fill") { library.playNext(in: player) }
                    .labelStyle(.iconOnly).help("播放队列中的下一个")
                Menu {
                    Button("播放队列", systemImage: "list.triangle") { library.show(.queue, player: player) }
                    if let next = player.nextPart { Button("下一集") { player.choose(next) } }
                } label: { ControlChevron() }
                    .buttonStyle(.automatic).fixedSize().help("播放队列与分集").accessibilityLabel("播放队列与分集")
            }
        } else if let next = player.nextPart {
            Button("下一集", systemImage: "forward.end.fill") { player.choose(next) }
                .labelStyle(.iconOnly).help("下一集 · " + next.name)
        }
    }
}

private struct ControlChevron: View {
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            .frame(width: 14, height: 20).contentShape(Rectangle())
    }
}

struct BulletControl: View {
    let library: Library
    @ObservedObject var player: Playback

    var body: some View {
        let title = player.showBullets ? "关闭弹幕" : "开启弹幕"
        Button {
            player.showBullets.toggle()
            player.reveal()
        } label: {
            Image(systemName: player.showBullets ? "text.bubble.fill" : "text.bubble")
                .foregroundStyle(player.showBullets ? Color.bili : Color.white)
                .frame(width: 21, height: 20).contentShape(Rectangle())
        }
        .help(title + "（D）" + (player.local ? "" : " · 按回车键或右键写弹幕"))
        .accessibilityLabel(title)
        .contextMenu {
            if !player.local {
                Button("写弹幕…") {
                    library.show(.bullet(player.video, player.part, player.clock.time), login: true, player: player)
                }
            }
        }
    }
}

private struct EpisodeChooser: View {
    let library: Library
    @ObservedObject var player: Playback
    let hasParts: Bool
    let hasCollection: Bool
    @State private var collection = false

    var body: some View {
        let showCollection = !hasParts || collection
        let count = showCollection ? player.detail?.collection.count : player.detail?.parts.count
        let height = CGFloat(min(4, count ?? 0)) * 81 + (hasParts && hasCollection ? 88 : 52)
        VStack(spacing: 0) {
            if hasParts && hasCollection {
                Picker("切换列表", selection: $collection) {
                    Text((player.video.season ? "分集" : "分 P") + "  \(player.detail?.parts.count ?? 0)").tag(false)
                    Text("合集  \(player.detail?.collection.count ?? 0)").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.top, 12)
            }
            EpisodePanel(library: library, player: player, collection: showCollection, playInPlace: true)
                .id(showCollection)
        }
        .frame(width: 350, height: height)
        .foregroundStyle(.primary).presentationBackground(Color(white: 0.13))
        .buttonStyle(.automatic).menuStyle(.automatic).tint(.bili)
    }
}

// Keep menus independent of clock ticks. Each action has just one home at
// any window width, and shares its implementation between the two layouts.
struct PlaybackTools: View {
    let library: Library
    @ObservedObject var player: Playback
    let compact: Bool
    let playing: Bool

    var body: some View {
        if let detail = player.detail, !player.local, !player.video.live,
           detail.parts.count > 1 || !detail.collection.isEmpty {
            Button {
                player.showingEpisodes.toggle()
            } label: {
                HStack(spacing: 4) {
                    if !compact { Image(systemName: "rectangle.stack") }
                    Text("合集").font(.callout.weight(.medium))
                }.frame(minWidth: 22, minHeight: 22).contentShape(Rectangle())
            }
            .fixedSize().accessibilityLabel("合集").help("查看合集与切换分 P")
            .popover(isPresented: $player.showingEpisodes, arrowEdge: .bottom) {
                EpisodeChooser(library: library, player: player, hasParts: detail.parts.count > 1,
                               hasCollection: !detail.collection.isEmpty)
            }
            .onDisappear { if player.showingEpisodes { player.showingEpisodes = false } }
        }
        if !compact { pictureInPicture.labelStyle(.iconOnly) }
        Menu {
            if !player.audioOnly { captureActions }
            if compact { pictureInPicture }
            Button("迷你播放器", systemImage: "macwindow.on.rectangle", action: player.toggleMini)
                .disabled(player.fullScreen)
            Divider()
            if !player.local, let part = player.part {
                Button("DLNA 投屏…", systemImage: "tv") {
                    library.show(.cast(player.video, part, player.source?.id ?? 80), player: player)
                }.help("DLNA 投屏")
            }
            if !player.local || player.hasOfflineText {
                Button("弹幕列表", systemImage: "list.bullet") { library.show(.bullets, player: player) }
            }
            Divider()
            Toggle("播放信息", isOn: $player.statsVisible)
            if !player.audioOnly {
                Menu("Anime4K 超分辨率") {
                    Picker("处理模式", selection: $player.shaderLevel) {
                        Text("关闭").tag(0)
                        Text("高效率").tag(1)
                        Text("高质量").tag(2)
                    }.pickerStyle(.inline)
                    Text("1080P 及以下可放大两倍。高分辨率保留源尺寸。")
                }
            }
            if !player.video.live && player.mediaHasVideo {
                Button(player.audioOnly ? "恢复视频" : "只听音频") {
                    player.audioOnly.toggle()
                    player.engine?.enableVideo(!player.audioOnly)
                }
            }
            if compact {
                Menu("音量", systemImage: "speaker.wave.2") {
                    ForEach([0, 25, 50, 75, 100], id: \.self) { value in
                        Button("\(value)%") { player.volume = Double(value) }
                    }
                }
            }
            Divider()
            ProgressActions(library: library, player: player)
            TimingActions(player: player)
            if !player.video.live && (!player.local || player.offline != nil) {
                Button("记笔记", systemImage: "note.text") { library.show(.notes, player: player) }
            }
            if !player.previousEdges.isEmpty {
                Button("回到上一段剧情") { player.backToQuestion() }
                if let first = player.previousEdges.first?.part { Button("从头开始剧情") { player.choose(first) } }
            }
            Divider()
            Button("重新载入", systemImage: "arrow.clockwise", action: player.reload)
        } label: {
            Image(systemName: player.recording ? "record.circle" : "ellipsis.circle")
        }.buttonStyle(.automatic).toggleStyle(.automatic).fixedSize()
            .accessibilityLabel("更多选项").help("更多选项")
    }

    @ViewBuilder private var captureActions: some View {
        Button("保存当前帧…", systemImage: "photo") { player.capture(false, library: library) }.disabled(player.recording)
        Button(player.recording ? "正在录制…" : "截取 3 秒动图…", systemImage: "film") {
            player.capture(true, library: library)
        }.disabled(player.recording || !playing)
    }

    @ViewBuilder private var pictureInPicture: some View {
        if let pip = player.pip, !player.audioOnly {
            Button(player.showingPiP ? "收回画中画" : "画中画",
                   systemImage: player.showingPiP ? "pip.exit" : "pip", action: pip.toggle).help("画中画（P）")
        }
    }
}

private struct ProgressActions: View {
    let library: Library
    @ObservedObject var player: Playback
    @AppStorage("showEnergy") private var showEnergy = false
    @AppStorage("seekPreview") private var seekPreview = true

    var body: some View {
        let online = !player.local && player.part != nil
        let cuts = (player.chapters + (player.source?.cuts ?? []) + player.sponsors).sorted { $0.start < $1.start }
        if online || !cuts.isEmpty || player.skipError != nil {
            Menu("进度与片段", systemImage: "timeline.selection") {
                if online {
                    Toggle("进度条预览", isOn: $seekPreview)
                    Toggle("高能进度条", isOn: $showEnergy)
                    if let message = player.progress.issue { Text(message) }
                    if player.video.id.hasPrefix("BV") { Button("SponsorBlock 片段…") { library.show(.sponsors) } }
                }
                if let message = player.skipError { Text("SponsorBlock · " + message) }
                if !cuts.isEmpty {
                    Section("视频分段") {
                        ForEach(cuts.indices, id: \.self) { i in
                            Button(clockText(cuts[i].start) + " · " + cuts[i].text) { player.seek(cuts[i].start) }
                        }
                    }
                }
            }
        }
    }
}
