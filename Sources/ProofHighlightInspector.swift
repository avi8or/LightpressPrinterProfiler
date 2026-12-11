import AppKit

final class ProofHighlightInspector {
    private(set) var bands:ProofBands
    fileprivate var mode:ProofHighlightMode = .outsideGamut
    fileprivate var first=2,only:Int?
    fileprivate var graded=true,color=NSColor.magenta
    var advancedOpen=false
    private var checksAvailable=false
    private let defaults:UserDefaults
    private weak var livePanel:HighlightPanel?

    init(defaults:UserDefaults = appPreferences){
        self.defaults=defaults;bands=ProofBands.load(from:defaults)
    }
    func setAvailableChecks(_ checks:[Bool]){
        checksAvailable = !checks.isEmpty && checks.allSatisfy{$0}
    }
    fileprivate var effectiveMode:ProofHighlightMode {checksAvailable ? mode:.allShifts}
    func composite(_ analysis:ProofHighlightAnalysis,over base:CGImage)->CGImage? {
        let scope=effectiveMode
        return try? analysis.composite(over:base,bands:bands,mode:scope,from:only ?? first,only:only,flat:graded && scope != .allFlags ? nil:color)
    }
    func bandDescription(_ shift:Float)->String {
        let name=bands.band(for:shift).map{ProofBands.names[$0]} ?? "Below first band"
        return name+" · "+shift.formatted(.number.precision(.fractionLength(2)))+" ΔE00"
    }
    struct Side {
        let name:String,analysis:ProofHighlightAnalysis?,status:String?
    }
    func panel(sides:[Side],changed:@escaping ()->Void)->NSView{
        setAvailableChecks(sides.map{$0.analysis?.outside != nil})
        let panel=HighlightPanel(settings:self,sides:sides,changed:changed)
        livePanel=panel;return panel
    }
    fileprivate func setBands(_ edited:ProofBands){
        bands=edited;bands.save(to:defaults);livePanel?.bandsChanged()
    }
}

// Keep the four rows and slider in place during a drag. Recount only when band boundaries or scope change.
private final class HighlightPanel:NSStackView {
    private let settings:ProofHighlightInspector,sides:[ProofHighlightInspector.Side],changed:()->Void
    private let outsideShares:[Double?]
    private let scope=NSPopUpButton(frame:.zero,pullsDown:false)
    private let style=NSSegmentedControl(labels:["Graded","Flat"],trackingMode:.selectOne,target:nil,action:nil)
    private let well=NSColorWell(),slider=NSSlider(),threshold=NSTextField(wrappingLabelWithString:"")
    private let status=ProfileBrowser.footnote(""),summary=ProfileBrowser.footnote("")
    private var buttons=[NSButton](),ranges=[NSTextField](),values=[[NSTextField]]()
    private var shares=[[Double]?]()

