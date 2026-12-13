import AppKit
import QuartzCore

/// Exercise the same CA update path with a deterministic dense pool. No
/// media, account, application launch or display refresh timing is required.
@main struct BarrageLoad {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let count = 16000
        var raw: [Bullet] = []
        for i in 0..<count {
            raw.append(
                Bullet(
                    start: Double(i) / 80, text: "弹幕 \(i % 216) / \(i)", color: 0xffffff,
                    lane: 0, mode: i % 61 == 0 ? 6 : 1, id: String(i)))
        }
        let entries = Bullet.placed(raw)
        let view = BulletView(frame: NSRect(x: 0, y: 0, width: 1280, height: 720))
        let style = BulletStyle(
            size: 20, duration: 7, coverage: 1, hiddenModes: [], merge: true,
            blocked: (0..<32).map { "屏蔽词\($0)" }, patterns: [FilterPattern("广告|匹配测试")])
        var samples = [Double]()
        var peak = 0
        var timeline = MediaTimeline()
        for i in 0..<260 {
            try autoreleasepool {
                timeline.sample(position: 60 + Double(i) / 4, at: CACurrentMediaTime(), speed: 3)
                let input = BulletSurface(
                    entries: entries, timeline: timeline, preview: nil, opacity: 1, style: style)
                let now = CACurrentMediaTime()
                view.apply(input)
                let elapsed = (CACurrentMediaTime() - now) * 1000
                if i >= 20 { samples.append(elapsed) }
                guard let shown = view.layer?.sublayers?.first?.sublayers?.count, shown > 0, shown < 128 else {
                    throw ClientError("异常弹幕渲染数量")
                }
                peak = max(peak, shown)
            }
        }
        samples.sort()
        print("PASS · dense 3x, \(count) rows, peak \(peak) visible, \(samples.count) CA updates")
        print(
            String(
                format: "median %.4f ms, p95 %.4f ms, total %.3f ms", samples[samples.count / 2],
                samples[samples.count * 95 / 100], samples.reduce(0, +)))
    }
}
