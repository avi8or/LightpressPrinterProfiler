import AppKit

/// The first matching region owns the patch so counts remain disjoint
enum RefineRegion:String,CaseIterable {
    case shadows="Shadows",highlights="Highlights",neutrals="Neutrals",nearNeutrals="Near-neutrals"
    case reds="Reds",yellows="Yellows",greens="Greens",cyans="Cyans",blues="Blues",magentas="Magentas"

    /// Use media-relative predictions for the recipe and device black so printed and proposed patches share a classification
    init(lab:Lab,black:Double) {
        let chroma=hypot(lab.a,lab.b),range=100-black
        if lab.l<black+0.2*range {self = .shadows}
        else if lab.l>100-0.1*range,chroma<15 {self = .highlights}
        else if chroma<5 {self = .neutrals}
        else if chroma<15 {self = .nearNeutrals}
        else {
            let angle=atan2(lab.b,lab.a)*180/Double.pi
            // Approximate CIELCh sectors place process cyan near 200° and deep blues near 300°
            switch angle<0 ? angle+360:angle {
            case 60..<115:self = .yellows
            case 115..<170:self = .greens
            case 170..<235:self = .cyans
            case 235..<310:self = .blues
            case 310..<350:self = .magentas
            default:self = .reds
            }
        }
    }
}

struct RefineEvidence {
    struct Row {
        let region:RefineRegion,fitted:Int,count:Int
        let median:Double?,p95:Double?
    }
    static let medianFloor=5,percentileFloor=20
    let rows:[Row]
    /// False means the rows report fit residuals, which cannot establish independent accuracy
    let unseen:Bool
    /// Median fit ΔE00 even when the rows show unseen readings
    let fitted:Double
    /// Median of the largest within-recipe ΔE00 values, one per repeated recipe
    let spread:Double?,repeated:Int
    /// Number of unseen readings held out on the same sheet as the fit
    let heldBack:Int
    var basis:ProfileBasis = .standard
    var measurementNotices=[String]()

    init(fitted:[(RefineRegion,Double)],unseen readings:[(RefineRegion,Double)],repeats:[Double],heldBack:Int=0) {
        func median(_ values:[Double])->Double? {
            let sorted=values.sorted()
            return sorted.isEmpty ? nil:(sorted[(sorted.count-1)/2]+sorted[sorted.count/2])/2
        }
        unseen = !readings.isEmpty
        let errors=Dictionary(grouping:unseen ? readings:fitted,by:{$0.0}).mapValues{$0.map(\.1).sorted()}
        let known=Dictionary(grouping:fitted,by:{$0.0}).mapValues(\.count)
        rows=RefineRegion.allCases.map{region in
            let values=errors[region] ?? []
            return Row(region:region,fitted:known[region] ?? 0,count:values.count,median:values.count<Self.medianFloor ? nil:median(values),
                       p95:values.count<Self.percentileFloor ? nil:values[Int(ceil(0.95*Double(values.count)))-1])
        }
        self.fitted=median(fitted.map(\.1)) ?? 0
        spread=median(repeats);repeated=repeats.count;self.heldBack=heldBack
    }

    static func observation(_ lab:Lab,row:Int)throws->[Int] {
        try [lab.l,lab.a,lab.b].map{value in
            guard let key=Int(exactly:(value*10_000).rounded()) else{
                throw WorkError("Check the measured color in data row \(row+1). Its Lab values are outside the range for refinement.")
            }
            return key
        }
    }
}

