import Foundation

/// Normalized positions. Advanced text uses a 672 × 438 stage; BAS uses percentages.
struct BarrageMotion: Hashable {
    struct Container: Hashable {
        var x: Double
        var y: Double
        var dx: Double
        var dy: Double
        var angle: Double
        var scale: Double
        var anchorX: Double
        var anchorY: Double
        var width: Double?
        var height: Double?
    }
    struct Frame: Hashable {
        var t = 0.0
        var x = 0.0
        var y = 0.0
        var opacity = 1.0
        var scale = 1.0
        var angle = 0.0
        var tilt = 0.0
        var pitch = 0.0
        var dx = 0.0
        var dy = 0.0
        var color: Int?
        var stroke: Int?
        var line = 0.0
        var fillAlpha = 1.0
        var strokeAlpha = 1.0
        var background: Int?
        var backgroundAlpha = 1.0
        var parents = [Container]()
    }
    var frames: [Frame]
    var size: Double
    var anchorX = 0.0
    var anchorY = 0.0
    var shadow = true
    var path: String?
    var viewBox = [Double]()
    var width: Double?
    var height: Double?
    var relativeFont: Double?
    var family = ""
    var bold = false
    var button = false
    var destination: BASDestination?
    var layer = 0.0
    var node = ""
    var duration: Double { frames.last?.t ?? 0 }
    static let maxDuration = 60.0

    static func points(for item: Bullet, font: Double) -> [Bullet] {
        if item.mode == 7 { return legacy(item, font: font).map { [$0] } ?? [] }
        if item.mode == 9 { return bas(item) }
        var standard = item
        if font == 18 { standard.fontSize = 18 }
        return [standard]
    }

    private static func legacy(_ item: Bullet, font: Double) -> Bullet? {
        guard item.text.utf8.count <= 16384,
            let fields = try? JSONSerialization.jsonObject(with: Data(item.text.utf8)) as? [Any],
            fields.count >= 5, let title = fields[4] as? String, !title.isEmpty
        else { return nil }
        func field(_ i: Int) -> String { fields.indices.contains(i) ? String(describing: fields[i]) : "" }
        func number(_ i: Int, _ fallback: Double) -> Double {
            guard let n = Double(field(i)), n.isFinite else { return fallback }
            return n
        }
        func unit(_ n: Double, _ axis: Double) -> Double {
            min(8, max(-8, abs(n) <= 1 ? n : n / axis))
        }
        let alphas = field(2).split(separator: "-").compactMap { Double($0) }.filter(\.isFinite).map {
            min(1, max(0, $0))
        }
        let end = min(maxDuration, max(0.05, number(3, 4.5)))
        let delay = min(end, max(0, number(10, 0) / 1000))
        let travel = min(end - delay, max(0.001, number(9, end * 1000) / 1000))
        let x = number(0, 0)
        let y = number(1, 0)
        var start = Frame(
            x: unit(x, 672), y: unit(y, 438), opacity: alphas.first ?? 1,
            angle: number(5, 0).truncatingRemainder(dividingBy: 360),
            tilt: number(6, 0).truncatingRemainder(dividingBy: 360))
        var frames = [start]
        if delay > 0 {
            start.t = delay
            frames.append(start)
        }
        let path = field(14).split(whereSeparator: { "MLml".contains($0) }).prefix(128).compactMap {
            point -> (Double, Double)? in
            let numbers = point.split(separator: ",")
            guard numbers.count == 2, let a = Double(numbers[0]), let b = Double(numbers[1]), a.isFinite && b.isFinite
            else { return nil }
            return (unit(a, 672), unit(b, 438))
        }
        let targets = path.isEmpty ? [(unit(number(7, x), 672), unit(number(8, y), 438))] : Array(path.dropFirst())
        if travel > 0 {
            for (index, target) in targets.enumerated() {
                start.x = target.0
                start.y = target.1
                start.t = delay + travel * Double(index + 1) / Double(targets.count)
                frames.append(start)
            }
        }
        if start.t < end {
            start.t = end
            frames.append(start)
        }
        if let a = alphas.first, let b = alphas.last {
            for i in frames.indices { frames[i].opacity = a + (b - a) * frames[i].t / end }
        }
        var result = item
        result.text = String(title.prefix(512))
        result.motion = BarrageMotion(
            frames: frames, size: min(110, max(8, font)), shadow: !["0", "false"].contains(field(11)))
        return result
    }
}
