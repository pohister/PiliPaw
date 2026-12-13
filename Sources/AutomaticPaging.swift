import SwiftUI

/// Measure the scrollable content, independently of which reusable cells are mounted.
struct PageViewport: Equatable {
    let y: CGFloat
    let limit: CGFloat
    let height: CGFloat

    init(y: CGFloat, content: CGFloat, height: CGFloat) {
        self.y = y
        self.limit = max(0, content - height)
        self.height = height
    }

    init(_ geometry: ScrollGeometry) {
        let insets = geometry.contentInsets
        self.init(
            y: geometry.contentOffset.y + insets.top,
            content: geometry.contentSize.height + insets.top + insets.bottom,
            height: geometry.containerSize.height)
    }
}

/// Estimate arrival time from recent motion, and learn this list's page latency.
/// Discontinuous jumps and corrections to lazy row heights aren't velocity samples.
struct PageForecast {
    private var last: TimeInterval?
    private(set) var speed: CGFloat = 0
    private(set) var latency: TimeInterval = 0.26

    mutating func sample(_ travel: CGFloat, height: CGFloat, now: TimeInterval) {
        defer { last = now }
        guard let last, now > last, now - last <= 0.15, travel > 0, travel < height * 0.8 else {
            speed = 0
            return
        }
        let instant = min(12 * height, travel / max(now - last, 1.0 / 240))
        // Catch an accelerating flick early, but do not shorten the lead on
        // the first slow sample at the beginning of a new page.
        let weight: CGFloat = instant > speed ? 0.8 : 0.25
        speed = speed == 0 ? instant : speed + weight * (instant - speed)
    }

    mutating func stop() {
        last = nil
        speed = 0
    }

    mutating func observe(_ seconds: TimeInterval) {
        latency = 0.7 * latency + 0.3 * min(1.5, max(0.04, seconds))
    }

    func publishDistance(height: CGFloat) -> CGFloat {
        min(height, max(120, speed * 0.20))
    }

    func lead(height: CGFloat, staged: Bool) -> CGFloat {
        // Only a revocable read may run far ahead. Ordinary lists insert
        // results immediately, so keep their window smaller.
        let floor = staged ? height : min(240, height / 3)
        let budget = latency + (staged ? 0.28 : 0.14)
        return min(height * (staged ? 4 : 2), max(floor, speed * budget))
    }
}

/// Shared by NSScrollView, SwiftUI List and ScrollView. Geometry changes don't
/// publish state. A speculative read must never move the document by itself.
@MainActor final class PageTrigger: ObservableObject {
    typealias Prepare = @MainActor () -> PageWarmup?
    private var viewport: PageViewport?
    private var scrolling = false
    private var approaching = false
    private var filled = false
    private var delivered: (limit: CGFloat, lastMotion: CFTimeInterval)?
    private var wasReady = false
    private var pending: Task<Void, Never>?
    private static let quiet: TimeInterval = 0.2
    private var forecast = PageForecast()
    private var preview: PageWarmup?
    private var consumed: PageWarmup?
    private var loadStarted: CFTimeInterval?

    func reset() {
        cancel()
        viewport = nil
        filled = false
        scrolling = false
        delivered = nil
        wasReady = false
        forecast = PageForecast()
        consumed = nil
        loadStarted = nil
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
        approaching = false
        preview?.cancel()
        preview = nil
        forecast.stop()
    }

    func phase(_ active: Bool, edge: VerticalEdge = .bottom, ready: Bool, load: @escaping @MainActor () -> Void) {
        guard active != scrolling else { return }
        scrolling = active
        if active {
            delivered = nil
            forecast.stop()
        }
        guard delivered == nil else { return }
        settle(edge: edge, ready: ready, ended: !active, load: load)
    }

