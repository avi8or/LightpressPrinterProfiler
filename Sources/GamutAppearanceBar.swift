import AppKit

final class ProfileBrowserHeader:NSView {
    private let subjects:NSStackView,mode:NSSegmentedControl,pair:GamutProfileBar
    private let gap:CGFloat=12
    var showsPair=false {
        didSet {
            subjects.isHidden=showsPair && !showsSubjectTools;pair.isHidden = !showsPair
            invalidateIntrinsicContentSize();needsLayout=true
        }
    }
    var showsSubjectTools=false
    weak var artwork:NSPopUpButton?
    init(subjects:NSStackView,mode:NSSegmentedControl,pair:GamutProfileBar) {
        self.subjects=subjects;self.mode=mode;self.pair=pair
        super.init(frame:.zero)
        addSubview(subjects);addSubview(mode);addSubview(pair);pair.isHidden=true
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
    override var isFlipped:Bool {true}
    private func wraps(at width:CGFloat)->Bool {
        let preferred=showsPair ? pair.intrinsicContentSize.width:subjects.fittingSize.width
        return preferred>0 && width>0 && width<preferred+gap+mode.intrinsicContentSize.width
    }
    override var intrinsicContentSize:NSSize {
        let modeHeight=mode.intrinsicContentSize.height,subjectHeight=ceil(showsPair ? pair.intrinsicContentSize.height:subjects.fittingSize.height)
        let height=wraps(at:bounds.width) ? modeHeight+6+subjectHeight:max(modeHeight,subjectHeight)
        let toolsHeight=showsPair && showsSubjectTools ? ceil(subjects.fittingSize.height)+6:0
        return NSSize(width:NSView.noIntrinsicMetric,height:height+toolsHeight)
    }
    override func setFrameSize(_ newSize:NSSize){
        let wasWrapped=wraps(at:bounds.width)
        if let artwork,artwork.isDescendant(of:subjects) {
            let size:CGFloat=newSize.width>=760 ? 17:14
            if artwork.font?.pointSize != size {artwork.font = .systemFont(ofSize:size,weight:.semibold);invalidateIntrinsicContentSize()}
        }
        super.setFrameSize(newSize)
        if wraps(at:newSize.width) != wasWrapped {invalidateIntrinsicContentSize()}
    }
    override func layout(){
        super.layout()
        let wrapped=wraps(at:bounds.width),modeSize=mode.intrinsicContentSize
        let modeWidth=min(bounds.width,modeSize.width)
        let group:NSView=showsPair ? pair:subjects,size=showsPair ? pair.intrinsicContentSize:subjects.fittingSize
        let topHeight=max(size.height,modeSize.height)
        let leading = showsPair || artwork?.isDescendant(of:subjects)==true
        let offset = leading && !wrapped ? bounds.width-modeWidth:0
        mode.frame=NSRect(x:offset,y:wrapped ? 0:floor((topHeight-modeSize.height)/2),width:modeWidth,height:modeSize.height)
        let start=wrapped || leading ? 0:modeWidth+gap
        let available=max(0,bounds.width-(wrapped ? 0:modeWidth+gap))
        let preferred=showsPair ? max(560,ceil(size.width)):ceil(size.width)
        group.frame=NSRect(x:start,y:wrapped ? mode.frame.maxY+6:floor((topHeight-size.height)/2),width:min(available,preferred),height:ceil(size.height))
        if showsPair && showsSubjectTools {
            subjects.frame=NSRect(x:0,y:max(group.frame.maxY,mode.frame.maxY)+6,width:bounds.width,height:ceil(subjects.fittingSize.height))
        }
    }
}

final class GamutProfileBar:NSView {
    let first=NSPopUpButton(),second=NSPopUpButton()
    private let status=label("",12,.medium),lightnessValue=label("",12)
    let lightness=NSSlider(value:50,minValue:5,maxValue:95,target:nil,action:nil)
    private let sliceInfo=profilesInfo(.slice)
    func setLightness(_ value:Double?){
        lightnessValue.isHidden=value==nil;lightness.isHidden=value==nil;sliceInfo.isHidden=value==nil
        if let value {
            lightness.doubleValue=value;lightnessValue.stringValue="L* \(Int(value))"
            lightness.setAccessibilityValueDescription(lightnessValue.stringValue)
        }
    }
    private let locate=NSButton(title:"Locate Original…",target:nil,action:nil)
    private var recovery:NSMenuItem?
    private var nameWidths=[NSLayoutConstraint]()
    override var intrinsicContentSize:NSSize {
        NSSize(width:max(440,nameWidths.reduce(16){$0+$1.constant}),height:status.isHidden ? 46:74)
    }
    func showStatus(_ title:String,warning:String?=nil,action:NSMenuItem?=nil){
        status.stringValue=title;status.isHidden=title.isEmpty
        status.textColor=warning==nil ? .secondaryLabelColor:.systemOrange
        status.toolTip=warning ?? title;status.setAccessibilityHelp(warning)
        recovery=action;locate.isHidden=action==nil
        invalidateIntrinsicContentSize()
    }
    @objc private func locateOriginal(){
        if let recovery,let action=recovery.action {NSApp.sendAction(action,to:recovery.target,from:recovery)}
    }
    func fitSelectedNames(){
        // AppKit includes every menu item in the fitting width even when only the selection needs space
        for (picker,width) in zip([first,second],nameWidths) {
            let name=(picker.titleOfSelectedItem ?? "") as NSString
            width.constant=max(80,ceil(name.size(withAttributes:[.font:picker.font ?? NSFont.preferredFont(forTextStyle:.body)]).width)+36)
        }
        invalidateIntrinsicContentSize()
    }

