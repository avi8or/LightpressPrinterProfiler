import AppKit

final class PatchTableSplit:NSSplitView {
    // Window resizing bypasses the divider drag limits
    private var available:CGFloat {bounds.height-dividerThickness}
    var minimumTableHeight:CGFloat {
        let twoRows:CGFloat=bounds.width<500 ? 161:(bounds.width<PatchEntryRow.wrapWidth ? 174:144)
        return min(twoRows,max(twoRows-24,available-200))
    }
    var minimumPreviewHeight:CGFloat {min(220,available-minimumTableHeight)}
    override func resizeSubviews(withOldSize oldSize:NSSize) {
        super.resizeSubviews(withOldSize:oldSize)
        guard arrangedSubviews.count==2,minimumPreviewHeight>0 else{return}
        let current=arrangedSubviews[0].frame.height
        let height=min(available-minimumTableHeight,max(minimumPreviewHeight,current))
        guard current != height else{return}
        arrangedSubviews[0].frame=NSRect(x:0,y:0,width:bounds.width,height:height)
        arrangedSubviews[1].frame=NSRect(x:0,y:height+dividerThickness,width:bounds.width,height:available-height)
    }
}

// Scrolled RGB values can show through the pinned header
final class PatchColumnHeader:NSTableHeaderView {
    override func draw(_ dirtyRect:NSRect) {
        WorkspacePalette.light(WorkspacePalette.workspace,otherwise:.controlBackgroundColor).setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }
}

