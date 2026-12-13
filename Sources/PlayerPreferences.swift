import SwiftUI

struct PlayerPreferences: View {
    @AppStorage("jumpInterval") private var interval = 10
    @AppStorage("pauseOnMinimize") private var pause = false
    @AppStorage("wheelVolume") private var wheel = true
    @AppStorage("keyboardControl") private var keyboard = true
    @AppStorage("doubleTapSeek") private var doubleTap = false
    @AppStorage("enableLongShowControl") private var longer = false
    @AppStorage("subtitlePreferenceV2") private var subtitle = 0
    @AppStorage("autoFullScreen") private var enter = false
    @AppStorage("autoExitFullScreen") private var leave = false
    var body: some View {
        Section("播放操作") {
            Stepper("快进与快退 \(interval) 秒", value: $interval, in: 1...120).pointerHighlight()
            Toggle("双击画面左右两侧快退与快进", isOn: $doubleTap)
            Toggle("在画面上滚动调节播放器音量", isOn: $wheel)
            Toggle("用键盘控制播放", isOn: $keyboard)
            Text("空格播放或暂停，← 快退，→ 快进，按住 → 临时 3 倍速。F 切换全屏，⇧F 或右键切换窗口内全屏。按住 ⌘ 查看更多快捷键。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("最小化时暂停，恢复窗口时继续", isOn: $pause)
            Toggle("播放控件延长显示至 30 秒", isOn: $longer)
            Toggle("开始播放时自动全屏", isOn: $enter)
            Toggle("播放结束时退出全屏", isOn: $leave)
            Picker("自动启用字幕", selection: $subtitle) {
                Text("关闭").tag(0)
                Text("优先人工字幕").tag(1)
                Text("仅人工字幕").tag(2)
                Text("仅静音时允许 AI 字幕").tag(3)
            }.pointerHighlight()
        }
    }
}

struct DisplayAndCachePreferences: View {
    @AppStorage("alwaysExpandIntroPanel") private var intro = false
    @AppStorage("showRelatedVideo") private var related = true
    @AppStorage("showSidebarNames") private var names = true
    @AppStorage("coverResolution") private var resolution = 1
    @AppStorage("cacheDanmaku") private var comments = true
    @AppStorage("cacheSubtitles") private var subtitles = true
    var body: some View {
        Section("浏览与离线缓存") {
            Toggle("侧栏显示栏目名称", isOn: $names)
            Toggle("默认展开视频简介", isOn: $intro)
            Toggle("视频页显示相关推荐", isOn: $related)
            Picker("视频封面分辨率", selection: $resolution) {
                Text("节省流量").tag(0)
                Text("标准").tag(1)
                Text("高清").tag(2)
            }.pointerHighlight()
            Toggle("下载视频时保存弹幕", isOn: $comments)
            Toggle("下载视频时保存字幕与章节", isOn: $subtitles)
        }
    }
}

struct NavigationLabelStyle: LabelStyle {
    var showTitle: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.frame(width: 20, alignment: .center)
            if showTitle {
                configuration.title.lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: showTitle ? .leading : .center)
    }
}

struct PlayerSurfaceInput: NSViewRepresentable {
    let player: Playback
    let wheel: Bool
    final class Region: NSView {
        var monitor: Any?
        var wheel = false
        var rightPressed = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Region {
        let region = Region()
        region.monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .rightMouseDown, .rightMouseUp]) {
            [weak region, weak player] event in
            guard let region, let player, let window = region.window else { return event }
            let inside = window === event.window && window.attachedSheet == nil
                && player.canUseSurface && region.visibleRect.contains(region.convert(event.locationInWindow, from: nil))
            // Commit on release so a cancelled press or drag outside never
            // changes the window while AppKit is tracking the mouse.
            if event.type == .rightMouseDown {
                region.rightPressed = inside
                return inside ? nil : event
            }
            if event.type == .rightMouseUp {
                guard region.rightPressed else { return event }
                region.rightPressed = false
                if inside { player.togglePresentation(inWindow: true) }
                return nil
            }
            guard window.isKeyWindow, event.window === window else { return event }
            guard window.attachedSheet == nil,
                  event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty else {
                player.cancelSlide()
                player.input.pinch = nil
                return event
            }
            let handled = event.type == .magnify ? player.pinchVideo(event, inside: inside)
                : player.slideVideo(event, inside: inside, wheel: region.wheel)
            return handled ? nil : event
        }
        return region
    }
    func updateNSView(_ view: Region, context: Context) { view.wheel = wheel }
    static func dismantleNSView(_ view: Region, coordinator: ()) {
        if let monitor = view.monitor {
            NSEvent.removeMonitor(monitor)
            view.monitor = nil
        }
    }
}

extension Subtitle {
    static func preferred(_ tracks: [Subtitle], mode: Int, muted: Bool) -> Subtitle? {
        guard mode != 0 else { return nil }
        if let manual = tracks.first(where: { !$0.generated }) { return manual }
        return mode == 1 || (mode == 3 && muted) ? tracks.first : nil
    }
}
