import SwiftUI

// Observe the modifier without claiming key events. A short tap followed by
// a held Command shows the guide until release, including during shortcuts.
@MainActor final class ShortcutGuide: ObservableObject {
    @Published private(set) var visible = false
    private var pressed: TimeInterval?
    private var tapped: TimeInterval?
    private var hold: Task<Void, Never>?

    func reset() {
        pressed = nil
        tapped = nil
        hold?.cancel()
        hold = nil
        if visible { visible = false }
    }

    func handle(_ event: NSEvent) {
        if event.type == .keyUp { return }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control, .function])
        if visible {
            if !flags.contains(.command) { reset() }
            return
        }
        guard event.type == .flagsChanged, event.keyCode == 54 || event.keyCode == 55 else {
            if pressed != nil || tapped != nil || hold != nil { reset() }
            return
        }
        let time = event.timestamp
        if flags == .command, pressed == nil, hold == nil {
            if let last = tapped, time - last <= NSEvent.doubleClickInterval {
                tapped = nil
                hold = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(300)) }
                    catch is CancellationError { return }
                    catch { assertionFailure(error.localizedDescription); return }
                    guard !Task.isCancelled,
                          UserDefaults.standard.object(forKey: "showCommandHints") as? Bool != false else { return }
                    self?.visible = true
                }
            } else {
                tapped = nil
                pressed = time
            }
        } else if flags.isEmpty, let start = pressed, time - start < 0.3 {
            pressed = nil
            tapped = time
        } else {
            reset()
        }
    }
}

struct ShortcutHints: View {
    @ObservedObject var guide: ShortcutGuide
    let kind: String
    weak var library: Library?
    weak var panel: ReadingPanel?
    @AppStorage("showCommandHints") private var enabled = true
    @Environment(\.appearsActive) private var active

    private typealias Hint = (String, String)
    private func binding(_ key: BrowseKey, _ title: String? = nil) -> Hint {
        (key.label, title ?? key.spec.0)
    }
    private var hints: [Hint] {
        let edges = [binding(.top), binding(.bottom)]
        let zoom = [binding(.larger), binding(.smaller), binding(.reset)]
        let comments = [binding(.previousComment), binding(.nextComment)]
        let search = [binding(.find), binding(.global)]
        let window = [("Esc", "返回"), ("⌘W", "关闭窗口")]
        let grid = [
            ([BrowseKey.left, .up, .down, .right].map(\.label).joined(separator: " "), "选择视频"),
            binding(.open), binding(.preview)
        ] + zoom
        if kind == "main", let library {
            var items = search + [binding(.back), binding(.forward), ("⌘R", "刷新")] + edges
            if !library.items.isEmpty {
                if library.selecting {
                    items += [binding(.selectAll), binding(.remove), (BrowseKey.preview.label, "切换选中"), ("Esc", "退出多选")]
                } else {
                    items += grid
                }
            }
            return items
        }
        var items: [Hint] = []
        switch kind {
        case "gallery":
            items = [binding(.left, "上一张"), binding(.right, "下一张")] + zoom +
                [binding(.copyImage), binding(.saveImage)]
        case "playback":
            if UserDefaults.standard.object(forKey: "keyboardControl") as? Bool != false {
                items = [("空格", "播放或暂停"), ("F / ⇧F", "全屏 / 窗口内全屏"), ("↑ ↓", "音量"),
                         ("M", "静音"), ("P", "画中画"), ("L", "全屏或画中画锁定"),
                         ("S", "全屏截图"), ("D", "弹幕"), ("↩", "跳过片段或发弹幕")]
                if panel?.player?.video.live == true { items += [("Q / R", "刷新直播")] }
                else {
                    items += [("← →", "快退 / 快进"), ("按住 ←", "后退预览"), ("按住 →", "临时倍速"),
                              (",  .", "调整倍速"), ("⇧1 / ⇧2", "一倍 / 两倍")]
                    if panel?.player?.local != true {
                        items += [("[  ]", "上一集 / 下一集"), ("Q", "点赞"), ("长按 Q / R", "三连"),
                                  ("W", "投币"), ("E", "快速收藏"), ("T / V", "稍后再看"), ("G", "关注")]
                    }
                }
            }
            if panel?.player?.panel == .comments { items += comments }
        case "compose", "chat": items = [binding(.send)]
        case "thread", "dynamic", "comments": items = comments + edges
        default:
            if panel?.inputView(SearchAnchor.Target.self) != nil { items.append(binding(.find)) }
            if panel?.inputView(VideoScrollView.self) != nil { items += grid }
            if kind == "web" { items += [binding(.back), binding(.forward)] }
            items += edges
        }
        if panel?.refresh != nil { items.append(("⌘R", "刷新")) }
        return items + window
    }

    var body: some View {
        Color.clear
            .overlay {
                if enabled && guide.visible {
                    let rows = hints
                    GeometryReader { proxy in
                        let count = min(3, max(1, Int((proxy.size.width + 8) / 182)))
                        let columns = Array(repeating: GridItem(.flexible(), spacing: 22), count: count)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 7) {
                            ForEach(rows.indices, id: \.self) { index in
                                let item = rows[index]
                                HStack(spacing: 6) {
                                    Text(item.1).lineLimit(1).minimumScaleFactor(0.75)
                                    Spacer(minLength: 0)
                                    Text(item.0).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.75)
                                        .padding(.horizontal, 6).frame(height: 20)
                                        .background(.quaternary, in: .rect(cornerRadius: 5))
                                }
                            }
                        }
                        .font(.system(size: 12)).padding(16)
                        .frame(maxWidth: CGFloat(count) * 221)
                        .background {
                            RoundedRectangle(cornerRadius: 18).fill(.regularMaterial)
                                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                        }
                        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.12)) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }.padding(8)
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
            .onChange(of: active) { _, active in if !active { guide.reset() } }
            .onChange(of: enabled) { _, _ in guide.reset() }
    }
}
