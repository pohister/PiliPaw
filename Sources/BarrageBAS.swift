import CoreGraphics
import Foundation

extension BarrageMotion {
    static func bas(_ item: Bullet) -> [Bullet] {
        guard let script = try? BASScript(item.text) else { return [] }
        var scene = BASScene()
        return scene.compile(script, source: item)
    }
}

/// Compile once per received message, off the UI thread. Static property
/// changes are split into independently seekable intervals. Motion curves on
/// either side of a split are sampled against the original script time.
private struct BASScene {
    typealias Frame = BarrageMotion.Frame
    typealias Fields = [String: String]
    private var nodes = [String: Node]()
    private static let discrete: Set<String> = [
        "content", "text", "fontSize", "fontFamily", "bold", "fontWeight",
        "textShadow", "d", "viewBox", "width", "height", "anchorX", "anchorY",
    ]

    private struct Tween {
        let start: Double
        let end: Double
        let from: Double
        let to: Double
        let easing: String
        func value(_ t: Double, color: Bool) -> Double {
            if t >= end { return to }
            if t <= start { return from }
            let k = (t - start) / (end - start)
            let v: Double
            switch easing {
            case "ease-in": v = k * k
            case "ease-out": v = 1 - (1 - k) * (1 - k)
            case "ease", "ease-in-out": v = k * k * (3 - 2 * k)
            case "step-end": v = 0
            case "step-start": v = 1
            default: v = k
            }
            if !color { return from + (to - from) * v }
            var packed = 0
            for offset in [0, 8, 16] {
                let a = (Int(from) >> offset) & 255
                let b = (Int(to) >> offset) & 255
                packed |= Int((Double(a) + Double(b - a) * v).rounded()) << offset
            }
            return Double(packed)
        }
    }

    private struct Node {
        let kind: String
        let fields: Fields
        let parent: String?
        var tracks = [String: [Tween]]()
        var times: Set<Double> = [0]
        var duration: Double? { fields["duration"].flatMap(BASScript.time) }
        var discrete = [Double: Fields]()
        var targets = [Double: BASScript.TargetChange]()
        var height: Double? { BASScene.dimension(fields["height"]) }
        var width: Double? { BASScene.dimension(fields["width"]) }
        var anchorX: Double { BASScene.unit(fields["anchorX"]) }
        var anchorY: Double { BASScene.unit(fields["anchorY"]) }
        func value(_ key: String, _ t: Double) -> Double {
            if let tween = tracks[key]?.last(where: { $0.start <= t }) {
                return tween.value(t, color: key.hasSuffix("Color"))
            }
            switch key {
            case "scale", "alpha", "fillAlpha", "strokeAlpha", "textAlpha": return 1
            case "fillColor" where kind == "button": return Double(0x007ba8)
            case "textColor", "fillColor": return Double(0xffffff)
            default: return 0
            }
        }
        mutating func add(_ props: Fields, at start: Double, until end: Double, easing: String) {
            var updates = [String: Double]()
            for axis in ["x", "y"] {
                guard let raw = props[axis], let number = BASScene.number(raw) else { continue }
                updates[axis] = raw.hasSuffix("%") ? number / 100 : 0
                updates["d" + axis] = raw.hasSuffix("%") ? 0 : number
            }
            for key in [
                "rotateZ", "rotateY", "rotateX", "scale", "alpha", "fillAlpha", "strokeAlpha", "strokeWidth",
            ] {
                if let value = BASScene.number(props[key]) { updates[key] = value }
            }
            if let width = BASScene.number(props["borderWidth"]) { updates["strokeWidth"] = width }
            if let alpha = BASScene.number(props["borderAlpha"]) { updates["strokeAlpha"] = alpha }
            if let alpha = BASScene.number(props["textAlpha"]) { updates["textAlpha"] = alpha }
            updates["fillColor"] = BASScene.color(props["fillColor"] ?? props["color"])
            updates["textColor"] = BASScene.color(props["textColor"] ?? props["color"])
            updates["strokeColor"] = BASScene.color(props["borderColor"] ?? props["strokeColor"])
            for (key, next) in updates {
                let tween = Tween(start: start, end: end, from: value(key, start), to: next, easing: easing)
                tracks[key, default: []].append(tween)
            }
            times.insert(start)
            times.insert(end)
            if !easing.isEmpty && easing != "linear" && end > start {
                for n in 1..<12 { times.insert(start + (end - start) * Double(n) / 12) }
            }
        }

