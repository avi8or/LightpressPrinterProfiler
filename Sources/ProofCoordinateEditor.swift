import AppKit

/// Coordinates stay relative to the upright original when a crop limits the valid range
final class ProofCoordinateEditor: NSObject {
    private let area: ProofCrop
    private let pins: [ProofPoint], marks: [ProofMark]
    private let item: ProofDrawing?
    private let shape = NSSegmentedControl(labels: ["Point", "Line", "Area"], trackingMode: .selectOne, target: nil, action: nil)
    private let values: [LiveTextField]
    private let counts: [Int]
    private let count = LiveTextField()
    private let quantity = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "")
    private var refresh: (() -> Void)?
    private var kind: ProofMark.Kind? { shape.selectedSegment == 0 ? nil : shape.selectedSegment == 1 ? .line : .area }

    init(area: ProofCrop, pins: [ProofPoint], marks: [ProofMark], item: ProofDrawing?, tool: ProofTool, counts: [Int]) {
        self.area = area
        self.pins = pins
        self.marks = marks
        self.item = item
        self.counts = counts
        var start = ProofPoint(x: area.x, y: area.y)
        var end = ProofPoint(x: area.x + area.width - 1, y: area.y + area.height - 1)
        var initial = tool == .pan ? ProofMark.Kind.line : tool.markKind
        var amount: Int?
        switch item {
        case .pin(let i): start = pins[i]; initial = nil
        case .mark(let i):
            let mark = marks[i]
            start = mark.from; end = mark.to; initial = mark.kind; amount = mark.count
        case nil: break
        }
        values = [start.x, start.y, end.x, end.y].map { LiveTextField(string: String($0)) }
        super.init()
        shape.selectedSegment = initial == .area ? 2 : initial == .line ? 1 : 0
        shape.target = self
        shape.action = #selector(changeShape)
        shape.setAccessibilityLabel("Drawing shape")
        shape.isEnabled = item == nil
        changeShape()
        if let amount { count.stringValue = String(amount) }
    }

    @objc private func changeShape() {
        for field in [values[2], values[3], count] { field.isEnabled = kind != nil }
        quantity.stringValue = kind == .area ? "Per side" : "Samples"
        count.setAccessibilityLabel(quantity.stringValue)
        count.stringValue = kind.map { String(counts[$0 == .line ? 0 : 1]) } ?? "1"
        refresh?()
    }

    private func point(_ index: Int) -> ProofPoint? {
        guard let x = Int(values[index].stringValue), let y = Int(values[index + 1].stringValue) else { return nil }
        let point = ProofPoint(x: x, y: y)
        return area.contains(point) ? point : nil
    }

    private var mark: ProofMark? {
        guard let kind, let from = point(0), let to = point(2), let n = Int(count.stringValue), kind.counts.contains(n) else { return nil }
        var mark = ProofMark(kind: kind, from: from, to: to, count: n)
        if case .mark(let i) = item, n == marks[i].count {
            mark.excluded = marks[i].excluded
            mark.omitted = marks[i].omitted
            mark.absoluteRounding = marks[i].absoluteRounding
        }
        return mark
    }

    private func problem() -> String? {
        summary.stringValue = " "
        guard let start = point(0), kind == nil || point(2) != nil else {
            return "Use X \(area.x)–\(area.x + area.width - 1), Y \(area.y)–\(area.y + area.height - 1)."
        }
        if let kind {
            guard let mark else { return "Enter \(kind.counts.lowerBound)–\(kind.counts.upperBound) samples" + (kind == .area ? " per side." : ".") }
            guard !mark.points.isEmpty else { return "These coordinates leave no samples after exclusions. Extend the drawing or change the sample count." }
            if marks.indices.contains(where: { .mark($0) != item && marks[$0] == mark }) { return "This drawing already exists." }
            summary.stringValue = mark.descriptionForSampling
        } else if pins.indices.contains(where: { .pin($0) != item && pins[$0] == start }) { return "This point already exists." }
        return nil
    }

    func begin(in window: NSWindow, apply: @escaping ([ProofPoint], [ProofMark], ProofDrawing) -> Void) {
        let sheet = NSAlert()
        sheet.messageText = item == nil ? "Add drawing" : "Edit " + (kind?.rawValue.lowercased() ?? "point")
        sheet.informativeText = "Measure from the top left of the original image. X \(area.x)–\(area.x + area.width - 1)   Y \(area.y)–\(area.y + area.height - 1)"
        let ok = sheet.addButton(withTitle: item == nil ? "Add drawing" : "Apply")
        sheet.addButton(withTitle: "Cancel")
        func coordinates(_ name: String, _ offset: Int) -> [NSView] {
            let x = values[offset], y = values[offset+1]
            x.setAccessibilityLabel(name + " X")
            y.setAccessibilityLabel(name + " Y")
            let row = workStack([NSTextField(labelWithString: "X"), x, NSTextField(labelWithString: "Y"), y])
            x.widthAnchor.constraint(equalTo: y.widthAnchor).isActive = true
            return [NSTextField(labelWithString: name), row]
        }
        var rows = [[NSView]]()
        if item == nil { rows.append([NSTextField(labelWithString: "Shape"), shape]) }
        let pointOnly = item != nil && kind == nil
        rows.append(coordinates(pointOnly ? "Point" : "Start", 0))
        if !pointOnly { rows += [coordinates("End", 2), [quantity, count]] }
        for field in values + [count] { field.alignment = .right; field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular) }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        summary.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        summary.textColor = .secondaryLabelColor
        let form = workStack(pointOnly ? [grid] : [grid, summary], vertical: true)
        grid.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        let gated = formGate(form, confirm: ok, watching: values + [count]) { [weak self] in self?.problem() }
        refresh = gated.refresh
        sheet.fitAccessory(gated.view, relativeTo: window, preferredWidth: 330)
        sheet.beginSheetModal(for: window) { [self] response in
            shape.target = nil
            guard response == .alertFirstButtonReturn, problem() == nil else { return }
            if let mark {
                var next = marks
                if case .mark(let i) = item { next[i] = mark } else { next.append(mark) }
                apply(pins, next, item ?? .mark(marks.count))
            } else if let point = point(0) {
                var next = pins
                if case .pin(let i) = item { next[i] = point } else { next.append(point) }
                apply(next, marks, item ?? .pin(pins.count))
            }
        }
    }
}