    override init(frame:NSRect) {
        super.init(frame:frame)
        let columns=workStack([])
        columns.spacing=16;columns.distribution = .fill
        for (index,picker) in [first,second].enumerated() {
            let title=index==0 ? "Profile A":"Profile B"
            let dot=NSImageView(image:NSImage(systemSymbolName:"circle.fill",accessibilityDescription:nil) ?? NSImage())
            dot.symbolConfiguration = .init(pointSize:8,weight:.regular);dot.contentTintColor=WorkPlot.color(index)
            dot.setAccessibilityElement(false)
            let caption=label(title,12,.semibold)
            let heading=workStack([dot,caption]);heading.spacing=5
            picker.font = .preferredFont(forTextStyle:.body)
            picker.setAccessibilityLabel(title);picker.cell?.lineBreakMode = .byTruncatingMiddle
            picker.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            let column=workStack([heading,picker],vertical:true);column.spacing=4
            picker.widthAnchor.constraint(equalTo:column.widthAnchor).isActive=true
            let width=column.widthAnchor.constraint(greaterThanOrEqualToConstant:80)
            width.priority = .defaultHigh;width.isActive=true;nameWidths.append(width)
            columns.addArrangedSubview(column)
            if index==1,let first=columns.arrangedSubviews.first {
                let equal=column.widthAnchor.constraint(equalTo:first.widthAnchor)
                equal.priority = .init(500);equal.isActive=true
            }
        }
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        locate.controlSize = .small;locate.target=self;locate.action = #selector(locateOriginal)
        lightness.controlSize = .small;lightness.setAccessibilityLabel("Lightness slice")
        let track=lightness.widthAnchor.constraint(equalToConstant:110)
        track.priority = .defaultHigh;track.isActive=true
        lightnessValue.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        let headline=workStack([status,locate,NSView(),lightnessValue,lightness,sliceInfo])
        headline.detachesHiddenViews=true
        let content=workStack([columns,headline],vertical:true)
        content.spacing=6
        content.translatesAutoresizingMaskIntoConstraints=false;addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo:leadingAnchor),content.trailingAnchor.constraint(equalTo:trailingAnchor),
            content.centerYAnchor.constraint(equalTo:centerYAnchor),columns.widthAnchor.constraint(equalTo:content.widthAnchor),
            headline.widthAnchor.constraint(equalTo:content.widthAnchor)])
        setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
}