        func frame(_ time: Double) -> Frame {
            var f = Frame(
                t: time, x: value("x", time), y: value("y", time), opacity: max(0, min(1, value("alpha", time))),
                scale: max(0, min(10, value("scale", time))), angle: value("rotateZ", time),
                tilt: value("rotateY", time), pitch: value("rotateX", time),
                dx: value("dx", time), dy: value("dy", time))
            f.color = Int(value(kind == "path" ? "fillColor" : "textColor", time))
            if kind == "button" { f.background = Int(value("fillColor", time)) }
            f.stroke = Int(value("strokeColor", time))
            f.line = min(24, max(0, value("strokeWidth", time)))
            f.fillAlpha = max(0, min(1, value(kind == "button" ? "textAlpha" : "fillAlpha", time)))
            if kind == "button" { f.backgroundAlpha = max(0, min(1, value("fillAlpha", time))) }
            f.strokeAlpha = max(0, min(1, value("strokeAlpha", time)))
            return f
        }
    }
    private static func number(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let token = raw.hasSuffix("%") ? raw.dropLast() : raw.hasSuffix("px") ? raw.dropLast(2) : raw[...]
        guard let value = Double(token), value.isFinite else { return nil }
        return min(32000, max(-32000, value))
    }
    private static func unit(_ raw: String?) -> Double {
        guard let raw, let value = number(raw) else { return 0 }
        return min(1, max(0, raw.hasSuffix("%") ? value / 100 : value))
    }
    // A negative stored dimension is a fraction of the parent stage.
    private static func dimension(_ raw: String?) -> Double? {
        guard let raw, let size = number(raw), size > 0 else { return nil }
        return raw.hasSuffix("%") ? -min(4, size / 100) : min(4096, size)
    }
    private static func color(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let text = raw.lowercased()
        var hex = text.hasPrefix("0x") ? String(text.dropFirst(2)) : String(text.dropFirst())
        if text.hasPrefix("#") && hex.count == 3 {
            hex = hex.map { String(repeating: String($0), count: 2) }.joined()
        }
        let n = text.hasPrefix("0x") || text.hasPrefix("#") ? Int(hex, radix: 16) : Int(text)
        return n.map { Double($0 & 0xffffff) }
    }
    mutating func compile(_ script: BASScript, source: Bullet) -> [Bullet] {
        for declaration in script.definitions {
            let fields = declaration.fields
            var node = Node(kind: declaration.kind, fields: fields, parent: fields["parent"])
            node.add(fields, at: 0, until: 0, easing: "")
            nodes[declaration.name] = node
        }
        for move in script.moves.sorted(by: { $0.start < $1.start }) {
            nodes[move.name]?.add(move.fields, at: move.start, until: move.end, easing: move.easing)
            let styles = move.fields.filter { Self.discrete.contains($0.key) }
            let isButton = nodes[move.name]?.kind == "button"
            if let target = move.target, isButton {
                nodes[move.name]?.targets[move.start] = target
            }
            if !styles.isEmpty || (isButton && move.target != nil) {
                nodes[move.name]?.discrete[move.start, default: [:]].merge(styles) { $1 }
            }
        }
        var result = [Bullet]()
        var budget = 4096
        for declaration in script.definitions {
            let name = declaration.name
            guard let node = nodes[name], node.kind != "group" else { continue }
            var parents = [Node]()
            var id = node.parent
            var seen: Set<String> = [name]
            while let parent = id, let group = nodes[parent], parents.count < 8, seen.insert(parent).inserted {
                parents.append(group)
                id = group.parent
            }
            if id != nil { continue }
            var times = node.times
            for parent in parents { times.formUnion(parent.times) }
            let latest = times.max() ?? 0
            let begin = declaration.start
            let requested = node.duration.map { begin + $0 } ?? (latest > begin ? latest : begin + 4)
            let end = min(BASScript.maxDuration, requested, parents.compactMap(\.duration).min() ?? requested)
            guard end > begin else { continue }
            let cuts = [begin] + node.discrete.keys.filter { $0 > begin && $0 < end }.sorted() + [end]
            var fields = node.fields
            var destination = declaration.target
            for (start, stop) in zip(cuts, cuts.dropFirst()) {
                if let update = node.discrete[start] { fields.merge(update) { $1 } }
                if let action = node.targets[start] { destination = action.destination }
                let path = node.kind == "path" ? fields["d"] : nil
                let label = path == nil ? fields["content"] ?? fields["text"] ?? "" : "矢量图形 · " + name
                guard !label.isEmpty, path?.isEmpty != true else { continue }
                let keys = [start] + times.filter { $0 > start && $0 < stop }.sorted() + [stop]
                guard keys.count <= 384, keys.count * (1 + parents.count) <= budget else { continue }
                budget -= keys.count * (1 + parents.count)
                let frames: [Frame] = keys.map { t in
                    var frame = node.frame(t)
                    frame.t = t - start
                    for parent in parents.reversed() {
                        let state = parent.frame(t)
                        frame.opacity *= state.opacity
                        frame.parents.append(
                            BarrageMotion.Container(
                                x: state.x, y: state.y, dx: state.dx, dy: state.dy, angle: state.angle,
                                scale: state.scale,
                                anchorX: parent.anchorX, anchorY: parent.anchorY, width: parent.width,
                                height: parent.height))
                    }
                    return frame
                }
                var motion = BarrageMotion(
                    frames: frames, size: min(120, max(6, Self.number(fields["fontSize"]) ?? 25)),
                    anchorX: Self.unit(fields["anchorX"]), anchorY: Self.unit(fields["anchorY"]))
                motion.path = path
                motion.viewBox = (fields["viewBox"] ?? "").split(whereSeparator: { $0 == "," || $0.isWhitespace })
                    .prefix(5).compactMap { Double($0) }.filter { $0.isFinite && abs($0) <= 1e6 }
                motion.width = Self.dimension(fields["width"])
                motion.height = Self.dimension(fields["height"])
                motion.family = String((fields["fontFamily"] ?? "").prefix(64))
                motion.bold = ["1", "true", "bold", "700"].contains(fields["bold"] ?? fields["fontWeight"] ?? "")
                motion.shadow = ["1", "true"].contains(fields["textShadow"] ?? "")
                motion.button = node.kind == "button"
                motion.destination = destination
                motion.layer = max(-100, min(100, Self.number(fields["zIndex"]) ?? 0))
                motion.node = name
                if let font = fields["fontSize"], font.hasSuffix("%"), let number = Self.number(font) {
                    motion.relativeFont = min(0.5, max(0.001, number / 100))
                }
                result.append(
                    Bullet(
                        start: source.start + start, text: String(label.prefix(512)),
                        color: frames.first?.color ?? source.color, lane: source.lane, mode: source.mode,
                        id: source.id, owner: source.owner, weight: source.weight, motion: motion))
            }
        }
        return result
    }
}

