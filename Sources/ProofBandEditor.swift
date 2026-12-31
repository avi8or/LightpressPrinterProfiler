import SwiftUI

/// Apply commits a sheet, while valid popovers commit on dismissal unless cancelled or detached
final class ProofBandEditor: NSStackView, NSPopoverDelegate {
    private weak var ruler: ProofShiftRuler?
    private let original: ProofBands
    private let initialCutoff: Int
    private let index: Int?
    private let unit: String, maximum: Double
    private var cutoff: Int
    private var fields = [LiveTextField](), wells = [BandTintWell]()
    private var removeButtons = [NSButton]()
    private let contents = workStack([], vertical: true)
    private let opacity = NSSlider(value: 75, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let percentage = NSTextField(labelWithString: "")
    private let problem = NSTextField(wrappingLabelWithString: "")
    private let feedback = workStack([])
    private var names = [String]()
    private weak var invalidField: LiveTextField?
    private lazy var showField = WorkButton("Show Field") { [weak self] in
        guard let self, let field = self.invalidField else { return }
        self.window?.makeFirstResponder(field)
        field.selectText(nil)
    }
    private let colors = NSPopover()
    private var previewing = false
    private var resized: ProofBands?
    private lazy var apply = WorkButton("Apply") { [weak self] in self?.endSheet(.OK) }
    private lazy var add = WorkButton("Add divider") { [weak self] in self?.insert() }

    init(_ ruler: ProofShiftRuler, index: Int? = nil) {
        self.ruler = ruler
        original = ruler.bands
        initialCutoff = ruler.first
        cutoff = ruler.first
        self.index = index
        unit = ruler.unit
        maximum = ruler.maximum
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 10
        let pad: CGFloat = index == nil ? 18 : 16
        edgeInsets = NSEdgeInsets(top: pad, left: pad, bottom: pad, right: pad)
        func wide(_ row: NSView) {
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor, constant: -2 * pad).isActive = true
        }
        let title = index.map { i in
            let name = original.starts.count == ProofBands.names.count ? " (\(original.name(at: i)))" : ""
            return ruler.outputName + " · Band \(i + 1)" + name
        } ?? "Edit " + ruler.titleForEditor
        let heading = inspectorHeading(title)
        let font = NSFont.preferredFont(forTextStyle: index == nil ? .title2 : .title3)
        heading.font = .systemFont(ofSize: font.pointSize, weight: .semibold)
        let scheme = NSButton(title: "Color Schemes…", target: self, action: #selector(showSchemes))
        scheme.controlSize = .small
        scheme.toolTip = "Choose, save or manage band color schemes"
        let header = workStack([heading, NSView(), scheme])
        wide(header)
        if ruler.linked && ruler.otherBands != nil {
            let note = NSTextField(labelWithString: "Dividers affect both proofs. Colors affect \(ruler.outputName) only.")
            note.font = .preferredFont(forTextStyle: .callout)
            note.textColor = .secondaryLabelColor
            addArrangedSubview(note)
            setCustomSpacing(3, after: header)
        }
        wide(contents)
        opacity.target = self
        opacity.action = #selector(changeOpacity)
        opacity.setAccessibilityLabel("Overlay opacity")
        opacity.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        percentage.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        percentage.alignment = .right
        percentage.widthAnchor.constraint(equalToConstant: 42).isActive = true
        wide(workStack([NSTextField(labelWithString: "Opacity"), opacity, percentage]))
        problem.font = .preferredFont(forTextStyle: .callout)
        problem.textColor = .systemRed
        problem.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        problem.preferredMaxLayoutWidth = index == nil ? 330 : 184
        showField.controlSize = .small
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil)
        icon.contentTintColor = .systemRed
        icon.setAccessibilityElement(false)
        for view in [icon, problem, showField] { feedback.addArrangedSubview(view) }
        feedback.isHidden = true
        wide(feedback)
        let rule = NSBox()
        rule.boxType = .separator
        wide(rule)
        if let index {
            let remove = WorkButton("Remove divider") { [weak self] in self?.remove(index) }
            remove.image = NSImage(systemSymbolName: "minus", accessibilityDescription: nil)
            add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            for button in [add, remove] { button.imagePosition = .imageLeading }
            removeButtons = [remove]
            remove.toolTip = "Remove the divider at the start of this band"
            add.toolTip = "Split this band at its midpoint"
            wide(workStack([add, NSView(), remove]))
        } else {
            let restore = WorkButton("Restore defaults") { [weak self] in
                guard let self, let ruler = self.ruler else { return }
                self.cutoff = min(2, ruler.defaultBands.starts.count - 1)
                self.display(ruler.defaultBands)
            }
            let cancel = WorkButton("Cancel") { [weak self] in self?.endSheet(.cancel) }
            cancel.keyEquivalent = "\u{1b}"
            apply.keyEquivalent = "\r"
            wide(workStack([add, restore, NSView(), cancel, apply]))
        }
        display(original)
    }
    required init?(coder: NSCoder) { fatalError() }

