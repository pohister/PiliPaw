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
        for (query, page) in ["倍速": SettingsPage.playback, "4k": .streams, "hdr": .streams, "直播 勋章": .live,
                              "时间戳": .subtitles, "UID": .bookmarks, "触控板": .input, "赞助": .skipping,
                              "Spotlight": .privacy, "下载目录": .downloads, "关键词": .posts, "WebDAV": .backups] {
            if !page.matches(query) { throw ClientError("搜索无结果 · " + query) }
        }
        try await Task.sleep(for: .milliseconds(380))
        guard let window = NSApp.windows.first(where: { $0.title == "设置检查" }), let root = window.contentView
        else { throw ClientError("未创建设置窗口") }
        let directory = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "out") ?? "test-results/1.0.0/settings", isDirectory: true)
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
        for (i, page) in SettingsPage.allCases.enumerated() {
            library.settingsPage = page
            try await snapshot(String(format: "%02d", i+1))
        }
        search.keyword = "倍速"
        try await snapshot("search-speed")
        search.keyword = "WebDAV"
        try await snapshot("search-webdav")
        search.keyword = ""
        window.setContentSize(NSSize(width: 790, height: 500))
        style.scheme = .dark
        for page in [SettingsPage.input, .bookmarks, .backups, .downloads] {
            library.settingsPage = page
            try await snapshot("compact-\(SettingsPage.allCases.firstIndex(of: page)! + 1)")
        }
        guard window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua else { throw ClientError("未切换到深色外观") }
        print("PASS 19 settings pages, search aliases, compact layout and dark appearance")
    }
}