private final class GamutStyleButton:NSButton {
    let style:SolidLook.Style

    init(_ style:SolidLook.Style,subject:String){
        self.style=style
        super.init(frame:.zero)
        isBordered=false;title=style.title
        setAccessibilityLabel(subject+", "+title)
        toolTip=title+" · This preview uses the sRGB gamut"
    }
    required init?(coder:NSCoder){fatalError()}
    override func draw(_ dirtyRect:NSRect){
        let active=state == .on,accent=NSColor.controlAccentColor
        let rect=NSRect(x:1,y:1,width:bounds.width-2,height:54)
        let box=NSBezierPath(roundedRect:rect,xRadius:7,yRadius:7)
        (active ? accent:NSColor.labelColor).withAlphaComponent(isHighlighted ? 0.18:active ? 0.09:0.035).setFill()
        box.fill();box.lineWidth=active ? 2:1
        (active ? accent:NSColor.separatorColor).setStroke();box.stroke()
        image?.draw(in:NSRect(x:floor(rect.midX)-22,y:rect.midY-22,width:44,height:44),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        if active {
            let circle=NSRect(x:rect.maxX-16,y:rect.minY+4,width:12,height:12)
            accent.setFill();NSBezierPath(ovalIn:circle).fill()
            let mark=NSBezierPath()
            mark.move(to:.init(x:circle.minX+3,y:circle.minY+6))
            mark.line(to:.init(x:circle.minX+5,y:circle.minY+8))
            mark.line(to:.init(x:circle.minX+9,y:circle.minY+4))
            mark.lineWidth=1.5;NSColor.white.setStroke();mark.stroke()
        }
        let attributes:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:11,weight:active ? .semibold:.regular),
            .foregroundColor:active ? NSColor.labelColor:NSColor.secondaryLabelColor]
        let width=(title as NSString).size(withAttributes:attributes).width
        (title as NSString).draw(at:.init(x:floor((bounds.width-width)/2),y:rect.maxY+3),withAttributes:attributes)
    }
    override var isFlipped:Bool {true}
}

private final class GamutColorWell:NSColorWell {
    override func activate(_ exclusive:Bool){
        if !isActive {sendAction(action,to:target)}
        super.activate(exclusive)
    }
}

final class GamutAppearanceEditor:NSView {
    let subject:String
    private let heading:NSTextField,profileName:NSTextField,actions=NSButton(),eye=NSButton(),helpButton=profilesInfo(.look)
    private let styles:[GamutStyleButton]
    private let colors:[NSButton]
    private let tint=GamutColorWell(),opacity=NSSlider(value:1,minValue:0.05,maxValue:1,target:nil,action:nil)
    private let percentage=label("100%",11),caption=label("Opacity",11)
    private let comparison:String?
    private(set) var look:SolidLook
    var changed:((SolidLook)->Void)?
    var commands:(()->[NSMenuItem])?
    private var previewTint:NSColor?

