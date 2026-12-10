import AppKit

enum WorkspacePalette {
    static func inputOutline(for appearance: NSAppearance, increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast) -> NSColor {
        if isLight(appearance) { return gray(increaseContrast ? 0x36 : 0x67) }
        return gray(increaseContrast ? 0xD4 : 0x98)
    }
    static let workspace = light(gray(0xE5), otherwise: .windowBackgroundColor)
    static let pane = gray(0xD7)
    static let table = gray(0xEB)
    static let alternateRow = gray(0xE2)
    static let plot = light(gray(0xDF), otherwise: .textBackgroundColor)
    static let controlCanvas = light(gray(0xDF), otherwise: .controlBackgroundColor)
    static let proofSurround = light(gray(0xD5), otherwise: .controlBackgroundColor)
    static let paperSurround = light(gray(0xD5), otherwise: .underPageBackgroundColor)
    static let paneCaption = NSColor(name: nil) { appearance in
        guard isLight(appearance) else { return .secondaryLabelColor }
        return gray(appearance.name == .accessibilityHighContrastAqua ? 0x40 : 0x55)
    }

    static func isLight(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
    }

    static func light(_ color: NSColor, otherwise fallback: NSColor) -> NSColor {
        NSColor(name: nil) { isLight($0) ? color : fallback }
    }

    private static func gray(_ level: UInt8) -> NSColor {
        // Equal sRGB channels keep the surround free of a warm or cool cast.
        let channel = CGFloat(level) / 255
        return NSColor(srgbRed: channel, green: channel, blue: channel, alpha: 1)
    }

    static func shadePane(_ view: NSView) {
        let background = PaneBackground(frame: view.bounds)
        background.autoresizingMask = [.width, .height]
        view.addSubview(background, positioned: .below, relativeTo: nil)
    }

    static func shadeStripedRow(_ view: NSTableRowView, at row: Int) {
        let stripe = row % 2
        view.backgroundColor = light(stripe == 0 ? table : alternateRow, otherwise: .alternatingContentBackgroundColors[stripe])
    }

    private final class PaneBackground: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard WorkspacePalette.isLight(effectiveAppearance) else { return }
            WorkspacePalette.pane.setFill()
            dirtyRect.fill()
        }
    }
}

private extension NSTextField {
    func drawInputOutline() {
        guard isEnabled, isEditable, isBezeled else { return }
        let rect = alignmentRect(forFrame: bounds).insetBy(dx: 0.5, dy: 0.5)
        let radius: CGFloat = self is NSSearchField ? rect.height / 2 : 5
        let outline = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        WorkspacePalette.inputOutline(for: effectiveAppearance).setStroke()
        outline.stroke()
    }
}

class FormTextField: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawInputOutline()
    }
}

final class FormSearchField: NSSearchField {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawInputOutline()
    }
}

final class FormTokenField: NSTokenField {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawInputOutline()
    }
}
