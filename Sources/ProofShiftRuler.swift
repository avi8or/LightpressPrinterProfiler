import AppKit

final class ProofShiftRuler: NSView, NSPopoverDelegate {
    let side: Int
    var bands = ProofBands.defaults {
        didSet {
            selection = min(selection, bands.starts.count - 1)
            needsDisplay = true
            if bands.starts != oldValue.starts {
                readouts.removeAll()
                if window != nil { NSAccessibility.post(element: self, notification: .valueChanged) }
            }
        }
    }
    var first: Int = 2 { didSet { needsDisplay = true } }
    var isolated: Int? { didSet { needsDisplay = true } }
    var includeTail = true { didSet { needsDisplay = true } }
    var unit = "ΔE00" { didSet { updateAccessibility() } }
    var outputName: String { didSet { updateAccessibility() } }
    var titleForEditor: String { outputName + " bands" }
    var defaultBands = ProofBands.defaults
    var otherBands: ProofBands?
    var linked = true
    var maximum: Double { unit == "ΔE00" ? 100 : 400 }
    var onClear: (() -> Void)?
    var onApply: ((ProofBands, Int) -> Void)?
    var onEdit: ((ProofBands) -> Void)?
    var onIsolate: ((Int) -> Void)?
    var onPreview: ((Int?) -> Void)?
    var onSelectCutoff: ((Int) -> Void)?
    var onDrag: ((ProofBands?) -> Void)?

