import AppKit
import Combine
import SwiftUI

// Keeping this out of Library.objectWillChange lets a feed keep its scroll
// position when an arbitrary number of detail windows open or close.
@MainActor final class WorkspacePresentation: ObservableObject {
    let focusSearch = PassthroughSubject<Bool, Never>()
    let commandHeld = PassthroughSubject<Bool, Never>()
    let shortcutGuide = ShortcutGuide()
    @Published private(set) var keyPlayer: Playback?
    private(set) weak var recentPlayer: Playback?
    var players: [Playback] {
        spaces.compactMap { space in
            if case .playback = space.route { return space.player }
            return nil
        }
    }
    var originPlayer: Playback? { (NSApp.keyWindow as? ReadingPanel)?.player }
    func focus(_ player: Playback?) {
        if let player { recentPlayer = player }
        if keyPlayer !== player { keyPlayer = player }
    }
    weak var main: NSWindow?
    private(set) var spaces: [Workspace] = []
    private var panels: [UUID: ReadingPanel] = [:]

    func attach(_ window: NSWindow, library: Library) {
        main = window
        for space in spaces where panels[space.id] == nil { present(space, library: library) }
    }
    func open(_ space: Workspace, library: Library) {
        if case .playback = space.route { recentPlayer = space.player }
        spaces.append(space)
        if main != nil || !panels.isEmpty { present(space, library: library) }
    }
    private func present(_ space: Workspace, library: Library) {
        guard let owner = NSApp.keyWindow as? ReadingPanel ?? main ?? panels.values.first else { return }
        let panel = ReadingPanel()
        let view = WorkPanel(library: library, space: space)
        let id = space.id
        panels[id] = panel
        panel.library = library
        panel.player = space.player
        if case let .playback(video, cached) = space.route, let player = space.player {
            for previous in players where previous !== player && previous.window != nil { previous.yieldPlayback(forNewWindow: true) }
            player.window = panel
            panel.playbackHost = self
            player.load(video, cached: cached)
        }
        panel.didClose = { [weak self, weak library] in
            guard let self else { return }
            panels[id] = nil
            spaces.removeAll { $0.id == id }
            if case .playback = space.route, let player = space.player {
                player.window = nil
                if keyPlayer === player { focus(nil) }
                if recentPlayer === player { recentPlayer = players.last }
                library?.didClosePlayer(player)
            }
        }
        func showPanel() {
            panel.present(view, title: space.route.title, kind: space.route.frameKey,
                          size: CGSize(width: view.layout.0, height: view.layout.1), in: owner)
        }
        switch space.route {
        case .replies, .repliesFor, .dynamicDetail:
            // A click can arrive inside the opener's animation group. The
            // window's order animation is separate from its initial resize.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                showPanel()
            }
        default:
            showPanel()
        }
    }
    func panel(for id: UUID) -> ReadingPanel? { panels[id] }
    func close(_ id: UUID) {
        if let panel = panels[id] { panel.close() }
        else {
            spaces.removeAll { $0.id == id }
            recentPlayer = players.last
        }
    }
    func closeAll() {
        for window in ReadingPanel.openWindows { window.close() }
        spaces.removeAll()
        recentPlayer = nil
        focus(nil)
    }
    func focusLogin() {
        ReadingPanel.openWindows.first { $0.title == "登录哔哩哔哩" }?.makeKeyAndOrderFront(nil)
    }
    func focusMain() {
        if let main, !main.isKeyWindow { main.makeKeyAndOrderFront(nil) }
    }
}

