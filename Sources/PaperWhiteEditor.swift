import AppKit
import UniformTypeIdentifiers

final class PaperWhiteEditor:NSObject {
    static func present(on window:NSWindow,profile:CatalogProfile,current:PaperWhiteEdit?,spot:SpotReadPage,
                        preview:((PaperWhiteEdit?)->Void)?,save:@escaping(PaperWhiteEdit,@escaping()->Void)->Void) {
        do {
            let icc=try profile.verifiedICC()
            guard icc.purpose=="Printer output" else{throw WorkError("Choose a printer output profile to edit its paper white.")}
            var mode=profile.measurementMode
            if let corrected=profile.paperWhiteEdit {mode=corrected.condition}
            else if mode==nil,let training=icc.training,let table=(try? WorkTable.read(training,indexOnly:true))?.first {
                mode=ChartAcquisition.declaredMode(table)
            }
            let original=icc.mediaWhite.flatMap{tag in ProfileBrowser.ends(icc)?.white ?? tag}
            let editor=PaperWhiteEditor(name:profile.name,original:original,mode:mode,current:current,spot:spot,preview:preview,save:save)
            editor.show(on:window)
        }catch{failureAlert(error,operation:"Couldn’t edit paper white",at:profile.url).beginSheetModal(for:window)}
    }

    private enum Decision {case cancel,preview(PaperWhiteEdit?),save(PaperWhiteEdit)}
    private var decision=Decision.cancel,finishing=false
    private let preview:((PaperWhiteEdit?)->Void)?,save:(PaperWhiteEdit,@escaping()->Void)->Void
    let sheet=NSWindow(contentRect:.zero,styleMask:[.titled],backing:.buffered,defer:true)
    let reader:SpotReadPage
    private let original:Lab?,mode:String?,current:PaperWhiteEdit?
    private let spot:SpotReadPage
    private var blocked:String? {
        if spot.simulated != nil {return "Turn off instrument simulation to measure paper. You can still open real Spot Read samples or enter Lab values."}
        if spot.isConnected || spot.canStartInstrument?()==false {return "Disconnect the instrument in Spot Read or finish scanning before measuring paper. You can use a sample from Spot Read now."}
        return nil
    }
    private var samples=[SpotSample]()
    private let swatch=SpotSwatchView(),comparison=label("",13),note=NSTextField(wrappingLabelWithString:"")
    private let conditionIcon=NSImageView(),conditionTitle=label("",13,.semibold)
    private let sourceIssue=NSTextField(wrappingLabelWithString:"")
    private lazy var warning=workStack([conditionIcon,conditionTitle])
    private lazy var problem=workStack([NSImageView(image:NSImage(systemSymbolName:"exclamationmark.circle",accessibilityDescription:"Cannot use this reading")!),sourceIssue])
    let methods=NSSegmentedControl(labels:["Measure","Spot Read","Enter Lab"],trackingMode:.selectOne,target:nil,action:nil)
    let fields=["L*","a*","b*"].map{axis in let field=LiveTextField();field.setAccessibilityLabel(axis);return field}
    let condition=NSPopUpButton(),sample=NSPopUpButton()
    private let session=label("",13,.medium)
    private let measure=NSStackView(),reuse=NSStackView(),manual=NSStackView()
    private(set) var edit:PaperWhiteEdit?
    private lazy var use=WorkButton("Use in Proof"){[weak self] in if let self,let edit {finish(.preview(edit))}}
    private lazy var saveCopy=WorkButton("Save Profile…"){[weak self] in if let self,let edit {finish(.save(edit))}}