final class PatchEntryRow:NSStackView {
    static let wrapWidth:CGFloat=760
    private var color=PatchColor()
    private let status=label("",12),inlineStatus=label("",11)
    private weak var header:NSStackView?,pairButton:NSButton?,spotButton:NSButton?
    private let fields=workStack([]),numbers=workStack([]),actions=workStack([])
    private let name=FormTextField(),mode=NSPopUpButton()
    private lazy var caption=workStack([name,inlineStatus])
    private let channels=(0..<3).map{_ in label("R")}
    private let values=(0..<3).map{_ in LiveTextField()}
    private let swatch=NSButton(title:"Sliders…",target:nil,action:nil)
    private let add=NSButton(title:"Add Patch…",target:nil,action:nil)
    private lazy var buttonWidth=swatch.widthAnchor.constraint(equalToConstant:112)
    private lazy var modeWidth=mode.widthAnchor.constraint(equalToConstant:98)
    private lazy var valueWidth=values[0].widthAnchor.constraint(equalToConstant:58)
    private lazy var stackedWidths=[caption,numbers].map{$0.widthAnchor.constraint(equalTo:fields.widthAnchor)}
    private let popover=NSPopover()
    private let modes=NSSegmentedControl(labels:PatchColor.Mode.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    private let sliders=(0..<3).map{_ in NSSlider()}
    private let axes=(0..<3).map{_ in label("")}
    private let inputs=(0..<3).map{_ in LiveTextField()}
    private let preview=NSBox(),result=label("",13,.medium),note=NSTextField(wrappingLabelWithString:"")
    var submit:((PatchSourceRow,String)->Void)?

    override init(frame:NSRect) {
        super.init(frame:frame)
        orientation = .horizontal;alignment = .centerY;spacing=8
        edgeInsets = .init(top:0,left:18,bottom:6,right:18)
        setAccessibilityLabel("Add a patch")
        name.placeholderString="Patch name (optional)";name.setAccessibilityLabel("Patch name, optional")
        name.toolTip="Optional name for this patch"
        name.widthAnchor.constraint(greaterThanOrEqualToConstant:84).isActive=true
        name.setContentCompressionResistancePriority(.init(200),for:.horizontal)
        name.setContentHuggingPriority(.init(1),for:.horizontal)
        mode.addItems(withTitles:PatchColor.Mode.allCases.map(\.title))
        mode.setAccessibilityLabel("Patch color space");mode.target=self;mode.action=#selector(switchMode)
        modeWidth.priority = .init(999);modeWidth.isActive=true
        caption.detachesHiddenViews=true
        fields.addArrangedSubview(caption);fields.addArrangedSubview(numbers)
        numbers.addArrangedSubview(mode)
        for i in values.indices {
            let pair=workStack([channels[i],values[i]]);pair.spacing=2
            numbers.addArrangedSubview(pair)
            channels[i].widthAnchor.constraint(equalToConstant:20).isActive=true
            channels[i].alignment = .right
            for field in [values[i],inputs[i]] {
                field.alignment = .right
                field.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
                field.changed={[weak self,weak field] text in
                    self?.color.set(text,at:i);self?.refreshColor(editing:field)
                }
            }
            inputs[i].widthAnchor.constraint(equalToConstant:72).isActive=true
            if i>0 {values[i].widthAnchor.constraint(equalTo:values[0].widthAnchor).isActive=true}
            values[i].setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            values[i].target=self;values[i].action=#selector(review)
        }
        valueWidth.priority = .init(999);valueWidth.isActive=true
        swatch.target=self;swatch.action=#selector(showSliders);swatch.imagePosition = .imageLeading
        actions.addArrangedSubview(swatch);actions.addArrangedSubview(add)
        buttonWidth.priority = .init(999);buttonWidth.isActive=true
        add.widthAnchor.constraint(equalTo:swatch.widthAnchor).isActive=true
        swatch.toolTip="Choose a color with RGB, HSB or Lab sliders."
        swatch.isBordered=false;swatch.contentTintColor = .linkColor
        swatch.setAccessibilityLabel("Color sliders")
        add.image=NSImage(systemSymbolName:"plus",accessibilityDescription:nil);add.imagePosition = .imageLeading
        add.target=self;add.action=#selector(review)
        for text in [status,inlineStatus] {
            text.font = .monospacedDigitSystemFont(ofSize:text===status ? 12:11,weight:.regular)
            text.lineBreakMode = .byTruncatingTail
            text.setContentCompressionResistancePriority(.init(500),for:.horizontal)
        }
        addArrangedSubview(fields);addArrangedSubview(actions)
        setUpSliders()
        refreshColor()
    }
    required init?(coder:NSCoder){fatalError()}

    func heading(detail:NSTextField,pair:NSButton,spot:NSButton)->NSStackView {
        detail.textColor = WorkspacePalette.paneCaption
        detail.lineBreakMode = .byTruncatingMiddle
        detail.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        pair.setContentCompressionResistancePriority(.required,for:.horizontal)
        spot.setContentCompressionResistancePriority(.required,for:.horizontal)
        let navigation=workStack([pair,spot]);navigation.detachesHiddenViews=true
        let heading=inspectorHeading("Patch RGB table")
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
        let row=workStack([heading,detail,navigation,NSView(),status])
        row.detachesHiddenViews=true
        row.edgeInsets = .init(top:4,left:18,bottom:4,right:18)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant:28).isActive=true
        header=row;pairButton=pair;spotButton=spot
        return row
    }

    func fitColumns(in table:NSTableView,encoding:TargetEncoding?=nil) {
        let sample:String
        if encoding?.dithered==true {
            // One step in a 16-bit dither aim needs nine decimal places as a percentage
            sample="Dither aim · 0.001525902%  0.001525902%  0.001525902%"
        }else if encoding?.outputLevels==1_000_000 {
            sample="PS · 99.9999%  99.9999%  99.9999%"
        }else if encoding?.outputLevels==255 {
            sample="8-bit · 255  255  255"
        }else{sample="16-bit · 65535  65535  65535"}
        let font=NSFont.monospacedDigitSystemFont(ofSize:12,weight:.semibold)
        let rgb=ceil((sample as NSString).size(withAttributes:[.font:font]).width)+8
        let minimum:[String:CGFloat]=["id":108,"source":100,"kind":96,"rgb":rgb,"change":76]
        for column in table.tableColumns {
            let key=column.identifier.rawValue
            guard let width=minimum[key] else{continue}
            let limit=key=="rgb" ? width:max(column.minWidth,width)
            if column.minWidth != limit {column.minWidth=limit}
            if column.width<column.minWidth {column.width=column.minWidth}
        }
    }