extension SupplementalTarget {
    static let regionalAdditionsLimit=2000
    /// The predictor must return one media-relative Lab value per device recipe in input order
    static func regional(counts:[RefineRegion:Int],controls:Int,checks:Int,fit:[[Double]],avoiding:[[Double]],fitControls:[[Double]],
                         encoding:TargetEncoding,seed:Int,profileSHA256:String?,fitSHA256:String?,accepts:([Double])->Bool={_ in true},
                         predict:([[Double]])throws->[Lab])throws->Self {
        let wanted=counts.filter{$0.value>0}
        guard !wanted.isEmpty,wanted.values.reduce(0,+)<=Self.regionalAdditionsLimit,(0...1000).contains(checks) else{throw WorkError("Add 1–2,000 patches in at least one region.")}
        guard (1...100).contains(controls) else{throw WorkError("A refinement chart needs 1 to 100 repeat patches to compare the new print with the original.")}
        var unique=Set<Int>()
        let familiar=fitControls.compactMap(encoding.reproducible).filter{unique.insert(encoding.key($0)).inserted}
        guard controls<=familiar.count else{throw WorkError("This TIFF bit depth allows \(familiar.count) \(familiar.count==1 ? "repeat patch":"repeat patches").")}
        // Keep white and black out of new recipes even when absent from the fit
        var occupied=Set((fit+avoiding+[[0,0,0],[1,1,1]]).compactMap(encoding.reproducible).map(encoding.key))
        let black=try predict([[0,0,0]])[0].l
        // Spacing still uses fitted colors that a lower TIFF depth cannot reproduce exactly
        let known=try predict(fit)
        var pools=[RefineRegion:[(rgb:[Double],lab:Lab)]](),cursor=0
        func next(_ count:Int)->[[Double]] {
            var batch=[[Double]]()
            while batch.count<count && cursor<1<<24 {
                let v=encoding.delivered(validationCandidate((seed+cursor)&0xFFFFFF).map{Double($0)/255})
                cursor+=1
                if accepts(v),occupied.insert(encoding.key(v)).inserted {batch.append(v)}
            }
            return batch
        }
        // Relax oversampling after 2^18 candidates so sparse regions can finish with fewer choices
        while cursor<1<<20 {
            let multiplier=cursor<1<<18 ? 8:1
            guard wanted.contains(where:{(pools[$0.key]?.count ?? 0)<$0.value*multiplier}) else{break}
            let batch=next(4096)
            for (rgb,lab) in zip(batch,try predict(batch)) {
                let region=RefineRegion(lab:lab,black:black)
                if let goal=wanted[region],(pools[region]?.count ?? 0)<goal*8 {pools[region,default:[]].append((rgb,lab))}
                else {occupied.remove(encoding.key(rgb))}
            }
        }
        var patches=[Impression]()
        for region in RefineRegion.allCases {
            guard let count=wanted[region] else{continue}
            let pool=pools[region] ?? []
            guard pool.count>=count else{throw WorkError("The search found \(pool.count) of \(count) new colors in \(region.rawValue). Ask for fewer patches in that region.")}
            func squared(_ p:Lab,_ q:Lab)->Double {
                let l=p.l-q.l,a=p.a-q.a,b=p.b-q.b
                return l*l+a*a+b*b
            }
            var nearest=pool.map{candidate in known.reduce(Double.infinity){min($0,squared(candidate.lab,$1))}}
            for _ in 0..<count {
                let pick=nearest.indices.max{nearest[$0]<nearest[$1]}!
                patches.append(Impression(rgb:pool[pick].rgb,role:"build"))
                for i in pool.indices {nearest[i]=min(nearest[i],squared(pool[i].lab,pool[pick].lab))}
                nearest[pick] = -1
            }
        }
        let fresh=next(checks)
        guard fresh.count==checks else{throw WorkError("No more unused colors are available at this precision. Reduce the fresh check patch count.")}
        patches += fresh.map{Impression(rgb:$0,role:"validation")}
        var shared=[Int]()
        func gap(_ i:Int,_ anchor:Double)->Double {familiar[i].map{abs($0-anchor)}.reduce(0,+)}
        for anchor in [1.0,0.0,0.5] where shared.count<controls {
            shared.append(familiar.indices.filter{!shared.contains($0)}.min{gap($0,anchor)<gap($1,anchor)}!)
        }
        let rest=familiar.indices.filter{!shared.contains($0)},more=controls-shared.count
        for k in 0..<more {shared.append(rest[k*rest.count/more])}
        patches += shared.map{Impression(rgb:familiar[$0],role:"control")}
        return Self(purpose:.characterization,profileSHA256:profileSHA256,fitSHA256:fitSHA256,patches:patches)
    }
}