/// SVG path *data* only. Never pass a remote SVG document to a browser or
/// image loader. Keep geometry bounded and reject malformed drawing commands.
enum BASVector {
    static func path(_ source: String) -> CGPath? {
        guard source.utf8.count <= 24576 else { return nil }
        let reader = Scanner(string: source)
        reader.charactersToBeSkipped = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))
        reader.locale = Locale(identifier: "en_US_POSIX")
        let result = CGMutablePath()
        var previous: CGPoint?
        var prior: Character = " "
        var cmd: Character = " "
        var current = CGPoint.zero
        var first = CGPoint.zero
        var count = 0
        func number() -> Double? {
            guard let n = reader.scanDouble(), n.isFinite, abs(n) <= 65536 else { return nil }
            return n
        }
        func pair() -> CGPoint? {
            guard let x = number(), let y = number() else { return nil }
            let point = cmd.isLowercase ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
            guard abs(point.x) <= 1e6, abs(point.y) <= 1e6 else { return nil }
            return point
        }
        while !reader.isAtEnd {
            count += 1
            guard count <= 1024 else { return nil }
            let index = reader.currentIndex
            if let letter = reader.scanCharacter(), letter.isLetter {
                guard letter.isASCII else { return nil }
                cmd = letter
            } else {
                reader.currentIndex = index
            }
            let command = Character(cmd.uppercased())
            if count == 1 && command != "M" { return nil }
            var handle: CGPoint?
            let mirror = previous.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
            switch command {
            case "M":
                guard let point = pair() else { return nil }
                result.move(to: point)
                first = point
                current = point
                cmd = cmd.isLowercase ? "l" : "L"
            case "L":
                guard let point = pair() else { return nil }
                result.addLine(to: point)
                current = point
            case "H", "V":
                guard let n = number() else { return nil }
                if command == "H" {
                    current.x = cmd.isLowercase ? current.x + n : n
                } else {
                    current.y = cmd.isLowercase ? current.y + n : n
                }
                if abs(current.x) > 1e6 || abs(current.y) > 1e6 { return nil }
                result.addLine(to: current)
            case "C", "S":
                let c1 = command == "C" ? pair() : (prior == "C" || prior == "S" ? mirror : current)
                guard let c1, let c2 = pair(), let point = pair() else { return nil }
                result.addCurve(to: point, control1: c1, control2: c2)
                handle = c2
                current = point
            case "Q", "T":
                let control = command == "Q" ? pair() : (prior == "Q" || prior == "T" ? mirror : current)
                guard let control, let point = pair() else { return nil }
                result.addQuadCurve(to: point, control: control)
                handle = control
                current = point
            case "A":
                guard let rx = number(), let ry = number(), let angle = number(),
                    let large = number(), let sweep = number(), [0, 1].contains(large), [0, 1].contains(sweep),
                    let point = pair()
                else { return nil }
                guard
                    arc(
                        result, from: current, to: point, radii: CGSize(width: abs(rx), height: abs(ry)),
                        angle: angle, large: large == 1, sweep: sweep == 1)
                else { return nil }
                current = point
            case "Z":
                result.closeSubpath()
                current = first
                cmd = " "
            default: return nil
            }
            prior = command
            previous = handle
        }
        return result.isEmpty ? nil : result
    }

    /// Endpoint-to-center conversion for rotated elliptical arcs.
    private static func arc(
        _ path: CGMutablePath, from p: CGPoint, to q: CGPoint, radii: CGSize,
        angle: Double, large: Bool, sweep: Bool
    ) -> Bool {
        if p == q { return true }
        var rx = radii.width
        var ry = radii.height
        if rx < 0.0001 || ry < 0.0001 {
            path.addLine(to: q)
            return true
        }
        let theta = angle * .pi / 180
        let c = cos(theta)
        let s = sin(theta)
        let x = c * (p.x - q.x) / 2 + s * (p.y - q.y) / 2
        let y = -s * (p.x - q.x) / 2 + c * (p.y - q.y) / 2
        let scale = max(1, hypot(x / rx, y / ry))
        rx *= scale
        ry *= scale
        let d = (x / rx) * (x / rx) + (y / ry) * (y / ry)
        if d <= 1e-12 || rx > 1e6 || ry > 1e6 { return false }
        let k = (large == sweep ? -1.0 : 1.0) * sqrt(max(0, (1 - d) / d))
        let localX = k * rx * y / ry
        let localY = -k * ry * x / rx
        let center = CGPoint(
            x: c * localX - s * localY + (p.x + q.x) / 2, y: s * localX + c * localY + (p.y + q.y) / 2)
        let a = atan2((y - localY) / ry, (x - localX) / rx)
        let b = atan2((-y - localY) / ry, (-x - localX) / rx)
        let matrix = CGAffineTransform(a: c * rx, b: s * rx, c: -s * ry, d: c * ry, tx: center.x, ty: center.y)
        path.addArc(center: .zero, radius: 1, startAngle: a, endAngle: b, clockwise: !sweep, transform: matrix)
        return true
    }
}

