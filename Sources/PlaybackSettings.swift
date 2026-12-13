import SwiftUI

struct PlaybackSettings: View {
    @ObservedObject var library: Library
    @AppStorage("autoPlayEnable") private var autoplay = true
    @AppStorage("pauseOnMinimize") private var pause = false
    @AppStorage("enableLongShowControl") private var longer = false
    @AppStorage("autoFullScreen") private var enter = false
    @AppStorage("autoExitFullScreen") private var leave = false
    @AppStorage("seekPreview") private var preview = true
    @AppStorage("showEnergy") private var energy = false
    @AppStorage("miniOnTop") private var onTop = true
    @AppStorage("endMode") private var end = "stop"
    @AppStorage("sleepMinutes") private var minutes = 30
    var body: some View {
        Section("播放行为") {
            Toggle("打开视频时自动播放", isOn: $autoplay)
            Picker("播放结束后", selection: $end) {
                Text("停止分集连播").tag("stop")
                Text("下一集").tag("next")
                Text("单集循环").tag("repeat")
                Text("循环播放队列").tag("loop")
                Text("连播相关推荐").tag("related")
            }
            SettingsNote("手动建立的播放队列优先于相关推荐。单集循环会留在当前视频，片段循环可在播放器的 A–B 菜单中单独控制。")
            Stepper("定时暂停自选档 \(minutes) 分钟", value: $minutes, in: 1...240)
            SettingsNote("在播放器的“定时暂停”中选择时长后开始计时，只暂停对应窗口。")
        }
        Section("窗口与控制条") {
            Toggle("迷你播放器保持在最前面", isOn: $onTop).id("window")
            Toggle("最小化时暂停，恢复窗口时继续", isOn: $pause)
            Toggle("开始播放时自动全屏", isOn: $enter)
            Toggle("播放结束时退出全屏", isOn: $leave)
            Toggle("播放控件延长显示至 30 秒", isOn: $longer)
            Toggle("拖动进度条时预览画面", isOn: $preview)
            Toggle("显示高能进度条", isOn: $energy)
        }
    }
}

struct SpeedSettings: View {
    @ObservedObject var library: Library
    @AppStorage("speed") private var speed = 1.0
    @AppStorage("temporarySpeed") private var temporary = false
    @AppStorage("holdSpeed") private var hold = 3.0
    @AppStorage("speedSteps") private var steps = ""
    private var editing = State<String?>(initialValue: nil)
    private var draft: String { editing.wrappedValue ?? steps }
    private var valid: Bool { draft.isEmpty || SpeedSteps.parse(draft) != nil }
    var body: some View {
        Section("播放速度") {
            Picker("默认倍速", selection: Binding(get: { speed.clampedSpeed }, set: { value in
                speed = value
                if !library.player.transientRate { library.player.rate = value }
            })) {
                ForEach(SpeedSteps.options(including: speed.clampedSpeed), id: \.self) { Text($0.speedLabel).tag($0) }
            }.id("speed")
            Toggle("播放器调速默认仅本次有效", isOn: $temporary)
                .onChange(of: temporary) { library.player.transientRate = temporary }
            Slider(value: $hold, in: 0.5...4, step: 0.05) { Text("长按 → 临时 " + hold.speedLabel) }
            TextField("倍速档位", text: Binding(get: { draft }, set: { value in
                editing.wrappedValue = value
                if value.isEmpty || SpeedSteps.parse(value) != nil { steps = value }
            }), prompt: Text("0.5 0.75 1 1.25 1.5 1.75 2 2.5 3 3.5 4"))
            if !valid { Text("输入无效，仍使用上次有效的档位。").foregroundStyle(.red) }
            HStack {
                SettingsNote("用空格或逗号分隔 0.5 到 4 的数值，最多 24 档，留空使用原版档位。")
                Spacer()
                Button("还原档位") { steps = ""; editing.wrappedValue = nil }.disabled(draft.isEmpty)
            }
        }
    }
}

struct StreamSettings: View {
    @ObservedObject var library: Library
    @AppStorage("quality") private var quality = 0
    @AppStorage("preferHEVC") private var hevc = false
    @AppStorage("preferAV1") private var av1 = false
    @AppStorage("animeShader") private var shader = 0
    @AppStorage("audioFormat") private var audio = 0
    @AppStorage("volume") private var volume = 65.0
    @AppStorage("mediaKeys") private var mediaKeys = true
    static let qualities = [(0, "最高常规画质（最高 4K）"), (127, "8K"), (126, "杜比视界"), (125, "HDR"),
                            (120, "4K"), (116, "1080P 60"), (112, "1080P+"), (80, "1080P"), (74, "720P 60"),
                            (64, "720P"), (32, "480P"), (16, "360P")]
    static let audios = [(0, "最高可用码率"), (30251, "无损 FLAC"), (30250, "杜比全景声"), (30280, "高"), (30232, "中"), (30216, "低")]

