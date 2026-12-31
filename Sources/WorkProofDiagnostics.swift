import AppKit

struct TransitionSupport {
    let rgb:[Double],lab:Lab,fresh:Bool
    let controlVariation:Double?
    var independentControl=false,impression:String?
    static func mapping(_ table:WorkTable,explicit:ColumnMap?)throws->ColumnMap {
        guard !table.simulated else{throw WorkError(SimulatedInstrument.unmeasured+" Choose physical measurements for sample predictions.")}
        guard !table.explicitlyEmissive,let map=explicit ?? ColumnMap.standard(table),map.device.count==3 else{
            throw WorkError("Choose reflective printer readings with RGB and measured Lab or XYZ columns.")
        }
        let model=map.printerSpace(in:table)
        let declared=table.metadata["COLOR_REP"]?.uppercased().split(separator:"_").first
        guard declared==nil || declared=="RGB" || declared=="IRGB",
              model=="RGB" || (model==nil && explicit != nil) else{throw WorkError("These readings are not printer RGB. Choose a compatible RGB table.")}
        return map
    }
}
struct TransitionSample {
    let point:ProofPoint,source:[Float],artwork:Lab
    let recipes:[[Double]],predictions:[Lab]
}
struct TransitionAnalysis {
    let samples:[TransitionSample],hasTransparency:Bool
    init(source:OriginalProofImage,pair:ProofPair,profiles:[WorkICC],cancelled:()->Bool={false})throws {
        guard pair.crop.fits(source.width,source.height) else{throw WorkError("The crop is outside this image.")}
        for mark in pair.marks ?? [] {try mark.validate(in:pair.crop)}
        let points=ProofPair.orderedSamples(pins:pair.points,marks:pair.marks ?? [],limit:ProofPair.sampleLimit+1)
        guard points.count<=ProofPair.sampleLimit else{throw WorkError("Reduce the sample count to 100,000 or fewer pixels.")}
        if cancelled(){throw CancellationError()}
        guard profiles.count==2,points.allSatisfy(pair.crop.contains) else{throw WorkError("A saved sample falls outside the crop. Check the crop and sample coordinates.")}
        guard !points.isEmpty else{samples=[];hasTransparency=false;return}
        let native=try source.nativeSamples(points,tileEdge:512,cancelled:cancelled)
        hasTransparency=native.contains{$0.alpha<1}
        let values=native.flatMap(\.onWhite),n=source.channels
        let labs=try source.sourceLabs(values)
        let recipes=try [pair.a,pair.b].enumerated().map{index,side in
            if cancelled(){throw CancellationError()}
            let transform=try ProofDeviceTransform(source:source.taggedProfile,printer:profiles[index],intent:side.intent,bpc:pair.options(forSide:index).compensation)
            return try transform.recipes(values).map{Double($0)/65535}
        }
        let predictions=try zip(recipes,profiles).map{try $1.predict($0.map(Float.init),absolute:true)}
        let own=points.indices.map{i in recipes.map{Array($0[i*3..<i*3+3])}}
        // Preserve distinct pixels even when they produce the same printer RGB
        samples=points.indices.map{i in
            TransitionSample(point:points[i],source:Array(values[i*n..<i*n+n]),artwork:labs[i],recipes:own[i],predictions:predictions.map{$0[i]})
        }
    }
}
struct TransitionEvidence {
    let rows:[[String]],summary:String
    init(_ samples:[TransitionSample],side:Int,support:[TransitionSupport],lineSegments:[ProofTransitionSeries.Segment]?=nil,cancelled:()->Bool={false}) {
        let byEndpoint = lineSegments.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.toRow, $0) }) }
        func key(_ rgb:[Double])->[Int]{rgb.map{Int((min(1,max(0,$0))*65535).rounded())}}
        func numbers(_ values:[Double])->String {
            guard let lo=values.min(),let hi=values.max() else{return "—"}
            return hi-lo<0.0005 ? String(format:"%.3f",hi):String(format:"%.3f–%.3f",lo,hi)
        }
        let grouped=Dictionary(grouping:support,by:{key($0.rgb)})
        let keys=Set(samples.map{key($0.recipes[side])})
        let checked=keys.filter{grouped[$0]?.contains(where:{$0.fresh})==true}.count
        summary=keys.isEmpty ? "Enter X and Y to check the predicted color of a single pixel.":
            "Exact matches to independent readings · \(checked) of \(keys.count) distinct 16-bit printer RGB \(keys.count == 1 ? "value":"values") · Differences in ΔE00"
        var resolved=[[Int]:(lab:String,error:String,spread:String,nearest:String)](),display=[[String]]()
        let available=grouped.keys.sorted{$0.lexicographicallyPrecedes($1)}
        func nearest(_ recipe:[Int])->String {
            guard !available.isEmpty else{return "—"}
            var match=available[0],distance=Int.max
            if grouped[recipe] != nil {match=recipe}
            else {
                var low=0,high=available.count
                while low<high {
                    let mid=(low+high)/2
                    if available[mid][0]<recipe[0]{low=mid+1}else{high=mid}
                }
                // A larger red difference alone rules out every farther entry in this direction
                for step in [1,-1] {
                    var index=step==1 ? low:low-1
                    while available.indices.contains(index) {
                        let candidate=available[index],dr=candidate[0]-recipe[0]
                        if dr*dr>distance || (index.isMultiple(of:256) && cancelled()){break}
                        let dg=candidate[1]-recipe[1],db=candidate[2]-recipe[2],d=dr*dr+dg*dg+db*db
                        if d<distance || (d==distance && candidate.lexicographicallyPrecedes(match)) {distance=d;match=candidate}
                        index+=step
                    }
                }
            }
            let fresh=grouped[match]?.contains(where:\.fresh)==true
            return match.map(String.init).joined(separator:" ")+(fresh ? " · independent":" · measured")
        }
        func resolve(_ rgb:[Int],prediction:Lab)->(lab:String,error:String,spread:String,nearest:String) {
            if let result=resolved[rgb]{return result}
            let same=grouped[rgb] ?? [],fresh=same.filter(\.fresh)
            var seen=Set<String>()
            let printed=same.filter{row in
                guard row.fresh || row.independentControl,let id=row.impression,!id.isEmpty else{return false}
                return seen.insert(id).inserted
            }
            var spread=same.filter(\.independentControl).compactMap(\.controlVariation).max()
            for i in printed.indices{
                if cancelled(){break}
                for j in 0..<i{spread=max(spread ?? 0,workDE00(printed[i].lab,printed[j].lab))}
            }
            let result=(fresh.isEmpty ? "—":fresh.map{$0.lab.label}.joined(separator:" / "),numbers(fresh.map{workDE00($0.lab,prediction)}),
                        numbers(spread.map{[$0]} ?? []),nearest(rgb))
            resolved[rgb]=result;return result
        }
        for (i,s) in samples.enumerated(){
            if cancelled(){break}
            let rgb=key(s.recipes[side]),result=resolve(rgb,prediction:s.predictions[side])
            let artworkDelta:Double?,printDelta:Double?
            if let byEndpoint {
                let segment=byEndpoint[i]
                artworkDelta=segment?.original
                printDelta=side==0 ? segment?.a:segment?.b
            } else {
                // A nil segment list links consecutive rows, while an empty list leaves every row disconnected
                let previous=i>0 ? samples[i-1]:nil
                artworkDelta=previous.map{workDE00($0.artwork,s.artwork)}
                printDelta=previous.map{workDE00($0.predictions[side],s.predictions[side])}
            }
            display.append(["\(s.point.x), \(s.point.y)",rgb.map(String.init).joined(separator:" "),s.predictions[side].label,
                    result.lab,result.error,result.spread,numbers(artworkDelta.map{[$0]} ?? []),
                    numbers(printDelta.map{[$0]} ?? []),
                    s.source.map{String(format:"%.6f",$0)}.joined(separator:" "),result.nearest])
        }
        rows=display
    }
}

