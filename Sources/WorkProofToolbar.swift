import AppKit

final class ProofIntentChoice:NSControl {
    private let choices=["Relative","Perceptual"].map{NSButton(radioButtonWithTitle:$0,target:nil,action:nil)}
    var selectedSegment:Int=0 {
        didSet {for (i,button) in choices.enumerated(){button.state=i==selectedSegment ? .on:.off}}
    }
    init(letter:String) {
        super.init(frame:.zero)
        let row=workStack(choices)
        for (i,button) in choices.enumerated() {
            button.target=self;button.tag=i;button.action=#selector(choose(_:));button.controlSize = .small
            button.setAccessibilityLabel(button.title+" for "+letter)
        }
        setAccessibilityElement(false)
        setAccessibilityLabel("Rendering intent for "+letter)
        row.translatesAutoresizingMaskIntoConstraints=false;addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo:leadingAnchor),row.trailingAnchor.constraint(equalTo:trailingAnchor),
            row.topAnchor.constraint(equalTo:topAnchor),row.bottomAnchor.constraint(equalTo:bottomAnchor)])
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
    @objc private func choose(_ button:NSButton){
        selectedSegment=button.tag
        _=sendAction(action,to:target)
    }
}

final class ProofSideCard:NSStackView {
    override func setFrameSize(_ newSize:NSSize) {
        super.setFrameSize(newSize)
        let direction:NSUserInterfaceLayoutOrientation=newSize.width>=640 ? .horizontal:.vertical
        guard direction != orientation else{return}
        orientation=direction;alignment=direction == .vertical ? .leading:.centerY
        spacing=direction == .vertical ? 3:12
    }
}

/// Retain both count fields across tool changes so pending edits can commit
final class ProofSampleCount:NSView {
    override var intrinsicContentSize:NSSize {
        subviews.first{!$0.isHidden}?.fittingSize ?? .zero
    }
    override func layout(){
        super.layout()
        for count in subviews where !count.isHidden {count.frame=bounds}
    }
}

final class ProofToolRow:NSView {
    private let preview:NSView,layouts:NSStackView,tools:NSStackView,zoom:NSView
    private let layoutButtons:[NSButton]
    private let toolButtons:[NSButton]
    private let iconWidths:[NSLayoutConstraint]
    private let secondary:NSView?
    private let spacing:NSTextField
    init(preview:NSView,layouts:[NSButton],menu:NSPopUpButton,tools:[NSView],toolButtons:[NSButton],
         zoom:NSView,spacing:NSTextField,secondary:NSView?) {
        self.preview=preview;layoutButtons=layouts;self.toolButtons=toolButtons;self.zoom=zoom
        self.layouts=workStack(layouts+[menu])
        self.tools=workStack(tools)
        iconWidths=(layouts+tools.compactMap{$0 as? NSButton}).map{$0.widthAnchor.constraint(equalToConstant:25)}
        self.spacing=spacing;self.secondary=secondary
        super.init(frame:.zero)
        self.tools.spacing=4;self.layouts.spacing=3
        for child in [preview,self.layouts,self.tools,zoom,spacing,secondary].compactMap({$0}) {addSubview(child)}
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
    override var isFlipped:Bool {true}
    override var intrinsicContentSize:NSSize {NSSize(width:NSView.noIntrinsicMetric,height:secondary==nil ? 62:90)}
    override func layout() {
        super.layout()
        func labels(_ buttons:[NSButton],visible:Bool){
            let style:NSControl.ImagePosition=visible ? .imageLeading:.imageOnly
            for button in buttons where button.imagePosition != style {button.imagePosition=style}
        }
        let compact=bounds.width<640
        if iconWidths.first?.isActive != compact {
            if compact {NSLayoutConstraint.activate(iconWidths)} else {NSLayoutConstraint.deactivate(iconWidths)}
            tools.spacing=compact ? 2:4
        }
        labels(layoutButtons,visible:bounds.width>=735)
        labels(toolButtons,visible:bounds.width>=840)
        func place(_ child:NSView,x:CGFloat,y:CGFloat){
            let size=child.fittingSize
            child.frame=NSRect(x:x,y:y+floor((30-size.height)/2),width:ceil(size.width),height:ceil(size.height))
        }
        place(preview,x:0,y:0)
        place(layouts,x:bounds.width-ceil(layouts.fittingSize.width),y:0)
        place(tools,x:0,y:31)
        place(zoom,x:bounds.width-ceil(zoom.fittingSize.width),y:31)
        let space=zoom.frame.minX-tools.frame.maxX-14
        spacing.isHidden=spacing.stringValue.isEmpty || spacing.fittingSize.width>space
        if spacing.isHidden {spacing.frame = .zero}
        else {place(spacing,x:tools.frame.maxX+6,y:31)}
        if let secondary {place(secondary,x:0,y:60)}
    }
}

enum ProofSurround: Int, CaseIterable {
    case automatic, dark, medium, light
    private static let key = "ProofCanvasSurround"
    static var current: Self { Self(rawValue: appPreferences.integer(forKey: key)) ?? .automatic }
    var name: String {
        switch self { case .automatic: return "Automatic"; case .dark: return "Dark gray"; case .medium: return "Middle gray"; case .light: return "Light gray" }
    }
    func apply(to stage: ProofStage, save: Bool = false) {
        if save { appPreferences.set(rawValue, forKey: Self.key) }
        let color: NSColor
        switch self {
        case .automatic: color = WorkspacePalette.proofSurround
        case .dark: color = NSColor(white: 0.11, alpha: 1)
        case .medium: color = NSColor(white: 0.50, alpha: 1)
        case .light: color = NSColor(white: 0.83, alpha: 1)
        }
        for pane in stage.panes { pane.backgroundColor = color }
    }
}