    override func setFrameSize(_ newSize:NSSize) {
        super.setFrameSize(newSize)
        let stacked=newSize.width<Self.wrapWidth,small=newSize.width<500
        guard newSize.width>0,stacked != (fields.orientation == .vertical) || small != (mode.controlSize == .small) else{return}
        // Reuse the controls to preserve the field editor and selection
        NSLayoutConstraint.deactivate(stackedWidths)
        for group in [fields,actions] {
            group.orientation=stacked ? .vertical:.horizontal
            group.alignment=stacked ? .leading:.centerY
            group.spacing=stacked ? 4:8
        }
        valueWidth.isActive = !stacked
        if stacked {NSLayoutConstraint.activate(stackedWidths)}
        let inset:CGFloat=small ? 8:18
        edgeInsets = .init(top:0,left:inset,bottom:small ? 2:6,right:inset)
        header?.edgeInsets = .init(top:4,left:inset,bottom:4,right:inset)
        for case let button? in [pairButton,spotButton] {
            button.controlSize=small ? .small:.regular
            button.font=small ? .systemFont(ofSize:11):.preferredFont(forTextStyle:.body)
        }
        numbers.spacing=small ? 3:8;spacing=small ? 6:8
        name.placeholderString=small ? "Name (optional)":"Patch name (optional)"
        modeWidth.constant=small ? 84:98
        buttonWidth.constant=small ? 92:112
        add.imagePosition=small ? .noImage:.imageLeading
        for control in [mode,swatch,add] {
            control.controlSize=small ? .small:.regular
            control.font = .systemFont(ofSize:small ? 11:13)
        }
        for field in values {field.font = .monospacedDigitSystemFont(ofSize:small ? 11:13,weight:.regular)}
        updateStatus()
    }

    func reset() {
        popover.close()
        name.stringValue="";color=PatchColor();refreshColor()
    }
    @objc private func review(){
        guard let rgb=color.rgb else{return}
        let title=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let patch=PatchSourceRow(rgb:rgb.map{Double($0)/255},name:title.isEmpty ? nil:title)
        let text=(title.isEmpty ? "":title+" · ")+"Device RGB "+rgb.map(String.init).joined(separator:"  ")
        submit?(patch,text+(color.clipped ? " · Clipped to sRGB":""))
    }

    private func setUpSliders() {
        modes.target=self;modes.action=#selector(switchMode);modes.setAccessibilityLabel("Slider color space")
        let body=workStack([modes],vertical:true)
        body.spacing=8;body.edgeInsets = .init(top:16,left:16,bottom:16,right:16)
        body.setCustomSpacing(16,after:modes)
        for i in sliders.indices {
            let slider=sliders[i]
            slider.target=self;slider.action=#selector(slide(_:));slider.tag=i;slider.isContinuous=true
            axes[i].widthAnchor.constraint(equalToConstant:98).isActive=true
            axes[i].textColor = .secondaryLabelColor
            body.addArrangedSubview(workStack([axes[i],slider,inputs[i]]))
        }
        preview.boxType = .custom;preview.borderColor = .separatorColor;preview.cornerRadius=4
        preview.widthAnchor.constraint(equalToConstant:48).isActive=true
        preview.heightAnchor.constraint(equalToConstant:44).isActive=true
        preview.setAccessibilityElement(false)
        result.font = .monospacedDigitSystemFont(ofSize:14,weight:.semibold)
        note.font = .preferredFont(forTextStyle:.callout);note.preferredMaxLayoutWidth=310
        note.maximumNumberOfLines=3
        note.heightAnchor.constraint(greaterThanOrEqualToConstant:30).isActive=true
        let rule=NSBox();rule.boxType = .separator
        body.setCustomSpacing(16,after:body.arrangedSubviews.last!)
        body.addArrangedSubview(rule);body.setCustomSpacing(12,after:rule)
        let explanation=workStack([result,note],vertical:true);explanation.spacing=3
        note.widthAnchor.constraint(equalTo:explanation.widthAnchor).isActive=true
        body.addArrangedSubview(workStack([preview,explanation]))
        let done=WorkButton("Done"){[weak self] in self?.popover.close()}
        done.keyEquivalent="\r";done.bezelColor = .controlAccentColor
        body.addArrangedSubview(workStack([NSView(),done]))
        body.widthAnchor.constraint(equalToConstant:406).isActive=true
        for item in body.arrangedSubviews {item.widthAnchor.constraint(equalTo:body.widthAnchor,constant:-32).isActive=true}
        let controller=NSViewController();controller.view=body
        popover.contentViewController=controller;popover.behavior = .transient
    }

