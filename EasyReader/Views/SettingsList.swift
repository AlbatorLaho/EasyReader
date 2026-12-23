import SwiftUI

extension View {
    /// The padding keeps rows from drawing over a border around the list.
    func settingsListStyle() -> some View {
        listStyle(.inset).clipped().padding(1)
    }

    func settingsRow() -> some View {
        padding(.vertical, 2).background(ScrollerFocusBlocker())
    }
}

/// Keeps Tab from stopping at the scroll bar of the list it's in.
private struct ScrollerFocusBlocker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { BlockerView() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class BlockerView: NSView {
        override func viewDidMoveToWindow() {
            guard let scrollView = enclosingScrollView, !(scrollView.verticalScroller is UnfocusableScroller) else { return }
            scrollView.verticalScroller = UnfocusableScroller()
        }
    }

    // AppKit resets `refusesFirstResponder` each time the scroll bar shows.
    private final class UnfocusableScroller: NSScroller {
        override static var isCompatibleWithOverlayScrollers: Bool { true }
        override var acceptsFirstResponder: Bool { false }
        override var canBecomeKeyView: Bool { false }
    }
}