extension BarrageMotion {
    static func length(_ value: Double?, of axis: Double, otherwise fallback: Double) -> Double {
        guard let value else { return fallback }
        return value < 0 ? -value * axis : value
    }

    func shape(stage: CGSize) -> (CGPath, CGSize)? {
        guard let path, let geometry = BASVector.path(path) else { return nil }
        let box: CGRect
        if viewBox.count == 4, viewBox[2] > 0, viewBox[3] > 0 {
            box = CGRect(x: viewBox[0], y: viewBox[1], width: viewBox[2], height: viewBox[3])
        } else {
            let rect = geometry.boundingBoxOfPath
            guard rect.origin.x.isFinite, rect.origin.y.isFinite else { return nil }
            box = CGRect(x: rect.minX, y: rect.minY, width: max(1, rect.width), height: max(1, rect.height))
        }
        guard box.width >= 0.001, box.height >= 0.001 else { return nil }
        let w = min(4096, max(1, Self.length(width, of: stage.width, otherwise: box.width)))
        let h = min(4096, max(1, Self.length(height, of: stage.height, otherwise: w * box.height / box.width)))
        let sx = w / box.width
        let sy = h / box.height
        var matrix = CGAffineTransform(a: sx, b: 0, c: 0, d: -sy, tx: -box.minX * sx, ty: box.maxY * sy)
        guard let finished = geometry.copy(using: &matrix) else { return nil }
        return (finished, CGSize(width: w, height: h))
    }

    /// Compose parent anchors and transforms on the current stage, including
    /// parent-relative percentages. Recalculated only on resize or style change.
    func layout(_ frame: Frame, stage: CGSize) -> (point: CGPoint, scale: Double, angle: Double) {
        var space = stage
        var matrix = CGAffineTransform.identity
        var scale = frame.scale
        var angle = frame.angle
        for parent in frame.parents {
            let size = CGSize(
                width: Self.length(parent.width, of: space.width, otherwise: space.width),
                height: Self.length(parent.height, of: space.height, otherwise: space.height))
            matrix = matrix.translatedBy(
                x: space.width * parent.x + parent.dx, y: space.height * parent.y + parent.dy
            )
            .rotated(by: parent.angle * .pi / 180)
            .scaledBy(x: parent.scale, y: parent.scale)
            .translatedBy(x: -size.width * parent.anchorX, y: -size.height * parent.anchorY)
            angle += parent.angle
            scale *= parent.scale
            space = size
        }
        let point = CGPoint(x: space.width * frame.x + frame.dx, y: space.height * frame.y + frame.dy).applying(
            matrix)
        return (CGPoint(x: point.x, y: stage.height - point.y), min(32, scale), angle)
    }
}
