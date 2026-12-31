import AppKit

final class ProofOutputButton:NSButton {
    private var selected=false
    func updateOutput(_ selected:Bool) {
        self.selected=selected
        contentTintColor=tag==0 ? .systemBlue:.systemOrange
        imageHugsTitle=true
        setAccessibilitySelected(selected)
        setAccessibilityValue(selected ? "Selected":"")
        image=selected ? NSImage(systemSymbolName:"checkmark",accessibilityDescription:nil):nil
        imagePosition=selected ? .imageLeading:.noImage
        needsDisplay=true
    }
    override func draw(_ dirtyRect:NSRect) {
        let tint:NSColor=tag==0 ? .systemBlue:.systemOrange
        tint.withAlphaComponent(selected ? 0.18:0.07).setFill()
        NSBezierPath(roundedRect:bounds,xRadius:6,yRadius:6).fill()
        super.draw(dirtyRect)
        if selected {
            tint.setFill()
            NSRect(x:5,y:isFlipped ? bounds.maxY-2:bounds.minY,width:bounds.width-10,height:2).fill()
        }
    }
}

final class ProofHistoryButton:WorkButton {
    let redo:Bool
    init(redo:Bool,perform:@escaping()->Void) {
        self.redo=redo
        super.init(redo ? "Redo":"Undo",perform)
        bezelStyle = .accessoryBarAction;controlSize = .small
        showsBorderOnlyWhileMouseInside=true
        image=NSImage(systemSymbolName:redo ? "arrow.uturn.forward":"arrow.uturn.backward",accessibilityDescription:nil)
        imagePosition = .imageOnly
        refreshHistory()
    }
    required init?(coder:NSCoder){fatalError()}
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        let center=NotificationCenter.default
        for name in [NSWindow.didUpdateNotification,.NSUndoManagerDidCloseUndoGroup,.NSUndoManagerDidUndoChange,.NSUndoManagerDidRedoChange] {
            center.removeObserver(self,name:name,object:nil)
            if let window {
                let source:AnyObject?=name==NSWindow.didUpdateNotification ? window:window.undoManager
                center.addObserver(self,selector:#selector(refreshHistory),name:name,object:source)
            }
        }
        refreshHistory()
    }
    @objc private func refreshHistory(){
        let history=window?.undoManager
        let enabled=(redo ? history?.canRedo:history?.canUndo) ?? false
        let label=enabled ? (redo ? history?.redoMenuItemTitle:history?.undoMenuItemTitle) ?? title:title
        if isEnabled != enabled {isEnabled=enabled}
        if toolTip != label {toolTip=label;setAccessibilityLabel(label)}
    }
}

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
    func setChoiceSize(_ size:NSControl.ControlSize) {
        for choice in choices where choice.controlSize != size {choice.controlSize=size}
    }
    @objc private func choose(_ button:NSButton){
        selectedSegment=button.tag
        _=sendAction(action,to:target)
    }
}

final class ProofSideCard:NSView {
    private let heading:NSStackView, rendering:NSStackView
    private let intent:ProofIntentChoice, compensation:NSButton, paper:NSButton, white:NSView?
    private let caption=NSTextField(labelWithString:"Intent")
    private let divider=NSBox()
    private var compact:Bool { bounds.width < 490 }
    private var roomy:Bool { bounds.width >= 590 }