/// Supply the gamut and all point layers in absolute Lab with the D50 PCS white
final class ProofSlice:NSView {
    let gamut:GamutSamples,measured:[Lab],artwork:[Lab],proposed:[Lab]
    var lightness:Double{didSet{needsDisplay=true}}
    init(gamut:GamutSamples,measured:[Lab],artwork:[Lab],proposed:[Lab],lightness:Double){
        self.gamut=gamut;self.measured=measured;self.artwork=artwork;self.proposed=proposed;self.lightness=lightness
        super.init(frame:.zero)
        setAccessibilityElement(true);setAccessibilityRole(.image);setAccessibilityLabel("D50 absolute lightness slice, measured circles, artwork crosses and predicted squares")
    }
    required init?(coder:NSCoder){fatalError()}
    override func draw(_ rect:NSRect){
        WorkspacePalette.controlCanvas.setFill();bounds.fill()
        let s=min(bounds.height-28,bounds.width-50)/260
        func xy(_ a:Double,_ b:Double)->NSPoint{NSPoint(x:bounds.midX+a*s,y:bounds.midY+b*s)}
        let axis=NSBezierPath()
        axis.move(to:xy(-128,0));axis.line(to:xy(128,0));axis.move(to:xy(0,-128));axis.line(to:xy(0,128));NSColor.gridColor.setStroke();axis.stroke()
        let ring=gamut.slice(lightness),edge=NSBezierPath()
        if let first=ring.first{edge.move(to:xy(first.x,first.y));for point in ring.dropFirst(){edge.line(to:xy(point.x,point.y))};edge.close();NSColor.secondaryLabelColor.setStroke();edge.stroke()}
        for (index,items) in [measured,artwork,proposed].enumerated(){
            for lab in items where abs(lab.l-lightness)<=3 {
                let p=xy(lab.a,lab.b),rect=NSRect(x:p.x-3,y:p.y-3,width:6,height:6)
                if index==0{NSColor.systemBlue.setFill();NSBezierPath(ovalIn:rect).fill()}
                if index==1{let mark=NSBezierPath();mark.move(to:.init(x:p.x-4,y:p.y-4));mark.line(to:.init(x:p.x+4,y:p.y+4));mark.move(to:.init(x:p.x-4,y:p.y+4));mark.line(to:.init(x:p.x+4,y:p.y-4));NSColor.systemOrange.setStroke();mark.lineWidth=2;mark.stroke()}
                if index==2{NSColor.systemPurple.setStroke();NSBezierPath(rect:rect).stroke()}
            }
        }
    }
}

