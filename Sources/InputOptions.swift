import SwiftUI

enum InputOptions {
    static var gestures: Bool { UserDefaults.standard.object(forKey: "trackpadActions") as? Bool ?? true }
    static var sensitivity: CGFloat {
        CGFloat(UserDefaults.standard.object(forKey: "trackpadSensitivity") as? Double ?? 1)
    }
}

private struct LocalSearch: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.focused($focused).background {
            SearchAnchor { focused = true }
        }
    }
}

struct SearchAnchor: NSViewRepresentable {
    let focus: () -> Void
    final class Target: NSView {
        var focus: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.focus = focus }
}

extension View {
    func localSearchTarget() -> some View { modifier(LocalSearch()) }
}