struct WorkspacePresenter: NSViewRepresentable {
    let library: Library
    let presentation: WorkspacePresentation
    final class Anchor: NSView {
        weak var library: Library?
        var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
                center.removeObserver(self, name: name, object: nil)
                if let window { center.addObserver(self, selector: #selector(resetShortcuts), name: name, object: window) }
            }
            if let window, let library { library.presentation.attach(window, library: library) }
        }
        // After ⌘W the modifier release can go to another window or app.
        @objc private func resetShortcuts() {
            library?.presentation.commandHeld.send(false)
            library?.presentation.shortcutGuide.reset()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.library = library
        anchor.monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]) { [weak anchor] event in
            guard let window = anchor?.window, (event.window ?? NSApp.keyWindow) === window,
                  window.attachedSheet == nil, let library = anchor?.library else { return event }
            library.presentation.shortcutGuide.handle(event)
            if !event.modifierFlags.contains(.command) {
                library.presentation.commandHeld.send(false)
            } else if event.type == .flagsChanged, event.keyCode == 54 || event.keyCode == 55, window.isKeyWindow {
                library.presentation.commandHeld.send(true)
            }
            guard event.type == .keyDown else { return event }
            if window.browse(event, library: library) { return nil }
            guard event.isBackKey else { return event }
            if event.isARepeat { return nil }
            if let editor = window.firstResponder as? NSTextView, editor.isEditable { return event }
            if library.selecting {
                library.selection.removeAll()
                library.selecting = false
            } else if !library.query.isEmpty {
                library.select(library.section)
            } else { return event }
            return nil
        }
        return anchor
    }
    func updateNSView(_ view: Anchor, context: Context) {}
    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }
}

extension NSEvent {
    var isBackKey: Bool {
        type == .keyDown && keyCode == 53 && modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
    }
}

// Use stable kinds rather than storing titles, names or content IDs in defaults.
extension Route {
    var frameKey: String {
        switch self {
        case .playback: "playback"
        case .confirm: "confirm"
        case .comment: "compose"
        case .replies: "thread"
        case .dynamicDetail: "dynamic"
        case .topic: "topic"
        case .repliesFor: "comments"
        case .chat: "chat"
        case .web: "web"
        case .catalog, .catalogLink: "catalog"
        case .community: "community"
        case .share: "share"
        default: title
        }
    }
}

private struct RequestClosePanelKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}
private struct ClosePanelKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}
extension EnvironmentValues {
    var requestPanelClose: () -> Void {
        get { self[RequestClosePanelKey.self] }
        set { self[RequestClosePanelKey.self] = newValue }
    }
    var closePanel: () -> Void {
        get { self[ClosePanelKey.self] }
        set { self[ClosePanelKey.self] = newValue }
    }
}

struct PanelControls: PreferenceKey {
    struct Value {
        var refresh: (() -> Void)?
        var blockedClose: (() -> Void)?
    }
    static let defaultValue = Value()
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let child = nextValue()
        value.refresh = child.refresh ?? value.refresh
        value.blockedClose = child.blockedClose ?? value.blockedClose
    }
}

// A child is an independent document window, not an attached sheet. Its
// opener is only used to choose the initial screen and appearance.
final class ReadingPanel: NSWindow, NSWindowDelegate {
    private(set) static var openWindows = [ReadingPanel]()
    weak var library: Library?
    let shortcutGuide = ShortcutGuide()
    private(set) var kind = ""
    var isGallery: Bool { kind == "gallery" }
    private var edgeReturn = EdgeReturn()
    weak var player: Playback?
    weak var playbackHost: WorkspacePresentation?
    var didClose: (() -> Void)?
    var blockedClose: (() -> Void)?
    var refresh: (() -> Void)?
    private var frameKey = ""
    private var observedFrame: CGRect?
    private var monitor: Any?
    #if CONTRACT_CHECK
    private static var frames = [String: String]()
    #else
    private static let frames = UserDefaults.standard
    #endif

