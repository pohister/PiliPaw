import SwiftUI
import AppKit

// Use the same bindings in the key handler, the help overlay and Settings.
enum BrowseKey: String, CaseIterable, Identifiable {
    case find, global, back, forward, top, bottom, larger, smaller, reset
    case selectAll, remove, copyImage, saveImage, previousComment, nextComment, send
    case left, right, up, down, open, preview
    var id: String { rawValue }
    var preference: String { "shortcut." + rawValue }
    var spec: (String, String) {
        switch self {
        case .find: ("进入或退出搜索", "⌘F")
        case .global: ("全局搜索", "⌘L")
        case .back: ("后退", "⌘[")
        case .forward: ("前进", "⌘]")
        case .top: ("回到顶部", "⌘↑")
        case .bottom: ("已加载的末尾", "⌘↓")
        case .larger: ("放大", "⌘+")
        case .smaller: ("缩小", "⌘-")
        case .reset: ("还原大小", "⌘0")
        case .selectAll: ("全选已加载", "⌘A")
        case .remove: ("移除所选", "⌫")
        case .copyImage: ("复制图片", "⌘C")
        case .saveImage: ("保存图片", "⌘S")
        case .previousComment: ("上一条主评论", "⌥↑")
        case .nextComment: ("下一条主评论", "⌥↓")
        case .send: ("发送评论或私信", "⌘↩")
        case .left: ("向左或上一张图", "←")
        case .right: ("向右或下一张图", "→")
        case .up: ("向上", "↑")
        case .down: ("向下", "↓")
        case .open: ("打开视频", "↩")
        case .preview: ("预览视频", "空格")
        }
    }
    var label: String { UserDefaults.standard.string(forKey: preference) ?? spec.1 }

    static func available(_ chord: String, for key: Self) -> Bool {
        guard chord != key.spec.1 else { return true }
        guard chord.range(of: #"^⌃?⌥?⇧?⌘[A-Z]$"#, options: .regularExpression) != nil,
              !allCases.contains(where: { $0 != key && $0.spec.1 == chord }) else { return false }
        return !["⌘Q", "⌘W", "⌘R", "⌘V", "⌘O", "⌘Z", "⌘X", "⌘H", "⌘M", "⌘N",
                 "⇧⌘V", "⇧⌘D", "⇧⌘T", "⇧⌘Z", "⌃⌘F", "⌥⌘H", "⌥⌘W", "⌥⌘M"].contains(chord)
    }

    static func chord(_ event: NSEvent) -> String? {
        let flags = event.modifierFlags
        let key: String
        switch event.keyCode {
        case 123: key = "←"
        case 124: key = "→"
        case 125: key = "↓"
        case 126: key = "↑"
        case 36, 76: key = "↩"
        case 49: key = "空格"
        case 51, 117: key = "⌫"
        default:
            guard let raw = event.charactersIgnoringModifiers?.uppercased(), raw.count == 1 else { return nil }
            switch raw {
            case "=", "+": key = "+"
            case "-", "_": key = "-"
            case "[", "{": key = "["
            case "]", "}": key = "]"
            default: key = raw
            }
        }
        var prefix = ""
        if flags.contains(.control) { prefix += "⌃" }
        if flags.contains(.option) { prefix += "⌥" }
        if flags.contains(.shift) && key != "+" { prefix += "⇧" }
        if flags.contains(.command) { prefix += "⌘" }
        return prefix + key
    }

    @MainActor private static var bindings = activeBindings()
    private static func activeBindings() -> [String: Self] {
        Dictionary(allCases.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
    }
    @MainActor static func reload() { bindings = activeBindings() }
    @MainActor static func match(_ event: NSEvent) -> Self? {
        guard let chord = chord(event) else { return nil }
        return bindings[chord]
    }

    // The list, chat and comment responders share their normal event paths.
    func nativeEvent(_ event: NSEvent) -> NSEvent {
        guard Self.chord(event) != spec.1 else { return event }
        let code: UInt16, key: String, mods: NSEvent.ModifierFlags
        switch self {
        case .left: (code, key, mods) = (123, "\u{f702}", [])
        case .right: (code, key, mods) = (124, "\u{f703}", [])
        case .up, .previousComment: (code, key, mods) = (126, "\u{f700}", self == .up ? [] : .option)
        case .down, .nextComment: (code, key, mods) = (125, "\u{f701}", self == .down ? [] : .option)
        case .preview: (code, key, mods) = (49, " ", [])
        case .open, .send: (code, key, mods) = (36, "\r", self == .send ? .command : [])
        default: return event
        }
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: event.timestamp,
            windowNumber: event.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: event.isARepeat, keyCode: code) ?? event
    }
}

@MainActor private final class KeyRecorder: ObservableObject {
    @Published var recording: BrowseKey?
    @Published var error: String?
    private var monitor: Any?

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }
    func begin(_ action: BrowseKey) {
        let previous = recording
        stop()
        error = nil
        guard previous != action, let window = NSApp.keyWindow else { return }
        recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, event.window === window else { return event }
            if event.keyCode == 53 { stop(); return nil }
            guard !event.isARepeat, let chord = BrowseKey.chord(event) else { return nil }
            if chord == action.spec.1 {
                UserDefaults.standard.removeObject(forKey: action.preference)
            } else if let taken = BrowseKey.allCases.first(where: { $0 != action && ($0.label == chord || $0.spec.1 == chord) }) {
                error = "该组合已用于「\(taken.spec.0)」"
                return nil
            } else if !BrowseKey.available(chord, for: action) {
                error = "请选择未占用的 ⌘ 与英文字母组合，也可加 ⌥、⌃ 或 ⇧"
                return nil
            } else {
                UserDefaults.standard.set(chord, forKey: action.preference)
            }
            BrowseKey.reload()
            error = nil
            stop()
            return nil
        }
    }
}

