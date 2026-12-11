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
        super.setFrameSize(newSize)
        if wraps(at:newSize.width) != wasWrapped {invalidateIntrinsicContentSize()}
    }
    override func layout(){
        super.layout()
        let wrapped=wraps(at:bounds.width),modeSize=mode.intrinsicContentSize
        let modeWidth=min(bounds.width,modeSize.width)
        let group:NSView=showsPair ? pair:subjects,size=showsPair ? pair.intrinsicContentSize:subjects.fittingSize
        let topHeight=max(size.height,modeSize.height)
        mode.frame=NSRect(x:bounds.width-modeWidth,y:wrapped ? 0:floor((topHeight-modeSize.height)/2),width:modeWidth,height:modeSize.height)
        let available=wrapped ? bounds.width:max(0,mode.frame.minX-gap)
        group.frame=NSRect(x:0,y:wrapped ? mode.frame.maxY+6:floor((topHeight-size.height)/2),width:min(available,ceil(size.width)),height:ceil(size.height))
        if showsPair && showsSubjectTools {
            subjects.frame=NSRect(x:0,y:max(group.frame.maxY,mode.frame.maxY)+6,width:bounds.width,height:ceil(subjects.fittingSize.height))
        }
    }
}

final class GamutProfileBar:NSView {
    let first=NSPopUpButton(),second=NSPopUpButton()
    private var nameWidths=[NSLayoutConstraint]()
    override var intrinsicContentSize:NSSize {
        NSSize(width:max(440,nameWidths.reduce(12){$0+$1.constant}),height:38)
    }
    func fitSelectedNames(){
        // A pop-up's fitting size includes every menu item. Only the selected names need space above the canvas.
        for (picker,width) in zip([first,second],nameWidths) {
            let name=(picker.titleOfSelectedItem ?? "") as NSString
            width.constant=max(80,ceil(name.size(withAttributes:[.font:NSFont.systemFont(ofSize:NSFont.smallSystemFontSize)]).width)+32)
        }
        invalidateIntrinsicContentSize()
    }