    private var selection = 0 {
        didSet {
            needsDisplay = true
            if oldValue != selection { NSAccessibility.post(element: self, notification: .valueChanged) }
        }
    }
    private var tracking: NSTrackingArea?
    private var hoveredDivider: Int? { didSet { needsDisplay = true } }
    private var hoveredBand: Int?
    private var readouts = [NSRect]()
    private let popover = NSPopover()
    private var editedColors: ProofBands?
    private var discarding = false
    var commitsPopover: Bool {
        let event = NSApp.currentEvent
        return !discarding && !(event?.type == .keyDown && event?.keyCode == 53)
    }
    func dismissEditor() { popover.close() }
    func resizeEditor(_ editor: ProofBandEditor) {
        guard popover.isShown, popover.contentViewController?.view === editor else { return }
        popover.contentSize = editor.fittingSize
    }
    // Keep the initial palette for cancellation because a linked preview can update both rulers
    private var grab: (x: CGFloat, original: ProofBands, movable: Bool)?
    private var dragging: ProofBands?
    private var keyboardFocus = false
    private var indicated: Int? {
        if grab?.movable == true { return selection }
        return hoveredDivider ?? (keyboardFocus ? selection : nil)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 60) }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        event?.modifierFlags.contains(.control) == true
    }
    private var track: NSRect { NSRect(x: bounds.minX, y: bounds.maxY - 29, width: bounds.width, height: 22) }
    private var scale: Double {
        let last = (grab?.original ?? bands).starts.last ?? 0
        return max(15, (last / 5).rounded(.down) * 5 + 5)
    }
    private func x(_ value: Double) -> CGFloat { track.minX + min(1, value / scale) * track.width }
    private func value(at p: NSPoint) -> Double { max(0, min(1, (p.x - track.minX) / max(1, track.width))) * scale }

    init(side: Int) {
        self.side = side
        outputName = side == 0 ? "A" : "B"
        super.init(frame: .zero)
        focusRingType = .none
        toolTip = "Drag a divider to move it or click it to set the cutoff. Click a band to isolate it. Double-click to add a divider. Right-click or press E to edit."
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        updateAccessibility()
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Previous divider") { [weak self] in
                guard let self, self.selection > 0 else { return false }
                self.selection -= 1
                return true
            },
            NSAccessibilityCustomAction(name: "Next divider") { [weak self] in
                guard let self, self.selection + 1 < self.bands.starts.count else { return false }
                self.selection += 1
                return true
            },
            NSAccessibilityCustomAction(name: "Set cutoff") { [weak self] in self?.accessibilityPerformPress() ?? false },
            NSAccessibilityCustomAction(name: "Edit band") { [weak self] in
                guard let self else { return false }
                self.editSelection()
                return true
            },
            NSAccessibilityCustomAction(name: "Isolate band") { [weak self] in
                guard let self else { return false }
                self.onIsolate?(self.selection)
                return true
            }
        ])
    }
    private func updateAccessibility() {
        setAccessibilityLabel(titleForEditor + " · Divider")
        setAccessibilityHelp("Up and down select a divider. Left and right adjust by 0.1 " + unit + ". Space sets the cutoff. Return isolates the band. Escape clears isolation. E edits the band. Delete removes a divider.")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let shown = dragging ?? bands
        let path = NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSColor.secondaryLabelColor.withAlphaComponent(0.16).setFill()
        track.fill()
        for i in shown.starts.indices {
            let start = x(shown.starts[i])
            let end = i + 1 < shown.starts.count ? x(shown.starts[i + 1]) : track.maxX
            let segment = NSRect(x: start, y: track.minY, width: end - start, height: track.height)
            let active = isolated.map { $0 == i } ?? (i >= first && (includeTail || i != shown.starts.count - 1))
            shown.colors[i].withAlphaComponent(active || i == hoveredBand ? 1 : 0.42).setFill()
            segment.fill()
            if i == hoveredBand, segment.width > 2 {
                NSColor.labelColor.withAlphaComponent(0.7).setStroke()
                let outline = NSBezierPath(rect: segment.insetBy(dx: 1, dy: 1))
                outline.lineWidth = 2
                outline.stroke()
            }
        }
        NSColor.secondaryLabelColor.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 2
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()

        for i in shown.starts.indices {
            let width: CGFloat = indicated == i ? (keyboardFocus || grab != nil ? 8 : 7) : 5
            let center = min(bounds.maxX - width / 2, max(bounds.minX + width / 2, x(shown.starts[i])))
            let grip = NSRect(x: center - width / 2, y: track.midY - 18, width: width, height: 36)
            NSColor.black.withAlphaComponent(0.83).setFill()
            NSBezierPath(roundedRect: grip, xRadius: width / 2, yRadius: width / 2).fill()
            NSColor.white.setFill()
            NSBezierPath(roundedRect: grip.insetBy(dx: (width - 2) / 2, dy: 2), xRadius: 1, yRadius: 1).fill()
        }
        drawReadouts(shown)
    }

    /// Favor the active divider and cutoff when the labels cannot all fit
    private func drawReadouts(_ shown: ProofBands) {
        struct Mark {
            let anchor: CGFloat, width: CGFloat, text: NSString, font: NSFont, color: NSColor, priority: Int, index: Int?
            var center: CGFloat
        }
        var marks = [Mark]()
        readouts = Array(repeating: .zero, count: shown.starts.count)
        func add(_ value: Double, divider: Int? = nil) {
            let active = divider != nil && divider == indicated
            let cutoff = divider == first
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: active || cutoff ? .semibold : .regular)
            let number = value.formatted(.number.precision(.fractionLength(divider == nil ? 0...0 : 1...3))) as NSString
            let width = ceil(number.size(withAttributes: [.font: font]).width)
            let color: NSColor = cutoff ? .controlAccentColor : divider == nil ? .secondaryLabelColor : .labelColor
            let priority = active ? 3 : cutoff ? 2 : divider == nil ? 0 : 1
            marks.append(Mark(anchor: x(value), width: width, text: number, font: font, color: color,
                              priority: priority, index: divider, center: x(value)))
        }
        if shown.starts[0] > 0 { add(0) }
        for i in shown.starts.indices { add(shown.starts[i], divider: i) }
        if shown.starts.last != scale { add(scale) }

        let gap: CGFloat = 4
        while marks.reduce(-gap, { $0 + $1.width + gap }) > bounds.width,
              let index = marks.indices.min(by: { marks[$0].priority < marks[$1].priority }) {
            marks.remove(at: index)
        }
        var left = bounds.minX
        for i in marks.indices {
            let half = marks[i].width / 2
            marks[i].center = max(marks[i].anchor, left + half)
            left = marks[i].center + half + gap
        }
        var right = bounds.maxX
        for mark in marks.reversed() {
            let center = min(mark.center, right - mark.width / 2)
            let origin = NSPoint(x: center - mark.width / 2, y: track.minY - 31)
            if mark.priority > 0, abs(center - mark.anchor) > 2 {
                NSColor.secondaryLabelColor.withAlphaComponent(0.65).setStroke()
                NSBezierPath.strokeLine(from: NSPoint(x: mark.anchor, y: track.minY - 11),
                                        to: NSPoint(x: center, y: origin.y + 14))
            }
            mark.text.draw(at: origin, withAttributes: [.font: mark.font, .foregroundColor: mark.color])
            if let i = mark.index { readouts[i] = NSRect(origin: origin, size: NSSize(width: mark.width, height: 15)).insetBy(dx: -2, dy: -1) }
            right = origin.x - gap
        }
    }

    // Exact decimal neighbors may leave no valid 0.1 step for a selectable divider
    private func steps(for index: Int) -> ClosedRange<Double>? {
        let starts = (grab?.original ?? bands).starts
        let lower = index == 0 ? 0 : floor(starts[index - 1] * 10) + 1
        let upper = index + 1 == starts.count ? maximum * 10 : ceil(starts[index + 1] * 10) - 1
        return lower <= upper ? lower...upper : nil
    }
    private func adjusted(_ value: Double) -> ProofBands? {
        let original = grab?.original ?? bands
        var starts = original.starts
        guard let range = steps(for: selection) else { return nil }
        starts[selection] = min(range.upperBound, max(range.lowerBound, (value * 10).rounded())) / 10
        return ProofBands(starts: starts, colors: original.colors)
    }

    private func step(_ amount: Double) -> Bool {
        let current = bands.starts[selection]
        guard let edited = adjusted(current + amount), (edited.starts[selection] - current) * amount > 0 else { return false }
        onEdit?(edited)
        return true
    }
    override func accessibilityValue() -> Any? { (dragging ?? bands).starts[selection] }
    override func accessibilityValueDescription() -> String? {
        let shown = dragging ?? bands
        return shown.name(at: selection) + " · " + shown.starts[selection].formatted() + " " + unit + (selection == first ? ", cutoff" : "") + (selection == isolated ? ", isolated" : "")
    }
    override func accessibilityPerformIncrement() -> Bool { step(0.1) }
    override func accessibilityPerformDecrement() -> Bool { step(-0.1) }
    override func accessibilityPerformPress() -> Bool {
        guard let onSelectCutoff else { return false }
        onSelectCutoff(selection)
        return true
    }
    override func becomeFirstResponder() -> Bool {
        keyboardFocus = true
        needsDisplay = true
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        keyboardFocus = false
        cancelDrag()
        needsDisplay = true
        return super.resignFirstResponder()
    }
    override func keyDown(with event: NSEvent) {
        if grab != nil {
            if event.keyCode == 53 { cancelDrag() }
            return
        }
        keyboardFocus = true
        hoveredDivider = nil
        preview(nil)
        if event.characters?.lowercased() == "e" {
            editSelection()
            return
        }
        switch event.keyCode {
        case 123: _ = step(-0.1)
        case 124: _ = step(0.1)
        case 125: selection = min(selection + 1, bands.starts.count - 1)
        case 126: selection = max(0, selection - 1)
        case 49: onSelectCutoff?(selection)
        case 36, 76: onIsolate?(selection)
        case 53: onClear?()
        case 51, 117: removeDivider(selection)
        default: super.keyDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate], owner: self)
        tracking = area
        addTrackingArea(area)
    }
    func divider(at p: NSPoint) -> Int? {
        guard bounds.contains(p), abs(p.y - track.midY) <= 18 else { return nil }
        let distances = bands.starts.map { abs(x($0) - p.x) }
        guard let index = distances.indices.min(by: { distances[$0] < distances[$1] }), distances[index] <= 7 else { return nil }
        return index
    }
    func movableDivider(at p: NSPoint) -> Int? {
        guard let i = divider(at: p), let range = steps(for: i) else { return nil }
        let value = bands.starts[i]
        return range.lowerBound / 10 < value || value < range.upperBound / 10 ? i : nil
    }
    private func preview(_ band: Int?) {
        guard hoveredBand != band else { return }
        hoveredBand = band
        needsDisplay = true
        onPreview?(band)
    }
    private func updatePointer(_ event: NSEvent) {
        if let grab {
            (grab.movable ? NSCursor.columnResize : .arrow).set()
            return
        }
        guard !popover.isShown, NSEvent.pressedMouseButtons == 0 || event.type == .leftMouseUp else { return }
        let point = convert(event.locationInWindow, from: nil)
        hoveredDivider = movableDivider(at: point)
        if hoveredDivider != nil { NSCursor.columnResize.set() }
        else if readouts.contains(where: { $0.contains(point) }) { NSCursor.pointingHand.set() }
        else { NSCursor.arrow.set() }
        preview(divider(at: point) == nil && track.contains(point) ? bands.band(for: Float(value(at: point))) : nil)
    }
    override func cursorUpdate(with event: NSEvent) { updatePointer(event) }
    override func mouseEntered(with event: NSEvent) { updatePointer(event) }
    override func mouseMoved(with event: NSEvent) { updatePointer(event) }
    override func mouseExited(with event: NSEvent) {
        if grab != nil { updatePointer(event); return }
        hoveredDivider = nil
        preview(nil)
    }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        window?.makeFirstResponder(self)
        keyboardFocus = false
        hoveredDivider = nil
        preview(nil)
        let point = convert(event.locationInWindow, from: nil)
        if let index = divider(at: point) {
            selection = index
            grab = (point.x, bands, movableDivider(at: point) != nil)
            updatePointer(event)
        } else if track.contains(point) {
            if event.clickCount == 2 {
                insertDivider(at: value(at: point))
            } else if let index = bands.band(for: Float(value(at: point))) {
                selection = index
                onIsolate?(index)
            } else { onClear?() }
        } else if let index = readouts.firstIndex(where: { $0.contains(point) }), bands.starts.indices.contains(index) {
            selection = index
            onSelectCutoff?(index)
        } else {
            onClear?()
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let grab, grab.movable else { return }
        NSCursor.columnResize.set()
        let delta = convert(event.locationInWindow, from: nil).x - grab.x
        guard dragging != nil || abs(delta) >= 2 else { return }
        let value = grab.original.starts[selection] + delta / max(1, track.width) * scale
        guard let edited = adjusted(min(scale, value)), edited != dragging else { return }
        dragging = edited
        needsDisplay = true
        onDrag?(edited)
    }
    override func mouseUp(with event: NSEvent) {
        guard let grab else { return }
        let edited = dragging
        cancelDrag()
        if let edited {
            if edited != grab.original { onEdit?(edited) }
        } else { onSelectCutoff?(selection) }
        updatePointer(event)
    }
    private func cancelDrag() {
        guard let original = grab?.original else { return }
        grab = nil
        hoveredDivider = nil
        NSCursor.arrow.set()
        needsDisplay = true
        guard dragging != nil else { return }
        dragging = nil
        if bands != original { bands = original }
        onDrag?(nil)
    }
    @objc private func lostWindow() {
        cancelDrag()
        hoveredDivider = nil
        preview(nil)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        if newWindow !== window {
            lostWindow()
            discarding = true
            popover.close()
            discarding = false
        }
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(lostWindow), name: NSWindow.didResignKeyNotification, object: newWindow)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func insertDivider(at value: Double) {
        let start = (value * 10).rounded() / 10
        var starts = bands.starts, colors = bands.colors
        guard starts.count < ProofBands.capacity, start <= maximum, !starts.contains(start) else { return }
        let i = starts.firstIndex { $0 > start } ?? starts.count
        let left: NSColor = i == 0 ? .white : colors[i - 1]
        let right: NSColor = i == colors.count ? .black : colors[i]
        starts.insert(start, at: i)
        let tint = left.blended(withFraction: 0.5, of: right) ?? left
        colors.insert(tint.withAlphaComponent(colors[0].alphaComponent), at: i)
        if let edited = ProofBands(starts: starts, colors: colors) {
            onEdit?(edited)
            selection = min(i, bands.starts.count - 1)
        }
    }
    private func removeDivider(_ index: Int) {
        var starts = bands.starts, colors = bands.colors
        guard starts.count > 1, starts.indices.contains(index) else { return }
        starts.remove(at: index)
        colors.remove(at: index)
        if let edited = ProofBands(starts: starts, colors: colors) { onEdit?(edited) }
    }
    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        keyboardFocus = false
        hoveredDivider = nil
        preview(nil)
        let point = convert(event.locationInWindow, from: nil)
        selection = divider(at: point) ?? readouts.indices.first(where: { bands.starts.indices.contains($0) && readouts[$0].contains(point) })
            ?? bands.band(for: Float(value(at: point))) ?? 0
        editSelection(at: point.x)
    }
    private func editSelection(at location: CGFloat? = nil) {
        guard window != nil else { return }
        popover.close()
        let editor = ProofBandEditor(self, index: selection)
        let controller = NSViewController()
        controller.view = editor
        popover.contentViewController = controller
        popover.delegate = editor
        popover.animates = false
        popover.behavior = .semitransient
        popover.contentSize = editor.fittingSize
        let anchor = NSRect(x: location ?? x(bands.starts[selection]), y: track.minY, width: 1, height: track.height)
        popover.show(relativeTo: anchor, of: self, preferredEdge: .minY)
    }
    func editBands() {
        guard let window else { return }
        popover.close()
        preview(nil)
        ProofBandEditor(self).beginSheet(in: window)
    }
    func previewEdit(_ value: ProofBands?) {
        dragging = value
        needsDisplay = true
        onDrag?(value)
    }
    func editColors(_ anchor: NSView) {
        popover.close()
        preview(nil)
        let original = bands
        let controller = ProofBandEditor.schemeController(self, colors: original.colors, showOpacity: true) { [weak self] colors in
            guard let self, let next = ProofBands(starts: original.starts, colors: colors) else { return }
            self.editedColors = next
            self.previewEdit(next)
        }
        popover.contentViewController = controller
        popover.delegate = self
        popover.behavior = .semitransient
        popover.animates = false
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }
    func popoverWillClose(_ notification: Notification) {
        guard let editedColors else { return }
        self.editedColors = nil
        previewEdit(nil)
        if commitsPopover { onEdit?(editedColors) }
    }
}
