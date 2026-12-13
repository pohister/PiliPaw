import AppKit
import QuartzCore

@main struct BarrageAnimation {
    @MainActor static func main() async {
        do {
            try await render()
        } catch {
            print("FAILED", error.localizedDescription)
            exit(1)
        }
    }

    @MainActor static func render() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 40, y: 40, width: 800, height: 400)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let view = BulletView(frame: frame)
        window.contentView = view
        window.title = "PiliPlus · 逆向与高级弹幕运动验证"
        window.backgroundColor = .darkGray
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let raw = #"""
            <i><d p="0,6,25,16777215">逆向弹幕</d>
            <d p="0,7,25,16777215">[0.25,0.5,"1-1",5,"高级弹幕",0,0,0.75,0.5,5000,0]</d>
            <d p="0,9,25,16777215">def text x {content="BAS" x=10% y=75%} set x {x=80%} 5s</d></i>
            """#
        let entries = try DanmakuParser.parse(Data(raw.utf8))
        var timeline = MediaTimeline()
        func push(_ t: Double, speed: Double, hidden: Set<Int> = []) {
            let style = BulletStyle(
                size: 20, duration: 7, coverage: 1, hiddenModes: hidden, merge: false, blocked: [])
            timeline.sample(position: t, at: CACurrentMediaTime(), speed: speed)
            view.apply(BulletSurface(entries: entries, timeline: timeline, preview: nil, opacity: 1, style: style))
            CATransaction.flush()
        }
        func positions() -> [String: CGFloat] {
            var result = [String: CGFloat]()
            for sub in view.layer?.sublayers?.first?.sublayers ?? [] {
                if let text = (sub as? CATextLayer)?.string as? NSAttributedString,
                    let shown = sub.presentation(), shown.opacity > 0.5
                {
                    result[text.string] = shown.position.x
                }
            }
            return result
        }
        push(0.6, speed: 3)
        try await Task.sleep(for: .milliseconds(80))
        let start = positions()
        try await Task.sleep(for: .milliseconds(250))
        let end = positions()
        guard start.count == 3, end.count == 3, start.allSatisfy({ (end[$0.key] ?? 0) - $0.value > 20 })
        else { throw ClientError("3 倍速位移异常 \(start) → \(end)") }
        push(1.5, speed: 0)
        try await Task.sleep(for: .milliseconds(100))
        let frozen = positions()
        try await Task.sleep(for: .milliseconds(125))
        guard frozen.count == 3, frozen == positions() else { throw ClientError("暂停漂移") }
        push(2, speed: 0, hidden: [7, 9])
        try await Task.sleep(for: .milliseconds(80))
        guard positions().count == 1, positions()["逆向弹幕"] != nil else { throw ClientError("模式过滤失败") }
        print("PASS · 3× reverse and animated DM, pause, filters", start, end)
        let scene = #"""
            def group parent {x=10% y=20%}
            def path icon {d="M0 0 H100 V100 H0 Z" viewBox="0 0 100 100" fillColor=0xff0000 width=40 height=40 parent=parent}
            def text label {content="按钮文字" color=0x0000ff parent=parent y=80}
            set parent {x=60%} 2s
            set icon {fillColor=0x00ff00} 2s
            set label {color=0xffffff} 2s
            """#
        let items = BarrageMotion.points(
            for: Bullet(start: 0, text: scene, color: 0xffffff, lane: 0, mode: 9), font: 25)
        let style = BulletStyle(size: 25, duration: 7, coverage: 1, hiddenModes: [], merge: true, blocked: [])
        view.apply(BulletSurface(entries: items, timeline: timeline, preview: 1, opacity: 1, style: style))
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(90))
        guard let track = view.layer?.sublayers?.first, track.sublayers?.count == 2,
            let icon = track.sublayers?.first?.presentation(),
            abs(icon.position.x - 280) < 1, abs(icon.position.y - 320) < 1,
            let shape = icon.sublayers?.first as? CAShapeLayer, let fill = shape.fillColor,
            let color = NSColor(cgColor: fill)?.usingColorSpace(.sRGB), color.greenComponent > 0.25,
            color.redComponent > 0.25,
            view.item(at: CGPoint(x: 300, y: 100))?.motion?.node == "icon"
        else { throw ClientError("BAS 分组、矢量颜色或点击命中失败") }
        print("PASS · BAS shape, grouped movement, interpolated color and hit test")
    }
}
