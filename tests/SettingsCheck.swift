import AppKit
import SwiftUI

@main @MainActor struct SettingsCheck: App {
    @StateObject private var library = Library()
    @StateObject private var style = Presentation()
    @StateObject private var search = SheetState()
    private final class Presentation: ObservableObject {
        @Published var scheme = ColorScheme.light
    }
    var body: some Scene {
        Window("设置检查", id: "main") {
            Preferences(library: library, search: search)
                .pointerControls().preferredColorScheme(style.scheme)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .task {
                    do {
                        try await run()
                        exit(0)
                    } catch {
                        print("FAIL", error.localizedDescription)
                        exit(1)
                    }
                }
        }.windowResizability(.contentSize).defaultSize(width: 894, height: 678)
    }
    private func run() async throws {
        precondition(Bundle.main.bundleIdentifier != NativeRelease.bundleID)
        precondition(SettingsPage.groups.flatMap { $0.1 } == SettingsPage.allCases)
        for (query, page) in [
            "倍速": SettingsPage.playback, "4k": .streams, "hdr": .streams, "直播 勋章": .live,
            "时间戳": .subtitles, "字幕延迟": .subtitles, "自定义倍速": .playback, "下载位置": .downloads, "H.265": .streams,
            "文稿": .subtitles, "A-B": .playback, "WebVTT": .subtitles, "预解码": .network, "UID": .bookmarks, "触控板": .input, "赞助": .skipping,
            "Spotlight": .privacy, "下载目录": .downloads, "关键词": .posts, "WebDAV": .backups,
        ] {
            if !page.matches(query) { throw ClientError("搜索无结果 · " + query) }
        }
        for (query, page, block) in [
            ("无痕播放与搜索", SettingsPage.privacy, nil as String?),
            ("多窗口 内存", .network, "releasePausedVideo"),
            ("下滑刷新", .input, "keys"), ("下拉刷新", .input, "keys"),
            ("刷新指示器高度", .input, "keys"), ("刷新滑动距离", .input, "keys"),
            ("显示相关推荐", .general, "intro"), ("还原档位", .playback, "speed"),
            ("WebDAV 密码", .backups, "webdav"), ("直播 恢复前缓存", .network, "liveBuffer"),
            ("触控板 灵敏度", .input, "keys"), ("屏蔽复制视频简介的评论", .replies, "suppress"),
            ("自动载入可用的第二字幕", .subtitles, nil), ("重新扫描", .downloads, "files"),
            ("按账号分开保存资料", .privacy, "isolation"), ("播放结束时退出全屏", .playback, "window"),
            ("打开字幕全文时读取站点 AI 摘要与大纲", .subtitles, "notes")
        ] {
            guard page.matches(query), page.anchor(query) == block else {
                throw ClientError("设置未定位到目标区块 · " + query)
            }
        }
        try await Task.sleep(for: .milliseconds(380))
        guard let window = NSApp.windows.first(where: { $0.title == "设置检查" }), let root = window.contentView
        else { throw ClientError("未创建设置窗口") }
        let directory = URL(
            fileURLWithPath: UserDefaults.standard.string(forKey: "out") ?? "test-results/1.0.4/ui/settings",
            isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        print("Initial", root.bounds.size)
        func snapshot(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(180))
            root.layoutSubtreeIfNeeded()
            guard root.bounds.width >= 790, root.bounds.height >= 500, window.isVisible else {
                throw ClientError("无效的窗口尺寸或窗口不可见")
            }
            let file = directory.appendingPathComponent(name + ".png")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l\(window.windowNumber)", file.path]
            try process.run()
            while process.isRunning { try await Task.sleep(for: .milliseconds(12)) }
            guard process.terminationStatus == 0, NSImage(contentsOf: file) != nil else { throw ClientError("无法保存截图") }
            print(name, root.bounds.size)
        }
        window.setContentSize(NSSize(width: 894, height: 678))
        for (i, page) in SettingsPage.allCases.enumerated() {
            library.settingsPage = page
            try await snapshot(String(format: "%02d", i + 1))
        }
        func send(_ text: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) async throws {
            guard window.isKeyWindow, let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            else { throw ClientError("设置检查窗口没有键盘焦点") }
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(120))
        }
        func enterQuery(_ value: String) async throws {
            try await send("f", code: 3, modifiers: .command)
            guard let editor = window.firstResponder as? NSTextView else {
                throw ClientError("⌘F 未聚焦到搜索框 · " + value)
            }
            editor.selectAll(nil)
            editor.insertText(value, replacementRange: editor.selectedRange())
            try await Task.sleep(for: .milliseconds(120))
            guard search.keyword == value else { throw ClientError("搜索词未进入设置搜索框") }
        }
        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<100 {
            if NSApp.isActive && window.isKeyWindow { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        print("Keyboard target", NSApp.isActive, window.isKeyWindow)
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(100))
        try await enterQuery("连按两下")
        try await send("f", code: 3, modifiers: .command)
        guard search.keyword.isEmpty else { throw ClientError("第二次 ⌘F 没有清除设置搜索词") }
        guard !window.editingText else { throw ClientError("第二次 ⌘F 没有退出设置搜索") }
        print("PASS enter and exit settings search")
        try await enterQuery("倍速")
        try await send("\r", code: 36)
        guard library.settingsPage == .playback else { throw ClientError("回车没有选中播放设置") }
        try await snapshot("search-speed")
        try await enterQuery("WebDAV")
        try await send("\r", code: 36)
        guard library.settingsPage == .backups else { throw ClientError("回车没有选中备份设置") }
        try await snapshot("search-webdav")
        print("PASS keyboard focus, entering Chinese and English, Return selects matching settings")
        library.settingsPage = .bookmarks
        await Task.yield()
        guard search.keyword.isEmpty else { throw ClientError("外部设置入口被上次搜索挡住") }
        window.setContentSize(NSSize(width: 790, height: 500))
        style.scheme = .dark
        for page in [SettingsPage.input, .bookmarks, .backups, .downloads] {
            library.settingsPage = page
            try await snapshot("compact-\(SettingsPage.allCases.firstIndex(of: page)! + 1)")
        }
        guard window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua else {
            throw ClientError("未切换到深色外观")
        }
        print("PASS 19 settings pages, search aliases, compact layout and dark appearance")
    }
}
