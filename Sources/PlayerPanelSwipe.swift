import AppKit
import SwiftUI

struct PlayerSidebar<Content: View>: View {
    @Binding var selection: Panel
    let tabs: [Panel]
    let commentCount: Int?
    let refreshID: AnyHashable
    let canRefresh: Bool
    let refresh: () -> Void
    let content: (Panel) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var displayed = State<Panel?>(initialValue: nil)
    private var outgoing = State<Panel?>(initialValue: nil)
    private var warmed = State(initialValue: false)
    private var drag = State(initialValue: CGFloat.zero)
    private func tabWidth(_ tab: Panel) -> CGFloat {
        if tab == .comments, let commentCount {
            return 44 + CGFloat(countText(commentCount).count) * 7
        }
        return tabs.count == 5 ? 40 : 50
    }

    private var active: Panel { displayed.wrappedValue ?? selection }
    private var index: Int { tabs.firstIndex(of: active) ?? 0 }
    private var position: CGFloat { CGFloat(index) + drag.wrappedValue }

    private func switchPanel(from old: Panel, to next: Panel) {
        guard !reduceMotion, old != next, tabs.contains(old) else {
            outgoing.wrappedValue = nil
            displayed.wrappedValue = next
            drag.wrappedValue = 0
            return
        }
        outgoing.wrappedValue = old
        withAnimation(.easeOut(duration: 0.14), completionCriteria: .removed) {
            drag.wrappedValue = 0
            displayed.wrappedValue = next
        } completion: {
            if outgoing.wrappedValue == old { outgoing.wrappedValue = nil }
        }
    }

    private var picker: some View {
        let widths = tabs.map(tabWidth)
        let marker = min(max(0, position), CGFloat(tabs.count - 1))
        let slot = Int(marker), progress = marker - CGFloat(slot)
        let left = widths.prefix(slot).reduce(0, +) + progress * widths[slot]
        let width = widths[slot] + progress * (widths[min(slot + 1, tabs.count - 1)] - widths[slot])
        return HStack(spacing: 0) {
            ForEach(tabs) { tab in
                Button { selection = tab } label: {
                    HStack(spacing: 3) {
                        Text(tab.rawValue)
                        if tab == .comments, let commentCount {
                            Text(countText(commentCount)).font(.caption.monospacedDigit())
                                .help("\(commentCount) 条评论").accessibilityLabel("\(commentCount) 条")
                        }
                    }
                    .foregroundStyle(active == tab ? Color.white : .primary)
                    .frame(width: tabWidth(tab), height: 24)
                    .lineLimit(1).contentShape(Rectangle())
                }
                .hoverButtons(.plain)
                .accessibilityAddTraits(active == tab ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6).fill(Color.bili)
                .frame(width: width).offset(x: left)
        }
        .background(.primary.opacity(0.08), in: .rect(cornerRadius: 6))
        .accessibilityElement(children: .contain).accessibilityLabel("视频内容")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            picker.padding(.horizontal, 14).padding(.vertical, 12)
            Divider()
            GeometryReader { bounds in
                // Keep the expensive recommendation and comment lists alive once.
                // Other pages only participate while visible or animating.
                ForEach(Array(tabs.enumerated()), id: \.element) { slot, tab in
                    Color.clear.overlay {
                        let moving = tab == active || tab == outgoing.wrappedValue
                        if moving || (warmed.wrappedValue && (tab == .related || tab == .comments)) {
                            let peek = abs(slot - index) == 1 && CGFloat(slot - index) * drag.wrappedValue > 0
                            SidebarHost(
                                page: content(tab), tracking: drag.wrappedValue != 0 || outgoing.wrappedValue != nil,
                                visible: moving || peek
                            ).transition(.identity)
                        }
                    }
                    .geometryGroup()
                    .allowsHitTesting(tab == active)
                    .accessibilityHidden(tab != active)
                    .offset(x: min(1, max(-1, CGFloat(slot) - position)) * bounds.size.width)
                }
            }
            .overlay {
                // Stay below the tabs and, for comments, the write/sort row.
                FeedRefresh(id: refreshID, enabled: canRefresh, refresh: refresh)
                    .padding(.top, selection == .comments ? 48 : 0)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .clipped()
        }
        .task {
            // Let the visible page draw before mounting its neighbour.
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            warmed.wrappedValue = true
        }
        .onChange(of: selection, initial: true, switchPanel)
        .background {
            PlayerPanelSwipe(selection: $selection, tabs: tabs, drag: reduceMotion ? .constant(0) : drag.projectedValue)
        }
    }
}

// Move each page as a single native view. Keep its SwiftUI environment and
// scroll state, and apply model changes together when the gesture settles.
private struct SidebarHost<Page: View>: NSViewRepresentable {
    let page: Page
    let tracking: Bool
    let visible: Bool

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSHostingView<AnyView>, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func makeNSView(context: Context) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(page.environment(\.self, context.environment)))
        host.sizingOptions = []
        return host
    }

    func updateNSView(_ view: NSHostingView<AnyView>, context: Context) {
        if !tracking { view.rootView = AnyView(page.environment(\.self, context.environment)) }
        view.isHidden = !visible
    }
}

