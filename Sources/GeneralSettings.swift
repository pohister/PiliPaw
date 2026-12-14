import SwiftUI

struct SettingsNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct GeneralSettings: View {
    @ObservedObject var library: Library
    @AppStorage("nativeTheme") private var theme = "system"
    @AppStorage("startSection") private var section = SectionID.home.rawValue
    @AppStorage("showSidebarNames") private var names = true
    @AppStorage("showMenuBarIcon") private var menuBarIcon = true
    @AppStorage("alwaysExpandIntroPanel") private var intro = false
    @AppStorage("showRelatedVideo") private var related = true
    @AppStorage("coverResolution") private var resolution = 1
    @AppStorage("articleFontSize") private var font = 17.0
    @AppStorage("restoreQueue") private var queue = false
    @AppStorage("restoreWindows") private var windows = false
    @AppStorage("incognito") private var hidden = false

    var body: some View {
        Section("外观") {
            Picker("颜色模式", selection: $theme) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }.pickerStyle(.segmented)
            Toggle("侧栏显示栏目名称", isOn: $names)
            Toggle("在菜单栏显示图标", isOn: $menuBarIcon)
            Picker("视频卡片", selection: $library.columns) {
                Text("紧凑").tag(1)
                Text("标准").tag(0)
                Text("宽松").tag(2)
            }
            Picker("视频封面分辨率", selection: $resolution) {
                Text("节省流量").tag(0)
                Text("标准").tag(1)
                Text("高清").tag(2)
            }
            Slider(value: $font, in: 13...30, step: 1) { Text("专栏字号 \(Int(font))") }
        }
        Section("视频详情") {
            Toggle("默认展开视频简介", isOn: $intro).id("intro")
            Toggle("显示相关推荐", isOn: $related)
        }
        Section("启动") {
            Picker("启动页", selection: $section) {
                ForEach(SectionID.allCases) { entry in Text(entry.rawValue).tag(entry.rawValue) }
            }.id("launch")
            Toggle("恢复上次的播放队列", isOn: $queue)
                .onChange(of: queue) { if !queue { library.forgetSession("queue") } }
            Toggle("恢复上次的播放窗口并暂停", isOn: $windows)
                .onChange(of: windows) { if !windows { library.forgetSession("windows") } }
            SettingsNote(hidden ? "无痕模式下暂停保存与恢复。" : "按登录会话在这台 Mac 保存，正常退出时记录。直播和手动打开的本地文件不恢复。")
        }
    }
}

struct PlayerInputSettings: View {
    @AppStorage("jumpInterval") private var interval = 10
    @AppStorage("wheelVolume") private var wheel = true
    @AppStorage("keyboardControl") private var keyboard = true
    @AppStorage("doubleTapSeek") private var doubleTap = false
    @AppStorage("holdSpeed") private var hold = 3.0

    var body: some View {
        Section("播放器操作") {
            Toggle("用键盘控制播放", isOn: $keyboard)
            Stepper("快进与快退 \(interval) 秒", value: $interval, in: 1...120)
            Toggle("双击画面左右两侧快退与快进", isOn: $doubleTap)
            Toggle("在画面上滚动调节音量", isOn: $wheel)
            SettingsNote("空格播放或暂停，← 快退，→ 快进，按住 → 临时以 " + hold.speedLabel + " 播放。F 切换全屏，⇧F 或右键切换窗口内全屏。输入文字时保留编辑键位。")
        }
    }
}

