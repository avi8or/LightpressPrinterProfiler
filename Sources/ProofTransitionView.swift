import AppKit

extension ProofTransitionSeries {
    func view(ledger: WorkGrid, artwork: URL, pair: ProofPair, profiles: [WorkICC], screen: NSColorSpace) -> NSView {
        var heading = "Line \(lineIndex + 1) · Separation between samples · Absolute D50 · ΔE00"
        if repeated > 0 { heading += " · \(repeated) repeated \(repeated == 1 ? "position" : "positions")" }
        let title = NSTextField(wrappingLabelWithString: heading)
        title.font = .preferredFont(forTextStyle: .headline)
        guard !segments.isEmpty else {
            let hint = NSTextField(wrappingLabelWithString: "To compare samples, keep two consecutive points on the line that fall on different pixels.")
            return workStack([title, hint], vertical: true)
        }

        let chart = TransitionPlot(series: self)
        let crops = TransitionCrops(area: pair.crop)
        let selection = NSTextField(wrappingLabelWithString: "")
        selection.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        ledger.table.allowsMultipleSelection = true
        let table = TransitionTable(segments: segments) { [weak ledger] row in
            let segment = segments[row]
            chart.selected = row
            crops.segment = segment
            selection.stringValue = segment.caption
            ledger?.table.selectRowIndexes(IndexSet([segment.fromRow, segment.toRow]), byExtendingSelection: false)
        }
        chart.pick = { [weak table] row in table?.select(row) }
        let comparison = workStack([chart, table])
        let panel = workStack([title, comparison, selection, crops], vertical: true)
        for child in panel.arrangedSubviews {
            child.widthAnchor.constraint(equalTo: panel.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            comparison.heightAnchor.constraint(equalToConstant: 124),
            chart.heightAnchor.constraint(equalTo: comparison.heightAnchor),
            table.heightAnchor.constraint(equalTo: comparison.heightAnchor),
            table.widthAnchor.constraint(equalToConstant: 343),
            crops.heightAnchor.constraint(equalToConstant: 88)
        ])
        table.select(0)
        crops.render(artwork: artwork, pair: pair, profiles: profiles, screen: screen)
        return panel
    }
}

private final class TransitionTable: NSScrollView, NSTableViewDelegate, NSTableViewDataSource {
    private let table = StationarySelectionTable()
    private let segments: [ProofTransitionSeries.Segment]
    private let change: (Int) -> Void