    func present<Content: View>(_ content: Content, title: String, kind: String,
                                size: CGSize, in owner: NSWindow) {
        self.kind = kind
        if library == nil {
            library = (owner as? ReadingPanel)?.library ?? owner.inputView(WorkspacePresenter.Anchor.self)?.library
        }
        isReleasedWhenClosed = false
        styleMask = [.titled, .closable, .miniaturizable, .resizable]
        self.title = title
        tabbingMode = .disallowed
        collectionBehavior = playbackHost == nil ? [.fullScreenAuxiliary] : [.fullScreenPrimary]
        animationBehavior = .none
        isMovable = true
        appearance = owner.effectiveAppearance
        frameKey = "panel.frame." + kind
        // Lay out the first scroll viewport at the restored window size.
        contentMinSize = playbackHost == nil
            ? CGSize(width: min(size.width, 390), height: min(size.height, 245))
            : CGSize(width: 740, height: 390)
        let proposed = frameRect(forContentRect: CGRect(origin: .zero, size: size)).size
        let previous = savedFrame
        setFrame(initialFrame(size: proposed, owner: owner, previous: previous), display: false)
        let root = NSHostingView(rootView: PanelPage(page: content, panel: self))
        root.sizingOptions = []
        root.frame = CGRect(origin: .zero, size: contentLayoutRect.size)
        if playbackHost != nil {
            // AVKit interprets the content layer's return rect in bottom-left
            // coordinates. NSHostingView is flipped, putting a top-aligned
            // video at the bottom of the window on the way back from PiP.
            let container = NSView(frame: root.frame)
            container.wantsLayer = true
            root.autoresizingMask = [.width, .height]
            container.addSubview(root)
            contentView = container
        } else { contentView = root }
        // An automatic offset belongs only to this instance. A sibling that
        // closes later must not overwrite the user's most recent adjustment.
        if previous == nil { remember() } else { observedFrame = frame }
        delegate = self
        Self.openWindows.append(self)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown, .keyUp, .flagsChanged, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]) { [weak self] event in
            guard let self, (event.window ?? NSApp.keyWindow) === self, self.attachedSheet == nil else { return event }
            self.shortcutGuide.handle(event)
            if event.type == .scrollWheel {
                if self.playbackHost == nil, !self.isGallery, self.edgeReturn.finished(event) {
                    DispatchQueue.main.async { [weak self] in self?.requestBack() }
                }
                return event
            }
            guard event.type == .keyDown || event.type == .keyUp else { return event }
            if self.browse(event, library: self.library) { return nil }
            if event.isBackKey {
                if !event.isARepeat { self.goBack(event) }
                return nil
            }
            if self.playbackHost != nil, let player = self.player,
                event.type == .keyUp || (!self.editingText && UserDefaults.standard.object(forKey: "keyboardControl") as? Bool != false),
                player.handlePlaybackKey(event, library: self.library) { return nil }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard event.type == .keyDown, modifiers == .command else { return event }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w":
                if !event.isARepeat { self.performClose(nil) }
            case "r":
                guard let refresh = self.refresh else { return event }
                if !event.isARepeat { refresh() }
            default: return event
            }
            return nil
        }
        makeKeyAndOrderFront(nil)
    }

    func requestBack() {
        guard isVisible, attachedSheet == nil, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        else { return }
        goBack(escape)
    }

    private func goBack(_ event: NSEvent) {
        if let editor = firstResponder as? NSTextView, editor.isEditable {
            if editor.hasMarkedText() { editor.keyDown(with: event) }
            else { makeFirstResponder(nil) }
            return
        }
        if styleMask.contains(.fullScreen) {
            toggleFullScreen(nil)
            return
        }
        if playbackHost != nil, let player {
            if playbackFrame != nil { return }
            if player.theater { player.toggleTheater(); return }
            if !player.previousEdges.isEmpty { player.backToQuestion(); return }
        }
        // Give the visible page's Back or Cancel button first refusal.
        // Use performClose so busy operations and unsaved edits stay protected.
        if blockedClose != nil || !performKeyEquivalent(with: event) { performClose(nil) }
    }

    private var savedFrame: CGRect? {
        #if CONTRACT_CHECK
        Self.frames[frameKey].map(NSRectFromString)
        #else
        Self.frames.string(forKey: frameKey).map(NSRectFromString)
        #endif
    }

    private func initialFrame(size: CGSize, owner: NSWindow, previous: CGRect?) -> CGRect {
        let screen = previous.flatMap { rect in
            NSScreen.screens.first { $0.visibleFrame.contains(CGPoint(x: rect.midX, y: rect.midY)) }
        } ?? owner.screen ?? NSScreen.main
        let area = (screen?.visibleFrame ?? owner.frame).insetBy(dx: 6, dy: 6)
        let wanted = previous?.size ?? size
        let w = min(area.width, max(wanted.width, minSize.width))
        let h = min(area.height, max(wanted.height, minSize.height))
        func bounded(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(x: min(max(area.minX, x), area.maxX - w).rounded(),
                   y: min(max(area.minY, y), area.maxY - h).rounded(), width: w, height: h)
        }
        let first = bounded(previous?.minX ?? (owner.frame.midX - w / 2),
                            previous?.minY ?? (owner.frame.midY - h / 2))
        let others = Self.openWindows.filter { $0.isVisible && !$0.isMiniaturized }.map(\.frame)
        func titleIsFree(_ rect: CGRect) -> Bool {
            !others.contains { abs($0.maxY - rect.maxY) < 25 && abs($0.minX - rect.minX) < 80 }
        }
        // A saved window can intentionally overlap part of its opener.
        if previous != nil && titleIsFree(first) { return first }
        guard others.contains(where: { $0.intersects(first) }) else { return first }

        // Keep both title bars reachable. Try adjacent free space, then
        // cascade when a small display cannot fit both full-sized windows.
        var choices = [first]
        for frame in others {
            choices += [bounded(frame.maxX + 8, first.minY), bounded(frame.minX - w - 8, first.minY),
                        bounded(first.minX, frame.maxY + 8), bounded(first.minX, frame.minY - h - 8)]
        }
        if let clear = choices.first(where: { rect in !others.contains { $0.intersects(rect) } }) { return clear }
        for offset in 1...(others.count + 1) {
            let delta = CGFloat(offset * 32)
            for rect in [bounded(first.minX + delta, first.minY - delta), bounded(first.minX - delta, first.minY + delta)] {
                if titleIsFree(rect) { return rect }
            }
        }
        return choices.last ?? first
    }

    private func remember() {
        guard player?.mini != true, playbackFrame == nil, frame != observedFrame, !inLiveResize, !isMiniaturized, !styleMask.contains(.fullScreen) else { return }
        observedFrame = frame
        let value = NSStringFromRect(frame)
        #if CONTRACT_CHECK
        Self.frames[frameKey] = value
        #else
        Self.frames.set(value, forKey: frameKey)
        #endif
    }
    func windowDidBecomeKey(_ notification: Notification) {
        player?.cancelPendingRelease()
        playbackHost?.focus(player)
    }
    func windowDidResignKey(_ notification: Notification) {
        shortcutGuide.reset()
        if playbackHost != nil { player?.cancelPlaybackInput() }
        if let host = playbackHost, host.keyPlayer === player { host.focus(nil) }
    }
    private var playbackFrame: CGRect?
    private var fullSize: CGSize?
    private var motion: PlaybackTransition?
    private var stageBackdrop: NSPanel?

    func customWindowsToEnterFullScreen(for window: NSWindow) -> [NSWindow]? {
        guard playbackHost != nil, player != nil else { return nil }
        guard let screen, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return [self] }
        // The outgoing desktop slides behind our transparent canvas before
        // the first animation tick. Keep its title bars out of the letterbox.
        if let stageBackdrop { return [self, stageBackdrop] }
        var rect = screen.frame
        rect.size.height -= screen.safeAreaInsets.top
        let shade = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        shade.level = level
        shade.backgroundColor = .black
        shade.isOpaque = true
        shade.hasShadow = false
        shade.ignoresMouseEvents = true
        shade.isReleasedWhenClosed = false
        shade.animationBehavior = .none
        shade.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
        shade.order(.below, relativeTo: windowNumber)
        stageBackdrop = shade
        return [self, shade]
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        guard playbackHost != nil, let player else { return }
        playbackFrame = frame
        player.changingFullScreen = true
        // Freeze the hosting view before AppKit removes the title bar. The
        // style change supplies the destination size below the camera housing.
        contentView?.subviews.first?.autoresizingMask = []
        fullSize = nil
        styleMask.insert(.fullScreen)
    }

    func window(_ window: NSWindow, willUseFullScreenContentSize proposedSize: NSSize) -> NSSize {
        fullSize = proposedSize
        return proposedSize
    }

    func window(_ window: NSWindow, startCustomAnimationToEnterFullScreenWithDuration duration: TimeInterval) {
        guard let playbackFrame, let player, let screen else { return }
        let full = CGRect(origin: screen.frame.origin, size: fullSize ?? screen.frame.size)
        prepareMotion(player, windowed: playbackFrame, fullscreen: full, entering: true)
        animateMotion(duration, target: full)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        endMotion(completed: true)
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        if playbackHost != nil {
            player?.fullScreen = false
            contentView?.subviews.first?.autoresizingMask = [.width, .height]
        }
        endMotion()
        playbackFrame = nil
    }

    func customWindowsToExitFullScreen(for window: NSWindow) -> [NSWindow]? {
        playbackFrame == nil ? nil : [window]
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        guard let playbackFrame, let player else { return }
        player.changingFullScreen = true
        prepareMotion(player, windowed: constrainFrameRect(playbackFrame, to: screen), fullscreen: frame, entering: false)
    }

    func window(_ window: NSWindow, startCustomAnimationToExitFullScreenWithDuration duration: TimeInterval) {
        guard let playbackFrame else { return }
        animateMotion(duration, target: constrainFrameRect(playbackFrame, to: screen))
    }

    private func prepareMotion(_ player: Playback, windowed: CGRect, fullscreen: CGRect, entering: Bool) {
        guard let motion = PlaybackTransition(source: self, player: player, windowed: windowed,
                                              fullscreen: fullscreen, entering: entering) else {
            player.fullScreen = entering
            if let view = contentView {
                view.subviews.first?.autoresizingMask = [.width, .height]
                view.subviews.first?.frame = view.bounds
                view.layoutSubtreeIfNeeded()
            }
            return
        }
        // Rebuild the controls' cursor regions once at the end of the flight.
        disableCursorRects()
        self.motion = motion
        motion.prepare(player: player)
    }

    private func animateMotion(_ duration: TimeInterval, target: CGRect) {
        guard let motion else {
            if player?.fullScreen != true { styleMask.remove(.fullScreen) }
            setFrame(target, display: true)
            endMotion(completed: true)
            return
        }
        guard duration > 0 else { endMotion(completed: true); return }
        // Reserve a display interval to put the live layer back before
        // AppKit takes over at the end of the Space transition.
        motion.animate(duration: duration * 0.97) { [weak self, weak motion] in
            if self?.motion === motion { self?.endMotion(completed: true) }
        }
    }

    private func endMotion(completed: Bool = false) {
        defer {
            stageBackdrop?.close()
            stageBackdrop = nil
        }
        if let motion {
            self.motion = nil
            if completed && motion.entering { player?.fullScreen = true }
            motion.finish(completed: completed)
            enableCursorRects()
        }
        // Rebuild the controls after the video is back on its live surface.
        guard player?.changingFullScreen == true else { return }
        withAnimation(completed ? .easeOut(duration: 0.12) : nil) { player?.changingFullScreen = false }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        endMotion(completed: true)
        playbackFrame = nil
        if playbackHost != nil, player?.fullScreen == true { player?.fullScreen = false }
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        if playbackHost != nil { player?.fullScreen = true }
        endMotion()
    }
    func windowDidMove(_ notification: Notification) { remember() }
    func windowDidEndLiveResize(_ notification: Notification) { remember() }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let blockedClose { blockedClose(); return false }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        endMotion()
        remember()
        if playbackHost != nil { player?.cancelPlaybackInput() }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        refresh = nil
        blockedClose = nil
        delegate = nil
        Self.openWindows.removeAll { $0 === self }
        contentView = nil
        didClose?()
        didClose = nil
    }
}