    init(name:String,original:Lab?,mode:String?,current:PaperWhiteEdit?,spot:SpotReadPage,
         preview:((PaperWhiteEdit?)->Void)?,save:@escaping(PaperWhiteEdit,@escaping()->Void)->Void) {
        self.original=original;self.current=current;self.mode=mode;self.preview=preview;self.save=save
        self.spot=spot
        let live=spot.state.samples
        // A paper measurement must never replace or autosave over the active Spot Read session.
        reader=SpotReadPage(wanted:spot.wanted,paperWhite:true)
        super.init()
        reader.instrument=spot.instrument;reader.selectedPort=spot.selectedPort;reader.discover=spot.discover
        reader.canStartInstrument={[weak self] in
            guard let self else{return false}
            if blocked != nil {update();return false}
            return true
        }
        reader.instrumentSettingsChanged()
        if let mode,reader.conditionMenu.item(withTitle:mode)?.isEnabled==true {
            reader.conditionMenu.selectItem(withTitle:mode)
            _=reader.conditionMenu.sendAction(reader.conditionMenu.action,to:reader)
        }
        let width:CGFloat=600
        let title=label("Edit Paper White",17,.semibold),profile=label(name,12)
        profile.textColor = .secondaryLabelColor;profile.lineBreakMode = .byTruncatingMiddle
        profile.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);profile.toolTip=name
        let identity=workStack([title,profile],vertical:true);identity.spacing=3
        let heading=workStack([identity,NSView(),methods]);heading.spacing=16
        methods.setContentCompressionResistancePriority(.required,for:.horizontal)
        methods.setAccessibilityLabel("Paper white source");methods.target=self;methods.action=#selector(selectMethod)
        methods.selectedSegment=current != nil ? 2:blocked != nil && !live.isEmpty ? 1:0
        for pane in [measure,reuse,manual] {
            pane.orientation = .vertical;pane.alignment = .leading;pane.spacing=10
            pane.widthAnchor.constraint(equalToConstant:width).isActive=true
        }
        let readHelp=label("Measure unprinted paper. Only checked readings count toward the latest sample.",12)
        readHelp.textColor = .secondaryLabelColor
        measure.addArrangedSubview(readHelp)
        measure.addArrangedSubview(reader.view)
        reader.view.widthAnchor.constraint(equalTo:measure.widthAnchor).isActive=true
        reader.view.heightAnchor.constraint(greaterThanOrEqualToConstant:300).isActive=true
        let open=WorkButton("Open Session…"){[weak self] in self?.openSession()}
        let latest=WorkButton("Current Session"){[weak self] in if let self {load(self.spot.state.samples,name:"Current Spot Read session")}}
        latest.isEnabled = !live.isEmpty || spot.isConnected
        session.lineBreakMode = .byTruncatingMiddle;session.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let choices=workStack([session,NSView(),latest,open])
        sample.setAccessibilityLabel("Paper white sample");sample.target=self;sample.action=#selector(update)
        sample.lineBreakMode = .byTruncatingMiddle;sample.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        reuse.addArrangedSubview(choices);reuse.addArrangedSubview(sample)
        for row in [choices,sample] as [NSView] {row.widthAnchor.constraint(equalTo:reuse.widthAnchor).isActive=true}
        let row=workStack([])
        for (index,field) in fields.enumerated(){
            field.widthAnchor.constraint(equalToConstant:86).isActive=true
            field.changed={[weak self] _ in self?.update()}
            row.addArrangedSubview(label(["L*","a*","b*"][index],13));row.addArrangedSubview(field)
        }
        if let color=current?.lab ?? original {
            for (field,value) in zip(fields,[color.l,color.a,color.b]) {field.stringValue=current==nil ? String(format:"%.4f",value):String(value)}
        }
        condition.addItems(withTitles:["Unknown"]+ChartAcquisition.modes.map(\.0))
        condition.setAccessibilityLabel("Measurement condition");condition.target=self;condition.action=#selector(update)
        if let known=current?.condition {
            if condition.item(withTitle:known)==nil {condition.addItem(withTitle:known)}
            condition.selectItem(withTitle:known)
        }
        row.addArrangedSubview(label("Condition",13));row.addArrangedSubview(condition)
        let entryHelp=label("Use D50 Lab values for the 2° observer. Choose a measurement condition only if known.",12)
        entryHelp.textColor = .secondaryLabelColor
        manual.addArrangedSubview(entryHelp)
        manual.addArrangedSubview(row)
        comparison.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
        comparison.maximumNumberOfLines=3;comparison.lineBreakMode = .byTruncatingTail
        comparison.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        swatch.widthAnchor.constraint(equalToConstant:68).isActive=true;swatch.heightAnchor.constraint(equalToConstant:62).isActive=true
        let colors=workStack([swatch,comparison]);colors.spacing=14
        note.font = .systemFont(ofSize:12);note.preferredMaxLayoutWidth=width
        note.textColor = .secondaryLabelColor
        sourceIssue.font = .preferredFont(forTextStyle:.body);sourceIssue.preferredMaxLayoutWidth=width-32
        sourceIssue.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        problem.alignment = .firstBaseline
        let cancel=WorkButton("Cancel"){[weak self] in self?.finish(.cancel)}
        let reset=WorkButton("Reset to Profile"){[weak self] in self?.finish(.preview(nil))}
        cancel.keyEquivalent="\u{1b}";reset.isHidden=preview==nil || current==nil;use.isHidden=preview==nil
        let buttons=workStack([reset,NSView(),cancel,saveCopy,use]);buttons.detachesHiddenViews=true
        let line=NSBox();line.boxType = .separator
        let form=workStack([heading,measure,reuse,manual,problem,line,warning,colors,note,buttons],vertical:true)
        form.detachesHiddenViews=true;form.spacing=12;form.edgeInsets = .init(top:18,left:20,bottom:16,right:20)
        form.setCustomSpacing(18,after:heading)
        for part in [heading,problem,line,colors,note,buttons] as [NSView] {part.widthAnchor.constraint(equalToConstant:width).isActive=true}
        sheet.isReleasedWhenClosed=false
        showSource()
        sheet.contentView=form
        load(live,name:"Current Spot Read session")
        reader.onProgress={[weak self] in self?.update()}
    }

    func show(on window:NSWindow) {
        decision = .cancel;finishing=false
        window.beginSheet(sheet){[self] _ in
            switch decision {
            case .cancel:reader.close()
            case .preview(let edit):reader.close();preview?(edit)
            case .save(let edit):
                // The instrument has drained. Keep the disconnected readings and form alive until the destination resolves.
                reader.console.close()
                save(edit){[self] in show(on:window)}
            }
        }
        selectMethod()
    }

    private func showSource(){
        measure.isHidden=methods.selectedSegment != 0 || blocked != nil
        reuse.isHidden=methods.selectedSegment != 1
        manual.isHidden=methods.selectedSegment != 2
    }
    @objc private func selectMethod(){
        showSource()
        if methods.selectedSegment != 0 {reader.cancelPendingLookup()}
        update()
        switch methods.selectedSegment {
        case 0 where blocked==nil:sheet.makeFirstResponder(reader.view)
        case 2:sheet.makeFirstResponder(fields[0])
        default:sheet.makeFirstResponder(methods)
        }
    }

    private func openSession(){
        let panel=NSOpenPanel();panel.allowedContentTypes=[UTType(filenameExtension:"lightpressspot")!]
        panel.message="Choose a Spot Read session with a paper white measurement."
        panel.beginSheetModal(for:sheet){[weak self] reply in
            guard let self,reply == .OK,let url=panel.url else{return}
            do {
                let archive=try SpotReadPage.Archive.read(url)
                load(archive.state.samples,name:url.lastPathComponent)
            }catch{failureAlert(error,operation:"Couldn’t open Spot Read session",at:url).beginSheetModal(for:sheet)}
        }
    }
    func load(_ items:[SpotSample],name:String){
        session.stringValue=name;session.toolTip=name;samples=items
        sample.removeAllItems()
        for (index,item) in items.enumerated(){
            let count=item.used.count
            let title="\(index+1). \(item.name) · \(count) of \(item.readings.count) included · \(item.readings.first?.condition ?? "unknown")"
            sample.addItem(withTitle:title)
        }
        sample.isEnabled = !items.isEmpty
        if items.isEmpty{sample.addItem(withTitle:"No color samples")}
        update()
    }

    static func measured(_ sample:SpotSample)throws->PaperWhiteEdit {
        let used=sample.used
        guard let reading=used.first else{throw WorkError("Include at least one reading in this sample.")}
        guard used.allSatisfy({!$0.simulated && $0.simulatedReference != true}) else{throw WorkError("Choose a sample measured with a real instrument. This sample includes simulated data.")}
        guard used.allSatisfy({$0.basis==SpotOptions().basis && $0.relativeWhite==nil && $0.paperWhite==nil && $0.emissionFilterFailed != true && $0.condition==reading.condition}),
              let lab=sample.lab else{throw WorkError("Choose uncompensated reflective D50 readings with the 2° observer and a single measurement condition.")}
        let count=used.count==1 ? "1 reading":"average of \(used.count) readings"
        return PaperWhiteEdit(lab:lab,condition:reading.condition,source:"Spot Read · \(sample.name) · "+count)
    }
    private func candidate()throws->PaperWhiteEdit {
        switch methods.selectedSegment {
        case 0:
            if let blocked {throw WorkError(blocked)}
            guard let sample=reader.state.current else{throw WorkError("Connect and measure unprinted paper, or select another source.")}
            return try Self.measured(sample)
        case 1:
            guard samples.indices.contains(sample.indexOfSelectedItem) else{throw WorkError("Open a saved Spot Read session with a blank-paper sample.")}
            return try Self.measured(samples[sample.indexOfSelectedItem])
        default:
            let typed=fields.map(\.stringValue)
            let color=try WantedColor(name:"Paper white",l:typed[0],a:typed[1],b:typed[2])
            let known=condition.indexOfSelectedItem>0 ? condition.titleOfSelectedItem:nil
            if let current,current.lab==color.lab,current.condition==known{return current}
            return PaperWhiteEdit(lab:color.lab,condition:known,source:"Entered Lab")
        }
    }

    @objc func update(){
        guard !finishing else{return}
        if methods.selectedSegment==0 {measure.isHidden=blocked != nil}
        methods.isEnabled = !reader.isConnected
        methods.toolTip=reader.isConnected ? "Disconnect before changing the paper white source.":nil
        warning.isHidden=true;problem.isHidden=true;note.isHidden=false
        do {
            let chosen=try candidate()
            _=try WorkICC.paperWhiteTag(chosen.lab)
            edit=chosen
            let known=ChartAcquisition.modes.map(\.0)
            if let mode,let measured=chosen.condition,known.contains(mode),known.contains(measured) {
                if mode==measured {note.stringValue="The profile and paper use \(mode)."}
                else {
                    conditionIcon.image=NSImage(systemSymbolName:"exclamationmark.triangle",accessibilityDescription:"Different measurement conditions")
                    conditionIcon.contentTintColor = .systemOrange
                    conditionTitle.stringValue="Profile \(mode) · Paper \(measured)"
                    warning.isHidden=false
                    note.stringValue="The profile uses \(mode) and this paper was measured under \(measured). Different conditions can change paper color."
                }
            }else{
                conditionIcon.image=NSImage(systemSymbolName:"info.circle",accessibilityDescription:"Information")
                conditionIcon.contentTintColor = .secondaryLabelColor
                conditionTitle.stringValue="Unknown measurement condition"
                warning.isHidden=false
                note.stringValue="The measurement condition is unknown for the profile or this paper. Differences may come from lighting."
            }
        }catch{
            edit=nil;sourceIssue.stringValue=failureDetail(error)
            note.isHidden=true;problem.isHidden=false
        }
        func figures(_ lab:Lab?,_ mode:String?)->String {
            guard let lab else{return "Unavailable"}
            return String(format:"L* %.2f   a* %.2f   b* %.2f",lab.l,lab.a,lab.b)+"   ·   "+(mode ?? "Condition unknown")
        }
        swatch.show(earlier:original,now:edit?.lab,tone:.controlAccentColor,referenceLabel:"Profile paper")
        var lines=["Profile    "+figures(original,mode)]
        if let edit {
            lines.append("New        "+figures(edit.lab,edit.condition))
            lines.append((original.map{String(format:"%.2f ΔE00   ·   ",workDE00($0,edit.lab))} ?? "")+edit.source)
        }
        comparison.stringValue=lines.joined(separator:"\n");comparison.toolTip=comparison.stringValue
        let ready=edit != nil && (!reader.isConnected || reader.state.waiting == .ready)
        use.isEnabled=ready;saveCopy.isEnabled=ready
        use.bezelColor=ready ? .controlAccentColor:nil
        saveCopy.bezelColor=ready && preview==nil ? .controlAccentColor:nil
        if let form=sheet.contentView,form.fittingSize != form.frame.size {sheet.setContentSize(form.fittingSize)}
    }

    private func finish(_ action:Decision) {
        guard !finishing else{return}
        finishing=true;decision=action
        reader.cancelPendingLookup()
        let dismiss={[weak self] in
            guard let self else{return}
            sheet.sheetParent?.endSheet(sheet)
        }
        if reader.isConnected {reader.sessionClosed=dismiss;reader.endSession(drainingFor:sheet)}
        else{dismiss()}
    }
}