extension WorkInspector {
    func refineEvidence(_ profile:WorkFile,retained:[(WorkFile,SavedCheck)]=[],job:TaskJournal?=nil)throws->RefineEvidence {
        let icc=try self.profile(profile),receipt=work.record.candidateFits?[profile.id.uuidString]
        guard let fitted=file(receipt?.actual ?? work.record.buildInputs[profile.id.uuidString]),let table=try tableList(fitted).first,
              let map=ColumnMap.standard(table),map.device.count==3 else{throw WorkError("This revision doesn’t include the readings used to build it.")}
        let black=try icc.predict([0,0,0])[0].l
        func check(_ measured:(table:WorkTable,mapping:ColumnMap,basis:ProfileBasis),_ precision:PatchPrecision,repeats:Bool=true)throws->[(row:ProfileCheck.Row,region:RefineRegion,key:[Int])] {
            if job?.cancellation?.isCancelled==true {throw CancellationError()}
            job?.phase("Calculating regional errors for "+String(measured.table.rows.count)+" patches")
            let samples=try measured.mapping.samples(measured.table),recipes=samples.map{$0.rgb.map(precision.delivered)}
            let places=try icc.predict(recipes.flatMap{$0}.map(Float.init))
            return try ProfileCheck(icc,table:measured.table,mapping:measured.mapping,precision:precision,basis:measured.basis,includeRepeats:repeats,cancellation:job?.cancellation).rows.map{row in
                let lab=samples[row.index].lab
                let observation=try RefineEvidence.observation(lab,row:row.index)
                return (row,RefineRegion(lab:places[row.index],black:black),precision.recipe(samples[row.index].rgb)+observation)
            }
        }
        let fit=try check(work.measured(fitted,table:table,index:0,mapping:map,for:profile,job:job),receipt?.precision ?? PatchPrecision())
        // Recover repeats from the original sheet because averaging and control removal hide them in the fit
        var sheet=fit
        if let receipt,let source=file(receipt.source),source.id != fitted.id,let t=try tableList(source).first,let m=ColumnMap.standard(t),m.device.count==3 {
            sheet=try check(work.measured(source,table:t,index:0,mapping:m,for:profile,job:job),receipt.precision)
        }
        let repeats=Dictionary(grouping:sheet.compactMap{item in item.row.variation.map{(Array(item.key.prefix(3)),$0)}},by:\.0).values.map{$0.map(\.1).max()!}
        var unseen=[(RefineRegion,Double)](),holdoutCounts=[[Int]:Int](),heldBack=0
        let retainedIDs=Set(retained.map{$0.0.id})
        var notices=Set<String>()
        struct Occurrence {
            let reading:WorkFile,table:WorkTable,index:Int,mapping:ColumnMap,evidence:PatchEvidence
            let retained:Bool
        }
        var occurrences=[String:[Occurrence]]()
        let inputs=retained.map{($0.0,Optional($0.1))}+readings.filter{!retainedIDs.contains($0.id)}.map{($0,nil)}
        for (reading,saved) in inputs {
            if job?.cancellation?.isCancelled==true {throw CancellationError()}
            let index=saved?.table ?? 0
            if reading.id==fitted.id && index==0 {continue}
            do {
                let tables=try tableList(reading)
                guard tables.indices.contains(index) else{throw WorkError("Missing table "+String(index+1))}
                let t=tables[index]
                guard !t.simulated else{continue}
                guard !t.explicitlyEmissive,let m=saved?.mapping ?? ColumnMap.standard(t),m.device.count==3 else{throw WorkError("Couldn’t identify reflective RGB measurements in this table.")}
                let key=(t.sourceDigest ?? reading.digest ?? reading.id.uuidString)+"/"+String(index)+"/"+String(describing:m)
                let evidence=try work.patchEvidence(profile:profile,icc:icc,evidence:reading,table:t,index:index,mapping:m,savedOrigin:saved?.origin,job:job)
                occurrences[key,default:[]].append(Occurrence(reading:reading,table:t,index:index,mapping:m,evidence:evidence,retained:saved != nil))
            }catch is CancellationError {throw CancellationError()}
            catch{if saved != nil {work.importProblems.append(reading.name+" · table "+String(index+1)+" · "+failureDetail(error))}}
        }
        for key in occurrences.keys.sorted() {
            if job?.cancellation?.isCancelled==true {throw CancellationError()}
            guard let group=occurrences[key] else{continue}
            let qualified=group.filter{$0.evidence.populations.contains(.fresh) || $0.evidence.populations.contains(.holdout)}
            guard let first=qualified.first else{continue}
            let origins=Set(group.compactMap{$0.evidence.origin?.kind}).subtracting([.unknown])
            let evidence=first.evidence
            var populations=evidence.populations
            // Unknown origins supply no evidence of independence and conflicting copies invalidate it
            guard origins.count<=1,origins.isDisjoint(with:[.reread,.mismatch]),
                  qualified.allSatisfy({$0.evidence.precision==evidence.precision}),
                  group.allSatisfy({ occurrence in
                      for (i,other) in occurrence.evidence.populations.enumerated() where other != .unknown && other != .unknownFit {
                          if populations[i] == .unknown || populations[i] == .unknownFit {populations[i]=other}
                          else if populations[i] != other {return false}
                      }
                      return true
                  }) else{
                let names=Set(group.map{ $0.reading.name }).sorted().joined(separator:", ")
                work.importProblems.append(names+" · Conflicting records for these readings. Refine excludes the affected patches.")
                continue
            }
            do {
                let measured=try work.measured(first.reading,table:first.table,index:first.index,mapping:first.mapping,for:profile,job:job)
                var counts=[[Int]:Int]()
                for item in try check(measured,evidence.precision,repeats:false) where [.holdout,.fresh].contains(populations[item.row.index]) {
                    if populations[item.row.index] == .holdout {
                        counts[item.key,default:0]+=1
                        if counts[item.key,default:0]<=holdoutCounts[item.key,default:0]{continue}
                    }
                    unseen.append((item.region,item.row.error))
                    if populations[item.row.index] == .holdout {heldBack+=1}
                }
                if let notice=evidence.measurementNotice {notices.insert(notice)}
                holdoutCounts.merge(counts,uniquingKeysWith:max)
            }catch is CancellationError {throw CancellationError()}
            catch{if group.contains(where:\.retained) {work.importProblems.append(first.reading.name+" · table "+String(first.index+1)+" · "+failureDetail(error))}}
        }
        var result=RefineEvidence(fitted:fit.map{($0.region,$0.row.error)},unseen:unseen,repeats:repeats,heldBack:heldBack)
        result.measurementNotices=notices.sorted()
        result.basis=work.basis(of:profile);return result
    }
}