private struct PanelPage<Page: View>: View {
    let page: Page
    weak var panel: ReadingPanel?
    var body: some View {
        page.pointerControls().environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.closePanel, { [weak panel] in panel?.close() })
            .environment(\.requestPanelClose, { [weak panel] in panel?.performClose(nil) })
            .overlay {
                if let panel {
                    ShortcutHints(guide: panel.shortcutGuide, kind: panel.kind, library: panel.library, panel: panel)
                }
            }
            .backgroundPreferenceValue(PanelControls.self) { controls in
                PanelActions(panel: panel, controls: controls).frame(width: 0, height: 0)
            }
    }
}

private struct PanelActions: NSViewRepresentable {
    weak var panel: ReadingPanel?
    let controls: PanelControls.Value
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        panel?.refresh = controls.refresh
        panel?.blockedClose = controls.blockedClose
    }
}

extension View {
    func panelCloseDisabled(_ disabled: Bool, onAttempt: @escaping () -> Void = {}) -> some View {
        preference(key: PanelControls.self, value: .init(blockedClose: disabled ? onAttempt : nil))
    }

    func childWindow<Item: Identifiable, Content: View>(
        _ title: String, item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        let selected = item.wrappedValue
        return background {
            BoundWindow(title: title, key: selected.map { AnyHashable($0.id) }, page: selected.map(content)) {
                if item.wrappedValue?.id == selected?.id {
                    item.wrappedValue = nil
                    onDismiss?()
                }
            }.frame(width: 0, height: 0)
        }
    }

