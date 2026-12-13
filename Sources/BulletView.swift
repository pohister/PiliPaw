import QuartzCore
import SwiftUI

@MainActor final class BulletHitTarget: ObservableObject {
    weak var view: BulletView?
    private var pressing = false
    private var selection: (point: CGPoint, item: Bullet?, date: Double)?
    func press(at point: CGPoint) {
        guard !pressing else { return }
        pressing = true
        // Single-click recognition waits for the double-click gesture. At 3×
        // the selected layer may already be far from this point by then.
        selection = (point, view?.item(at: point), CACurrentMediaTime())
    }
    func release() { pressing = false }
    func clear() {
        pressing = false
        selection = nil
    }
    func tapped(at point: CGPoint) -> Bullet? {
        defer { clear() }
        if let selection, abs(selection.point.x - point.x) < 6, abs(selection.point.y - point.y) < 6,
            CACurrentMediaTime() - selection.date < NSEvent.doubleClickInterval + 0.75
        {
            return selection.item
        }
        return view?.item(at: point)
    }
}

struct BulletSurface: NSViewRepresentable {
    let entries: [Bullet]
    let timeline: MediaTimeline
    let preview: Double?
    let opacity: Double
    let style: BulletStyle
    var target: BulletHitTarget? = nil
    var hover = false

    func makeNSView(context: Context) -> BulletView { BulletView(frame: .zero) }
    func updateNSView(_ view: BulletView, context: Context) { view.apply(self) }
}