    func beginSheet(in parent: NSWindow) {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = self
        parent.beginSheet(panel) { [self] code in finish(apply: code == .OK) }
    }
    private func endSheet(_ code: NSApplication.ModalResponse) {
        if let window { window.sheetParent?.endSheet(window, returnCode: code) }
    }
    func popoverWillClose(_ notification: Notification) {
        finish(apply: ruler?.commitsPopover == true)
    }
    private func finish(apply: Bool) {
        colors.close()
        guard let ruler else { return }
        if previewing { ruler.previewEdit(nil) }
        guard apply, let result = resized ?? edited, result != original || cutoff != initialCutoff else { return }
        if let onApply = ruler.onApply { onApply(result, cutoff) }
        else {
            if result != original { ruler.onEdit?(result) }
            if cutoff != initialCutoff { ruler.onSelectCutoff?(cutoff) }
        }
    }

    private var parsedStarts: [Double?] {
        let decimal = FloatingPointFormatStyle<Double>.number.grouping(.never)
        return fields.map { $0.stringValue.trimmingCharacters(in: .whitespaces).wholeMatch(of: decimal)?.output }
    }
    private var edited: ProofBands? {
        let starts = parsedStarts.compactMap { $0 }
        guard !wells.contains(where: { !$0.hexValid }), starts.allSatisfy({ $0 <= maximum }) else { return nil }
        return ProofBands(starts: starts, colors: wells.map { $0.color.withAlphaComponent(opacity.doubleValue / 100) })
    }
    @objc private func changeOpacity() {
        opacity.doubleValue.round()
        refresh()
    }
    private func validationIssue(prefer editedIndex: Int?) -> (LiveTextField, String)? {
        let values = parsedStarts
        // Neighboring bands constrain the popover's range but cannot receive focus in it.
        var order = values.indices.filter { fields[$0].isDescendant(of: contents) }
        if let editedIndex, order.contains(editedIndex) {
            order.removeAll { $0 == editedIndex }
            order.insert(editedIndex, at: 0)
        }
        for i in order {
            if !wells[i].hexValid {
                return (wells[i].hex, names[i] + " needs six sRGB hex digits, for example #E940AF.")
            }
            let lower = i > 0 ? values[i - 1] : nil
            let upper = i + 1 < values.count ? values[i + 1] : nil
            let invalid = values[i].map { value in
                !value.isFinite || !(0...maximum).contains(value) || lower.map { value <= $0 } == true || upper.map { value >= $0 } == true
            } ?? true
            guard invalid else { continue }
            func formatted(_ value: Double) -> String { value.formatted(.number.grouping(.never).precision(.significantDigits(1...17))) + " " + unit }
            let start = lower.map { "above " + formatted($0) } ?? "at or above " + formatted(0)
            let end = upper.map { "below " + formatted($0) } ?? "at or below " + formatted(maximum)
            let subject = index.map { i == $0 + 1 ? names[$0] + " must end " : names[i] + " must start " } ?? names[i] + " must start "
            return (fields[i], subject + start + " and " + end + ".")
        }
        return nil
    }
    private func refresh(prefer editedIndex: Int? = nil) {
        percentage.stringValue = (opacity.doubleValue / 100).formatted(.percent)
        opacity.setAccessibilityValueDescription(percentage.stringValue)
        let draft = edited
        let issue = draft == nil ? validationIssue(prefer: editedIndex) : nil
        if let previous = invalidField {
            previous.layer?.borderWidth = 0
            previous.setAccessibilityHelp(nil)
        }
        invalidField = issue?.0
        let message = issue?.1 ?? ""
        if message != problem.stringValue {
            problem.stringValue = message
            feedback.isHidden = issue == nil
            if index == nil { window?.setContentSize(fittingSize) }
            else { ruler?.resizeEditor(self) }
        }
        if let (field, message) = issue {
            field.wantsLayer = true
            field.layer?.borderColor = NSColor.systemRed.cgColor
            field.layer?.cornerRadius = 4
            field.layer?.borderWidth = 1.5
            field.setAccessibilityHelp(message)
        }
        apply.isEnabled = draft != nil
        add.isEnabled = draft.flatMap(splitPoint) != nil
        for button in removeButtons { button.isEnabled = draft != nil && fields.count > 1 }
        if let draft, draft != original, draft.starts.count == original.starts.count {
            previewing = true
            ruler?.previewEdit(draft)
        } else if previewing {
            previewing = false
            ruler?.previewEdit(nil)
        }
    }
    private func display(_ bands: ProofBands) {
        for view in contents.arrangedSubviews { view.removeFromSuperview() }
        names = bands.starts.indices.map { bands.name(at: $0) }
        fields = bands.starts.map { LiveTextField(string: $0.formatted(.number.grouping(.never).precision(.significantDigits(1...17)))) }
        wells = bands.colors.map(BandTintWell.init)
        opacity.doubleValue = bands.colors[0].alphaComponent * 100
        for i in fields.indices {
            let name = bands.name(at: i)
            fields[i].font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            fields[i].alignment = index == nil ? .right : .left
            wells[i].hex.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            for field in [fields[i], wells[i].hex] {
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                field.setContentHuggingPriority(.defaultLow, for: .horizontal)
                field.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
            }
            fields[i].setAccessibilityLabel(name + " band start in " + unit)
            fields[i].changed = { [weak self] _ in self?.refresh(prefer: i) }
            wells[i].setAccessibilityLabel(name + " band color")
            wells[i].hex.setAccessibilityLabel(name + " band sRGB hex color")
            wells[i].refresh = { [weak self] in self?.refresh(prefer: i) }
        }
        var rows = [[NSView]]()
        if let index {
            let end: NSView
            if fields.indices.contains(index + 1) {
                fields[index + 1].setAccessibilityLabel(bands.name(at: index) + " band end in " + unit)
                end = fields[index + 1]
            } else { end = NSTextField(labelWithString: "No limit") }
            func caption(_ title: String) -> NSTextField {
                let label = NSTextField(labelWithString: title)
                label.font = .preferredFont(forTextStyle: .callout)
                label.textColor = .secondaryLabelColor
                return label
            }
            rows = [[caption("Start (\(unit))"), caption("End (\(unit))")],
                    [fields[index], end], [caption("Color"), caption("sRGB hex")],
                    [wells[index], wells[index].hex]]
        } else {
            removeButtons.removeAll()
            rows.append(["Cutoff", "Start · " + unit, "Color", "sRGB hex", ""].map(inspectorHeading))
            (rows[0][1] as? NSTextField)?.alignment = .right
            for i in fields.indices {
                let button = NSButton(radioButtonWithTitle: bands.name(at: i), target: self, action: #selector(choose(_:)))
                button.tag = i
                button.state = i == cutoff ? .on : .off
                button.setAccessibilityLabel("Cutoff at band \(i + 1)")
                let remove = WorkButton("") { [weak self] in self?.remove(i) }
                remove.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Remove divider \(i + 1)")
                remove.isBordered = false
                removeButtons.append(remove)
                remove.toolTip = "Remove this divider"
                rows.append([button, fields[i], wells[i], wells[i].hex, remove])
            }
        }
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 12
        grid.rowSpacing = index == nil ? 7 : 4
        if index != nil { grid.row(at: 2).topPadding = 6 }
        let widths: [CGFloat] = index == nil ? [100, 120, 52, 112, 22] : [146, 146]
        for i in widths.indices {
            grid.column(at: i).width = widths[i]
            grid.column(at: i).xPlacement = .fill
        }
        contents.addArrangedSubview(grid)
        refresh()
        if index == nil { window?.setContentSize(fittingSize) }
    }
    @objc private func choose(_ sender: NSButton) { cutoff = sender.tag }
    private func splitPoint(_ bands: ProofBands) -> Double? {
        guard bands.starts.count < ProofBands.capacity else { return nil }
        let slot = index ?? bands.starts.count - 1
        let lower = bands.starts[slot]
        let upper = slot + 1 < bands.starts.count ? bands.starts[slot + 1] : min(maximum, lower + 5)
        let mid = (lower + upper) / 2
        return lower < mid && mid < upper ? mid : nil
    }
    private func insert() {
        guard let bands = edited, let start = splitPoint(bands) else { return }
        var starts = bands.starts, tints = bands.colors
        let slot = (index ?? starts.count - 1) + 1
        let next = slot < tints.count ? tints[slot] : .white
        let tint = tints[slot - 1].blended(withFraction: 0.5, of: next) ?? next
        starts.insert(start, at: slot)
        tints.insert(tint.withAlphaComponent(tints[0].alphaComponent), at: slot)
        if cutoff >= slot { cutoff += 1 }
        resize(starts, tints)
        if index == nil { window?.makeFirstResponder(fields[slot]) }
    }
    private func remove(_ slot: Int) {
        guard fields.count > 1, let bands = edited else { return }
        var starts = bands.starts, tints = bands.colors
        starts.remove(at: slot)
        tints.remove(at: slot)
        cutoff = min(cutoff - (slot < cutoff ? 1 : 0), starts.count - 1)
        resize(starts, tints)
    }
    private func resize(_ starts: [Double], _ tints: [NSColor]) {
        guard let bands = ProofBands(starts: starts, colors: tints) else { return }
        if index == nil { display(bands) }
        else {
            resized = bands
            ruler?.dismissEditor()
        }
    }
    @objc private func showSchemes(_ sender: NSButton) {
        if colors.isShown { colors.performClose(nil); return }
        guard let ruler, !wells.contains(where: { !$0.hexValid }) else { return }
        let sample = wells.map { $0.color.withAlphaComponent(opacity.doubleValue / 100) }
        colors.contentViewController = Self.schemeController(ruler, colors: sample, showOpacity: false) { [weak self] tints in
            guard let self else { return }
            for (well, tint) in zip(wells, tints) { well.color = tint.withAlphaComponent(1); well.syncHex(notify: false) }
            opacity.doubleValue = tints[0].alphaComponent * 100
            refresh()
        }
        colors.behavior = .semitransient
        colors.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
    }
    static func schemeController(_ ruler: ProofShiftRuler, colors: [NSColor], showOpacity: Bool, changed: @escaping ([NSColor]) -> Void) -> NSViewController {
        let match = ruler.otherBands.map { BandScheme(name: ruler.side == 0 ? "Match B" : "Match A", colors: $0.colors) }
        let library = BandSchemeList(title: ruler.titleForEditor, match: match, showOpacity: showOpacity, current: colors, changed: changed)
        return NSHostingController(rootView: library)
    }
}

/// Keep the well’s full RGB precision until the user enters a valid hex color
private final class BandTintWell:NSColorWell {
    let hex=LiveTextField(string:"")
    private(set) var hexValid=true
    var refresh:(()->Void)?
    init(_ tint:NSColor) {
        super.init(frame:.zero)
        color=tint.withAlphaComponent(1)
        target=self;action=#selector(choseTint)
        syncHex()
        hex.changed={[weak self] raw in
            guard let self else{return}
            let digits=raw.hasPrefix("#") ? String(raw.dropFirst()):raw
            if digits.count==6,digits.allSatisfy(\.isHexDigit),let rgb=Int(digits,radix:16) {
                self.color=NSColor(srgbRed:CGFloat(rgb>>16)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
                self.hexValid=true
            } else {self.hexValid=false}
            self.refresh?()
        }
    }
    required init?(coder:NSCoder){fatalError()}
    @objc private func choseTint() { syncHex() }
    func syncHex(notify:Bool=true) {
        guard let rgb=color.usingColorSpace(.sRGB) else{hexValid=false;refresh?();return}
        func byte(_ channel:CGFloat)->Int {Int((min(1,max(0,channel))*255).rounded())}
        hex.stringValue=String(format:"#%02X%02X%02X",byte(rgb.redComponent),byte(rgb.greenComponent),byte(rgb.blueComponent))
        hexValid=true;if notify {refresh?()}
    }
}

struct BandScheme: Codable {
    var name: String
    let stops: [ProofTint]