    init(subject:String,name:String,look:SolidLook,defaultColor:NSColor,comparison:String?){
        self.subject=subject;self.look=look;self.comparison=comparison
        heading=label(subject,13,.semibold)
        profileName=label(name,12)
        styles=SolidLook.Style.allCases.map{GamutStyleButton($0,subject:subject)}
        colors=["True color","Custom","Difference"].map{NSButton(radioButtonWithTitle:$0,target:nil,action:nil)}
        super.init(frame:.zero)
        profileName.textColor = .secondaryLabelColor
        profileName.toolTip=name;profileName.lineBreakMode = .byTruncatingMiddle
        for control in [actions,eye] {
            control.title="";control.isBordered=false;control.target=self;control.imagePosition = .imageOnly
        }
        actions.image=NSImage(systemSymbolName:"ellipsis.circle",accessibilityDescription:nil)
        actions.action = #selector(showActions)
        actions.toolTip=subject+" actions";actions.setAccessibilityLabel(actions.toolTip)
        eye.action = #selector(toggle)
        for button in styles {button.target=self;button.action = #selector(styleChanged(_:))}
        for button in colors {
            button.controlSize = .small;button.font = .systemFont(ofSize:11)
            button.target=self;button.action = #selector(colorChanged(_:))
            button.setAccessibilityLabel(subject+", "+button.title)
        }
        colors[2].isEnabled=comparison != nil
        colors[2].toolTip=comparison.map{"Orange marks where this gamut falls short of "+$0+". Blue marks where it extends farther."} ?? "Choose a second profile or a reference to compare gamut boundaries."
        tint.colorWellStyle = .minimal;tint.color=defaultColor
        tint.setAccessibilityLabel("Single color for "+name);tint.toolTip="Choose a custom color"
        tint.target=self;tint.action = #selector(tintChanged)
        opacity.isContinuous=true;opacity.controlSize = .small;opacity.target=self;opacity.action = #selector(fade)
        opacity.setAccessibilityLabel("Opacity of "+name)
        percentage.alignment = .right;percentage.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        percentage.setAccessibilityElement(false)
        for item in [heading,profileName,helpButton,actions,eye,tint,opacity,percentage,caption] as [NSView] {addSubview(item)}
        for button in styles {addSubview(button)}
        for button in colors {addSubview(button)}
        update()
    }
    required init?(coder:NSCoder){fatalError()}
    override var isFlipped:Bool {true}
    override func layout(){
        super.layout()
        let w=bounds.width
        heading.frame=NSRect(x:0,y:3,width:max(1,w-82),height:19)
        profileName.frame=NSRect(x:0,y:22,width:w,height:17)
        helpButton.frame=NSRect(x:w-76,y:1,width:20,height:22)
        actions.frame=NSRect(x:w-52,y:0,width:24,height:24)
        eye.frame=NSRect(x:w-24,y:0,width:24,height:24)
        let width=max(1,floor((w-12)/3))
        for (index,button) in styles.enumerated() {button.frame=NSRect(x:CGFloat(index)*(width+6),y:45,width:width,height:72)}
        var x:CGFloat=0
        for (index,button) in colors.enumerated(){
            let size=button.intrinsicContentSize
            button.frame=NSRect(x:x,y:124,width:ceil(size.width),height:ceil(size.height))
            x=button.frame.maxX+8
            if index==1 {tint.frame=NSRect(x:x-4,y:122,width:26,height:20);x=tint.frame.maxX+8}
        }
        caption.frame=NSRect(x:0,y:149,width:50,height:16)
        opacity.frame=NSRect(x:53,y:148,width:max(1,w-96),height:18)
        percentage.frame=NSRect(x:w-40,y:149,width:40,height:16)
    }
    override func hitTest(_ point:NSPoint)->NSView? {
        guard let hit=super.hitTest(point) else{return nil}
        if let event=NSApp.currentEvent,event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)){return self}
        return hit
    }
    override func menu(for event:NSEvent)->NSMenu? {actionMenu()}
    func actionMenu()->NSMenu {
        let menu=NSMenu();menu.items=commands?() ?? []
        return menu
    }
    @objc private func showActions(){actionMenu().popUp(positioning:nil,at:NSPoint(x:0,y:actions.bounds.maxY),in:actions)}
    @objc private func toggle(){look.hidden.toggle();commit()}
    @objc private func styleChanged(_ sender:GamutStyleButton){look.style=sender.style;commit()}
    func show(){if look.hidden {toggle()}}
    @objc private func colorChanged(_ sender:NSButton){
        look.paint=sender===colors[0] ? .own:sender===colors[1] ? .single(tint.color):.difference
        commit()
    }
    @objc private func tintChanged(){look.paint = .single(tint.color);commit()}
    @objc private func fade(){
        look.opacity=opacity.doubleValue
        updatePercentage();changed?(look)
    }
    func deactivate(){tint.deactivate()}
    func setLook(_ next:SolidLook){
        let hidden=look.hidden
        look=next;look.hidden=hidden
        if comparison==nil && look.paint == .difference {look.paint = .own}
        commit()
    }
    private func commit(){update();changed?(look)}
    private func update(){
        let name=(look.hidden ? "Show ":"Hide ")+subject
        eye.toolTip=name;eye.setAccessibilityLabel(name)
        eye.image=NSImage(systemSymbolName:look.hidden ? "eye.slash":"eye",accessibilityDescription:nil)
        heading.textColor=look.hidden ? .secondaryLabelColor:.labelColor
        let choice:Int
        switch look.paint {
        case .own:choice=0
        case .single(let color):choice=1;tint.color=color
        case .difference:choice=comparison==nil ? 0:2
        }
        for (index,button) in colors.enumerated(){button.state=index==choice ? .on:.off}
        let color=choice==1 ? tint.color:nil
        for button in styles {
            button.state=button.style==look.style ? .on:.off
            if color != previewTint || button.image==nil {button.image=GamutThumbnail.image(button.style,tint:color)}
            button.needsDisplay=true
        }
        previewTint=color
        opacity.doubleValue=look.opacity;updatePercentage()
    }
    private func updatePercentage(){
        percentage.stringValue="\(Int((look.opacity*100).rounded()))%"
        opacity.setAccessibilityValueDescription(percentage.stringValue)
    }
}

