import AppKit

/// Reuse the controls so asynchronous analysis preserves keyboard focus and the rename insertion point
final class ProofDetailInspector: NSObject, NSTextFieldDelegate {
    let view = workStack([], vertical: true)
    private weak var owner: ProofDetails?
    private let name = NSTextField(labelWithString: "")
    private let scope = NSTextField(wrappingLabelWithString: "")
    private let sheetHint = NSTextField(wrappingLabelWithString: "")
    private let thumbnails = workStack([], vertical: true)
    private let list = NSPopUpButton()
    private var currentID: UUID?
    private var previous: WorkButton!, next: WorkButton!, rename: WorkButton!, action: WorkButton!, popOut: WorkButton!

    init(owner: ProofDetails) {
        self.owner = owner
        super.init()
        view.spacing = 12
        func symbol(_ title: String, _ icon: String, _ perform: @escaping () -> Void) -> WorkButton {
            let button = WorkButton("", perform)
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            button.setAccessibilityLabel(title)
            button.toolTip = title
            button.isBordered = false
            button.widthAnchor.constraint(equalToConstant: 22).isActive = true
            button.heightAnchor.constraint(equalToConstant: 22).isActive = true
            return button
        }
        previous = symbol("Previous detail", "chevron.left") { [weak self] in self?.finishRename(); self?.owner?.step(-1) }
        next = symbol("Next detail", "chevron.right") { [weak self] in self?.finishRename(); self?.owner?.step(1) }
        rename = symbol("Rename detail", "pencil") { [weak self] in
            guard let self else { return }
            name.isEditable = true
            name.isBezeled = true
            name.drawsBackground = true
            name.selectText(nil)
        }
        popOut = symbol("Open detail loupe", "macwindow.on.rectangle") { [weak owner] in owner?.showLoupe() }
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        name.delegate = self
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let title = NSStackView(views: [name, rename, previous, next])
        title.spacing = 4
        scope.font = .preferredFont(forTextStyle: .callout)
        scope.textColor = .secondaryLabelColor
        let heading = workStack([title, scope], vertical: true)
        heading.spacing = 3
        for field in [title, scope] as [NSView] { field.widthAnchor.constraint(equalTo: heading.widthAnchor).isActive = true }
        list.controlSize = .small
        list.setAccessibilityLabel("Pinned details")
        list.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        list.setContentHuggingPriority(.defaultLow, for: .horizontal)
        list.target = self
        list.action = #selector(pick)
        action = WorkButton("Pin Detail") { [weak self, weak owner] in
            guard let self, let owner else { return }
            finishRename()
            if owner.selection == nil { owner.inspectCenter() }
            else if currentID == nil { owner.pin() }
            else { owner.remove() }
        }
        action.controlSize = .small
        let controls = NSStackView(views: [action, NSView(), popOut])
        controls.spacing = 4
        thumbnails.spacing = 12
        let back = WorkButton("Return to Image") { [weak owner] in
            owner?.inspecting = false
            owner?.onReturn()
        }
        back.controlSize = .small
        view.detachesHiddenViews = true
        sheetHint.font = .preferredFont(forTextStyle: .callout)
        sheetHint.textColor = .secondaryLabelColor
        for row in [heading, list, controls, sheetHint, thumbnails, back] as [NSView] {
            view.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
    }

    @objc private func pick() {
        // Renaming rebuilds the list and moves its selection
        let index = list.indexOfSelectedItem - 1
        finishRename()
        guard let owner, owner.pins.indices.contains(index) else { return }
        owner.choose(owner.pins[index])
    }

    /// Commit the typed name while its detail is still selected
    private func finishRename() {
        if name.currentEditor() != nil { name.window?.makeFirstResponder(nil) }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        let cancelled = notification.userInfo?["NSTextMovement"] as? Int == NSTextMovement.cancel.rawValue
        name.isEditable = false
        name.isSelectable = false
        name.isBezeled = false
        name.drawsBackground = false
        if !cancelled { owner?.rename(name.stringValue) }
        if let current = owner?.pins.first(where: { $0.id == currentID }) { name.stringValue = current.name }
    }

    func present(pins: [ProofDetailPin], selected: UUID?, active: Bool) {
        let index = pins.firstIndex { $0.id == selected }
        if currentID != selected { name.abortEditing() }
        currentID = selected
        if name.currentEditor() == nil {
            name.stringValue = index.map { pins[$0].name } ?? (active ? "Custom detail" : "Compare details")
            name.toolTip = name.stringValue
        }
        previous.isHidden = pins.isEmpty
        next.isHidden = pins.isEmpty
        previous.isEnabled = pins.count > 1 || index == nil
        next.isEnabled = previous.isEnabled
        rename.isHidden = index == nil
        list.isHidden = pins.isEmpty
        let titles = ["Pinned details (\(pins.count))"] + pins.map(\.name)
        if list.itemTitles != titles {
            list.removeAllItems()
            for title in titles { list.menu?.addItem(withTitle: title, action: nil, keyEquivalent: "") }
            list.item(at: 0)?.isEnabled = false
        }
        list.selectItem(at: index.map { $0 + 1 } ?? 0)
        popOut.isHidden = !active
        popOut.isEnabled = active
        action.title = !active ? "Inspect Center" : index == nil ? "Pin Detail" : "Unpin Detail"
        action.isEnabled = true
        sheetHint.isHidden = !active || owner?.canPrepareTestSheet() != true
        sheetHint.stringValue = pins.isEmpty ? "Pin at least one detail, then choose Proof › Preview Test Sheets." : "Choose Proof › Preview Test Sheets to review the pinned details."
        action.setAccessibilityHelp(sheetHint.isHidden ? nil : sheetHint.stringValue)
        if !active { message("Click the proof to compare that detail with the original.") }
    }

    func message(_ text: String) {
        for row in thumbnails.arrangedSubviews { row.removeFromSuperview() }
        thumbnails.isHidden = true
        popOut.isEnabled = false
        scope.stringValue = text
    }

    func present(tiles: [ProofDetailTile]) {
        guard let first = tiles.first else { return }
        scope.stringValue = "Detail · \(first.image.width) × \(first.image.height) preview pixels"
        for row in thumbnails.arrangedSubviews { row.removeFromSuperview() }
        thumbnails.isHidden = false
        for tile in tiles {
            let title = NSTextField(labelWithString: tile.title)
            title.font = .systemFont(ofSize: 12, weight: .medium)
            title.lineBreakMode = .byTruncatingTail
            title.toolTip = tile.title
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let thumbnail = NSImageView(image: NSImage(cgImage: tile.image, size: .zero))
            thumbnail.imageScaling = .scaleProportionallyUpOrDown
            thumbnail.setAccessibilityLabel(tile.title + " detail without analysis overlay")
            thumbnail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            thumbnail.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            let row = workStack([title, thumbnail], vertical: true)
            row.spacing = 4
            if let share = tile.share {
                let comparison = tile.inclusive ? "≥" : ">"
                let percentage = share.formatted(.percent.precision(.fractionLength(1)))
                let amount = NSTextField(wrappingLabelWithString: "\(percentage) of crop \(comparison) \(tile.cutoff.formatted()) ΔE00")
                amount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                amount.textColor = .secondaryLabelColor
                row.addArrangedSubview(amount)
            }
            thumbnails.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: thumbnails.widthAnchor).isActive = true
            for item in row.arrangedSubviews { item.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }
            let aspect = CGFloat(tile.image.height) / CGFloat(tile.image.width)
            thumbnail.heightAnchor.constraint(equalTo: row.widthAnchor, multiplier: min(1, max(0.2, aspect))).isActive = true
        }
    }
}