    init(name: String, colors: [NSColor]) {
        self.name = name
        stops = colors.map(ProofTint.init)
    }
    static func read(_ value: Any?) -> (items: [BandScheme], issue: String?) {
        guard let value else { return ([], nil) }
        guard let data = value as? Data else { return ([], "The saved color schemes have an unsupported format.") }
        do {
            let schemes = try JSONDecoder().decode([BandScheme].self, from: data)
            var issue: String?
            var names = Set<String>()
            let usable = schemes.filter { scheme in
                guard (1...ProofBands.capacity).contains(scheme.stops.count), scheme.stops.allSatisfy(\.valid) else {
                    issue = "“\(scheme.name)” needs 1–\(ProofBands.capacity) valid colors."
                    return false
                }
                guard !scheme.name.isEmpty, names.insert(scheme.name.lowercased()).inserted else {
                    issue = "Each saved scheme needs a unique name."
                    return false
                }
                return true
            }
            return (usable, issue)
        } catch { return ([], failureDetail(error)) }
    }
    static let builtIn: [BandScheme] = {
        func scheme(_ name: String, _ hex: [Int]) -> BandScheme {
            BandScheme(name: name, colors: hex.map {
                NSColor(srgbRed: CGFloat($0 >> 16) / 255, green: CGFloat(($0 >> 8) & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1)
            })
        }
        return [BandScheme(name: "Violet to rose", colors: ProofBands.defaults.colors),
                scheme("Purple to gold", [0x440154, 0x31688e, 0x35b779, 0xfde725]),
                scheme("Navy to yellow", [0x00224e, 0x575d6d, 0xa69d75, 0xfee838]),
                scheme("Ember", [0x170c3a, 0x932667, 0xed6925, 0xfcffa4]),
                scheme("Grayscale", [0x171717, 0x5e5e5e, 0xa5a5a5, 0xf4f4f4])]
    }()

    func colors(_ count: Int, opacity: Double? = nil) -> [NSColor] {
        (0..<count).map { i in
            let x = Double(stops.count - 1) * (count == 1 ? 1 : Double(i) / Double(count - 1))
            let lower = stops[Int(x)], upper = stops[min(Int(x) + 1, stops.count - 1)]
            func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * (x - floor(x)) }
            return NSColor(srgbRed: mix(lower.red, upper.red), green: mix(lower.green, upper.green),
                           blue: mix(lower.blue, upper.blue), alpha: opacity ?? lower.alpha)
        }
    }
}

private typealias ViewState<Value> = SwiftUI.State<Value>

private struct BandSchemeList: View {
    let title: String
    let match: BandScheme?
    let showOpacity: Bool
    @ViewState var current: [NSColor]
    let changed: ([NSColor]) -> Void

