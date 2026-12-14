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
// The last player can outlive the main SwiftUI window.
@MainActor private final class NativeDelegate: NSObject, NSApplicationDelegate {
    weak var library: Library?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        guard let library else { return }
        library.saveSession()
        CastSession.shared.close()
        for session in library.presentation.players { session.close() }
    }
}

struct NativeApp: App {
    @NSApplicationDelegateAdaptor(NativeDelegate.self) private var delegate
    @StateObject private var library = Library()
    @AppStorage("nativeTheme") var theme = "system"
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    private var scheme: ColorScheme? { theme == "dark" ? .dark : theme == "light" ? .light : nil }
    var body: some Scene {
        Window("PiliPaw", id: "main") {
            Shell(library: library).modifier(SocialNotificationMonitor(library: library)).preferredColorScheme(scheme)
                .frame(minWidth: 860, minHeight: 550)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .onAppear { delegate.library = library }
        }
        .defaultSize(width: 1260, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开本地视频…") { library.localFile() }.keyboardShortcut("o")
                Button("打开剪贴板中的哔哩哔哩链接或编号") {
                    guard let text = NSPasteboard.general.string(forType: .string), library.openLink(text) else {
                        library.flash("剪贴板中没有可打开的哔哩哔哩链接或编号")
                        return
                    }
                }.keyboardShortcut("v", modifiers: [.command, .shift])
            }
            NavigationCommands(library: library)
            PlaybackCommands(library: library, presentation: library.presentation)
        }
        Settings {
            Preferences(library: library).pointerControls().preferredColorScheme(scheme)
                .environment(\.locale, Locale(identifier: "zh_CN"))
        }.windowResizability(.contentSize).defaultSize(width: 894, height: 678)
        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarActions()
        } label: {
            // The system menu host cannot resolve our standalone SVG by name.
            Image(nsImage: NSImage(named: "PiliPawTemplate")!)
                .renderingMode(.template).accessibilityLabel("PiliPaw")
        }
    }
}

private struct MenuBarActions: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("显示主窗口") {
            NSApp.activate()
            openWindow(id: "main")
        }
        Button("设置…") {
            NSApp.activate()
            openSettings()
        }
        Divider()
        Button("退出 PiliPaw") { NSApp.terminate(nil) }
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
            Button("播放下一个", action: library.playNext).disabled(!library.hasNext)
            Button("播放队列") { library.show(.queue) }
            Button("开关弹幕") { session?.showBullets.toggle() }.keyboardShortcut(
                "d", modifiers: [.command, .shift]
            ).disabled(session == nil)
            Button("切换影院模式") { session?.toggleTheater() }.keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(session == nil)
            Button(session?.mini == true ? "退出迷你播放器" : "迷你播放器") { session?.toggleMini() }
                .disabled(session == nil || session?.fullScreen == true)
            Button("切换全屏") { if session?.mini == true { session?.toggleMini() } else { NSApp.keyWindow?.toggleFullScreen(nil) } }
                .keyboardShortcut("f", modifiers: [.command, .control])
        }
    }
}

struct Shell: View {
    @ObservedObject var library: Library
    @FocusState private var searching: Bool
    @AppStorage("searchSuggestions") private var suggest = false
    @AppStorage("incognito") private var privateSearch = false
    @AppStorage("mediaKeys") private var mediaKeys = true
    @AppStorage("miniOnTop") private var onTop = true

    var body: some View {
        NavigationSplitView(columnVisibility: $library.columnVisibility) {
            Sidebar(library: library)
                .navigationSplitViewColumnWidth(min: 160, ideal: 194, max: 240)
        } detail: {
            // Keep the sidebar and the native glass toolbar outside the feed's hover styles.
            Feed(library: library)
                .pointerControls()
                .overlay { ShortcutHints(guide: library.presentation.shortcutGuide, kind: "main", library: library) }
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
                .searchSuggestions {
                    ForEach(library.suggestions, id: \.self) { term in
                        Text(term).searchCompletion(term)
                    }
                }
                .searchFocused($searching)
                .task(id: [library.search, String(suggest), String(privateSearch), String(searching), library.identity]) {
                    await library.updateSuggestions(enabled: searching && suggest && !privateSearch)
                }
                .onReceive(library.presentation.focusSearch) { toggle in
                    if toggle && searching { searching = false; library.search = "" }
                    else { searching = true }
                }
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
        .onChange(of: [mediaKeys, privateSearch], initial: true) { _, _ in
            library.mediaControls.configure(library, enabled: mediaKeys, incognito: privateSearch)
        }
        .onChange(of: onTop) { for player in library.presentation.players { player.updateMiniLevel() } }
        .overlay(alignment: .bottom) {
            if let text = library.notice {
                Text(text).font(.callout).padding(.horizontal, 18).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule).padding(.bottom, 22).onTapGesture { library.notice = nil }
            }
        }
        .background { SpotlightMonitor(library: library).id(library.localSuffix) }
        .background { WorkspacePresenter(library: library, presentation: library.presentation) }
        .childWindow("登录哔哩哔哩", isPresented: $library.showLogin) { LoginPanel(library: library) }
        .confirmationDialog("退出本机登录？", isPresented: $library.showSignOut) {
            Button("退出登录", role: .destructive) { Task { await library.signOut() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移除 PiliPaw 的网页登录状态，保留本机书签与观看历史。")
        }
    }
}

struct Sidebar: View {
    private static let browse: [SectionID] = [.home, .hot, .subscriptions, .live]
    private static let collection: [SectionID] = [.history, .later, .favorites, .saved, .downloads]
    static let destinations = browse + collection

    @AppStorage("showSidebarNames") var showNames = true
    @AppStorage("showCommandHints") private var showHints = true
    private var commandDown = State(initialValue: false)
    private var showShortcuts = State(initialValue: false)
    @ObservedObject var library: Library

    private func updateCommand(_ down: Bool) {
        guard commandDown.wrappedValue != down else { return }
        commandDown.wrappedValue = down
        if !down { showShortcuts.wrappedValue = false }
    }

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
                        rows(SeasonCategory.all.map(\.section))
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
            .onReceive(library.presentation.commandHeld, perform: updateCommand)
            .onDisappear { updateCommand(false) }
            .task(id: commandDown.wrappedValue) {
                guard commandDown.wrappedValue else { return }
                do {
                    try await Task.sleep(for: .milliseconds(300))
                    if !Task.isCancelled && commandDown.wrappedValue { showShortcuts.wrappedValue = true }
                } catch is CancellationError {} catch { assertionFailure(error.localizedDescription) }
            }
            .navigationTitle("PiliPaw")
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