    var body: some View {
        Section("视频") {
            Picker("默认清晰度", selection: $quality) {
                ForEach(Self.qualities, id: \.0) { Text($0.1).tag($0.0) }
            }
            Picker("优先编码", selection: Binding(get: { av1 ? 13 : hevc ? 12 : 7 }, set: {
                av1 = $0 == 13
                hevc = $0 == 12
            })) {
                Text("AVC / H.264").tag(7)
                Text("HEVC / H.265").tag(12)
                Text("AV1").tag(13)
            }
            Picker("番剧 Anime4K 超分辨率", selection: $shader) {
                Text("关闭").tag(0)
                Text("高效率").tag(1)
                Text("高质量").tag(2)
            }
            SettingsNote("下次载入时按片源和账号权限匹配可用轨道。HDR 和杜比视界为片源偏好，实际显示还取决于解码和显示设备。")
        }
        Section("声音与系统控制") {
            Picker("优先音质", selection: $audio) {
                ForEach(Self.audios, id: \.0) { Text($0.1).tag($0.0) }
            }.id("audio")
            Slider(value: Binding(get: { volume }, set: { library.player.volume = $0 }), in: 0...100, step: 1) {
                Text("音量 \(Int(volume))%")
            }
            Toggle("响应系统媒体键并接入控制中心", isOn: $mediaKeys)
            SettingsNote("控制最近开始播放的窗口。无痕模式下隐藏片名与作者。")
        }
    }
}

struct NetworkSettings: View {
    @AppStorage("cacheLimit") private var limit = 128
    @AppStorage("cacheDuration") private var duration = 5
    @AppStorage("liveCacheLimit") private var liveLimit = 128
    @AppStorage("liveCacheDuration") private var liveDuration = 1
    @AppStorage("autoSwitchRoute") private var automatic = true
    @AppStorage("decodeAhead") private var decodeAhead = true
    @AppStorage("releasePausedVideo") private var releasePausedVideo = true
    @AppStorage("preferredMediaHost") private var host = ""
    var body: some View {
        Section("播放线路") {
            Toggle("播放失败或持续缓冲时尝试同画质备用线路", isOn: $automatic)
            LabeledContent("优先线路") {
                Text(host.isEmpty ? "站点默认" : host).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                if !host.isEmpty { Button("清除") { host = "" } }
            }
            SettingsNote("在播放器的线路面板中测速并点星标保存。只匹配站点返回的同名线路，不替换媒体地址。")
        }
        Section("点播缓冲") {
            Stepper("缓存上限 \(limit) MiB", value: $limit, in: 32...512, step: 32).id("vodBuffer")
            Stepper("恢复前缓存 \(duration) 秒", value: $duration, in: 1...15)
            Toggle("释放后台暂停窗口的播放缓存", isOn: $releasePausedVideo).id("releasePausedVideo")
            SettingsNote("打开新视频后，原窗口自动暂停。后台停留 10 秒后保留画面与进度，释放解码和预读缓存。直播、迷你窗口和画中画除外。普通倍速的在线视频开始播放时会减少预读，恢复已释放的在线窗口需要联网。")
            Toggle("点播使用独立音视频解码队列", isOn: $decodeAhead).id("decode")
            SettingsNote("可缓解高倍速下的画面停顿，会额外占用内存。最多预解码 6 帧视频，下次载入生效。直播不受影响。")
        }
        Section("直播缓冲") {
            Stepper("缓存上限 \(liveLimit) MiB", value: $liveLimit, in: 32...512, step: 32).id("liveBuffer")
            Stepper("恢复前缓存 \(liveDuration) 秒", value: $liveDuration, in: 1...15)
            SettingsNote("按片源时长计秒。增加缓冲可减少网络波动造成的卡顿，也会增加等待时间和内存占用。下次载入时生效。")
        }
    }
}

struct SubtitleSettings: View {
    @AppStorage("subtitlePreferenceV2") private var subtitle = 0
    @AppStorage("autoDualCaptions") private var dual = false
    @AppStorage("captionBottom") private var bottom = 20.0
    @AppStorage("captionSize") private var size = 20.0
    @AppStorage("captionDelay") private var delay = 0.0
    @AppStorage("secondaryDelay") private var secondary = 0.0
    @AppStorage("captionOpacity") private var opacity = 0.65
    @AppStorage("autoOutline") private var summary = false
    @AppStorage("noteScreenshots") private var capture = false
    var body: some View {
        Section("字幕轨道") {
            Picker("自动启用字幕", selection: $subtitle) {
                Text("关闭").tag(0)
                Text("优先人工字幕").tag(1)
                Text("仅人工字幕").tag(2)
                Text("仅静音时允许 AI 字幕").tag(3)
            }
            Toggle("自动载入可用的第二字幕", isOn: $dual)
            SettingsNote("可在播放器中选择双语轨道，导入 SRT、WebVTT、JSON、ASS 或 SSA 字幕，按轨导出。")
        }
        Section("样式与同步") {
            Slider(value: $bottom, in: 0...150, step: 5) { Text("底边距 \(Int(bottom))") }.id("caption")
            Slider(value: $size, in: 14...40, step: 1) { Text("字号 \(Int(size))") }
            Slider(value: $opacity, in: 0...1, step: 0.05) { Text("背景不透明度 \(Int((opacity*100).rounded()))%") }
            Slider(value: $delay, in: -5...5, step: 0.1) { Text(String(format: "整体延时 %.1f 秒", delay)) }
            Slider(value: $secondary, in: -5...5, step: 0.1) { Text(String(format: "第二字幕额外延时 %.1f 秒", secondary)) }
            Button("重置字幕延时") { delay = 0; secondary = 0 }.disabled(delay == 0 && secondary == 0)
        }
        Section("全文、摘要与时间笔记") {
            Toggle("打开字幕全文时读取站点 AI 摘要与大纲", isOn: $summary).id("notes")
            Toggle("新建时间笔记时附加当前画面截图", isOn: $capture)
            SettingsNote("点字幕或大纲可跳到对应时间，笔记窗口可导出 Markdown 和截图。摘要由站点提供，仅部分视频可用。")
        }
    }
}
