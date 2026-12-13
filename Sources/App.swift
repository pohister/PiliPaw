import AppKit
import SwiftUI
import WebKit

extension Color {
    static let bili = Color(red: 0.98, green: 0.31, blue: 0.52)
    static func reaction(_ active: Bool) -> Color { active ? .red : .primary }
}

#if !CONTRACT_CHECK
    @main enum NativeLauncher {
        @MainActor static func main() {
            if CommandLine.arguments.contains("--notification-check") {
                NoticeAgent.run()
            } else {
                NativeApp.main()
            }
        }
    }
#endif
struct NativeApp: App {
    @StateObject private var library = Library()
    @AppStorage("nativeTheme") var theme = "system"
    private var scheme: ColorScheme? { theme == "dark" ? .dark : theme == "light" ? .light : nil }
    var body: some Scene {
        Window("PiliPlus Native", id: "main") {
            Shell(library: library).modifier(SocialNotificationMonitor(library: library)).preferredColorScheme(scheme)
                .frame(minWidth: 860, minHeight: 550)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    CastSession.shared.close()
                    for session in library.presentation.players { session.close() }
                }
        }
        .defaultSize(width: 1260, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开本地视频…") { library.localFile() }.keyboardShortcut("o")
                Button("从剪贴板打开 BV 号") {
                    if let text = NSPasteboard.general.string(forType: .string), let id = Video.identifier(in: text) {
                        library.open(Video(id: id, title: id))
                    } else {
                        NSSound.beep()
                    }
                }.keyboardShortcut("v", modifiers: [.command, .shift])
            }
            NavigationCommands(library: library)
            PlaybackCommands(library: library, presentation: library.presentation)
        }
        Settings { Preferences(library: library).pointerControls().preferredColorScheme(scheme) }
    }
}