struct ProfileSettings: View {
    @ObservedObject var library: Library
    private var signOut = State(initialValue: false)
    var body: some View {
        Section("哔哩哔哩账号") {
            if let account = library.account {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.name).font(.headline)
                        Text("UID " + String(account.mid)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("编辑个人资料…") {
                        library.show(.web("编辑个人资料", URL(string: "https://account.bilibili.com/account/info")!), login: true)
                    }
                    Button("刷新") { Task { await library.refreshAccount() } }
                }
            } else {
                Button("登录哔哩哔哩…") { library.showLogin = true }
            }
            HStack {
                Menu("更多账号") { AccountChoices(library: library) }.fixedSize()
                if library.account != nil {
                    Spacer()
                    Button("退出登录…", role: .destructive) { signOut.wrappedValue = true }
                        .confirmationDialog("退出当前账号的本机登录？", isPresented: signOut.projectedValue, titleVisibility: .visible) {
                            Button("确认退出", role: .destructive) { Task { await library.signOut() } }
                        }
                }
            }
            if let error = library.accountError { Text(error).foregroundStyle(.red) }
            SettingsNote("资料编辑在当前会话的站内网页中完成。修改头像或昵称后，点“刷新”更新本机显示。")
        }.disabled(library.switching || library.cache.transferring)
    }
}

struct PrivacySettings: View {
    @ObservedObject var library: Library
    @ObservedObject var cache: OfflineCache
    @ObservedObject var index: LocalSearchIndex
    @AppStorage("incognito") private var hidden = false
    @AppStorage("syncProgress") private var sync = false
    @AppStorage("separateLibraries") private var separate = false
    @AppStorage("spotlight") private var spotlight = false
    @AppStorage("historyKind") private var history = "all"
    private var changing = State(initialValue: false)

    var body: some View {
        Section("观看与搜索") {
            Toggle("无痕播放与搜索", isOn: $hidden)
            SettingsNote("无痕时暂停本机历史、离线续播记录、搜索记录与联想、自动保存评论、进度同步、会话恢复及系统索引。仍会向站点请求播放内容。")
            Toggle("将播放进度同步至哔哩哔哩", isOn: $sync).disabled(hidden)
            Picker("云端历史的默认分类", selection: $history) {
                ForEach(HistoryKind.allCases) { Text($0.title).tag($0.rawValue) }
            }.onChange(of: history) { library.applyLibraryDefaults(.history) }
            if let profile = library.historyProfile {
                LabeledContent("云端历史 · " + profile.name) { CloudHistoryControl(library: library) }
                if let error = library.historyStatusError { SettingsNote(error) }
                SettingsNote("暂停云端历史会影响同一账号的其他设备，和本机无痕开关相互独立。")
            }
        }
        Section("本机资料库") {
            Toggle("按账号分开保存资料", isOn: Binding(get: { separate }, set: { _ in changing.wrappedValue = true })).id("isolation")
                .disabled(library.switching || cache.busy)
                .confirmationDialog(separate ? "切回此 Mac 的共享资料库？" : "为每个账号启用独立资料库？",
                                    isPresented: changing.projectedValue, titleVisibility: .visible) {
                    Button("切换资料库") { if !cache.busy { library.changeIsolation(!separate) } }
                } message: {
                    Text("将关闭播放窗口与相关面板，清空当前队列。原资料、下载和笔记保留在原库，不自动复制或合并。")
                }
            SettingsNote("分别保存书签、分组、笔记、本机历史、搜索、隐藏推荐和下载。当前使用" +
                         (library.localSuffix.isEmpty ? "共享资料库。" : "独立资料库 " + String(library.localSuffix.dropFirst()) + "。"))
            Toggle("允许 Spotlight 检索书签、离线视频和笔记", isOn: $spotlight)
            SettingsNote("开启后，当前资料库的标题、作者和笔记正文可出现在系统搜索中。关闭、切换资料库或启用无痕时移除本应用的资料索引。")
            if !index.status.isEmpty { SettingsNote(index.status) }
        }
    }
}

struct LaterSettings: View {
    @ObservedObject var library: Library
    @AppStorage("laterUnfinished") private var unfinished = false
    @AppStorage("laterAscending") private var ascending = false
    var body: some View {
        Section("稍后再看") {
            Toggle("默认只显示未看完的视频", isOn: $unfinished)
            Toggle("默认按最早添加优先排序", isOn: $ascending)
        }.onChange(of: [unfinished, ascending]) { library.applyLibraryDefaults(.later) }
    }
}