struct InputPreferences: View {
    @AppStorage("trackpadActions") private var enabled = true
    @AppStorage("pullToRefresh") private var pullToRefresh = true
    @AppStorage("refreshDisplacement") private var refreshHeight = RefreshMetrics.defaultHeight
    @AppStorage("trackpadSensitivity") private var sensitivity = 1.0
    @AppStorage("showCommandHints") private var hints = true
    @StateObject private var recorder = KeyRecorder()
    var body: some View {
        Section("触控板与快捷键") {
            Toggle("启用滑动返回、切换、卡片操作和播放手势", isOn: $enabled).id("keys")
            HStack {
                Slider(value: $sensitivity, in: 0.5...2, step: 0.1) { Text("手势灵敏度") }
                Text(sensitivity, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }.disabled(!enabled)
            Toggle("在列表顶部下拉刷新", isOn: $pullToRefresh)
            let metrics = RefreshMetrics(height: refreshHeight)
            HStack {
                Slider(value: $refreshHeight, in: RefreshMetrics.heightRange, step: 10) { Text("刷新指示器高度") }
                Text(refreshHeight, format: .number).monospacedDigit()
            }.disabled(!pullToRefresh)
            Text("刷新滑动距离 \(metrics.extent, specifier: "%.1f") 点，拉到 \(metrics.trigger, specifier: "%.0f") 点后松手即可刷新。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("连按两下 ⌘，第二下按住显示窗口快捷键", isOn: $hints)
            Text("按住期间可继续使用 ⌘ 组合键，松开即收起。单次按住 ⌘ 仍显示侧栏数字键。").font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("自定义浏览快捷键") {
                Text("点击按键后输入新组合，Esc 取消。播放器沿用原版键位。").font(.caption)
                ForEach(BrowseKey.allCases) { key in
                    HStack {
                        Text(key.spec.0)
                        Spacer()
                        if recorder.recording == key, let message = recorder.error {
                            Text(message).font(.caption).foregroundStyle(.red)
                        }
                        Button(recorder.recording == key ? "等待输入…" : key.label) { recorder.begin(key) }
                            .monospacedDigit()
                        Button("还原") {
                            recorder.stop()
                            UserDefaults.standard.removeObject(forKey: key.preference)
                            BrowseKey.reload()
                        }.disabled(key.label == key.spec.1)
                    }
                }
            }
        }
        .onDisappear { recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in recorder.stop() }
    }
}
