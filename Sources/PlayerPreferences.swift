import SwiftUI

struct NavigationLabelStyle: LabelStyle {
    var showTitle: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.frame(width: 20, alignment: .center)
            if showTitle {
                configuration.title.lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: showTitle ? .leading : .center)
    }
}

struct PlayerSurfaceInput: NSViewRepresentable {
    let player: Playback
    let wheel: Bool
    final class Region: NSView {
        var monitor: Any?
        var wheel = false
        var rightPressed = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Region {
        let region = Region()
        region.monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .rightMouseDown, .rightMouseUp]) {
            [weak region, weak player] event in
            guard let region, let player, let window = region.window else { return event }
            let inside = window === event.window && window.attachedSheet == nil
                && player.canUseSurface && region.visibleRect.contains(region.convert(event.locationInWindow, from: nil))
            // Commit on release so a cancelled press or drag outside never
            // changes the window while AppKit is tracking the mouse.
            if event.type == .rightMouseDown {
                region.rightPressed = inside
                return inside ? nil : event
            }
            if event.type == .rightMouseUp {
                guard region.rightPressed else { return event }
                region.rightPressed = false
                if inside { player.togglePresentation(inWindow: true) }
                return nil
            }
            guard window.isKeyWindow, event.window === window else { return event }
            guard window.attachedSheet == nil,
                  event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty else {
                player.cancelSlide()
                player.input.pinch = nil
                return event
            }
            let handled = event.type == .magnify ? player.pinchVideo(event, inside: inside)
                : player.slideVideo(event, inside: inside, wheel: region.wheel)
            return handled ? nil : event
        }
        return region
    }
    func updateNSView(_ view: Region, context: Context) { view.wheel = wheel }
    static func dismantleNSView(_ view: Region, coordinator: ()) {
        if let monitor = view.monitor {
            NSEvent.removeMonitor(monitor)
            view.monitor = nil
        }
    }
}

extension Subtitle {
    static func preferred(_ tracks: [Subtitle], mode: Int, muted: Bool) -> Subtitle? {
        guard mode != 0 else { return nil }
        if let manual = tracks.first(where: { !$0.generated }) { return manual }
        return mode == 1 || (mode == 3 && muted) ? tracks.first : nil
    }
}