    func update(
        _ next: PageViewport? = nil, edge: VerticalEdge = .bottom, ready: Bool, prepare: Prepare? = nil,
        load: @escaping @MainActor () -> Void
    ) {
        if ready && !wasReady {
            delivered?.lastMotion = CACurrentMediaTime()
            if let start = loadStarted {
                forecast.observe(consumed?.elapsed ?? CACurrentMediaTime() - start)
                consumed = nil
                loadStarted = nil
            }
        }
        wasReady = ready
        let old = viewport
        if let next { viewport = next }
        guard ready, let view = viewport, view.height > 0 else { return cancel() }
        // A short first page can be traversed faster than one round trip.
        // Warm one page without moving the boundary or exposing a spinner.
        if old == nil, edge == .bottom, view.y == 0, view.limit > 0, view.limit <= 1.5 * view.height {
            preview = prepare?()
        }
        // LazyVStack can resolve several tall estimates to shorter rows at
        // once. An active approach may then skip the entire insertion zone
        // without another change in y. Only consume an existing preview.
        if let next, let old, edge == .bottom, scrolling, approaching,
            delivered == nil, preview != nil, next.height == old.height {
            // The new end can move above the current offset. AppKit then
            // clamps the offset in a second update, sometimes within one point.
            if next.limit < old.limit, old.y <= old.limit, next.y >= old.y,
                next.y - old.y < next.height * 0.8,
                next.limit - next.y <= forecast.publishDistance(height: next.height) {
                schedule(wait: .zero, load: load)
                return
            }
            if pending != nil, next.limit == old.limit, old.y >= old.limit - 1,
                abs(next.limit - next.y) <= 1 {
                return
            }
        }
        if let next, let old, old.y != next.y {
            let travel = edge == .bottom ? next.y - old.y : old.y - next.y
            let distance = edge == .bottom ? next.limit - next.y : next.y
            let previous = edge == .bottom ? old.limit - old.y : old.y
            let now = CACurrentMediaTime()
            let advancing = next.height == old.height && travel > 0 && distance < previous && next.limit >= old.limit
            if travel < 0 && previous >= 0 && distance > 0 { return cancel() }
            if advancing { forecast.sample(travel, height: view.height, now: now) }
            let lead = forecast.lead(height: view.height, staged: prepare != nil)
            if let page = delivered {
                // A single gesture may traverse several pages. Rearm after
                // real movement into the newly added rows. Layout changes,
                // holding the old edge and jumping to the new end don't count.
                // List can revise its estimated height in the same callback
                // as a jump to the end. Compare against the pre-layout end.
                let crossed = edge == .bottom && advancing
                    && next.y > page.limit + 1 && next.y < old.limit - 1
                if !crossed && (scrolling || now - page.lastMotion < Self.quiet) {
                    delivered?.lastMotion = now
                    // When a round trip costs a screen or more, use the time
                    // before crossing the old end to warm the next short page.
                    // Keep the insertion gate closed until actually crossing.
                    let growth = old.limit - page.limit
                    if preview == nil, advancing, next.y < page.limit, growth > 0, growth < 2 * view.height,
                        forecast.speed * forecast.latency >= view.height, distance <= lead {
                        preview = prepare?()
                    }
                    return
                }
                delivered = nil
            }
            if advancing {
                approaching = true
                if distance <= lead {
                    if preview == nil { preview = prepare?() }
                    // Extend the document during a continuous approach, while
                    // the user is still above the edge. A hard hit must wait
                    // for release so momentum cannot chase the new endpoint.
                    let publishAt = prepare == nil ? lead : forecast.publishDistance(height: view.height)
                    if edge == .bottom, distance > 0, forecast.speed > 0, distance <= publishAt {
                        schedule(wait: .zero, load: load)
                        return
                    }
                }
            }
        }
        settle(edge: edge, ready: ready, ended: false, load: load)
    }

    private func settle(edge: VerticalEdge, ready: Bool, ended: Bool, load: @escaping @MainActor () -> Void) {
        guard ready, let viewport, viewport.height > 0 else { return cancel() }
        pending?.cancel()
        pending = nil
        let distance = edge == .bottom ? viewport.limit - viewport.y : viewport.y
        guard distance <= min(240, viewport.height / 3) else {
            if !scrolling { approaching = false }
            return
        }
        let fill = !filled && viewport.limit == 0 && edge == .bottom
        guard !scrolling, delivered == nil, approaching || fill else { return }
        let wait: Duration = ended ? .zero : fill ? .milliseconds(60) : .seconds(Self.quiet)
        schedule(wait: wait, fill: fill, load: load)
    }

    private func schedule(wait: Duration, fill: Bool = false, load: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pending = Task { [weak self] in
            if wait > .zero {
                do { try await Task.sleep(for: wait) } catch { return }
            }
            guard let self, !Task.isCancelled, let viewport = self.viewport else { return }
            self.pending = nil
            self.approaching = false
            self.filled = true
            if !fill { self.delivered = (viewport.limit, CACurrentMediaTime()) }
            // The consumer will claim the read in its own task. Do not
            // invalidate it when that task sets its busy state.
            // A completed preview can be committed inside one SwiftUI update.
            // In that case the busy/ready transition may never be rendered.
            if let elapsed = self.preview?.elapsed {
                self.forecast.observe(elapsed)
                self.consumed = nil
                self.loadStarted = nil
            } else {
                self.consumed = self.preview
                self.loadStarted = CACurrentMediaTime()
            }
            self.preview = nil
            load()
        }
    }
}

private struct PageInput: Equatable {
    let id: AnyHashable
    let ready: Bool
}

private struct AutomaticPaging: ViewModifier {
    let input: PageInput
    let edge: VerticalEdge
    let prepare: PageTrigger.Prepare?
    let load: @MainActor () -> Void
    @StateObject private var trigger = PageTrigger()

    func body(content: Content) -> some View {
        content
            .scrollBounceBehavior(.always, axes: .vertical)
            .onScrollGeometryChange(for: PageViewport.self) { PageViewport($0) } action: { _, viewport in
                trigger.update(viewport, edge: edge, ready: input.ready, prepare: prepare, load: load)
            }
            .onScrollPhaseChange { _, phase in
                trigger.phase(phase != .idle, edge: edge, ready: input.ready, load: load)
            }
            .onChange(of: input, initial: true) { old, current in
                if old.id != current.id { trigger.reset() }
                trigger.update(edge: edge, ready: current.ready, load: load)
            }
            .onDisappear { trigger.reset() }
    }
}

extension View {
    func automaticPaging(
        id: AnyHashable, more: Bool, busy: Bool, error: String?, edge: VerticalEdge = .bottom,
        prepare: PageTrigger.Prepare? = nil, load: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(AutomaticPaging(input: PageInput(id: id, ready: more && !busy && error == nil), edge: edge, prepare: prepare, load: load))
    }
}

