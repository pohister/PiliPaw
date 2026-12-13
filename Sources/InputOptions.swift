import SwiftUI

enum InputOptions {
    static var gestures: Bool { UserDefaults.standard.object(forKey: "trackpadActions") as? Bool ?? true }
    static var sensitivity: CGFloat {
        CGFloat(UserDefaults.standard.object(forKey: "trackpadSensitivity") as? Double ?? 1)
    }
}

struct LocalSearchField: View {
    let title: String
    @Binding private var text: String
    let onExit: (() -> Void)?
    @FocusState private var focused: Bool

    init(_ title: String, text: Binding<String>, onExit: (() -> Void)? = nil) {
        self.title = title
        _text = text
        self.onExit = onExit
    }

    var body: some View {
        TextField(title, text: $text).focused($focused).background {
            SearchAnchor(focused: focused) {
                if focused {
                    focused = false
                    if let onExit { onExit() }
                    else { text = "" }
                } else {
                    focused = true
                }
            }
        }
    }
}

struct SearchAnchor: NSViewRepresentable {
    let focused: Bool
    let toggle: () -> Void
    final class Target: NSView {
        var focused = false
        var toggle: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) {
        view.focused = focused
        view.toggle = toggle
    }
}