    init(segments: [ProofTransitionSeries.Segment], change: @escaping (Int) -> Void) {
        self.segments = segments
        self.change = change
        super.init(frame: .zero)
        table.style = .fullWidth
        table.intercellSpacing = NSSize(width: 6, height: 2)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (i, title) in ["Segment", "Original", "A", "B"].enumerated() {
            let column = NSTableColumn(identifier: .init(String(i)))
            column.title = title
            column.width = [97, 75, 62, 62][i]
            if i != 0 { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        table.identifier = NSUserInterfaceItemIdentifier("proofTransitionSegments")
        table.setAccessibilityLabel("Separation between consecutive samples in ΔE00, absolute D50")
        table.allowsColumnReordering = false
        table.allowsEmptySelection = false
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 22
        table.delegate = self
        table.dataSource = self
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        documentView = table
        table.reloadData()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func numberOfRows(in tableView: NSTableView) -> Int { segments.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let id = column?.identifier, let i = Int(id.rawValue) else { return nil }
        let segment = segments[row]
        let value = i == 0 ? segment.range : String(format: "%.3f", [segment.original, segment.a, segment.b][i - 1])
        return SwatchCell.render(in: tableView, text: value, color: nil, hint: segment.caption,
                                 font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                 alignment: i == 0 ? .left : .right)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if segments.indices.contains(table.selectedRow) { change(table.selectedRow) }
    }

    func select(_ row: Int) {
        if row == table.selectedRow { change(row) }
        else { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        table.scrollRowToVisible(row)
    }
}

private final class TransitionPlot: NSView {
    private let series: ProofTransitionSeries
    private let maximum: Double
    private var graph: NSRect { NSRect(x: 44, y: 24, width: max(1, bounds.width - 58), height: max(1, bounds.height - 58)) }
    var pick: ((Int) -> Void)?
    var selected = 0 {
        didSet {
            let segment = series.segments[selected]
            setAccessibilityValue("Segment " + segment.range + ". " + segment.caption)
            needsDisplay = true
        }
    }

    init(series: ProofTransitionSeries) {
        self.series = series
        let peak = series.segments.reduce(0.0) { max($0, $1.original, $1.a, $1.b) }
        maximum = max(0.1, ceil(peak * 10) / 10)
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Absolute D50 separation in ΔE00. Select a segment in the adjacent table.")
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func x(_ position: Int) -> CGFloat {
        let length = series.positionCount - 2
        return length > 0 ? graph.minX + graph.width * CGFloat(position) / CGFloat(length) : graph.midX
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard graph.insetBy(dx: -4, dy: -4).contains(p) else { return }
        let pos = Int(((p.x - graph.minX) / graph.width * CGFloat(series.positionCount - 2)).rounded())
        if let row = series.segments.firstIndex(where: { $0.position == pos }) { pick?(row) }
    }

    override func draw(_ dirtyRect: NSRect) {
        WorkspacePalette.controlCanvas.setFill()
        bounds.fill()
        let text: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.labelColor
        ]
        let area = graph
        for step in 0...2 {
            let y = area.minY + area.height * CGFloat(step) / 2
            NSColor.gridColor.setStroke()
            NSBezierPath.strokeLine(from: .init(x: area.minX, y: y), to: .init(x: area.maxX, y: y))
            let value = maximum * Double(step) / 2
            let tick = value.formatted(.number.precision(.fractionLength(0...2))) as NSString
            tick.draw(at: .init(x: area.minX - tick.size(withAttributes: text).width - 5, y: y - 7), withAttributes: text)
        }
        let current = series.segments[selected]
        let axis = ("Segment " + current.range) as NSString
        axis.draw(at: .init(x: area.midX - axis.size(withAttributes: text).width / 2, y: 4), withAttributes: text)
        if series.positionCount > 2, area.width > 225 {
            let last = String(series.positionCount - 1) as NSString
            ("1" as NSString).draw(at: .init(x: area.minX, y: 4), withAttributes: text)
            last.draw(at: .init(x: area.maxX - last.size(withAttributes: text).width, y: 4), withAttributes: text)
        }
        let marker = x(current.position)
        NSColor.secondaryLabelColor.setStroke()
        NSBezierPath.strokeLine(from: .init(x: marker, y: area.minY), to: .init(x: marker, y: area.maxY))
        let fields: [KeyPath<ProofTransitionSeries.Segment, Double>] = [\.original, \.a, \.b]
        for (channel, field) in fields.enumerated() {
            let color: NSColor = [.labelColor, .systemBlue, .systemOrange][channel]
            let dashes: [CGFloat] = [[], [6, 3], [2, 3]][channel]
            let path = NSBezierPath()
            path.lineWidth = 1.8
            if !dashes.isEmpty { path.setLineDash(dashes, count: dashes.count, phase: 0) }
            let left = area.minX + [0, 92, 150][channel], top = bounds.maxY - 14
            path.move(to: .init(x: left, y: top))
            path.line(to: .init(x: left + 22, y: top))
            (["Original", "A", "B"][channel] as NSString).draw(at: .init(x: left + 26, y: top - 7), withAttributes: text)
            color.setStroke()
            color.setFill()
            var last: Int?
            for (i, segment) in series.segments.enumerated() {
                let p = NSPoint(x: x(segment.position), y: area.minY + area.height * segment[keyPath: field] / maximum)
                if last == segment.position - 1 { path.line(to: p) } else { path.move(to: p) }
                let isolated = last != segment.position - 1 &&
                    (i + 1 == series.segments.count || series.segments[i + 1].position != segment.position + 1)
                if i == selected || isolated || series.segments.count < 36 {
                    let radius = (i == selected ? CGFloat(5) : CGFloat(3)) - CGFloat(channel) * 0.7
                    NSBezierPath(ovalIn: .init(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)).fill()
                }
                last = segment.position
            }
            path.stroke()
        }
    }
}

/// Crop cached previews for navigation while keeping predictions at source resolution
private final class TransitionCrops: NSView {
    private let area: ProofCrop
    private var images: [CGImage] = []
    private var status = "Preparing previews…"
    var segment: ProofTransitionSeries.Segment? {
        didSet {
            describePreviews()
            needsDisplay = true
        }
    }

    private func describePreviews() {
        let state=images.count==3 ? "Original, proof A and proof B previews for both endpoints.":status
        setAccessibilityLabel(state+" "+(segment?.caption ?? ""))
    }

    init(area: ProofCrop) {
        self.area = area
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        describePreviews()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func render(artwork: URL, pair: ProofPair, profiles: [WorkICC], screen: NSColorSpace) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard self != nil else { return }
            let result = Result { () throws -> [CGImage] in
                let pixels = try ProofPixels(artwork, crop: pair.crop)
                guard try OpenWork.stream(artwork).digest == pair.imageDigest else {
                    throw WorkError("The artwork changed. Reopen the image to inspect it.")
                }
                var frames = [try pixels.originalImage(in: screen)]
                for (i, side) in [pair.a, pair.b].enumerated() {
                    guard self != nil else { throw CancellationError() }
                    let options = pair.options(forSide: i)
                    let preview = try profiles[i].paperPreview(options.simulatePaper ? side.paperWhitePreview : nil)
                    frames.append(try pixels.render(preview, perceptual: side.intent.perceptual,
                                                    bpc: options.compensation, paper: options.simulatePaper, in: screen))
                }
                return frames
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                switch result {
                case .success(let frames): self.images = frames
                case .failure(let error):
                    self.status = "Can’t show the previews. " + failureDetail(error)
                }
                self.describePreviews()
                NSAccessibility.post(element:self,notification:.valueChanged)
                self.needsDisplay = true
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let text: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                                   .foregroundColor: NSColor.labelColor]
        guard let segment, let original = images.first, let context = NSGraphicsContext.current?.cgContext else {
            (status as NSString).draw(in: bounds, withAttributes: text)
            return
        }
        let region = ProofDetailRegion(area: area, width: original.width, height: original.height)
        let column = (bounds.width - 24) / 3, cell = (column - 4) / 2
        for (i, image) in images.enumerated() {
            let origin = CGFloat(i) * (column + 12)
            let name = ["Original", "A", "B"][i]
            let title = "\(name) preview · \(segment.position + 1) / \(segment.position + 2)"
            (title as NSString).draw(at: .init(x: origin, y: bounds.height - 17), withAttributes: text)
            for (j, point) in [segment.from, segment.to].enumerated() {
                let place = NSPoint(x: (CGFloat(point.x - area.x) + 0.5) / CGFloat(area.width),
                                    y: (CGFloat(point.y - area.y) + 0.5) / CGFloat(area.height))
                guard let rect = region.preview(for: region.crop(at: place)), let crop = image.cropping(to: rect) else { continue }
                let slot = NSRect(x: origin + CGFloat(j) * (cell + 4), y: 0, width: cell, height: bounds.height - 22)
                let scale = min((slot.width - 10) / rect.width, (slot.height - 10) / rect.height)
                guard scale > 0 else { continue }
                let w = rect.width * scale, h = rect.height * scale
                WorkspacePalette.proofSurround.setFill()
                slot.fill()
                let frame = CGRect(x: slot.midX - w / 2, y: slot.midY - h / 2, width: w, height: h)
                context.draw(crop, in: frame)
                // Outside ticks locate edge samples without covering their colors
                let x = frame.minX + (place.x * CGFloat(original.width) - rect.minX) * scale
                let y = frame.maxY - (place.y * CGFloat(original.height) - rect.minY) * scale
                NSColor.labelColor.setFill()
                for origin in [frame.minX - 5, frame.maxX + 1] {
                    NSRect(x: origin, y: y - 1, width: 4, height: 2).fill()
                }
                for origin in [frame.minY - 5, frame.maxY + 1] {
                    NSRect(x: x - 1, y: origin, width: 2, height: 4).fill()
                }
            }
        }
    }
}