    @AppStorage("ProofBandColorSchemes", store: appPreferences) private var library: Data?
    @ViewState private var name = ""
    @ViewState private var renaming: String?
    @ViewState private var deleting: String?
    @ViewState private var saveIssue: String?
    private enum Choice: Equatable {
        case match, builtIn(String), saved(String)
    }
    @ViewState private var chosen: Choice?

    private var contents: (items: [BandScheme], issue: String?) {
        if let library { return BandScheme.read(library) }
        return BandScheme.read(appPreferences.object(forKey: "ProofBandColorSchemes"))
    }
    private var saved: [BandScheme] { contents.items }
    private func store(_ next: [BandScheme]) -> Bool {
        guard contents.issue == nil else { return false }
        do {
            library = try JSONEncoder().encode(next)
            saveIssue = nil
            return true
        } catch {
            saveIssue = "Couldn’t save the scheme. " + failureDetail(error)
            return false
        }
    }
    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        (BandScheme.builtIn + saved).contains { $0.name != renaming && $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame }
    }
    var body: some View {
        let issue = contents.issue
        VStack(alignment: .leading, spacing: 9) {
            Text("Colors for " + title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if showOpacity {
                HStack {
                    Text("Opacity")
                    ValueSlider(value: Binding(get: { Double(current[0].alphaComponent) * 100 }, set: { percent in
                        current = current.map { $0.withAlphaComponent(percent / 100) }
                        switch chosen {
                        case .match: if match?.colors(current.count) != current { chosen = nil }
                        case .saved(let name): if saved.first(where: { $0.name == name })?.colors(current.count) != current { chosen = nil }
                        default: break
                        }
                        changed(current)
                    }), bounds: 0...100, step: 1)
                    .accessibilityLabel("Overlay opacity")
                    .accessibilityValue(Double(current[0].alphaComponent).formatted(.percent))
                    Text(Double(current[0].alphaComponent).formatted(.percent)).monospacedDigit().frame(width: 40, alignment: .trailing)
                }
            }
            if let match { row(match, choice: .match) }
            ForEach(BandScheme.builtIn, id: \.name) { row($0, choice: .builtIn($0.name), builtIn: true) }
            Divider()
            Text("My schemes").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Changes to saved schemes apply to all projects immediately.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !saved.isEmpty {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(saved, id: \.name) { scheme in
                            HStack {
                                row(scheme, choice: .saved(scheme.name))
                                Menu {
                                    Button("Rename…") { name = scheme.name; renaming = scheme.name }
                                    Button("Delete…", role: .destructive) { deleting = scheme.name }
                                } label: { Image(systemName: "ellipsis.circle") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .accessibilityLabel("Manage " + scheme.name).disabled(issue != nil)
                            }.frame(height: 22)
                        }
                    }
                }.frame(height: CGFloat(min(3, saved.count)) * 27)
            }
            HStack {
                TextField("Scheme name", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
                if renaming != nil { Button("Cancel") { reset() } }
                Button(renaming == nil ? "Save" : "Rename", action: save).disabled(cleanName.isEmpty || duplicate)
            }
            .disabled(issue != nil)
            if let issue {
                Text(issue + " Your saved schemes are unchanged. Restore Lightpress preferences from backup to edit them.")
                    .font(.callout).textSelection(.enabled)
            } else if saveIssue != nil || duplicate {
                Text(saveIssue ?? "That name is already in use.")
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small).padding(14).frame(width: 320)
        .confirmationDialog("Delete “\(deleting ?? "")” from My schemes?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { key in
            Button("Delete Scheme", role: .destructive) {
                guard store(saved.filter { $0.name != key }) else { return }
                if chosen == .saved(key) { chosen = nil }
                if renaming == key { reset() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Existing proofs keep their colors. Canceling Edit bands won’t restore the scheme.")
        }
    }
    private func row(_ scheme: BandScheme, choice: Choice, builtIn: Bool = false) -> some View {
        let sample = scheme.colors(current.count, opacity: builtIn ? current[0].alphaComponent : nil)
        let selected = chosen == choice && sample == current
        return Button {
            chosen = choice
            current = sample
            changed(sample)
        } label: {
            HStack {
                HStack(spacing: 0) {
                    ForEach(sample.indices, id: \.self) { index in
                        Rectangle().fill(Color(nsColor: sample[index].withAlphaComponent(1)))
                    }
                }.frame(width: 78, height: 13).clipShape(RoundedRectangle(cornerRadius: 3))
                    .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.2)) }
                    .accessibilityHidden(true)
                Text(scheme.name).lineLimit(1)
                Spacer(minLength: 1)
                if !builtIn { Text(Double(sample[0].alphaComponent).formatted(.percent)).foregroundStyle(.secondary) }
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }.frame(height: 18).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).help(scheme.name)
    }
    private func reset() { name = ""; renaming = nil }
    private func save() {
        guard !cleanName.isEmpty, !duplicate else { return }
        var next = saved
        if let renaming {
            guard let index = next.firstIndex(where: { $0.name == renaming }) else {
                saveIssue = "This scheme is no longer in My schemes. Cancel the rename and choose another."
                return
            }
            next[index].name = cleanName
        } else {
            next.append(BandScheme(name: cleanName, colors: current))
        }
        guard store(next) else { return }
        if let renaming, chosen == .saved(renaming) { chosen = .saved(cleanName) }
        reset()
    }
}