// Observe the native wheel stream in this sidebar only. The view stays in
// place when the tab changes so the rest of a flick can't switch another tab.
private struct PlayerPanelSwipe: NSViewRepresentable {
    let selection: Binding<Panel>
    let tabs: [Panel]
    let drag: Binding<CGFloat>

    final class Region: NSView {
        private enum Axis { case undecided, vertical, horizontal, switched }
        private var axis = Axis.vertical
        private weak var startedList: NSScrollView?
        private var horizontal: CGFloat = 0
        private var vertical: CGFloat = 0
        var selection: Binding<Panel>?
        var drag: Binding<CGFloat>?
        var tabs = [Panel]()
        var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, window.attachedSheet == nil,
                  let selection, tabs.count > 1, event.hasPreciseScrollingDeltas else { return event }
            if !event.momentumPhase.isEmpty {
                return axis == .horizontal || axis == .switched ? nil : event
            }
            if event.phase.contains(.began) {
                startedList = nil
                horizontal = 0
                vertical = 0
                let inSidebar = bounds.contains(convert(event.locationInWindow, from: nil))
                let plain = event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty
                axis = inSidebar && plain && !isHiddenOrHasHiddenAncestor ? .undecided : .vertical
            }
            // A short undecided start may have reached the outgoing list.
            // After a switch the pointer is over a different page, so normal
            // hit testing cannot reliably pair the end with that same list.
            if (axis == .horizontal || axis == .switched) && !event.phase.intersection([.ended, .cancelled]).isEmpty {
                if axis == .horizontal { withAnimation(.easeOut(duration: 0.10)) { drag?.wrappedValue = 0 } }
                if let list = startedList, list.window === window {
                    startedList = nil
                    list.scrollWheel(with: event)
                }
                return nil
            }
            guard !event.phase.intersection([.began, .changed]).isEmpty, axis != .vertical else { return event }
            if axis == .switched { return nil }

            horizontal += event.scrollingDeltaX
            vertical += abs(event.scrollingDeltaY)
            if axis == .undecided {
                guard max(abs(horizontal), vertical) >= 4 else {
                    if event.phase.contains(.began) {
                        startedList = window.contentView?.hitTest(event.locationInWindow)?.enclosingScrollView
                    }
                    return event
                }
                guard abs(horizontal) > vertical * 1.4 else {
                    axis = .vertical
                    return event
                }
                axis = .horizontal
            }
            guard let index = tabs.firstIndex(of: selection.wrappedValue) else { return event }
            let next = index + (horizontal < 0 ? 1 : -1)
            if !tabs.indices.contains(next) {
                drag?.wrappedValue = 0
            } else if abs(horizontal) >= 28 {
                axis = .switched
                selection.wrappedValue = tabs[next]
            } else {
                // Track precise deltas directly. Only the remainder needs easing.
                drag?.wrappedValue = -horizontal / bounds.width
            }
            return nil
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Region, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func makeNSView(context: Context) -> Region {
        let region = Region()
        region.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak region] event in
            guard let region else { return event }
            return region.handle(event)
        }
        return region
    }

    func updateNSView(_ view: Region, context: Context) {
        view.selection = selection
        view.tabs = tabs
        view.drag = drag
    }

    static func dismantleNSView(_ view: Region, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
        view.monitor = nil
        view.selection = nil
        view.drag = nil
    }
}