    func childWindow<Content: View>(
        _ title: String, isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        background {
            let visible = isPresented.wrappedValue
            BoundWindow(title: title, key: visible ? AnyHashable(true) : nil, page: visible ? content() : nil) {
                isPresented.wrappedValue = false
                onDismiss?()
            }.frame(width: 0, height: 0)
        }
    }
}

// Every selection gets its own window. Updates to the same selection keep the
// hosted view's identity. Unmounting the opener doesn't close the document.
private struct BoundWindow<Page: View>: NSViewRepresentable {
    let title: String
    let key: AnyHashable?
    let page: Page?
    let onClose: () -> Void

    final class Anchor: NSView {
        weak var panel: ReadingPanel?
        var current: AnyHashable?
        var request: BoundWindow?
        var scheduled = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { schedule() }
        }
        func schedule() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                guard let owner = self.window, let request = self.request else { return }
                self.update(request, owner: owner)
            }
        }
        func update(_ request: BoundWindow, owner: NSWindow) {
            guard let key = request.key, let page = request.page else {
                let closing = panel
                panel = nil
                current = nil
                closing?.close()
                return
            }
            let content = page.tint(Color.bili)
            if key == current {
                if let panel { updateContent(content, in: panel) }
                return
            }
            let child = ReadingPanel()
            panel = child
            current = key
            child.didClose = { [weak self, weak child] in
                if self?.panel === child { self?.panel = nil; self?.current = nil }
                request.onClose()
            }
            child.present(content, title: request.title, kind: "child." + request.title,
                          size: CGSize(width: 775, height: 600), in: owner)
        }
        private func updateContent<Content: View>(_ page: Content, in window: ReadingPanel) {
            let host = window.contentView as? NSHostingView<PanelPage<Content>>
            host?.rootView = PanelPage(page: page, panel: window)
        }
    }
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.request = self
        if key != nil || view.current != nil { view.schedule() }
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.request = nil }
}