    @objc private func showSliders(){
        if popover.isShown {popover.close();return}
        popover.animates = false
        popover.contentSize=popover.contentViewController!.view.fittingSize
        popover.show(relativeTo:swatch.bounds,of:swatch,preferredEdge:.maxY)
    }
    @objc private func switchMode(_ sender:NSControl) {
        guard let choice=PatchColor.Mode(rawValue:sender===mode ? mode.indexOfSelectedItem:modes.selectedSegment) else{return}
        color.select(choice);refreshColor()
    }
    @objc private func slide(_ sender:NSSlider) {
        color.slide(sender.doubleValue,at:sender.tag);refreshColor()
    }

    func verifyEntry(in root:URL,window:NSWindow,appearance:NSAppearance.Name,width:Int)throws {
        let path="Color \(width) \(appearance.rawValue)"
        func enter(_ text:String,_ index:Int){
            values[index].stringValue=text;values[index].changed?(text)
        }
        reset()
        guard !add.isEnabled else{throw WorkError("An empty color can be added.")}
        name.stringValue="Warm red"
        enter("196",0);enter("50",1);enter("270",2)
        guard !add.isEnabled else{throw WorkError("An invalid channel was accepted.")}
        enter("32",2)
        mode.selectItem(at:2);_=mode.sendAction(mode.action,to:mode.target)
        try captureWindow(window,to:root.appendingPathComponent(path+".png"))
        guard color.rgb==[196,50,32],add.isEnabled else{throw WorkError("The Lab display changed the RGB patch.")}
        let stacked=bounds.width<Self.wrapWidth
        guard (fields.orientation == .vertical)==stacked,status.isHidden==stacked,inlineStatus.isHidden != stacked else{
            throw WorkError("The patch status did not follow the entry controls at \(width) pt.")
        }
        let controls:[NSView]=[name,mode,swatch,add]+values
        for control in controls {
            let rect=control.convert(control.bounds,to:self)
            guard rect.width>=44,rect.height>0,bounds.insetBy(dx:-4,dy:-4).contains(rect) else{
                throw WorkError("A patch control at \(rect) falls outside the \(bounds.width) pt entry row.")
            }
        }
        swatch.performClick(nil)
        RunLoop.current.run(until:Date().addingTimeInterval(0.28))
        guard let panel=popover.contentViewController?.view.window,popover.isShown else{throw WorkError("The color sliders did not open.")}
        func capture(_ suffix:String)throws {
            panel.layoutIfNeeded()
            guard let view=popover.contentViewController?.view,let frame=panel.contentView?.superview else{throw WorkError("Missing slider panel.")}
            let rect=view.convert(view.bounds,to:frame)
            guard let image=frame.bitmapImageRepForCachingDisplay(in:rect) else{throw WorkError("No color slider preview.")}
            frame.cacheDisplay(in:rect,to:image)
            try image.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(path+suffix+".png"))
        }
        try capture(" Lab")
        modes.selectedSegment=1;_=modes.sendAction(modes.action,to:modes.target)
        for (slider,number) in zip(sliders,[240.0,100,100]) {
            slider.doubleValue=number;_=slider.sendAction(slider.action,to:slider.target)
        }
        guard color.rgb==[0,0,255],mode.indexOfSelectedItem==1 else{throw WorkError("The color sliders did not update the patch.")}
        try capture(" HSB")
        reset()
        RunLoop.current.run(until:Date().addingTimeInterval(0.1))
    }

    private func refreshColor(editing:NSTextField?=nil) {
        let selected=color.mode
        mode.selectItem(at:selected.rawValue);modes.selectedSegment=selected.rawValue
        let positions=color.values
        for i in channels.indices {
            let range=selected.limits[i],axis=selected.labels[i]
            let bounds=String(format:"%g to %g",range.lowerBound,range.upperBound)
            channels[i].stringValue=selected.shortLabels[i];axes[i].stringValue=axis
            for field in [values[i],inputs[i]] {
                if field !== editing {field.stringValue=color.fields[i]}
                field.placeholderString=selected == .rgb ? "0–255":nil
                field.toolTip=axis+", "+bounds
                field.setAccessibilityLabel(field.toolTip)
            }
            let slider=sliders[i]
            slider.minValue=range.lowerBound;slider.maxValue=range.upperBound;slider.doubleValue=positions[i]
            slider.setAccessibilityLabel(axis)
        }
        let rgb=color.rgb?.map(String.init).joined(separator:"  ")
        let sample=color.rgb.flatMap{TableColorSpace.rgb(255).color($0.map(Double.init))}
        preview.fillColor=sample ?? .controlBackgroundColor
        if let sample {
            swatch.image=NSImage(size:NSSize(width:26,height:14),flipped:false){rect in
                let path=NSBezierPath(roundedRect:rect.insetBy(dx:0.5,dy:0.5),xRadius:3,yRadius:3)
                sample.setFill();path.fill()
                NSColor.labelColor.withAlphaComponent(0.5).setStroke();path.stroke()
                return true
            }
        }else{swatch.image=NSImage(systemSymbolName:"slider.horizontal.3",accessibilityDescription:nil)}
        result.stringValue=rgb.map{"Device RGB  "+$0} ?? "Choose a color"
        let hint:String
        switch selected {
        case .rgb:hint="Enter whole numbers from 0 to 255."
        case .hsb:hint="Hue, saturation and brightness set the device RGB values."
        case .lab:hint="Lightpress converts D50 Lab to sRGB. The printed color depends on your printer and paper."
        }
        note.stringValue=color.error ?? (color.clipped ? "This color falls outside sRGB. Lightpress clips it to the RGB values shown.":hint)
        note.textColor=color.error==nil ? .secondaryLabelColor:.systemRed
        if let error=color.error {status.stringValue=error}
        else if let rgb,color.clipped {status.stringValue="Clipped to sRGB  "+rgb}
        else if selected == .rgb {status.stringValue=""}
        else {status.stringValue=rgb.map{"New patch · RGB  "+$0} ?? (selected == .lab ? "D50 → sRGB":"HSB → RGB")}
        updateStatus()
        swatch.setAccessibilityValue(result.stringValue)
        add.isEnabled=rgb != nil
        add.toolTip=rgb==nil ? note.stringValue:"Review the patch count and paper use before adding this color."
    }

    private func updateStatus() {
        let stacked=fields.orientation == .vertical
        inlineStatus.stringValue=status.stringValue
        if color.error != nil {
            switch color.mode {
            case .rgb:inlineStatus.stringValue="Whole numbers from 0 to 255"
            case .hsb:inlineStatus.stringValue="H 0–360° · S and B 0–100%"
            case .lab:inlineStatus.stringValue="L* 0–100 · a*, b* −150 to 150"
            }
        }
        status.isHidden=stacked || status.stringValue.isEmpty
        inlineStatus.isHidden = !stacked || inlineStatus.stringValue.isEmpty
        for text in [status,inlineStatus] {
            text.toolTip=note.stringValue
            text.textColor=color.error==nil && !color.clipped ? .secondaryLabelColor:.labelColor
        }
    }
}