struct TransitionReport {
    struct Output {
        let evidence:WorkFile?,support:[TransitionSupport],issue:String?
        let display:TransitionEvidence,gamut:GamutSamples
    }
    let source:OriginalProofImage,image:URL,profiles:[WorkICC],pair:ProofPair,files:[WorkFile]
    let analysis:TransitionAnalysis,line:ProofTransitionSeries?,outputs:[Output]
    init(_ work:OpenWork,pair:ProofPair,files:[WorkFile],selection:ProofDrawing?,job:TaskJournal,progress:Progress)throws {
        self.pair=pair;self.files=files
        guard let image=work.urls[pair.image] else{throw WorkError("The proof has no artwork file. Reopen it with the original image.")}
        self.image=image
        let input=try work.proofInputs(pair)
        source=input.original;profiles=input.profiles
        job.phase("Predicting sampled pixels for A and B")
        analysis=try TransitionAnalysis(source:source,pair:pair,profiles:profiles,cancelled:{progress.isCancelled})
        line=ProofTransitionSeries(marks:pair.marks ?? [],selection:selection,samples:analysis.samples)
        progress.completedUnitCount=1
        var results=[Output]()
        for side in [0,1] {
            if progress.isCancelled{throw CancellationError()}
            let chosen=files[side],printer=profiles[side]
            let id=work.record.evidence ?? work.record.buildInputs[chosen.id.uuidString]
            let evidence=work.record.files.first{$0.id==id}
            var support=[TransitionSupport](),issue:String?
            job.phase("Checking readings for "+(side==0 ? "A":"B"))
            if let evidence {
                do{
                    let index=evidence.id==work.record.evidence ? work.record.evidenceTable:0
                    let tables=try WorkTable.read(work.url(evidence))
                    guard tables.indices.contains(index),evidence.digest.map({$0==tables[index].sourceDigest}) ?? true else{throw WorkError("The measurement table changed. Choose the readings again.")}
                    let table=tables[index]
                    let mapping=try TransitionSupport.mapping(table,explicit:work.record.mappings[evidence.id.uuidString+"/\(index)"])
                    let measured=try work.measured(evidence,table:table,index:index,mapping:mapping,for:chosen,job:job)
                    let values=try measured.mapping.samples(measured.table)
                    let classification=try work.patchEvidence(profile:chosen,icc:printer,evidence:evidence,table:table,index:index,mapping:mapping)
                    guard !classification.populations.contains(.mismatch) else{throw WorkError(classification.origin?.reference ?? "These readings belong to another print or measurement condition.")}
                    guard values.count==classification.populations.count else{throw WorkError("The measurement table changed. Choose the readings again.")}
                    let location=table.fields.firstIndex(of:"SAMPLE_LOC"),sample=table.fields.firstIndex(of:"SAMPLE_ID")
                    support=values.enumerated().map{i,value in
                        let loc=location.map{table.rows[i][$0]},position=loc?.isEmpty==false ? loc:sample.map{table.rows[i][$0]}
                        return TransitionSupport(rgb:value.rgb.map(classification.precision.delivered),lab:value.lab,
                            fresh:classification.populations[i].isIndependentLocalEvidence,controlVariation:classification.controlVariation[i],
                            independentControl:classification.independentControls.contains(i),impression:position)
                    }
                }catch{issue=evidence.name+" · "+failureDetail(error,at:work.urls[evidence.id])}
            }
            let display=TransitionEvidence(analysis.samples,side:side,support:support,lineSegments:line?.segments ?? [],cancelled:{progress.isCancelled})
            if progress.isCancelled{throw CancellationError()}
            let gamut=try GamutSamples(printer,absolute:true)
            results.append(Output(evidence:evidence,support:support,issue:issue,display:display,gamut:gamut))
            progress.completedUnitCount+=1
        }
        outputs=results
    }
}