struct NavigationCommands: Commands {
    let library: Library
    var body: some Commands {
        CommandMenu("导航") {
            ForEach(Sidebar.destinations.indices, id: \.self) { index in
                let tab = Sidebar.destinations[index]
                Button(tab.rawValue) { library.select(tab) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
    }
}

struct PlaybackCommands: Commands {
    @ObservedObject var library: Library
    @ObservedObject var presentation: WorkspacePresentation
    @AppStorage("jumpInterval") var jump = 10
    @AppStorage("keyboardControl") var keyboard = true

    var body: some Commands {
        let session = presentation.keyPlayer
        CommandMenu("播放") {
            if keyboard {
                Button("播放或暂停") { session?.toggle() }.keyboardShortcut(.space, modifiers: [])
                    .disabled(session == nil)
                Button("快退 \(jump) 秒") { if let session { session.seek(session.clock.time - Double(jump)) } }
                    .keyboardShortcut(.leftArrow, modifiers: []).disabled(session == nil)
                Button("快进 \(jump) 秒") { if let session { session.seek(session.clock.time + Double(jump)) } }
                    .disabled(session == nil)
            }
            Divider()
            Button("播放下一个", action: library.playNext).disabled(library.queue.isEmpty)
            Button("播放队列") { library.show(.queue) }
            Button("开关弹幕") { session?.showBullets.toggle() }.keyboardShortcut(
                "d", modifiers: [.command, .shift]
            ).disabled(session == nil)
            Button("切换影院模式") { session?.toggleTheater() }.keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(session == nil)
            Button("切换全屏") { NSApp.keyWindow?.toggleFullScreen(nil) }
                .keyboardShortcut("f", modifiers: [.command, .control])
        }
    }
}

struct Shell: View {
    @ObservedObject var library: Library
    @FocusState private var searching: Bool

    var body: some View {
        NavigationSplitView(columnVisibility: $library.columnVisibility) {
            Sidebar(library: library)
                .navigationSplitViewColumnWidth(min: 160, ideal: 194, max: 240)
        } detail: {
            // Keep the sidebar and the native glass toolbar outside the feed's hover styles.
            Feed(library: library)
                .pointerControls()
                .overlay { ShortcutHints(signal: library.presentation.commandHeld, kind: "main", library: library) }
                .navigationTitle(library.title)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("私信与通知", systemImage: "envelope") {
                            library.show(.community(.sessions), login: true)
                        }.help("私信与通知")
                        Menu("更多入口", systemImage: "ellipsis.circle") {
                            Button("关注与粉丝", systemImage: "person.2") {
                                library.show(.community(.following), login: true)
                            }
                            Button("我的订阅", systemImage: "rectangle.stack.badge.person.crop") {
                                library.show(.shelves(nil), login: true)
                            }
                            Divider()
                            Button("本机笔记", systemImage: "note.text") { library.show(.notes) }
                            Button("打开本地视频…", systemImage: "folder", action: library.localFile)
                            Divider()
                            Button("更多服务", systemImage: "square.grid.2x2") { library.show(.services) }
                        }.menuIndicator(.hidden).help("社区、本地视频与更多服务")
                    }
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("搜索与发现", systemImage: "magnifyingglass.circle") { library.show(.search) }
                        Button("播放队列", systemImage: "list.triangle") { library.show(.queue) }
                        if library.section != .subscriptions || !library.query.isEmpty {
                            Menu("调整封面大小", systemImage: "square.grid.2x2") {
                                Picker("视频卡片", selection: $library.columns) {
                                    Text("紧凑").tag(1)
                                    Text("标准").tag(0)
                                    Text("宽松").tag(2)
                                }
                            }
                        }
                        Button("刷新", systemImage: "arrow.clockwise", action: library.reload).keyboardShortcut("r")
                    }
                }
                .searchable(text: $library.search, placement: .toolbar, prompt: "搜索视频或输入 BV 号")
                .searchFocused($searching)
                .onReceive(library.presentation.focusSearch) { searching = true }
                .onSubmit(of: .search, library.submit)
                .onChange(of: library.search) { _, value in
                    if value.isEmpty && !library.query.isEmpty {
                        library.select(library.section)
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .safeAreaInset(edge: .bottom, spacing: 0) { CastStatusBar(library: library) }
        .tint(.bili)
        .task { await library.start() }
        .overlay(alignment: .bottom) {
            if let text = library.notice {
                Text(text).font(.callout).padding(.horizontal, 18).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule).padding(.bottom, 22).onTapGesture { library.notice = nil }
            }
        }
        .background { WorkspacePresenter(library: library, presentation: library.presentation) }
        .childWindow("登录哔哩哔哩", isPresented: $library.showLogin) { LoginPanel(library: library) }
        .confirmationDialog("退出本机登录？", isPresented: $library.showSignOut) {
            Button("退出登录", role: .destructive) { Task { await library.signOut() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移除 PiliPlus Native 的网页登录状态，保留本机书签与观看历史。")
        }
    }
}

struct Sidebar: View {
    private static let browse: [SectionID] = [.home, .hot, .subscriptions, .live]
    private static let collection: [SectionID] = [.history, .later, .favorites, .saved, .downloads]
    static let destinations = browse + collection

    @AppStorage("showSidebarNames") var showNames = true
    @AppStorage("showCommandHints") private var showHints = true
    @Environment(\.appearsActive) private var active
    private var commandDown = State(initialValue: false)
    private var showShortcuts = State(initialValue: false)
    @ObservedObject var library: Library
    var body: some View {
        VStack(spacing: 0) {
            List(
                selection: Binding<SectionID?>(
                    get: {
                        library.query.isEmpty ? library.section : nil
                    }, set: { if let tab = $0 { library.select(tab) } })
            ) {
                Section("浏览") {
                    rows(Self.browse)
                    DisclosureGroup {
                        rows([.ranking, .weekly, .precious])
                    } label: {
                        Label("榜单精选", systemImage: "chart.bar").help("排行榜、每周必看、入站必刷")
                    }
                    DisclosureGroup {
                        rows([.series, .cartoon, .film, .documentary, .tv, .variety])
                    } label: {
                        Label("影视分区", systemImage: "film.stack").help("影视分区")
                    }
                }
                Section("资料库") {
                    rows(Self.collection)
                    DisclosureGroup {
                        rows([.followingAnime, .followingFilms])
                    } label: {
                        Label("追番追剧", systemImage: "heart").help("追番追剧")
                    }
                }
            }
            .listStyle(.sidebar).labelStyle(NavigationLabelStyle(showTitle: showNames))
            .onReceive(library.presentation.commandHeld) { commandDown.wrappedValue = $0 }
            .onChange(of: active) { _, active in
                if !active { commandDown.wrappedValue = false }
            }
            .task(id: commandDown.wrappedValue) {
                showShortcuts.wrappedValue = false
                guard commandDown.wrappedValue else { return }
                do {
                    try await Task.sleep(for: .milliseconds(300))
                    showShortcuts.wrappedValue = true
                } catch is CancellationError {} catch { assertionFailure(error.localizedDescription) }
            }
            .navigationTitle("PiliPlus")
            HStack(spacing: 8) {
                if let user = library.account {
                    // An AppKit-backed Menu extracts the original 96 px image
                    // from its label, bypassing SwiftUI's frame and circle mask.
                    Button {
                        library.show(.author(user.mid))
                    } label: {
                        Avatar(url: user.avatar, diameter: 28).id(user.avatar)
                            .overlay(Circle().strokeBorder(.primary.opacity(0.10), lineWidth: 0.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain).frame(width: 28, height: 28)
                    .accessibilityLabel("个人空间").help("打开个人空间")
                    Menu {
                        Button("个人空间") { library.show(.author(user.mid)) }
                        AccountChoices(library: library)
                        Button("退出登录", role: .destructive) { library.showSignOut = true }
                    } label: {
                        Text(user.name).lineLimit(1).truncationMode(.tail).fontWeight(.medium)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.visible)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(user.name + " · 账号管理")
                } else {
                    Button {
                        library.accountError = nil
                        library.showLogin = true
                    } label: {
                        Label("登录账号", systemImage: "person.crop.circle").font(.body.weight(.medium))
                    }.buttonStyle(.plain)
                }
                if library.account == nil && !library.profiles.isEmpty {
                    Menu {
                        AccountChoices(library: library)
                    } label: {
                        Image(systemName: "person.2")
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                if library.account == nil { Spacer(minLength: 0) }
                SettingsLink { Image(systemName: "gearshape").font(.system(size: 15)) }
                    .buttonStyle(.plain).help("设置")
            }.padding(.leading, 10).padding(.trailing, 14).frame(height: 46).glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 10).padding(.bottom, 12)
        }
    }
    func rows(_ sections: [SectionID]) -> some View {
        ForEach(sections) { tab in
            let shortcut = Self.destinations.firstIndex(of: tab).map { "⌘\($0 + 1)" }
            Label(tab.rawValue, systemImage: tab.icon).tag(tab).padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                .overlay(alignment: .trailing) {
                    if showHints && showShortcuts.wrappedValue, let shortcut {
                        Text(shortcut).font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.quaternary, in: .rect(cornerRadius: 5))
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(tab.rawValue)
                .help(tab.rawValue + (shortcut.map { "  " + $0 } ?? ""))
                .onHover { inside in
                    if inside && tab == .subscriptions { library.prepareFollowing() }
                }
        }
    }
}

struct LoginPanel: View {
    @StateObject private var login = LoginCode()
    @ObservedObject var library: Library
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("登录哔哩哔哩").font(.headline)
                Spacer()
                Button("取消") { library.showLogin = false }.keyboardShortcut(.cancelAction)
                Button(login.site ? "扫码登录" : "网页登录与验证") { login.site.toggle() }
                if login.site {
                    Button("已完成登录") { Task { await library.refreshAccount(fromLogin: true) } }.hoverButtons(
                        .borderedProminent)
                }
            }.padding()
            if let message = library.accountError {
                Text(message).foregroundStyle(.red).padding(.bottom, 8)
            }
            Divider()
            if login.site {
                LoginBrowser(store: library.webStore)
            } else {
                VStack(spacing: 20) {
                    if let image = login.image {
                        Image(nsImage: image).interpolation(.none).padding(18).background(
                            .white, in: .rect(cornerRadius: 17))
                    } else if login.problem == nil {
                        ProgressView()
                    }
                    Text(login.problem ?? login.prompt).font(.title3)
                    Button("刷新二维码") { login.generation += 1 }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).task(id: login.generation) {
                    await login.scan(library)
                }
            }
        }.frame(idealWidth: 820, idealHeight: 580)
    }
}

struct LoginBrowser: NSViewRepresentable {
    let store: WKWebsiteDataStore
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        let web = WKWebView(frame: .zero, configuration: config)
        web.load(URLRequest(url: URL(string: "https://passport.bilibili.com/login")!))
        return web
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct Preferences: View {
    @ObservedObject var library: Library
    @AppStorage("preferHEVC") var preferHEVC = false
    @AppStorage("quality") var quality = 0
    @AppStorage("bulletOpacity") var opacity = 0.85
    @AppStorage("bulletSize") var size = 19.0
    @AppStorage("incognito") var hidden = false
    @AppStorage("seekPreview") var seekPreview = true
    @AppStorage("showEnergy") var showEnergy = false
    @AppStorage("animeShader") var animeShader = 0
    @AppStorage("saveReply") var saveReply = false
    @AppStorage("syncProgress") var sync = false
    @AppStorage("skipIntros") var skipIntros = false
    @AppStorage("skipSponsors") var skipSponsors = false
    @AppStorage("endMode") var endMode = "stop"
    @AppStorage("bulletDuration") var duration = 7.0
    @AppStorage("bulletCoverage") var coverage = 1.0
    @AppStorage("hideRolling") var hideRolling = false
    @AppStorage("hideTop") var hideTop = false
    @AppStorage("hideBottom") var hideBottom = false
    @AppStorage("mergeBullets") var merge = false
    @AppStorage("bulletBlock") var blocked = ""
    @AppStorage("captionBottom") var captionBottom = 20.0
    @AppStorage("captionSize") var captionSize = 20.0
    @AppStorage("captionDelay") var delay = 0.0
    @StateObject private var search = SheetState()
    var body: some View {
        TabView {
            Form {
                topics(0..<4)
                topic(13)
            }.tabItem { Label("播放", systemImage: "play.rectangle") }
            Form { topics(4..<7) }.tabItem { Label("弹幕", systemImage: "text.bubble") }
            Form { topics(9..<12) }.tabItem { Label("内容", systemImage: "slider.horizontal.3") }
            Form {
                topic(12)
                topic(14)
                topic(17)
            }.tabItem { Label("通用", systemImage: "gearshape") }
            Form {
                topics(7..<9)
                topic(15)
                topic(16)
            }.tabItem { Label("账号与隐私", systemImage: "person.crop.circle") }
            VStack {
                TextField("搜索设置", text: $search.keyword).pointerHighlight().padding(.horizontal).padding(.top)
                let terms = search.keyword.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                let matches = keywords.indices.filter { index in
                    terms.allSatisfy { keywords[index].localizedCaseInsensitiveContains($0) }
                }
                if matches.isEmpty {
                    ContentUnavailableView("未找到相关设置", systemImage: "magnifyingglass")
                } else {
                    Form { ForEach(matches, id: \.self) { topic($0) } }.id(matches)
                }
            }.tabItem { Label("搜索", systemImage: "magnifyingglass") }
        }.formStyle(.grouped).frame(width: 580, height: 590)
            .childWindow("备份与恢复", isPresented: $search.detailOpen) {
                VStack(spacing: 0) {
                    HStack {
                        Text("备份与恢复").font(.headline)
                        Spacer()
                        Button("完成") { search.detailOpen = false }.keyboardShortcut(.cancelAction)
                    }.padding()
                    Divider()
                    BackupView(library: library)
                }.frame(idealWidth: 600, idealHeight: 520)
            }
    }

    private let keywords = [
        "播放 8K HDR 杜比视界 360P 默认清晰度 画质 4K 1080P 60 720P 480P 优先使用 HEVC 硬件解码 番剧 Anime4K 超分辨率 高能进度条 拖动预览 拖动进度条时预览画面",
        "播放结束 分集处理 停止 下一集 单集循环 连播 播放队列",
        "片段 自动跳过番剧片头片尾 SponsorBlock 赞助片段",
        "字幕 字号 大小 延时 延迟 位置 底边距",
        "弹幕 不透明度 字号 大小",
        "弹幕速度与范围 穿屏 显示区域 合并同屏重复弹幕 隐藏滚动弹幕 隐藏顶部弹幕 隐藏底部弹幕 隐藏逆向弹幕 隐藏高级弹幕 隐藏 BAS 文字与图形动画 单击弹幕打开操作菜单 点击弹幕 鼠标悬停时定住当前弹幕 视频弹幕统一为白色 最低弹幕权重 管理账号弹幕屏蔽规则 云屏蔽 云端规则 关键词 正则表达式 发送者 用户 UID 黑名单",
        "弹幕屏蔽关键词 本机过滤 黑名单",
        "账号 登录",
        "隐私 无痕播放与搜索 将播放进度同步至哔哩哔哩 历史 记录 保存自己发出的评论到本机",
        "首页推荐过滤 屏蔽标题关键词 屏蔽分区关键词 标题使用正则表达式 分区使用正则表达式 最低点赞率 最低播放量 最短时长 视频时长 豁免已关注的 UP 主 刷新首页时保留上次推荐 显示上次看到位置提示 也过滤播放页的相关视频 相关推荐",
        "评论 过滤评论 默认打开评论区 普通视频显示评论 番剧和影视显示评论 折叠行数 屏蔽带货评论 屏蔽复制视频简介的评论 屏蔽只包含提及的评论 关键词 评论使用正则表达式",
        "动态 显示动态互动内容 默认动态分类 过滤 关键词 显示动态警告和争议提示 屏蔽带货动态和相关转发 动态使用正则表达式",
        "窗口与外观 颜色模式 主题 深色 浅色 跟随系统 启动页 打开视频窗口时自动播放 播放倍速 默认音质 直播 网络缓冲 缓冲大小 缓冲时长 视频缓存上限 直播缓存上限 视频恢复前缓存 直播恢复前缓存",
        "播放操作 快进与快退 双击画面左右两侧快退与快进 双击快进 键盘 用空格和方向键控制播放 滚轮音量 在画面上滚动调节播放器音量 最小化时暂停 恢复窗口时继续 开始播放时自动全屏 播放结束时退出全屏 自动启用字幕 自动字幕 AI 人工 播放控件延长显示至 30 秒",
        "侧栏显示栏目名称 默认展开视频简介 视频页显示相关推荐 视频封面分辨率 画质 高清 节省流量 浏览与离线缓存 下载视频时保存弹幕 下载视频时保存字幕与章节",
        "备份与恢复 WebDAV 测试连接 钥匙串 导入 导出 文件 JSON 上传备份 下载并恢复 旧版 手机 平板 桌面",
        "消息通知 推送 系统 通知中心 私信 未关注人 回复 提及 赞 粉丝 macOS",
        "快捷键 自定义 触控板 手势 灵敏度 提示 滑动返回",
    ]
    func topics(_ range: Range<Int>) -> some View {
        ForEach(range, id: \.self) { topic($0) }
    }
    @ViewBuilder func topic(_ index: Int) -> some View {
        switch index {
        case 0:
            Section("播放") {
                Picker("默认清晰度", selection: $quality) {
                    Text("最高常规画质（最高 4K）").tag(0)
                    Text("8K").tag(127)
                    Text("杜比视界").tag(126)
                    Text("HDR").tag(125)
                    Text("4K").tag(120)
                    Text("1080P 60").tag(116)
                    Text("1080P+").tag(112)
                    Text("1080P").tag(80)
                    Text("720P 60").tag(74)
                    Text("720P").tag(64)
                    Text("480P").tag(32)
                    Text("360P").tag(16)
                }.pointerHighlight()
                Toggle("优先使用 HEVC 硬件解码", isOn: $preferHEVC)
                Toggle("拖动进度条时预览画面", isOn: $seekPreview)
                Toggle("高能进度条", isOn: $showEnergy)
                Picker("番剧 Anime4K 超分辨率", selection: $animeShader) {
                    Text("关闭").tag(0)
                    Text("高效率").tag(1)
                    Text("高质量").tag(2)
                }.pointerHighlight()
                Text("清晰度取决于视频源和账号权限，偏好将在下次打开视频时应用。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case 1:
            Section("播放结束") {
                Picker("分集处理", selection: $endMode) {
                    Text("停止").tag("stop")
                    Text("下一集").tag("next")
                    Text("单集循环").tag("repeat")
                }.pointerHighlight()
                Text("有播放队列时，分集处理完成后继续播放队列中的视频。").font(.caption).foregroundStyle(.secondary)
            }
        case 2:
            Section("片段") {
                Toggle("自动跳过番剧片头片尾", isOn: $skipIntros)
                Toggle("SponsorBlock 自动跳过赞助片段", isOn: $skipSponsors).disabled(hidden)
                Text("开启后，打开普通视频时向 www.bsbsb.top 查询 BV 号和分集编号。无痕模式下不查询。").font(.caption).foregroundStyle(
                    .secondary)
            }
        case 3:
            Section("字幕") {
                Slider(value: $captionBottom, in: 0...150, step: 5) { Text("底边距 \(Int(captionBottom))") }.pointerHighlight()
                Slider(value: $captionSize, in: 14...40, step: 1) { Text("字号 \(Int(captionSize))") }.pointerHighlight()
                Slider(value: $delay, in: -5...5, step: 0.1) { Text(String(format: "延时 %.1f 秒", delay)) }.pointerHighlight()
            }
        case 4:
            Section("弹幕") {
                Slider(value: $opacity, in: 0.2...1) { Text("不透明度") }.pointerHighlight()
                Slider(value: $size, in: 14...30, step: 1) { Text("字号 \(Int(size))") }.pointerHighlight()
            }
        case 5:
            Section("速度与范围") {
                Slider(value: $duration, in: 4...12, step: 0.5) { Text(String(format: "穿屏 %.1f 秒", duration)) }.pointerHighlight()
                Slider(value: $coverage, in: 0.25...1, step: 0.05) { Text("显示区域 \(Int(coverage*100))%") }.pointerHighlight()
                Toggle("合并同屏重复弹幕", isOn: $merge)
                Toggle("隐藏滚动弹幕", isOn: $hideRolling)
                Toggle("隐藏顶部弹幕", isOn: $hideTop)
                Toggle("隐藏底部弹幕", isOn: $hideBottom)
                BarragePreferences()
            }
        case 6:
            Section("屏蔽关键词，每行一个") {
                TextEditor(text: $blocked).pointerHighlight().frame(minHeight: 70)
            }
        case 7:
            Section("账号") {
                if let profile = library.account {
                    LabeledContent("已登录", value: profile.name)
                } else {
                    Text("可在主窗口左下角登录哔哩哔哩。").foregroundStyle(.secondary)
                }
            }
        case 8:
            Section("隐私") {
                Toggle("无痕播放与搜索", isOn: $hidden)
                Toggle("保存自己发出的评论到本机", isOn: $saveReply).disabled(hidden)
                Toggle("将播放进度同步至哔哩哔哩", isOn: $sync).disabled(hidden)
                Text("无痕模式暂停写入本机观看历史、搜索记录及进度同步。本机书签、缓存和笔记由此 Mac 的各账号共用。").font(.caption).foregroundStyle(
                    .secondary)
            }
        case 9: RecommendationPreferences()
        case 10: ReplyPreferences()
        case 11: Section("动态") { SocialFeedPreferences() }
        case 12: PlaybackPreferences(library: library)
        case 13: PlayerPreferences()
        case 14: DisplayAndCachePreferences()
        case 17: InputPreferences()
        case 16: SocialNotificationSettings(library: library)
        case 15:
            Section("偏好设置") {
                Button("备份与恢复…") { search.detailOpen = true }
                Text("通过本地 JSON 文件或 WebDAV 迁移设置。").font(.caption).foregroundStyle(.secondary)
            }
        default: EmptyView()
        }
    }
}

struct AccountChoices: View {
    @ObservedObject var library: Library
    var body: some View {
        Divider()
        ForEach(library.profiles.keys.sorted(), id: \.self) { key in
            if key != library.identity {
                Button("切换到 " + (library.profiles[key] ?? "")) { Task { await library.switchProfile(key) } }.disabled(
                    library.switching)
            }
        }
        Button("添加账号") { Task { await library.switchProfile(UUID().uuidString, login: true) } }.disabled(
            library.switching)
        Divider()
    }
}