final class GamutAppearanceBar:NSView {
    let reference=NSPopUpButton()
    private let tools:NSStackView
    private let scroll=NSScrollView(),document=WorkFlippedView()
    private(set) var editors=[GamutAppearanceEditor]()
    override var isFlipped:Bool {true}
    override init(frame:NSRect){
        tools=workStack([label("Reference",12,.semibold),profilesInfo(.reference),reference])
        super.init(frame:frame)
        reference.controlSize = .small;reference.setAccessibilityLabel("Reference color space")
        reference.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        reference.setContentHuggingPriority(.defaultLow,for:.horizontal)
        reference.widthAnchor.constraint(equalTo:tools.widthAnchor,constant:-100).isActive=true
        scroll.documentView=document;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false
        addSubview(scroll);addSubview(tools)
    }
    required init?(coder:NSCoder){fatalError()}
    func deactivate(){editors.forEach{$0.deactivate()}}
    func reveal(_ index:Int){
        guard editors.indices.contains(index) else{return}
        layoutSubtreeIfNeeded()
        let editor=editors[index]
        editor.scrollToVisible(editor.bounds)
    }
    func show(_ rows:[GamutAppearanceEditor]){
        deactivate()
        for child in document.subviews {child.removeFromSuperview()}
        editors=rows
        for row in rows {
            document.addSubview(row)
            if row !== rows.last {
                let divider=NSBox();divider.boxType = .separator
                document.addSubview(divider)
            }
        }
        needsLayout=true
    }
    override func layout(){
        super.layout()
        tools.frame=NSRect(x:14,y:8,width:max(1,bounds.width-28),height:22)
        scroll.frame=NSRect(x:0,y:37,width:bounds.width,height:max(0,bounds.height-37))
        let rowHeight:CGFloat=188
        let height=CGFloat(editors.count)*rowHeight
        document.frame.size=NSSize(width:scroll.contentSize.width,height:height)
        for (i,divider) in document.subviews.compactMap({$0 as? NSBox}).enumerated() {
            divider.frame=NSRect(x:14,y:CGFloat(i+1)*rowHeight-2,width:max(1,document.bounds.width-28),height:3)
        }
        for (i,editor) in editors.enumerated(){
            editor.frame=NSRect(x:14,y:CGFloat(i)*rowHeight+8,width:max(1,document.bounds.width-28),height:rowHeight-18)
        }
    }
    override func draw(_ dirtyRect:NSRect){
        NSColor.controlBackgroundColor.setFill();bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x:0,y:0,width:1,height:bounds.height).fill()
        NSRect(x:0,y:36,width:bounds.width,height:1).fill()
    }
}
