import SwiftUI

extension View {
    func actionCursor() -> some View { overlay { ActionCursor().allowsHitTesting(false) } }
}

private struct ActionCursor: NSViewRepresentable {
    @Environment(\.isEnabled) private var enabled

    final class Region: NSView {
        var enabled = true
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func resetCursorRects() {
            if enabled { addCursorRect(visibleRect, cursor: .pointingHand) }
        }
    }

    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {
        guard view.enabled != enabled else { return }
        view.enabled = enabled
        view.window?.invalidateCursorRects(for: view)
    }
}