final class LiveTextField:FormTextField {
    var changed:((String)->Void)?
    override func textDidChange(_ notification:Notification){super.textDidChange(notification);changed?(stringValue)}
}

final class CountField:NSStackView {
    private let field=LiveTextField(),stepper=NSStepper()
    var changed:((Int)->Void)?
    /// The count an emptied field stands for. Nil keeps the previous count until the field has a number again.
    var blank:Int?
    var value:Int {
        get{stepper.integerValue}
        set{stepper.integerValue=newValue;field.integerValue=stepper.integerValue}
    }
    init(_ value:Int,min:Int=0,max:Int,label:String) {
        blank=min
        super.init(frame:.zero)
        orientation = .horizontal;spacing=4
        stepper.minValue=Double(min);stepper.maxValue=Double(max);stepper.valueWraps=false
        field.alignment = .right;field.widthAnchor.constraint(equalToConstant:52).isActive=true
        let whole=NumberFormatter();whole.allowsFloats=false;whole.minimum=min as NSNumber;whole.maximum=max as NSNumber
        field.formatter=whole
        for control in [field,stepper] as [NSControl] {control.target=self;control.action=#selector(edited(_:));control.setAccessibilityLabel(label);addArrangedSubview(control)}
        // Commit edits while typing so a command can use the value before focus moves
        field.changed={[weak self] text in
            guard let self else{return}
            let text=text.trimmingCharacters(in:.whitespaces)
            guard let typed=text.isEmpty ? self.blank:Int(text) else{return}
            self.stepper.integerValue=typed
            if typed>self.stepper.integerValue {self.value=self.stepper.integerValue}
            self.changed?(self.stepper.integerValue)
        }
        self.value=value
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
    @objc private func edited(_ sender:NSControl){value=sender.integerValue;changed?(value)}
}

final class RefineRegionGrid:NSStackView {
    private(set) var counts=[RefineRegion:CountField]()
    let controls:CountField,checks:CountField
    private let total=NSTextField(wrappingLabelWithString:"")
    private let breakdown=NSTextField(wrappingLabelWithString:"")
    private let correction=NSTextField(wrappingLabelWithString:"")
    private let correctionIcon=NSImageView()
    var changed:(()->Void)?
    var additions:[RefineRegion:Int] {counts.mapValues(\.value).filter{$0.value>0}}
    var blocker:String? {
        let count=additions.values.reduce(0,+),limit=SupplementalTarget.regionalAdditionsLimit
        if count==0 {return "To create a new chart, add 1 to \(limit.formatted()) patches across the regions."}
        if count>limit {return "Remove \((count-limit).formatted()) \(patchLabel(count-limit)) to stay within the regional limit of \(limit.formatted())."}
        return nil
    }
    var canGenerate:Bool {blocker==nil}

    init(_ evidence:RefineEvidence,adding:[RefineRegion:Int],controls shared:Int,checks fresh:Int) {
        controls=CountField(shared,min:1,max:100,label:"Repeat patches");checks=CountField(fresh,max:1000,label:"Fresh check patches")
        super.init(frame:.zero)
        orientation = .horizontal;alignment = .top;spacing=18
        func heading(_ text:String)->NSTextField {let field=label(text,12,.medium);field.textColor = .secondaryLabelColor;return field}
        func figure(_ value:Double?,floor:Int)->NSTextField {
            let field=label(value.map{String(format:"%.2f",$0)} ?? "–")
            if value==nil {field.textColor = .secondaryLabelColor;field.toolTip="Fewer than \(floor) readings";field.setAccessibilityLabel(field.toolTip)}
            return field
        }
        let region=heading("Region")
        region.toolTip="Groups use the profile’s predicted media-relative Lab lightness, chroma and hue."
        var cells:[[NSView]]=[[region,heading("Fitted")]+(evidence.unseen ? [heading("Unseen")]:[])+[heading("Median ΔE00"),heading("95th ΔE00"),heading("Add")]]
        for row in evidence.rows {
            let add=CountField(adding[row.region] ?? 0,max:500,label:"Patches to add in "+row.region.rawValue)
            add.changed={[weak self] _ in self?.refresh()}
            counts[row.region]=add
            cells.append([label(row.region.rawValue),label(String(row.fitted))]+(evidence.unseen ? [label(String(row.count))]:[])+[figure(row.median,floor:RefineEvidence.medianFloor),figure(row.p95,floor:RefineEvidence.percentileFloor),add])
        }
        let grid=NSGridView(views:cells)
        grid.rowSpacing=6;grid.columnSpacing=13
        // Stretching to match longer rows below would open a gap between columns
        grid.setContentHuggingPriority(.required,for:.horizontal)
        for column in 1..<grid.numberOfColumns-1 {
            grid.column(at:column).xPlacement = .fill
            for row in 0..<grid.numberOfRows {
                guard let field=grid.cell(atColumnIndex:column,rowIndex:row).contentView as? NSTextField else{continue}
                field.alignment = .right
                if row>0 {field.font = .monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.body).pointSize,weight:.regular)}
            }
        }
        grid.column(at:grid.numberOfColumns-1).xPlacement = .trailing
        grid.setAccessibilityLabel("Regions")
        let population=evidence.unseen ? "Unseen":"Fitted"
        let scale=NSTextField(wrappingLabelWithString:"\(population) readings · A dash means too few readings. The median needs \(RefineEvidence.medianFloor) and the 95th percentile needs \(RefineEvidence.percentileFloor).")
        scale.font = .preferredFont(forTextStyle:.callout);scale.textColor = .secondaryLabelColor
        scale.preferredMaxLayoutWidth=380
        for field in [controls,checks] {field.changed={[weak self] _ in self?.refresh()}}
        let repeatRow=workStack([label("Repeat patches"),verificationPatchInfo(repeatPatch:true),NSView(),controls])
        let checkRow=workStack([label("Fresh check patches"),NSView(),checks])
        let repeatNote=NSTextField(wrappingLabelWithString:"Compare this print with the original.")
        let checkNote=NSTextField(wrappingLabelWithString:"Keep these colors out of the fit to test the new profile.")
        let width:CGFloat=224
        for note in [breakdown,repeatNote,checkNote] {
            note.font = .preferredFont(forTextStyle:.callout);note.textColor = .secondaryLabelColor
            note.preferredMaxLayoutWidth=width
        }
        total.font = .monospacedDigitSystemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
        total.preferredMaxLayoutWidth=width;total.setAccessibilityLabel("Refinement chart")
        correction.textColor = .labelColor;correction.preferredMaxLayoutWidth=width-24
        let warning=workStack([correctionIcon,correction]);warning.alignment = .top
        let inputs=workStack([repeatRow,repeatNote,checkRow,checkNote],vertical:true)
        inputs.spacing=4;inputs.setCustomSpacing(14,after:repeatNote)
        for row in [repeatRow,checkRow] {row.widthAnchor.constraint(equalTo:inputs.widthAnchor).isActive=true}
        let summary=workStack([total,breakdown,warning,inputs],vertical:true)
        summary.detachesHiddenViews=true;summary.spacing=14;summary.setCustomSpacing(4,after:total)
        summary.widthAnchor.constraint(equalToConstant:width).isActive=true
        for part in [total,breakdown,warning,inputs] as [NSView] {part.widthAnchor.constraint(equalTo:summary.widthAnchor).isActive=true}
        let regions=workStack([grid,scale],vertical:true);regions.toolTip=WorkflowHelp.refine.text
        let rule=NSBox();rule.boxType = .separator
        addArrangedSubview(regions);addArrangedSubview(rule);addArrangedSubview(summary)
        rule.heightAnchor.constraint(equalTo:regions.heightAnchor).isActive=true
        refresh()
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}
    private func refresh(){
        let new=additions.values.reduce(0,+)
        let count=new+controls.value+checks.value
        total.stringValue="\(count.formatted()) \(count==1 ? "patch":"patches")"
        breakdown.stringValue="\(new.formatted()) new · \(controls.value) repeat · \(checks.value) held out"
        let message=blocker
        if message != nil {
            correctionIcon.image=NSImage(systemSymbolName:new==0 ? "info.circle":"exclamationmark.triangle",accessibilityDescription:new==0 ? "Chart requirements":"Warning")
            correctionIcon.contentTintColor=new==0 ? .secondaryLabelColor:.systemOrange
        }
        correction.stringValue=message ?? "";correction.superview?.isHidden=message==nil
        total.toolTip=message ?? "Up to \(SupplementalTarget.regionalAdditionsLimit.formatted()) new patches per chart"
        changed?()
    }
}