    override init(frame:NSRect) {
        super.init(frame:frame)
        let columns=workStack([])
        columns.spacing=12;columns.distribution = .fill
        for (index,picker) in [first,second].enumerated() {
            let title=index==0 ? "Profile A":"Profile B"
            let dot=NSImageView(image:NSImage(systemSymbolName:"circle.fill",accessibilityDescription:nil) ?? NSImage())
            dot.symbolConfiguration = .init(pointSize:8,weight:.regular);dot.contentTintColor=WorkPlot.color(index)
            dot.setAccessibilityElement(false)
            let caption=label(title,11,.medium);caption.textColor = .secondaryLabelColor
            let heading=workStack([dot,caption]);heading.spacing=4
            picker.controlSize = .small;picker.font = .systemFont(ofSize:NSFont.smallSystemFontSize)
            picker.setAccessibilityLabel(title);picker.cell?.lineBreakMode = .byTruncatingMiddle
            picker.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            let column=workStack([heading,picker],vertical:true);column.spacing=2
            picker.widthAnchor.constraint(equalTo:column.widthAnchor).isActive=true
            let width=column.widthAnchor.constraint(greaterThanOrEqualToConstant:80)
            width.priority = .defaultHigh;width.isActive=true;nameWidths.append(width)
            columns.addArrangedSubview(column)
            if index==1,let first=columns.arrangedSubviews.first {
                let equal=column.widthAnchor.constraint(equalTo:first.widthAnchor)
                equal.priority = .init(500);equal.isActive=true
            }
        }
        columns.translatesAutoresizingMaskIntoConstraints=false;addSubview(columns)
        NSLayoutConstraint.activate([columns.leadingAnchor.constraint(equalTo:leadingAnchor),columns.trailingAnchor.constraint(equalTo:trailingAnchor),
            columns.centerYAnchor.constraint(equalTo:centerYAnchor)])
        setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
}

final class GamutAppearanceBar:NSView {
    let subject=NSPopUpButton(),reference=NSPopUpButton()
    let style=NSSegmentedControl(labels:SolidLook.Style.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    let paint=NSPopUpButton(),tint=NSColorWell()
    let opacity=NSSlider(value:1,minValue:0.05,maxValue:1,target:nil,action:nil)
    private let percentage=NSTextField(labelWithString:"100%")
    private struct Field {
        let group:NSStackView
        let minimum:CGFloat
        let share:CGFloat
    }
    private var fields=[Field]()
    private let inset:CGFloat=10,columnGap:CGFloat=12,rowGap:CGFloat=7
    private var rowHeight:CGFloat=0
    override var isFlipped:Bool {true}

    override init(frame:NSRect) {
        super.init(frame:frame)
        setAccessibilityElement(false)
        for control in [subject,reference,style,paint,opacity] as [NSControl] {
            control.controlSize = .small;control.font = .systemFont(ofSize:NSFont.smallSystemFontSize)
        }
        for menu in [subject,reference,paint] {
            menu.cell?.lineBreakMode = .byTruncatingMiddle
            menu.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        }
        subject.setAccessibilityLabel("Gamut to edit");reference.setAccessibilityLabel("Reference color space")
        style.segmentDistribution = .fillProportionally
        paint.addItems(withTitles:["True color","Single color","Difference"]);paint.autoenablesItems=false
        paint.toolTip="True color shows the profile’s own colors. Difference compares its surface with the reference."
        tint.colorWellStyle = .minimal;tint.widthAnchor.constraint(equalToConstant:28).isActive=true
        tint.heightAnchor.constraint(equalToConstant:20).isActive=true
        tint.toolTip="Choose a single color for this gamut."
        opacity.isContinuous=true
        percentage.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        percentage.textColor = .secondaryLabelColor;percentage.setAccessibilityElement(false)
        let color=workStack([paint,tint]);color.spacing=4
        let opacityRow=workStack([opacity])
        opacityRow.heightAnchor.constraint(equalToConstant:ceil(style.fittingSize.height)).isActive=true
        opacity.widthAnchor.constraint(equalTo:opacityRow.widthAnchor).isActive=true
        func addField(_ title:String,_ control:NSView,minimum:CGFloat,share:CGFloat,accessory:NSView?=nil) {
            let caption=label(title,11,.medium);caption.textColor = .secondaryLabelColor
            let heading=workStack([caption]);heading.spacing=4
            if let accessory {
                if accessory===percentage {heading.addArrangedSubview(NSView())}
                heading.addArrangedSubview(accessory)
            }
            heading.heightAnchor.constraint(equalToConstant:17).isActive=true
            let group=workStack([heading,control],vertical:true);group.spacing=1
            group.translatesAutoresizingMaskIntoConstraints=true
            for child in [heading,control] {child.widthAnchor.constraint(equalTo:group.widthAnchor).isActive=true}
            addSubview(group);fields.append(Field(group:group,minimum:minimum,share:share))
        }
        addField("Edit gamut",subject,minimum:100,share:3)
        addField("Reference",reference,minimum:91,share:1.5,accessory:profilesInfo(.reference))
        addField("Style",style,minimum:ceil(style.fittingSize.width),share:0.5,accessory:profilesInfo(.look))
        addField("Color",color,minimum:ceil(paint.fittingSize.width)+32,share:0.5)
        addField("Opacity",opacityRow,minimum:79,share:1.5,accessory:percentage)
        rowHeight=ceil(fields.map{$0.group.fittingSize.height}.max() ?? 0)
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
    func updateOpacity(_ value:Double){
        opacity.doubleValue=value;percentage.stringValue="\(Int((value*100).rounded()))%"
        opacity.setAccessibilityValueDescription(percentage.stringValue)
    }

    private func minimumWidth(_ row:[Field])->CGFloat {
        row.reduce(CGFloat.zero){$0+$1.minimum}+CGFloat(row.count-1)*columnGap
    }
    var preferredWidth:CGFloat {minimumWidth(fields)+2*inset+100}
    private func rows(for width:CGFloat)->[[Field]] {
        let available=width-2*inset
        if minimumWidth(fields)<=available{return [fields]}
        let choices=Array(fields.prefix(2)),appearance=Array(fields.suffix(3))
        if minimumWidth(appearance)<=available{return [choices,appearance]}
        let colorAndOpacity=Array(appearance.suffix(2))
        if minimumWidth(colorAndOpacity)<=available{return [choices,[appearance[0]],colorAndOpacity]}
        return [choices]+appearance.map{[$0]}
    }
    func height(for width:CGFloat)->CGFloat {
        let count=CGFloat(rows(for:width).count)
        return 2*inset+count*rowHeight+(count-1)*rowGap
    }
    override func layout(){
        super.layout()
        var y=inset
        for row in rows(for:bounds.width) {
            let extra=bounds.width-2*inset-minimumWidth(row)
            let shares=row.reduce(CGFloat.zero){$0+$1.share}
            var x=inset
            for (i,field) in row.enumerated() {
                let width=i==row.count-1 ? bounds.width-inset-x:floor(field.minimum+extra*field.share/shares)
                field.group.frame=NSRect(x:x,y:y,width:max(1,width),height:rowHeight)
                x+=width+columnGap
            }
            y+=rowHeight+rowGap
        }
    }
    override func draw(_ dirtyRect:NSRect){
        let edge=NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:10,yRadius:10)
        NSColor.windowBackgroundColor.setFill();edge.fill()
        NSColor.separatorColor.setStroke();edge.lineWidth=1;edge.stroke()
    }
}
