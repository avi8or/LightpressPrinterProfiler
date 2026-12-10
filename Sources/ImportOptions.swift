import AppKit

final class ImportOptionsView:NSView,NSOpenSavePanelDelegate {
    let picker=ImportOwnership.picker()
    let explanation=NSTextField(wrappingLabelWithString:"")
    private var panelDestination:URL?
    private var moveNote=""

    var ownership:ImportOwnership {ImportOwnership(rawValue:picker.indexOfSelectedItem) ?? .copy}

    override init(frame:NSRect) {
        super.init(frame:frame)
        let title=NSTextField(labelWithString:"Import method:")
        picker.autoenablesItems=false
        picker.target=self;picker.action=#selector(explain)
        let row=NSStackView(views:[title,picker])
        row.alignment = .centerY;row.spacing=6
        row.translatesAutoresizingMaskIntoConstraints=false
        addSubview(row)
        explanation.alignment = .center
        explanation.font = .systemFont(ofSize:NSFont.smallSystemFontSize)
        explanation.textColor = .secondaryLabelColor
        explanation.translatesAutoresizingMaskIntoConstraints=false
        addSubview(explanation)
        let fill=explanation.widthAnchor.constraint(equalTo:widthAnchor,constant:-16)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo:centerXAnchor),row.topAnchor.constraint(equalTo:topAnchor,constant:6),
            explanation.topAnchor.constraint(equalTo:row.bottomAnchor,constant:4),
            explanation.centerXAnchor.constraint(equalTo:centerXAnchor),
            explanation.widthAnchor.constraint(lessThanOrEqualToConstant:380),fill
        ])
        explain()
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    override var intrinsicContentSize:NSSize {NSSize(width:360,height:100)}

    func install(on panel:NSOpenPanel,destination:URL) {
        panelDestination=destination
        frame.size=intrinsicContentSize
        autoresizingMask=[.width]
        panel.accessoryView=self;panel.delegate=self;panel.isAccessoryViewDisclosed=true
        update(sources:panel.urls,destination:destination)
    }
    func panelSelectionDidChange(_ sender:Any?) {
        guard let panel=sender as? NSOpenPanel else{return}
        update(sources:panel.urls,destination:panelDestination)
    }
    func panel(_ sender:Any,didChangeToDirectoryURL url:URL?) {
        panelSelectionDidChange(sender)
    }
    func update(sources:[URL],destination:URL?) {
        let eligible=destination.map{ImportOwnership.canMove(sources,to:$0)} ?? false
        picker.item(at:ImportOwnership.move.rawValue)?.isEnabled=eligible
        if !eligible && ownership == .move {picker.selectItem(at:ImportOwnership.copy.rawValue)}
        moveNote = !eligible && !sources.isEmpty ? " Move requires every selected file to be on the project’s volume.":""
        explain()
    }
    @objc private func explain() {
        let text:String
        switch ownership {
        case .copy:text="The project keeps a copy. Your originals stay where they are."
        case .move:text="After the project copy is verified, the originals move to the Trash."
        case .link:text="Uses the originals without copying them. If a file is unavailable, reconnect its drive or choose “Locate…”."
        }
        explanation.stringValue=text+moveNote
        picker.setAccessibilityHelp(explanation.stringValue)
    }
}
