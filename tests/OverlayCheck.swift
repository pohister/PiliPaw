import AppKit
import QuartzCore

@main struct OverlayCheck {
    static func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw ClientError(message) }
    }
    @MainActor static func main() async {
        do {
            for speed in [1.0, 3.0] { try simulate(speed) }
            try await render()
            print("PASS")
        } catch {
            print("FAILED", error.localizedDescription)
            exit(1)
        }
    }

    static func simulate(_ speed: Double) throws {
        var timeline = MediaTimeline()
        var oldAnchor = 0.0
        var oldMedia = 0.0
        var lastOld = 0.0
        var lastNew = 0.0
        var oldBacksteps = 0
        var newBacksteps = 0
        var worst = 0.0
        for frame in 0...1200 {
            let now = Double(frame) / 120
            if frame % 15 == 0 {
                let delay = [0, 0.012, 0.033, 0.006, 0.018][frame / 15 % 5]
                let sample = floor((now - delay) * speed * 30) / 30
                oldAnchor = now
                oldMedia = sample
                timeline.sample(position: sample, at: now - delay, speed: speed)
            }
            let old = oldMedia + (now - oldAnchor) * speed
            let current = timeline.value(at: now)
            if old < lastOld - 0.00001 { oldBacksteps += 1 }
            if current < lastNew - 0.00001 { newBacksteps += 1 }
            worst = max(worst, abs(current - speed * now))
            lastOld = old
            lastNew = current
        }
        print(
            "rate", speed, "simulated callback jitter, backward steps before/after", oldBacksteps, newBacksteps,
            "max phase error", worst)
        try require(oldBacksteps > 0 && newBacksteps == 0 && worst < 0.05, "弹幕时钟抖动")
        timeline.sample(position: speed * 10, at: 10.125, speed: 0)
        let held = timeline.value(at: 10.125)
        timeline.sample(position: speed * 10 + 0.01, at: 10.25, speed: 0)
        timeline.sample(position: speed * 10 + 0.01, at: 10.375, speed: speed)
        try require(timeline.value(at: 10.375) >= held, "缓存结束时倒退")
        timeline.sample(position: 5, at: 11, speed: 0)
        try require(timeline.value(at: 14) == 5, "暂停时仍在前进")
        timeline.sample(position: 28, at: 14, speed: 0)
        timeline.sample(position: 28, at: 15, speed: speed)
        try require(timeline.value(at: 16) == 28 + speed, "暂停跳转或恢复失败")
    }

    @MainActor static func render() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 40, y: 40, width: 800, height: 400)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let view = BulletView(frame: frame)
        window.contentView = view
        window.title = "PiliPlus · 弹幕运动检查"
        window.backgroundColor = .darkGray
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let style = BulletStyle(size: 20, duration: 7, coverage: 1, hiddenModes: [], merge: true, blocked: ["过滤"])
        let xml = "<i><d p=\"0,1,25,16777215\">弹幕平滑测试</d><d p=\"0,1,25,1\">过滤词</d></i>"
        let entries = try DanmakuParser.parse(Data(xml.utf8))
        var timeline = MediaTimeline()
        func push(_ time: Double, _ rate: Double) {
            timeline.sample(position: time, at: CACurrentMediaTime(), speed: rate)
            view.apply(
                BulletSurface(
                    entries: entries, timeline: timeline, preview: nil, opacity: 1, style: style))
            CATransaction.flush()
        }
        func sample() throws -> CGFloat {
            guard let track = view.layer?.sublayers?.first, let bullets = track.sublayers, bullets.count == 1,
                let layer = bullets.first?.presentation(), layer.opacity > 0.5
            else { throw ClientError("弹幕未显示") }
            return layer.position.x
        }
        // Match NSViewRepresentable.makeNSView, where the first update can
        // precede the first nonzero layout or a seek can occur while hidden.
        let pending = BulletView(frame: .zero)
        var first = MediaTimeline()
        func mount(_ time: Double) {
            pending.frame = .zero
            first.sample(position: time, at: CACurrentMediaTime(), speed: 3, seek: true)
            pending.apply(BulletSurface(entries: entries, timeline: first, preview: nil, opacity: 1, style: style))
            pending.frame = NSRect(origin: .zero, size: frame.size)
            pending.layout()
        }
        mount(0.4)
        let track = pending.layer?.sublayers?.first
        print("Zero-size mount → layout at 0.4s", "time offset", track?.timeOffset ?? -1,
              "rendered rows", track?.sublayers?.count ?? 0)
        try require(track?.sublayers?.count == 1, "首帧布局前收到弹幕应在取得画面尺寸后显示")
        mount(50)
        try require(track?.sublayers?.isEmpty != false, "跳转后残留了已过期的弹幕")
        mount(0.6)
        try require(track?.sublayers?.count == 1, "隐藏期间向前跳转后弹幕未恢复")
        let start = CACurrentMediaTime()
        push(0.6, 3)
        var trajectory = [CGFloat]()
        for i in 0..<60 {
            try await Task.sleep(nanoseconds: 12_000_000)
            if i % 10 == 0 { push(0.6 + floor((CACurrentMediaTime() - start) * 90) / 30, 3) }
            trajectory.append(try sample())
        }
        let backsteps = zip(trajectory, trajectory.dropFirst()).filter { $1 > $0 + 0.05 }.count
        print(
            "Core Animation 3x", trajectory.count, "samples", trajectory.first!, trajectory.last!, "backsteps",
            backsteps)
        try require(backsteps == 0 && trajectory.first! - trajectory.last! > 150, "渲染位置反向或停止")
        push(1.5, 0)
        try await Task.sleep(nanoseconds: 120_000_000)
        let paused = try sample()
        try await Task.sleep(nanoseconds: 150_000_000)
        try require(abs(paused - (try sample())) < 0.01, "静止状态漂移")
    }
}
