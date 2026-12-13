import AppKit
import QuartzCore

@main struct BarrageHitCheck {
    @MainActor static func main() async {
        do {
            try await verify()
        } catch {
            print("FAILED", error.localizedDescription)
            exit(1)
        }
    }

    @MainActor static func verify() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 40, y: 40, width: 800, height: 400)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let view = BulletView(frame: frame)
        window.contentView = view
        window.title = "PiliPlus · 弹幕命中与悬停验证"
        window.backgroundColor = .darkGray
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let entries = [
            Bullet(start: 0, text: "单条悬停", color: 0xffffff, lane: 1, mode: 1),
            Bullet(start: 0, text: "继续运动", color: 0xffffff, lane: 2, mode: 1),
        ]
        var timeline = MediaTimeline()
        let target = BulletHitTarget()
        timeline.sample(position: 1.4, at: CACurrentMediaTime(), speed: 3)
        let style = BulletStyle(size: 20, duration: 7, coverage: 1, hiddenModes: [], merge: false, blocked: [])
        view.apply(
            BulletSurface(
                entries: entries, timeline: timeline, preview: nil, opacity: 1, style: style, target: target,
                hover: true))
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(80))
        func point(_ i: Int) throws -> CGPoint {
            guard let layer = view.layer?.sublayers?.first?.sublayers?[i].presentation()
            else { throw ClientError("未显示弹幕") }
            return CGPoint(x: layer.position.x, y: 400 - layer.position.y)
        }
        let hit = try point(0)
        let second = try point(1)
        guard target.view === view, view.item(at: hit) == entries[0], view.item(at: second) == entries[1],
            view.item(at: CGPoint(x: 300, y: 260)) == nil
        else { throw ClientError("未按实际画面命中 \(hit) \(second)") }
        target.press(at: second)
        target.release()
        view.hover(at: hit)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(80))
        let x = try point(0).x
        try await Task.sleep(for: .milliseconds(120))
        guard try abs(point(0).x - x) < 0.1, try point(1).x < second.x - 20 else { throw ClientError("悬停影响其他弹幕") }
        guard view.item(at: second) == nil, target.tapped(at: second) == entries[1] else {
            throw ClientError("单击等待双击时丢失目标")
        }
        view.hover(at: nil)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(90))
        guard try point(0).x < x - 20 else { throw ClientError("离开悬停后未恢复") }
        let scene =
            #"def button control {text="定位" x=25% y=25% width=120 height=40 duration=2m target = seek { time=1m15s }}"#
        let nodes = BarrageMotion.points(
            for: Bullet(start: 0, text: scene, color: 0xffffff, lane: 0, mode: 9), font: 25)
        func show(_ at: Double, _ items: [Bullet], _ options: BulletStyle) async throws {
            view.apply(
                BulletSurface(
                    entries: items, timeline: timeline, preview: at, opacity: 1, style: options, target: target))
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(60))
        }
        let spot = CGPoint(x: 220, y: 120)
        try await show(90, nodes, style)
        guard view.item(at: spot)?.motion?.destination == .seek(75) else { throw ClientError("长动画未命中") }
        try await show(121, nodes, style)
        guard view.item(at: spot) == nil else { throw ClientError("长动画未移除") }
        try await show(6, nodes, style)
        guard view.item(at: spot)?.motion?.destination == .seek(75) else { throw ClientError("回退后未重新命中") }
        var swap = nodes
        swap[0].text = "全新"
        swap[0].motion?.destination = .seek(7)
        try await show(6, swap, style)
        guard view.item(at: spot)?.motion?.destination == .seek(7) else { throw ClientError("替换池仍命中旧目标") }
        let hidden = BulletStyle(size: 20, duration: 7, coverage: 1, hiddenModes: [9], merge: false, blocked: [])
        try await show(6, swap, hidden)
        guard view.item(at: spot) == nil else { throw ClientError("隐藏后仍可命中") }
        let transparent = scene.replacingOccurrences(of: "target =", with: "fillAlpha=0 textAlpha=0 target =")
        try await show(
            6,
            BarrageMotion.points(
                for: Bullet(start: 0, text: transparent, color: 0xffffff, lane: 0, mode: 9), font: 25), style)
        guard view.item(at: spot) == nil else { throw ClientError("透明按钮不应拦截播放手势") }
        print("PASS · BAS button destination, 120 s visibility, expiry, rewind, replacement, hiding and transparency")
        print("PASS · 3× hit test, blank pass-through, isolated hover, resume")
    }
}
