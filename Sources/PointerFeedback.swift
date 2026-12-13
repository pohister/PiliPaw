import SwiftUI

// Keep hover local to the control. A highlight must not change its layout,
// swallow a click, or turn a swipe over a card into a different gesture.
private struct PointerFeedback<Outline: InsettableShape>: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var inside = State(initialValue: false)
    let shape: Outline
    let outlineOnly: Bool

    func body(content: Content) -> some View {
        content.overlay {
            shape
                .fill(Color.bili.opacity(outlineOnly ? 0 : scheme == .dark ? 0.18 : 0.10))
                .strokeBorder(Color.bili.opacity(0.44), lineWidth: 1)
                .opacity(enabled && inside.wrappedValue ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: inside.wrappedValue)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .onHover { inside.wrappedValue = $0 }
    }
}

// Decorate the native controls so keyboard shortcuts, roles, menu tracking,
// selected states and the original press feedback stay with their own styles.
private struct PointerButton<Base: PrimitiveButtonStyle>: PrimitiveButtonStyle {
    let base: Base
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration).buttonStyle(base).pointerHighlight()
    }
}

private struct PointerMenu<Base: MenuStyle>: MenuStyle {
    let base: Base
    func makeBody(configuration: Configuration) -> some View {
        // AppKit disables menu commands that inherit our custom PrimitiveButtonStyle.
        // Keep hover feedback on the menu trigger and let SwiftUI build native items.
        Menu(configuration).buttonStyle(.automatic).menuStyle(base).pointerHighlight()
    }
}

private struct PointerToggle<Base: ToggleStyle>: ToggleStyle {
    let base: Base
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(base).pointerHighlight()
    }
}

extension View {
    func pointerHighlight(outlineOnly: Bool = false) -> some View {
        pointerHighlight(in: RoundedRectangle(cornerRadius: 5, style: .continuous), outlineOnly: outlineOnly)
    }

    func pointerHighlight<S: InsettableShape>(in shape: S, outlineOnly: Bool = false) -> some View {
        modifier(PointerFeedback(shape: shape, outlineOnly: outlineOnly))
    }

    func hoverButtons<S: PrimitiveButtonStyle>(_ style: S) -> some View {
        buttonStyle(PointerButton(base: style))
    }

    func hoverMenus<S: MenuStyle>(_ style: S) -> some View {
        menuStyle(PointerMenu(base: style))
    }

    func pointerControls() -> some View {
        hoverButtons(.automatic).hoverMenus(.automatic).toggleStyle(PointerToggle(base: .automatic))
    }
}