    init(heading:NSStackView,intent:ProofIntentChoice,compensation:NSButton,paper:NSButton,white:NSView?) {
        self.heading=heading;self.intent=intent;self.compensation=compensation;self.paper=paper;self.white=white
        rendering=workStack([caption,intent])
        super.init(frame:.zero)
        caption.font = .preferredFont(forTextStyle:.callout);caption.textColor = .secondaryLabelColor
        divider.boxType = .separator
        rendering.detachesHiddenViews=true
        for child in [heading,rendering,divider,compensation,paper,white].compactMap({$0}) {
            child.translatesAutoresizingMaskIntoConstraints=true
            addSubview(child)
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel(intent.tag==0 ? "Proof A":"Proof B")
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
    override var isFlipped:Bool {true}
    override var intrinsicContentSize:NSSize {
        NSSize(width:NSView.noIntrinsicMetric,height:compact ? 80:roomy ? 70:62)
    }
    override func setFrameSize(_ newSize:NSSize) {
        let previous=intrinsicContentSize.height
        super.setFrameSize(newSize)
        if previous != intrinsicContentSize.height {invalidateIntrinsicContentSize()}
    }
    override func draw(_ dirtyRect:NSRect) {
        NSColor.quaternarySystemFill.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        for y in [CGFloat.zero,bounds.height-1] {NSRect(x:0,y:y,width:bounds.width,height:1).fill()}
    }
    override func layout() {
        super.layout()
        let inset:CGFloat=compact ? 8:12
        let right=bounds.width-inset
        let top:CGFloat=compact ? 17:roomy ? 20:18
        let bottom:CGFloat=compact ? 65:roomy ? 49:44
        let size:NSControl.ControlSize=roomy ? .regular:.small
        intent.setChoiceSize(size)
        for control in [compensation,paper] where control.controlSize != size {control.controlSize=size}
        let title=(compact && bounds.width>=360) || bounds.width>=725 ? "Black point compensation":"BPC"
        if compensation.title != title {compensation.title=title}
        caption.isHidden = !roomy && (!compact || bounds.width<400)
        divider.isHidden = compact && bounds.width<360
        func place(_ child:NSView,_ x:CGFloat,_ y:CGFloat,width:CGFloat?=nil) {
            let size=child.fittingSize
            child.frame=NSRect(x:x,y:floor(y-size.height/2),width:max(0,width ?? ceil(size.width)),height:ceil(size.height))
        }
        let controls:CGFloat=compact ? 43:bottom
        place(rendering,inset,controls)
        let gap:CGFloat=roomy ? 16:10
        let split=rendering.frame.maxX+gap
        divider.frame=NSRect(x:split,y:controls-8,width:1,height:16)
        place(compensation,divider.isHidden ? right-ceil(compensation.fittingSize.width):split+gap,controls)
        place(paper,compact ? inset:compensation.frame.maxX+gap,bottom)
        if let white {
            let x=paper.frame.maxX+8
            place(white,x,bottom,width:min(ceil(white.fittingSize.width),right-x))
        }
        place(heading,inset,top,width:min(right-inset,640))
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
    private let commands:[NSButton]
    private let iconWidths:[NSLayoutConstraint]
    private let secondary:NSView?
    private let spacing:NSTextField
    private let viewLabel=NSTextField(labelWithString:"Preview")
    private let layoutLabel=NSTextField(labelWithString:"Layout")
    private let toolLabel=NSTextField(labelWithString:"Tools")
    init(preview:NSView,layouts:[NSButton],menu:NSPopUpButton,tools:[NSView],toolButtons:[NSButton],
         zoom:NSView,spacing:NSTextField,secondary:NSView?) {
        self.preview=preview;layoutButtons=layouts;self.toolButtons=toolButtons;self.zoom=zoom
        self.layouts=workStack(layouts+[menu])
        self.tools=workStack(tools)
        commands=layouts+tools.compactMap{$0 as? NSButton}
        iconWidths=commands.map{$0.widthAnchor.constraint(equalToConstant:25)}
        self.spacing=spacing;self.secondary=secondary
        super.init(frame:.zero)
        self.tools.spacing=4;self.layouts.spacing=3
        for caption in [viewLabel,layoutLabel,toolLabel] {
            caption.font = .systemFont(ofSize:12,weight:.medium)
            caption.textColor = .secondaryLabelColor
            caption.setAccessibilityElement(false)
        }
        for child in [viewLabel,preview,layoutLabel,self.layouts,toolLabel,self.tools,zoom,spacing,secondary].compactMap({$0}) {addSubview(child)}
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
        let size:NSControl.ControlSize=bounds.width>=1070 ? .regular:.small
        for control in commands where control.controlSize != size {control.controlSize=size}
        if let preview=preview as? NSSegmentedControl,preview.controlSize != size {preview.controlSize=size}
        if iconWidths.first?.isActive != compact {
            if compact {NSLayoutConstraint.activate(iconWidths)} else {NSLayoutConstraint.deactivate(iconWidths)}
            tools.spacing=compact ? 2:4
        }
        labels(layoutButtons,visible:bounds.width>=710)
        labels(toolButtons,visible:bounds.width-zoom.fittingSize.width>=808)
        func place(_ child:NSView,x:CGFloat,y:CGFloat){
            let size=child.fittingSize
            child.frame=NSRect(x:x,y:y+floor((30-size.height)/2),width:ceil(size.width),height:ceil(size.height))
        }
        let captions=bounds.width>=865
        for caption in [viewLabel,layoutLabel,toolLabel] {caption.isHidden = !captions}
        let start:CGFloat=captions ? 60:0
        place(viewLabel,x:0,y:0)
        place(preview,x:start,y:0)
        place(layoutLabel,x:preview.frame.maxX+26,y:0)
        place(layouts,x:captions ? layoutLabel.frame.maxX+12:preview.frame.maxX+16,y:0)
        place(toolLabel,x:0,y:31)
        place(tools,x:start,y:31)
        place(zoom,x:bounds.width-ceil(zoom.fittingSize.width),y:31)
        let space=zoom.frame.minX-tools.frame.maxX-14
        spacing.isHidden=spacing.stringValue.isEmpty || spacing.fittingSize.width>space
        if spacing.isHidden {spacing.frame = .zero}
        else {place(spacing,x:tools.frame.maxX+6,y:31)}
        if let secondary {place(secondary,x:start,y:60)}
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