private final class TransitionEdits {
    struct Change {
        let pins:[ProofPoint],marks:[ProofMark]?,pixel:ProofPoint,added:Bool
    }
    var pixel:ProofPoint?
    var changes=[Change]()
}

extension WorkInspector {
    func inspectTransition(side:Int?=nil,selection:ProofDrawing?){
        let chosen=side ?? work.record.proofPair?.presentation.selectedSide
        showTransition(side:chosen==1 ? 1:0,selection:selection)
    }
    private func showTransition(side:Int,selection:ProofDrawing?,edits:TransitionEdits=TransitionEdits()) {
        guard let pair=work.record.proofPair,let a=file(pair.a.file),let b=file(pair.b.file) else{return}
        let snapshot=work,progress=Progress(totalUnitCount:3)
        let job=TaskConsole.shared.begin("Inspecting sample predictions",cancellation:progress)
        withFileOperation(in:window,title:"Checking the artwork and printer profiles…",cancellation:progress,journal:job,work:{
            try TransitionReport(snapshot,pair:pair,files:[a,b],selection:selection,job:job,progress:progress)
        }){[weak self] result in
            switch result {
            case .failure(let error) where error is CancellationError || progress.isCancelled:
                job.finish("Inspection canceled",canceled:true)
            case .failure(let error):job.finishFileError(error);self?.error(error,operation:"Couldn’t inspect sample predictions")
            case .success(let report):
                guard !progress.isCancelled,let self,self.work.record.proofPair?.imageDigest==pair.imageDigest else{job.finish("Inspection replaced",canceled:true);return}
                job.finish("Sample predictions ready")
                self.transitionPanel(report,side:side,selection:selection,edits:edits)
            }
        }
    }
    private func transitionPanel(_ report:TransitionReport,side:Int,selection:ProofDrawing?,edits:TransitionEdits) {
        let pair=report.pair,source=report.source,profiles=report.profiles,chosen=report.files[side],icc=profiles[side]
        let result=report.outputs[side],supportIssue=result.issue,evidence=result.evidence,measurements=result.display
        let samples=report.analysis.samples,selected=samples.map{$0.recipes[side]},predicted=samples.map{$0.predictions[side]}
        let drawings=pair.marks ?? [],line=report.line
        let sheet=NSPanel(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        sheet.title="Inspect Sample Predictions"
        let done=WorkButton("Done"){[weak sheet] in if let sheet{sheet.sheetParent?.endSheet(sheet)}}
        let redraw:(Int)->Void = {[weak self,weak sheet] next in
            guard let self,let panel=sheet else{return}
            self.window.endSheet(panel)
            if next==side,let updated=self.work.record.proofPair {
                self.changed?()
                self.showTransition(side:next,selection:selection?.following(pins:pair.points,marks:drawings,in:updated),edits:edits)
            }else{self.transitionPanel(report,side:next,selection:selection,edits:edits)}
        }
        let change=WorkButton(side==0 ? "Inspect side B":"Inspect side A"){redraw(1-side)}
        let bpc=pair.options(forSide:side).compensation ? "on":"off"
        let transparency=report.analysis.hasTransparency ? " Source values and predictions use pixels composited over white.":""
        let sourceInfo=NSTextField(wrappingLabelWithString:"\(source.sourceName) · \(source.image.bitsPerComponent)-bit original · \(pair.cmm) · \([pair.a,pair.b][side].intent.rawValue) · BPC \(bpc).\(transparency) Printer RGB shows profile inputs before any separate calibration curve. Other print apps may produce different values.")
        let xy=[LiveTextField(string:""),LiveTextField(string:"")]
        for (i,field) in xy.enumerated(){field.placeholderString=i==0 ? "Pixel X":"Pixel Y";field.setAccessibilityLabel(i==0 ? "Source pixel X coordinate":"Source pixel Y coordinate");field.widthAnchor.constraint(equalToConstant:66).isActive=true}
        let sampledPoints=Set(samples.map(\.point))
        func enteredPixel()->ProofPoint? {
            guard let x=Int(xy[0].stringValue),let y=Int(xy[1].stringValue) else{return nil}
            let point=ProofPoint(x:x,y:y)
            return pair.crop.contains(point) ? point:nil
        }
        let pickReadings=WorkButton("Choose measurements…"){[weak self,weak sheet] in
            guard let self,let panel=sheet else{return};self.window.endSheet(panel)
            self.selectFile("Measurements",importTitle:"Import measurements",candidates:self.work.record.measurementChoices,ext:WorkRecord.measurementFormats){[weak self] item in
                guard let self else{return}
                self.useReadings(item){[weak self] in
                    guard let self else{return}
                    let resume={ [weak self] in self?.showTransition(side:side,selection:selection,edits:edits);return }
                    do{
                        if let reading=try self.chosenReadings(),ColumnMap.standard(reading.table)==nil,
                           self.work.record.mappings[item.id.uuidString+"/\(reading.index)"]==nil {
                            self.mapDialog(item,reading.table,index:reading.index,then:resume)
                        }else{resume()}
                    }catch{self.error(error,operation:"Couldn’t use the measurements in “"+item.name+"”")}
                }
            }
        }
        let columns=["Original pixel","Printer RGB · 0–65535","Predicted Lab","Independent Lab reading","Prediction error","Max repeat difference","Line ΔE00 · artwork","Line ΔE00 · print","Source "+[1:"gray",4:"CMYK"][source.channels,default:"RGB"],"Nearest measured RGB"]
        // Use source profile Lab for the swatch because the channels can be gray, RGB or CMYK
        var measured=SwatchColumn(.lab(.d50),[3]),original=SwatchColumn(.lab(.d50),[8])
        measured.reading={i in
            let parts=measurements.rows[i][3].split(whereSeparator:\.isWhitespace).prefix(3).compactMap{Double($0)}
            return parts.count==3 ? parts:nil
        }
        original.reading={i in let lab=samples[i].artwork;return [lab.l,lab.a,lab.b]}
        let grid=WorkGrid(columns,measurements.rows,title:"Source samples, points first",swatches:[SwatchColumn(.lab(.d50),[2]),measured,original])
        // Keep row indices stable so line selections highlight the original endpoints
        grid.table.sortDescriptors=[]
        for column in grid.table.tableColumns{column.sortDescriptorPrototype=nil}
        grid.table.reloadData()
        grid.hasVerticalScroller=true
        func current(_ owner:WorkInspector)->Bool {
            guard let live=owner.work.record.proofPair else{return false}
            return live.imageDigest==pair.imageDigest && live.crop==pair.crop && live.points==pair.points && live.marks==pair.marks
        }
        let addPoint=WorkButton("Add pixel"){[weak self,weak grid] in
            guard let self,current(self),let point=enteredPixel() else{return}
            if let row=samples.firstIndex(where:{$0.point==point}) {
                grid?.table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
                grid?.table.scrollRowToVisible(row)
                return
            }
            guard sampledPoints.count<ProofPair.sampleLimit else{return}
            edits.changes.append(.init(pins:pair.points,marks:pair.marks,pixel:point,added:true))
            edits.pixel=point
            self.work.record.proofPair?.points.append(point)
            redraw(side)
        }
        let removalScope="Removes this pixel from every drawing."
        let remove=WorkButton("Remove pixel"){[weak self] in
            guard let self,current(self),let pixel=edits.pixel,sampledPoints.contains(pixel) else{return}
            edits.changes.append(.init(pins:pair.points,marks:pair.marks,pixel:pixel,added:false))
            edits.pixel=nil
            self.work.record.proofPair?.remove(pixel)
            redraw(side)
        }
        remove.isEnabled=false;remove.toolTip=removalScope;remove.setAccessibilityHelp(removalScope)
        let undo=WorkButton("Undo"){[weak self] in
            guard let self,current(self),let change=edits.changes.popLast() else{return}
            self.work.record.proofPair?.points=change.pins
            self.work.record.proofPair?.marks=change.marks
            edits.pixel=change.added ? nil:change.pixel
            redraw(side)
        }
        if let last=edits.changes.last {
            undo.toolTip=(last.added ? "Undo adding":"Undo removing")+" pixel (\(last.pixel.x), \(last.pixel.y))"
            undo.setAccessibilityLabel(undo.toolTip)
        }
        undo.isEnabled = !edits.changes.isEmpty
        let slice=ProofSlice(gamut:result.gamut,measured:result.support.map(\.lab),artwork:samples.map(\.artwork),proposed:predicted,lightness:(samples.first?.artwork.l ?? 50).rounded())
        let l=label("L* \(Int(slice.lightness)) ±3")
        let slider=WorkSlider(value:slice.lightness,min:0,max:100){[weak slice] value in slice?.lightness=value.rounded();l.stringValue="L* \(Int(value.rounded())) ±3"}
        slider.setAccessibilityLabel("Absolute D50 lightness slice");slider.widthAnchor.constraint(equalToConstant:160).isActive=true
        let evidenceSummary=NSTextField(wrappingLabelWithString:measurements.summary)
        evidenceSummary.font = .preferredFont(forTextStyle:.headline)
        sourceInfo.font = .preferredFont(forTextStyle:.callout);sourceInfo.textColor = .secondaryLabelColor
        let sideName=side==0 ? "A":"B"
        let export=WorkButton("Design diagnostic strip for "+sideName+"…"){[weak self,weak sheet] in
            guard let self,let panel=sheet else{return};self.window.endSheet(panel);self.onDiagnosticTarget?(chosen,selected)
        }
        export.isEnabled=selected.count>=2 && onDiagnosticTarget != nil
        let actions=workStack([export]);actions.addArrangedSubview(NSView());actions.addArrangedSubview(done)
        let title=ProfileBrowser.subjectHeading("Side "+sideName+" · "+icc.name)
        title.font = .systemFont(ofSize:17,weight:.semibold)
        change.setContentCompressionResistancePriority(.required,for:.horizontal)
        let heading=workStack([title,NSView()])
        let lines=drawings.indices.filter{drawings[$0].kind == .line}
        if lines.count>1 || (line==nil && !lines.isEmpty) {
            let picker=NSPopUpButton()
            picker.setAccessibilityLabel("Inspect line")
            if line==nil {picker.addItem(withTitle:"Choose line")}
            for i in lines {
                picker.menu?.addItem(RowCommand("Line " + String(i+1)){[weak self,weak sheet] in
                    guard let self,let sheet else{return}
                    self.window.endSheet(sheet)
                    self.showTransition(side:side,selection:.mark(i),edits:edits)
                })
            }
            if let current=line?.lineIndex {picker.selectItem(withTitle:"Line " + String(current+1))}
            heading.addArrangedSubview(picker)
        }
        heading.addArrangedSubview(change)
        title.setContentHuggingPriority(.defaultLow,for:.horizontal)
        change.setContentHuggingPriority(.required,for:.horizontal)
        let pixelControls=workStack([inspectorHeading("Source pixel"),xy[0],xy[1],addPoint,remove,undo])
        let order=formGate(pixelControls,confirm:addPoint,watching:xy,hint:"Removing a pixel removes it from every drawing."){
            addPoint.title="Add pixel"
            guard let point=enteredPixel() else{
                if sampledPoints.count>=ProofPair.sampleLimit {return ProofPair.sampleLimitMessage}
                if xy.allSatisfy({$0.stringValue.isEmpty}){return ""}
                return "Enter X from \(pair.crop.x) to \(pair.crop.x+pair.crop.width-1) and Y from \(pair.crop.y) to \(pair.crop.y+pair.crop.height-1)."
            }
            if sampledPoints.contains(point) {addPoint.title="Select pixel";return nil}
            if sampledPoints.count>=ProofPair.sampleLimit {return ProofPair.sampleLimitMessage}
            return nil
        }.view
        let info=label(supportIssue ?? ((evidence?.name ?? "No measurements selected")+" · Absolute · "+work.basis(of:chosen).label+" · ΔE00"),12)
        info.toolTip=info.stringValue
        info.lineBreakMode = .byTruncatingMiddle;info.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let evidenceBar=workStack([info,NSView()])
        if work.record.project != nil,onChooseProjectEvidence != nil{
            evidenceBar.addArrangedSubview(WorkButton("Open saved check…"){[weak self,weak sheet] in
                guard let self,let sheet else{return}
                self.window.endSheet(sheet)
                self.onChooseProjectEvidence?(chosen){[weak self] in self?.showTransition(side:side,selection:selection,edits:edits)}
            })
        }
        evidenceBar.addArrangedSubview(pickReadings)
        let marks=workStack([l,slider,label("● Measured   × Artwork   □ Predicted print",12)])
        var sections=[NSView]()
        if let line {
            sections.append(line.view(ledger:grid,artwork:report.image,pair:pair,profiles:profiles,screen:window.screen?.colorSpace ?? .sRGB))
        }else if lines.isEmpty{
            sections.append(NSTextField(wrappingLabelWithString:"To compare colors along a line, return to Proof and draw with the Line tool."))
        }
        if let point=edits.pixel,let row=samples.firstIndex(where:{$0.point==point}) {
            grid.table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
            grid.table.scrollRowToVisible(row)
        }
        grid.selectionChanged={[weak grid,weak remove] in
            guard let table=grid?.table,let remove else{return}
            let row=table.selectedSourceRow
            edits.pixel=table.numberOfSelectedRows==1 && samples.indices.contains(row) ? samples[row].point:nil
            remove.isEnabled=edits.pixel != nil
            remove.title=edits.pixel.map{"Remove pixel (\($0.x), \($0.y))"} ?? "Remove pixel"
            remove.setAccessibilityLabel(remove.title)
        }
        grid.selectionChanged?()
        sections.append(contentsOf:[evidenceSummary,grid,sourceInfo,marks,slice])
        let panel=workStack(sections,vertical:true)
        // The stack can compress its vertical insets when the sheet finishes opening.
        let headerTop:CGFloat=16,headerBottom:CGFloat=6
        heading.edgeInsets = .init(top:0,left:18,bottom:0,right:18)
        let rule=NSBox();rule.boxType = .separator
        let footer=workStack([rule,order,evidenceBar,actions],vertical:true)
        for row in [rule as NSView,order,evidenceBar,actions] {row.widthAnchor.constraint(equalTo:footer.widthAnchor).isActive=true}
        if !pair.observation.isEmpty {panel.addArrangedSubview(NSTextField(wrappingLabelWithString:"Print observation · "+pair.observation))}
        panel.edgeInsets = .init(top:6,left:18,bottom:4,right:18)
        for child in panel.arrangedSubviews{child.widthAnchor.constraint(equalTo:panel.widthAnchor,constant:-36).isActive=true}
        let viewport=grid.preferredViewport(maxRows:12)
        grid.heightAnchor.constraint(equalToConstant:viewport.height).isActive=true
        slice.heightAnchor.constraint(greaterThanOrEqualToConstant:180).isActive=true
        let plotHeight=slice.heightAnchor.constraint(equalToConstant:230);plotHeight.priority = .init(100);plotHeight.isActive=true
        let comparisonWidth:CGFloat=line?.segments.isEmpty == false ? 610:0
        let minWidth=36+max(footer.fittingSize.width,marks.fittingSize.width,change.fittingSize.width,comparisonWidth)
        let width=max(680,minWidth,viewport.width+36)
        let measureWidth=[heading,panel].map{$0.widthAnchor.constraint(equalToConstant:min(width,window.contentLayoutRect.width))}
        NSLayoutConstraint.activate(measureWidth)
        let height=headerTop+heading.fittingSize.height+headerBottom+panel.fittingSize.height+footer.fittingSize.height+22
        NSLayoutConstraint.deactivate(measureWidth)

        let host=NSView(),scroll=NSScrollView(),document=WorkFlippedView()
        scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false
        scroll.documentView=document;document.addSubview(panel)
        host.addSubview(heading);host.addSubview(scroll);host.addSubview(footer);sheet.contentView=host
        for child in [heading,scroll,document,panel,footer] as [NSView]{child.translatesAutoresizingMaskIntoConstraints=false}
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo:host.leadingAnchor),heading.trailingAnchor.constraint(equalTo:host.trailingAnchor),
            heading.topAnchor.constraint(equalTo:host.safeAreaLayoutGuide.topAnchor,constant:headerTop),
            scroll.leadingAnchor.constraint(equalTo:host.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:host.trailingAnchor),
            scroll.topAnchor.constraint(equalTo:heading.bottomAnchor,constant:headerBottom),scroll.bottomAnchor.constraint(equalTo:footer.topAnchor,constant:-8),
            footer.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:18),footer.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-18),
            footer.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-14),
            document.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),document.topAnchor.constraint(equalTo:scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),document.heightAnchor.constraint(greaterThanOrEqualTo:scroll.contentView.heightAnchor),
            panel.leadingAnchor.constraint(equalTo:document.leadingAnchor),panel.trailingAnchor.constraint(equalTo:document.trailingAnchor),
            panel.topAnchor.constraint(equalTo:document.topAnchor),panel.bottomAnchor.constraint(equalTo:document.bottomAnchor)])
        sheet.contentMinSize=NSSize(width:minWidth,height:240)
        sheet.fitOpeningContent(NSSize(width:width,height:height),relativeTo:window)
        window.beginSheet(sheet);sheet.defaultButtonCell=done.cell as? NSButtonCell
    }
}