final class BulletView: NSView {
    private var matches = [String: Bool]()
    // Only the insertion cursor and live rows advance on each media sample.
    // Never rescan a minute of expired comments or retest the same active words.
    private var candidates = [(index: Int, end: Double)]()
    private var longRows = [Int]()
    private var cursor = 0
    private var lastMedia = Double.infinity
    private var lastUpper = Double.infinity
    private var nextExpiry = Double.infinity
    private let track = CALayer()
    private weak var frozen: CATextLayer?
    private var contents: BulletSurface?
    private var layers = [Bullet: CATextLayer]()
    private var lastSize: CGSize = .zero
    // Avoid a zero CA beginTime, which means "start when committed".
    private let origin = 100.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(track)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    // SwiftUI reports a top-left point. Test the *presentation* layer so
    // moving text is selectable where it appears, not at its model origin.
    func localPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
    }
    func item(at point: CGPoint) -> Bullet? {
        let local = localPoint(point)
        guard bounds.contains(local), let shown = track.presentation(), let hit = shown.hitTest(local),
            let layer = (hit as? CATextLayer) ?? (hit.superlayer as? CATextLayer), layer.opacity > 0.05
        else { return nil }
        let model = layer.model()
        guard shown.opacity > 0.05, let item = layers.first(where: { $0.value === model })?.key else { return nil }
        // A button whose background and label have both faded out must not
        // intercept clicks meant for playback. Inspect the current CA values.
        if item.motion?.button == true, (layer.backgroundColor?.alpha ?? 0) <= 0.05 {
            let labelAlpha: CGFloat
            if let title = layer.string as? NSAttributedString, title.length > 0 {
                labelAlpha =
                    (title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.alphaComponent ?? 1
            } else {
                labelAlpha = layer.foregroundColor?.alpha ?? 0
            }
            if labelAlpha <= 0.05 || item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        }
        return item
    }
    func hover(at point: CGPoint?) {
        let selected = point.flatMap { item(at: $0) }.flatMap { layers[$0] }
        guard selected !== frozen else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        frozen?.speed = 1
        frozen?.timeOffset = 0
        frozen?.backgroundColor = nil
        frozen = selected
        if let selected {
            selected.speed = 0
            selected.timeOffset = track.convertTime(CACurrentMediaTime(), from: nil)
            selected.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
            selected.cornerRadius = 4
        }
    }
    override func layout() {
        super.layout()
        if bounds.size != lastSize, let contents { apply(contents) }
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        for text in layers.values { text.contentsScale = window?.backingScaleFactor ?? 2 }
    }

    func apply(_ input: BulletSurface) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // SwiftUI can supply data before layout. A zero-sized update retains
        // its input for layout(), but has not anchored the layer's clock. Its
        // default CA time is system uptime, not a previous playback position.
        let previous = lastSize.width > 0 && lastSize.height > 0 ? contents : nil
        let recreate = lastSize != bounds.size || contents?.style != input.style
        if recreate {
            matches.removeAll(keepingCapacity: true)
            lastSize = bounds.size
            track.frame = bounds
            layers.values.forEach { $0.removeFromSuperlayer() }
            layers.removeAll(keepingCapacity: true)
        }
        if recreate || input.target?.view !== self || input.timeline.generation != contents?.timeline.generation {
            input.target?.clear()
        }
        input.target?.view = self
        if !input.hover || input.preview != nil { hover(at: nil) }
        contents = input
        guard bounds.width > 0, bounds.height > 0 else { return }
        let now = CACurrentMediaTime()
        var media = input.preview ?? input.timeline.value(at: now)
        if let previous, previous.preview == nil, input.preview == nil,
            previous.timeline.generation == input.timeline.generation
        {
            media = max(media, track.convertTime(now, from: nil) - origin)
        }
        let rate = input.preview == nil ? input.timeline.rate : 0
        track.beginTime = layer?.convertTime(now, from: nil) ?? now
        track.timeOffset = origin + media
        track.speed = Float(rate)
        track.opacity = Float(input.opacity)
        let style = input.style
        let upper = media + rate * 0.35
        let unchanged: Bool
        if !recreate, let previous, previous.entries.count == input.entries.count {
            // Both COW values are alive; only use the addresses within this
            // scope. Any edit or replacement, even at the same count, resets.
            unchanged = previous.entries.withUnsafeBufferPointer { old in
                input.entries.withUnsafeBufferPointer { new in old.baseAddress == new.baseAddress }
            }
        } else {
            unchanged = false
        }
        let reset =
            !unchanged || media < lastMedia || upper < lastUpper
            || previous?.timeline.generation != input.timeline.generation
            || media - lastMedia > BarrageMotion.maxDuration
        lastMedia = media
        lastUpper = upper
        var changed = reset
        func include(_ index: Int) {
            let item = input.entries[index]
            guard item.lane >= 0 else { return }
            let end = item.start + (item.motion?.duration ?? (item.rolling ? style.duration : 4))
            guard end > media, style.allows(item) else { return }
            if !style.patterns.isEmpty {
                let blocked: Bool
                if let cached = matches[item.text] {
                    blocked = cached
                } else {
                    blocked = style.patterns.contains { $0.matches(item.text) }
                    if matches.count >= 4096 { matches.removeAll(keepingCapacity: true) }
                    matches[item.text] = blocked
                }
                if blocked { return }
            }
            candidates.append((index, end))
            nextExpiry = min(nextExpiry, end)
            changed = true
        }
        if reset {
            candidates.removeAll(keepingCapacity: true)
            cursor = 0
            var high = input.entries.count
            let threshold = media - BarrageMotion.maxDuration
            while cursor < high {
                let mid = (cursor + high) / 2
                if input.entries[mid].start < threshold { cursor = mid + 1 } else { high = mid }
            }
            nextExpiry = .infinity
            // A small separate index keeps long-lived BAS nodes seekable
            // without walking every earlier comment on a backward jump.
            if !unchanged {
                longRows = input.entries.indices.filter {
                    (input.entries[$0].motion?.duration ?? 0) > BarrageMotion.maxDuration
                }
            }
            for index in longRows {
                if index >= cursor { break }
                include(index)
            }
        } else if media >= nextExpiry {
            candidates.removeAll { $0.end <= media }
            nextExpiry = candidates.reduce(Double.infinity) { min($0, $1.end) }
            changed = true
        }
        while cursor < input.entries.count && input.entries[cursor].start <= upper {
            let index = cursor
            cursor += 1
            include(index)
        }
        guard changed else { return }
        var desired = Set<Bullet>()
        desired.reserveCapacity(candidates.count)
        var seen = Set<String>()
        for active in candidates {
            let item = input.entries[active.index]
            let duration = active.end - item.start
            if style.merge && item.motion == nil && !seen.insert(item.text).inserted { continue }
            guard desired.insert(item).inserted, layers[item] == nil else { continue }
            if let text = makeText(item, style: style, duration: duration) {
                layers[item] = text
                track.addSublayer(text)
            }
        }
        for (key, text) in layers where !desired.contains(key) {
            text.removeFromSuperlayer()
            layers.removeValue(forKey: key)
        }
    }

    private func makeText(_ item: Bullet, style: BulletStyle, duration: Double) -> CATextLayer? {
        if let motion = item.motion { return animated(item, motion, style: style) }
        let font = style.size * Double(item.fontSize) / 25
        let line = ceil(style.size * 1.4)
        let top = item.mode == 4 ? floor(bounds.height * style.coverage) - 2 * line : 8 + line * Double(item.lane)
        if top < 0 || top + line > bounds.height * style.coverage { return nil }
        let color = paint(item.color)
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 1.5
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.95)
        shadow.shadowOffset = NSSize(width: 0.8, height: -0.8)
        let text = NSAttributedString(
            string: item.text,
            attributes: [
                .font: NSFont.systemFont(ofSize: font, weight: .semibold),
                .foregroundColor: style.white ? NSColor.white : color, .shadow: shadow,
            ])
        let width = min(8192, ceil(text.size().width) + 4)
        let glyph = CATextLayer()
        glyph.contentsScale = window?.backingScaleFactor ?? 2
        glyph.alignmentMode = .center
        glyph.string = text
        glyph.frame = CGRect(x: (bounds.width - width) / 2, y: bounds.height - top - line, width: width, height: line)
        glyph.opacity = 0
        let lifetime = CABasicAnimation(keyPath: "opacity")
        lifetime.fromValue = 1
        lifetime.toValue = 1
        lifetime.duration = duration
        lifetime.beginTime = origin + item.start
        lifetime.isRemovedOnCompletion = false
        glyph.add(lifetime, forKey: "lifetime")
        if item.rolling {
            let scroll = CABasicAnimation(keyPath: "position.x")
            scroll.fromValue = item.mode == 6 ? -width / 2 : bounds.width + width / 2
            scroll.toValue = item.mode == 6 ? bounds.width + width / 2 : -width / 2
            scroll.timingFunction = CAMediaTimingFunction(name: .linear)
            scroll.duration = duration
            scroll.beginTime = lifetime.beginTime
            scroll.isRemovedOnCompletion = false
            glyph.add(scroll, forKey: "scroll")
        }
        return glyph
    }
}