    init(settings:ProofHighlightInspector,sides:[ProofHighlightInspector.Side],changed:@escaping ()->Void){
        self.settings=settings;self.sides=sides;self.changed=changed
        outsideShares=sides.map{$0.analysis?.outsideShare}
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=7
        addArrangedSubview(ProfileBrowser.explained(inspectorHeading("Highlights"),.highlights))
        scope.addItems(withTitles:ProofHighlightMode.allCases.map(\.title))
        scope.autoenablesItems=false;scope.target=self;scope.action=#selector(chooseScope)
        scope.controlSize = .small;scope.setAccessibilityLabel("Highlights scope")
        summary.textColor = .labelColor;status.textColor = .labelColor
        full(scope);full(status)
        let line=workStack([style,well])
        style.controlSize = .small;style.target=self;style.action=#selector(chooseStyle)
        style.setAccessibilityLabel("Highlight style")
        well.color=settings.color;well.target=self;well.action=#selector(chooseColor)
        well.setAccessibilityLabel("Flat highlight color");well.widthAnchor.constraint(equalToConstant:36).isActive=true
        well.heightAnchor.constraint(equalToConstant:22).isActive=true
        addArrangedSubview(line)
        addArrangedSubview(inspectorHeading("Show differences from"))
        threshold.font = .monospacedDigitSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular)
        full(threshold)
        slider.minValue=0;slider.maxValue=3;slider.numberOfTickMarks=4;slider.allowsTickMarkValuesOnly=true
        slider.isContinuous=true;slider.target=self;slider.action=#selector(chooseFirst)
        slider.setAccessibilityLabel("Show differences from")
        full(slider)
        let headers=sides.map{side in
            let label=NSTextField(labelWithString:side.name);label.alignment = .right
            label.font = .preferredFont(forTextStyle:.footnote);return label
        }
        var rows=[[NSView]]()
        rows.append([ProfileBrowser.footnote("Band · ΔE00")]+headers)
        for index in ProofBands.names.indices {
            let name=ProofBands.names[index]
            let button=NSButton(title:name,target:self,action:#selector(isolate(_:)))
            button.tag=index;button.setButtonType(.toggle);button.isBordered=false
            button.font = .systemFont(ofSize:NSFont.smallSystemFontSize)
            button.alignment = .left;button.imagePosition = .imageLeading
            button.image=NSImage(systemSymbolName:"circle.fill",accessibilityDescription:nil)
            button.alternateImage=NSImage(systemSymbolName:"checkmark.circle.fill",accessibilityDescription:nil)
            let range=ProfileBrowser.footnote("")
            range.textColor = .labelColor
            let band=workStack([button,range],vertical:true);band.spacing=0
            range.widthAnchor.constraint(equalTo:band.widthAnchor).isActive=true
            range.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            let percentages=sides.map{_ in
                let field=NSTextField(labelWithString:"");field.alignment = .right
                field.font = .monospacedDigitSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular)
                return field
            }
            buttons.append(button);ranges.append(range);values.append(percentages)
            rows.append([band]+percentages)
        }
        let legend=NSGridView(views:rows);legend.columnSpacing=5;legend.rowSpacing=3;legend.rowAlignment = .none
        legend.column(at:0).xPlacement = .fill
        for index in sides.indices {legend.column(at:index+1).xPlacement = .trailing}
        full(legend);full(summary)
        addArrangedSubview(WorkButton("Edit bands…"){[weak self] in self?.editBands()})
        update(recount:true)
    }
    required init?(coder:NSCoder){fatalError()}

    private func full(_ view:NSView){
        addArrangedSubview(view);view.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
    }
    private static func number(_ value:Double)->String {
        value.formatted(.number.grouping(.never).precision(.significantDigits(1...17)))
    }
    private static func share(_ value:Double)->String {
        if value>0 && value<0.001 {return "<0.1%"}
        return value.formatted(.percent.precision(.fractionLength(0...1)))
    }
    private func update(recount:Bool){
        let bands=settings.bands,mode=settings.effectiveMode
        if recount {shares=sides.map{$0.analysis?.shares(bands:bands,mode:mode)}}
        let loaded=sides.filter{$0.analysis != nil}
        let missing=loaded.filter{$0.analysis?.outside==nil}
        var messages=sides.filter{$0.analysis==nil}.map{($0.name=="Preview" ? "":$0.name+" · ")+($0.status ?? "Reading preview…")}
        if !missing.isEmpty {
            let name=sides.count==1 ? "This profile":missing.map(\.name).joined(separator:" and ")
            messages.append(name+(missing.count>1 ? " have":" has")+" no usable gamut check. Showing all predicted shifts.")
        }
        status.stringValue=messages.joined(separator:"\n");status.isHidden=messages.isEmpty
        scope.selectItem(at:mode.rawValue)
        for option in ProofHighlightMode.allCases {
            scope.item(at:option.rawValue)?.isEnabled = option == .allShifts || (loaded.count==sides.count && missing.isEmpty)
        }
        let showBands=mode != .allFlags
        style.selectedSegment=showBands && settings.graded ? 0:1;style.isEnabled=showBands
        well.isHidden=showBands && settings.graded
        slider.isEnabled=showBands;slider.integerValue=settings.first
        let level=ProofBands.names[settings.first]+" · "+Self.number(bands.starts[settings.first])+" ΔE00"
        if !showBands {threshold.stringValue="All flagged pixels"}
        else if let index=settings.only {
            let upper=index<3 ? " to <"+Self.number(bands.starts[index+1]):" and above"
            threshold.stringValue="Only "+ProofBands.names[index]+" · "+Self.number(bands.starts[index])+upper+" ΔE00"
        }else{threshold.stringValue=level}
        slider.toolTip=settings.only==nil ? "Move left to include smaller shifts.":"Move the slider to show a range of bands again."
        slider.setAccessibilityValueDescription(level)
        for index in buttons.indices {
            let range=Self.number(bands.starts[index])+(index<3 ? " to <"+Self.number(bands.starts[index+1]):" and above")
            ranges[index].stringValue=range
            let name=ProofBands.names[index],active=showBands && settings.only==index
            let button=buttons[index];button.state=active ? .on:.off;button.isEnabled=showBands
            let visible=showBands && (settings.only.map{$0==index} ?? (index>=settings.first))
            let title=NSAttributedString(string:name,attributes:[.foregroundColor:visible ? NSColor.labelColor:.secondaryLabelColor,
                .font:NSFont.systemFont(ofSize:NSFont.smallSystemFontSize,weight:visible ? .semibold:.regular)])
            button.attributedTitle=title;button.attributedAlternateTitle=title
            // A tinted symbol identifies the range without reducing the title's contrast.
            let config=NSImage.SymbolConfiguration(hierarchicalColor:settings.graded && showBands ? bands.colors[index]:settings.color)
            button.image=NSImage(systemSymbolName:"circle.fill",accessibilityDescription:nil)?.withSymbolConfiguration(config)
            button.alternateImage=NSImage(systemSymbolName:"checkmark.circle.fill",accessibilityDescription:nil)?.withSymbolConfiguration(config)
            button.setAccessibilityLabel((active ? "Stop isolating ":"Show only this band: ")+name+", "+range+" ΔE00")
            button.toolTip=active ? "Show bands from the selected threshold":"Show only this band"
            for side in sides.indices {
                let value=shares[side].map{Self.share($0[index])} ?? "—"
                values[index][side].stringValue=value
                values[index][side].setAccessibilityLabel(sides[side].name+" · "+name+" · "+value+" of the preview")
            }
        }
        let lines=sides.indices.compactMap{side->String? in
            guard let fractions=shares[side] else{return nil}
            let prefix=sides.count==1 && sides[side].name=="Preview" ? "":sides[side].name+" · "
            let outside=outsideShares[side].map{Self.share($0)+" outside the profile gamut."}
            if mode == .allFlags{return prefix+(outside ?? "")}
            let shown=settings.only.map{fractions[$0]} ?? fractions[settings.first...].reduce(0,+)
            return prefix+[outside,Self.share(shown)+" of the preview highlighted."].compactMap{$0}.joined(separator:" ")
        }
        summary.stringValue=lines.joined(separator:"\n")
    }
    @objc private func chooseScope(){
        guard let mode=ProofHighlightMode(rawValue:scope.indexOfSelectedItem) else{return}
        settings.mode=mode;settings.only=nil;update(recount:true);changed()
    }
    @objc private func chooseFirst(){
        let first=slider.integerValue
        guard first != settings.first || settings.only != nil else{return}
        settings.first=first;settings.only=nil;update(recount:false);changed()
    }
    @objc private func chooseStyle(){settings.graded=style.selectedSegment==0;update(recount:false);changed()}
    @objc private func chooseColor(){settings.color=well.color;update(recount:false);changed()}
    @objc private func isolate(_ sender:NSButton){
        settings.only=settings.only==sender.tag ? nil:sender.tag;update(recount:false);changed()
    }
    fileprivate func bandsChanged(){update(recount:true);changed()}
    private func editBands(){
        guard let window else{return}
        let sheet=NSAlert();sheet.messageText="Edit difference bands"
        sheet.informativeText="Each band starts at the value shown. Smaller differences than the first start stay clear."
        let apply=sheet.addButton(withTitle:"Apply");sheet.addButton(withTitle:"Cancel")
        let fields=settings.bands.starts.map{LiveTextField(string:Self.number($0))}
        let wells=settings.bands.colors.map{color in let well=NSColorWell();well.color=color;return well}
        var rows:[[NSView]]=[[inspectorHeading("Band"),inspectorHeading("Starts at · ΔE00"),inspectorHeading("Tint")]]
        for index in fields.indices {
            let name=ProofBands.names[index]
            fields[index].setAccessibilityLabel(name+" starts at, ΔE00")
            wells[index].setAccessibilityLabel(name+" band color")
            rows.append([NSTextField(labelWithString:name),fields[index],wells[index]])
        }
        let grid=NSGridView(views:rows);grid.columnSpacing=10;grid.rowSpacing=6
        grid.column(at:1).width=100;grid.column(at:2).width=44
        func edited()->ProofBands? {
            let decimal=FloatingPointFormatStyle<Double>.number.grouping(.never)
            let numbers=fields.compactMap{$0.stringValue.trimmingCharacters(in:.whitespaces).wholeMatch(of:decimal)?.output}
            return ProofBands(starts:numbers,colors:wells.map(\.color))
        }
        let gate=formGate(grid,confirm:apply,watching:fields){edited()==nil ? "Enter four increasing values of zero or more.":nil}
        let restore=WorkButton("Restore defaults"){
            for index in fields.indices {
                fields[index].stringValue=Self.number(ProofBands.defaults.starts[index])
                wells[index].color=ProofBands.defaults.colors[index]
            }
            gate.refresh()
        }
        let form=workStack([gate.view,restore],vertical:true)
        sheet.fitAccessory(form,relativeTo:window,preferredWidth:326)
        sheet.beginSheetModal(for:window){[settings] response in
            for field in fields {field.changed=nil}
            guard response == .alertFirstButtonReturn,let bands=edited() else{return}
            settings.setBands(bands)
        }
    }
}
