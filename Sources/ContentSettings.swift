import SwiftUI

struct DiscoverySettings: View {
    @ObservedObject var library: Library
    @AppStorage("recommendationSource") private var source = "web"
    @AppStorage("searchSuggestions") private var suggest = false
    @AppStorage("incognito") private var hidden = false
    private var clear = State(initialValue: false)
    private var filter = State(initialValue: "")
    var body: some View {
        Section("发现内容") {
            Picker("首页推荐源", selection: $source) {
                Text("网页").tag("web")
                Text("桌面").tag("desktop")
                Text("App").tag("app")
            }.pickerStyle(.segmented)
            SettingsNote("刷新首页时应用。App 卡片反馈取决于站点返回的原因和移动端授权。右键隐藏只保存在当前资料库。")
            Toggle("输入时显示站内搜索联想", isOn: $suggest).disabled(hidden)
            SettingsNote("开启后，输入的关键词会发送给哔哩哔哩。无痕模式下关闭。")
        }
        if !library.hiddenVideos.isEmpty {
            Section("本机隐藏的推荐 · \(library.hiddenVideos.count)") {
                TextField("按标题查找", text: filter.projectedValue)
                let rows = library.hiddenVideos.filter { filter.wrappedValue.isEmpty || $0.title.localizedCaseInsensitiveContains(filter.wrappedValue) }
                ForEach(Array(rows.prefix(20))) { video in
                    HStack {
                        Text(video.title).lineLimit(1).help(video.title)
                        Spacer()
                        Button("恢复") { library.unhide(video) }
                    }
                }
                if rows.count > 20 { SettingsNote("显示前 20 项，可用标题缩小范围。") }
                Button("恢复全部隐藏项…") { clear.wrappedValue = true }
                    .confirmationDialog("允许所有已隐藏项目重新出现在推荐中？", isPresented: clear.projectedValue, titleVisibility: .visible) {
                        Button("全部恢复") { library.unhide(nil) }
                    }
            }
        }
    }
}

struct DynamicSettings: View {
    @AppStorage("dynamicUnread") private var show = true
    @AppStorage("dynamicCheckMinutes") private var interval = 0
    var body: some View {
        Section("新动态") {
            Toggle("在原阅读位置提示新动态", isOn: $show)
            Picker("停留在动态页时检查更新", selection: $interval) {
                Text("不定时检查").tag(0)
                ForEach([1, 2, 5, 10, 15, 30, 60], id: \.self) { Text("每 \($0) 分钟").tag($0) }
            }.disabled(!show)
            SettingsNote("比较新首页与当前列表，点提示再跳到新内容。不会把站内消息标为已读。无痕时暂停定时检查。")
        }
    }
}

struct PostingSettings: View {
    @AppStorage("pinnedEmoji") private var favorites = ""
    @AppStorage("saveReply") private var save = false
    @AppStorage("checkReplyVisibility") private var verify = false
    @AppStorage("incognito") private var hidden = false
    var body: some View {
        Section("发布评论") {
            Toggle("在本机保存自己发出的评论", isOn: $save).disabled(hidden)
            Toggle("发布后检查访客能否看到评论", isOn: $verify)
            SettingsNote("可见性检查仅反映当时的访客视角，审核和加载延迟会影响结果。评论图片、@ 用户与同步发动态需在编辑器逐次选择。")
        }
        Section("常用表情") {
            TextField("表情名称，每行一个", text: $favorites, axis: .vertical).lineLimit(2...6)
            SettingsNote("使用站内的完整表情名称，例如 [笑哭]。也可在表情面板直接置顶。")
        }
    }
}

struct BulletSettings: View {
    @ObservedObject var library: Library
    @AppStorage("bullets") private var shown = false
    @AppStorage("bulletOpacity") private var opacity = 0.85
    @AppStorage("bulletSize") private var size = 19.0
    @AppStorage("bulletDuration") private var duration = 7.0
    @AppStorage("bulletCoverage") private var coverage = 1.0
    @AppStorage("hideRolling") private var rolling = false
    @AppStorage("hideTop") private var top = false
    @AppStorage("hideBottom") private var bottom = false
    @AppStorage("mergeBullets") private var merge = false
    @AppStorage("bulletBlock") private var blocked = ""
    var body: some View {
        Section("显示与速度") {
            Toggle("显示弹幕", isOn: Binding(get: { shown }, set: { library.player.showBullets = $0 }))
            Slider(value: $opacity, in: 0.2...1) { Text("不透明度 \(Int((opacity*100).rounded()))%") }
            Slider(value: $size, in: 14...30, step: 1) { Text("字号 \(Int(size))") }
            Slider(value: $duration, in: 4...12, step: 0.5) { Text(String(format: "穿屏 %.1f 秒", duration)) }
            Slider(value: $coverage, in: 0.25...1, step: 0.05) { Text("显示区域 \(Int((coverage*100).rounded()))%") }
        }
        Section("过滤与互动") {
            Toggle("合并同屏重复弹幕", isOn: $merge).id("interactions")
            Toggle("隐藏滚动弹幕", isOn: $rolling)
            Toggle("隐藏顶部弹幕", isOn: $top)
            Toggle("隐藏底部弹幕", isOn: $bottom)
            BarragePreferences()
        }
        Section("本机屏蔽关键词，每行一个") {
            TextEditor(text: $blocked).pointerHighlight().font(.body).frame(minHeight: 75).id("words")
        }
    }
}

struct LiveQualitySettings: View {
    @AppStorage("liveQuality") private var quality = 10000
    static let options = [(30000, "杜比"), (25000, "4K 原画"), (20000, "4K"), (15000, "2K"), (10000, "原画"),
                          (400, "蓝光"), (250, "超清"), (150, "高清"), (80, "流畅")]
    var body: some View {
        Section("直播清晰度") {
            Picker("默认画质", selection: $quality) {
                ForEach(Self.options, id: \.0) { Text($0.1).tag($0.0) }
                if !Self.options.contains(where: { $0.0 == quality }) { Text("站点档位 \(quality)").tag(quality) }
            }
            SettingsNote("实际画质由直播间与账号决定。播放中可切换并设为默认。直播缓冲在“线路与缓冲”中调整，账号屏蔽规则在直播间内管理。")
        }
    }
}

struct SkipSettings: View {
    @AppStorage("skipIntros") private var intros = false
    @AppStorage("skipSponsors") private var sponsors = false
    @AppStorage("sponsorCategories") private var categories = "sponsor"
    @AppStorage("incognito") private var hidden = false
    var body: some View {
        Section("自动跳过") {
            Toggle("跳过番剧片头与片尾", isOn: $intros)
            Toggle("使用 SponsorBlock 跳过标记片段", isOn: $sponsors).disabled(hidden)
            SettingsNote("开启后，播放普通视频会向 www.bsbsb.top 发送 BV 号与分集编号查询片段。无痕模式下不查询。")
        }
        Section("SponsorBlock 跳过类别") {
            SponsorCategories(enabled: $categories).id("categories")
        }
    }
}