extension BulletView {
    fileprivate func paint(_ value: Int, _ alpha: Double = 1) -> NSColor {
        NSColor(
            srgbRed: Double(value >> 16 & 255) / 255,
            green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255, alpha: alpha)
    }

    fileprivate func animated(_ item: Bullet, _ motion: BarrageMotion, style: BulletStyle) -> CATextLayer? {
        let frames = motion.frames
        guard let initial = frames.first, frames.count > 1, motion.duration > 0 else { return nil }
        let parent = CATextLayer()
        parent.contentsScale = window?.backingScaleFactor ?? 2
        parent.alignmentMode = .center
        parent.opacity = 0
        parent.zPosition = motion.layer
        let times = frames.map { NSNumber(value: $0.t / motion.duration) }
        func animate(_ layer: CALayer, _ path: String, _ values: [Any]) {
            let animation = CAKeyframeAnimation(keyPath: path)
            animation.values = values
            animation.keyTimes = times
            animation.duration = motion.duration
            animation.beginTime = origin + item.start
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: path)
        }
        func foreground(_ frame: BarrageMotion.Frame) -> NSColor {
            paint(style.white ? 0xffffff : frame.color ?? item.color, frame.fillAlpha)
        }
        func border(_ frame: BarrageMotion.Frame) -> NSColor {
            paint(frame.stroke ?? 0, frame.strokeAlpha)
        }
        if motion.path != nil {
            guard let (path, size) = motion.shape(stage: bounds.size) else { return nil }
            parent.bounds = CGRect(origin: .zero, size: size)
            let shape = CAShapeLayer()
            shape.frame = parent.bounds
            shape.path = path
            shape.contentsScale = parent.contentsScale
            shape.lineJoin = .round
            shape.lineCap = .round
            shape.fillColor = foreground(initial).cgColor
            shape.strokeColor = border(initial).cgColor
            shape.lineWidth = initial.line
            parent.addSublayer(shape)
            animate(shape, "fillColor", frames.map { foreground($0).cgColor })
            animate(shape, "strokeColor", frames.map { border($0).cgColor })
            animate(shape, "lineWidth", frames.map { NSNumber(value: $0.line) })
        } else {
            let size = min(
                120, max(8, (motion.relativeFont.map { $0 * bounds.width } ?? motion.size) * style.size / 25))
            let font: NSFont
            if !motion.family.isEmpty, let chosen = NSFont(name: motion.family, size: size) {
                font = motion.bold ? NSFontManager.shared.convert(chosen, toHaveTrait: .boldFontMask) : chosen
            } else {
                font = NSFont.systemFont(ofSize: size, weight: motion.bold ? .bold : .semibold)
            }
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 1.5
            shadow.shadowOffset = NSSize(width: 0.8, height: -0.8)
            shadow.shadowColor = motion.shadow ? NSColor.black.withAlphaComponent(0.95) : NSColor.clear
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: foreground(initial), .shadow: shadow,
            ]
            if initial.line > 0 && !motion.button {
                attributes[.strokeColor] = border(initial)
                attributes[.strokeWidth] = -min(30, initial.line / size * 100)
            }
            let text = NSAttributedString(string: item.text, attributes: attributes)
            let measured = text.size()
            let width = min(
                4096,
                max(
                    1,
                    BarrageMotion.length(
                        motion.width, of: bounds.width,
                        otherwise: ceil(measured.width) + (motion.button ? 24 : 4))))
            let height = min(
                1200,
                max(
                    1,
                    BarrageMotion.length(
                        motion.height, of: bounds.height,
                        otherwise: max(ceil(size * 1.4), ceil(measured.height)))))
            parent.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            parent.isWrapped = motion.width != nil
            if frames.contains(where: { $0.color != initial.color || $0.fillAlpha != initial.fillAlpha }) {
                parent.string = item.text
                parent.font = font
                parent.fontSize = size
                parent.foregroundColor = foreground(initial).cgColor
                if motion.shadow {
                    parent.shadowColor = NSColor.black.cgColor
                    parent.shadowOpacity = 0.95
                    parent.shadowOffset = CGSize(width: 0.8, height: -0.8)
                    parent.shadowRadius = 1.5
                }
                animate(parent, "foregroundColor", frames.map { foreground($0).cgColor })
            } else {
                parent.string = text
            }
            if motion.button {
                parent.cornerRadius = 6
                animate(
                    parent, "backgroundColor", frames.map { paint($0.background ?? 0, $0.backgroundAlpha).cgColor })
                animate(parent, "borderColor", frames.map { border($0).cgColor })
                animate(parent, "borderWidth", frames.map { NSNumber(value: $0.line) })
            }
        }
        parent.anchorPoint = CGPoint(x: motion.anchorX, y: 1 - motion.anchorY)
        let layouts = frames.map { motion.layout($0, stage: bounds.size) }
        animate(parent, "opacity", frames.map { NSNumber(value: $0.opacity) })
        animate(parent, "position", layouts.map { NSValue(point: $0.point) })
        animate(
            parent, "transform",
            zip(frames, layouts).map { frame, layout in
                var matrix = CATransform3DMakeScale(layout.scale, layout.scale, 1)
                matrix = CATransform3DRotate(matrix, -layout.angle * .pi / 180, 0, 0, 1)
                matrix = CATransform3DRotate(matrix, frame.tilt * .pi / 180, 0, 1, 0)
                matrix = CATransform3DRotate(matrix, frame.pitch * .pi / 180, 1, 0, 0)
                return NSValue(caTransform3D: matrix)
            })
        return parent
    }
}
