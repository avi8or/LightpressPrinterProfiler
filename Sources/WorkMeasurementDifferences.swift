import AppKit
import simd

struct RepeatDifference {
    let first:Int,second:Int,count:Int,delta:Double

    static func groups(_ samples:[(rgb:[Double],lab:Lab)],precision:PatchPrecision)->[[Int]] {
        Dictionary(grouping:samples.indices,by:{precision.printed(samples[$0].rgb)}).values.filter{$0.count>1}
    }
    static func variations(_ samples:[(rgb:[Double],lab:Lab)],precision:PatchPrecision,cancelled:()->Bool)throws->[Double?] {
        var values=Array<Double?>(repeating:nil,count:samples.count)
        for indices in groups(samples,precision:precision) {
            let repeats=Dictionary(grouping:indices,by:{samples[$0].lab})
            let labs=Array(repeats.keys)
            var maximum=Array(repeating:0.0,count:labs.count)
            for i in labs.indices {
                if cancelled() {throw CancellationError()}
                for j in (i+1)..<labs.count {
                    let delta=workDE00(labs[i],labs[j])
                    maximum[i]=max(maximum[i],delta)
                    maximum[j]=max(maximum[j],delta)
                }
                for row in repeats[labs[i]]! {values[row]=maximum[i]}
            }
        }
        return values
    }
    static func review(_ samples:[(rgb:[Double],lab:Lab)],groups:[[Int]],cancelled:()->Bool={false})->[Self]? {
        var results=[Self]()
        for indices in groups {
            var worst=Self(first:indices[0],second:indices[1],count:indices.count,delta:0)
            // Equal observations have identical distances, so ties go to the earliest row
            var seen=Set<Lab>()
            let distinct=indices.filter{seen.insert(samples[$0].lab).inserted}
            for (position,a) in distinct.enumerated() {
                guard !cancelled() else{return nil}
                for b in distinct.dropFirst(position+1) {
                    let delta=workDE00(samples[a].lab,samples[b].lab)
                    if delta>worst.delta{worst=Self(first:a,second:b,count:indices.count,delta:delta)}
                }
            }
            results.append(worst)
        }
        return results.sorted{$0.delta==$1.delta ? $0.first<$1.first : $0.delta>$1.delta}
    }
}

struct PatchColorColumns {
    let indices:[Int],name:String,space:TableColorSpace
    init?(_ table:WorkTable) {
        if table.kind=="CTI3" {
            guard let map=ColumnMap.standard(table) else{return nil}
            indices=map.measured;name=map.xyz ? "XYZ":"Lab"
            space=map.xyz ? .xyz(.d50):.lab(.d50)
        }else if let xyz=table.indices(xyzFields) {
            indices=xyz;name="XYZ";space = .xyz(.xyzColumns(in:table))
        }else if let lab=table.indices(labFields) {
            indices=lab;name="Lab";space = .lab(.d50)
        }else{return nil}
    }
    func comparisonLab(_ values:[Double])->Lab {
        if case .xyz(let white)=space {
            let p=white.toD50 * (SIMD3(values[0],values[1],values[2])/100)
            return labFromXYZ(p.x,p.y,p.z)
        }
        return Lab(l:values[0],a:values[1],b:values[2])
    }
}

final class MeasurementDifferencesView:NSStackView {
    enum Reference:Int {
        case nothing=0,chart = -3,swatches = -4
        var title:String {
            switch self {
            case .nothing:return "Nothing"
            case .chart:return "Chart estimate"
            case .swatches:return "sRGB swatch"
            }
        }
    }
    typealias Baseline=(shown:String,name:String,table:WorkTable,conditions:(now:String?,earlier:String?))
    private let observed:WorkTable,baseline:WorkTable?
    private var spotPatch:((Int)->Void)?
    private var repeats=[RepeatDifference]()
    private let repeatProgress=Progress(totalUnitCount:-1)
    private let deviceName:String
    private var repeatMode=false
    private let colorToggle=NSButton(checkboxWithTitle:"Color patches",target:nil,action:nil)
    private let deltaToggle=NSButton(checkboxWithTitle:"ΔE00",target:nil,action:nil)
    private let repeatButton=NSButton()
    private let values=NSTextField(wrappingLabelWithString:"")
    private let explanation=NSTextField(wrappingLabelWithString:"")
    private let footer=workStack([])
    private var display=Section(title:"Readings",detail:"")
    private var repeatSection:Section?
    private var grid:WorkGrid?
    private var selectedPatch:Int?
    private var estimateColumn:NSTableColumn?
    private var minimumForEstimate:CGFloat=0
    private(set) var comparison:SharedPatches?
    private(set) var reference:Reference = .nothing
    private(set) var offersChart=false
    var offersSwatches:Bool {deviceName=="RGB"}
    let summary=workStack([])
    private struct Section {
        let title:String,detail:String
        var columns=[String](),rows=[[String]](),swatches=[SwatchColumn]()
        var groups=[Int](),delta:Int?,referenceName:String?
    }
    private static func triple(_ numbers:[Double])->String {
        numbers.map{String(format:"%6.2f",$0)}.joined(separator:" ")
    }
    init(readings:WorkTable,target:WorkTable?,earlier:Baseline?=nil,precision:PatchPrecision?=nil,
         earlierPrecision:PatchPrecision?=nil,commonTarget:Bool=false,distinctOccurrences:Bool=false,requested:Reference?=nil,
         picker:NSStackView?=nil,spotPatch:((Int,Int?)->Void)?=nil) {
        observed=readings;baseline=earlier?.table
        let map=ColumnMap.standard(readings)
        deviceName=map?.printerSpace(in:readings) ?? "Device"
        let samples=map.flatMap{try? $0.samples(readings)} ?? []
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=7
        func wide(_ view:NSView) {
            addArrangedSubview(view);view.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
        }
        let keys=["SAMPLE_ID","SAMPLE_LOC"].compactMap{readings.fields.firstIndex(of:$0)}
        let measured=PatchColorColumns(readings)
        let estimate=target.flatMap(PatchColorColumns.init)
        let match=estimate == nil ? nil:target.map{ChartMatch.assess(readings,$0)}
        offersChart=match?.verified==true && measured != nil
        let automatic:Reference=offersChart ? .chart:.nothing
        reference=requested == .chart && !offersChart || requested == .swatches && !offersSwatches ? automatic:requested ?? automatic
        if let spotPatch {
            // A partial scan can have a different order and fewer rows than its chart.
            let slots=reference == .chart ? match?.slots:nil
            self.spotPatch={row in spotPatch(row,slots?[row])}
        }

        let summaryLabel=NSTextField(wrappingLabelWithString:"")
        summaryLabel.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        summaryLabel.stringValue="No repeated \(deviceName) values"
        summary.addArrangedSubview(summaryLabel)
        let delivery=precision ?? PatchPrecision(),groups=RepeatDifference.groups(samples,precision:delivery)
        if !groups.isEmpty,let measured {
            let pairs=groups.reduce(0){$0+$1.count*($1.count-1)/2}
            if pairs>10_000 {
                summaryLabel.stringValue="Checking \(pairs.formatted()) repeat pairs…"
                DispatchQueue.global(qos:.userInitiated).async{[weak self,repeatProgress] in
                    guard let result=RepeatDifference.review(samples,groups:groups,cancelled:{repeatProgress.isCancelled}) else{return}
                    DispatchQueue.main.async{[weak self] in
                        self?.showRepeats(result,measured:measured,precision:delivery,summaryLabel:summaryLabel)
                    }
                }
            }else if let result=RepeatDifference.review(samples,groups:groups) {
                showRepeats(result,measured:measured,precision:delivery,summaryLabel:summaryLabel)
            }
        }
        if let earlier {
            let sets=(readings.simulated || earlier.table.simulated ? "Simulated readings · practice comparison\n":"")+"Comparison: "+earlier.shown+"\nBaseline: "+earlier.name+"\n"
            var detail:String
            if !distinctOccurrences,let digest=readings.sourceDigest,digest==earlier.table.sourceDigest {
                detail="Choose another chart reading. Both selections refer to the same file."
            }else if readings.comparisonBasis==nil || readings.comparisonBasis != earlier.table.comparisonBasis {
                let bases="Comparison light and observer: "+(readings.comparisonBasis ?? "Unavailable")+"\nBaseline light and observer: "+(earlier.table.comparisonBasis ?? "Unavailable")+"\n"
                detail=sets+bases+"Choose readings with the same illuminant, observer and reference white."
            }else if map?.printerSpace(in:readings) != ColumnMap.standard(earlier.table)?.printerSpace(in:earlier.table) {
                detail=sets+"Choose readings with the same printer channels."
            }else if let shared=SharedPatches(now:readings,earlier:earlier.table,nowPrecision:precision,earlierPrecision:earlierPrecision,commonTarget:commonTarget) {
                comparison=shared
                detail=sets+shared.summary(conditions:earlier.conditions)+"\n"+shared.matching+"."
                if let digest=readings.sourceDigest,digest==earlier.table.sourceDigest {detail+=" Both files contain identical data, so this is not a repeat measurement."}
            }else{
                detail=sets+(commonTarget ? "No patches could be matched to the same recorded chart positions.":"No printer \(deviceName) values match the baseline.")
            }
            display=Section(title:"Baseline comparison",detail:detail,columns:["Patch"])
            if let shared=comparison {
                func lab(_ value:Lab)->String {Self.triple([value.l,value.a,value.b])}
                let rows=shared.pairs.map{[$0.name,Self.triple($0.rgb.map{$0*100}),lab($0.now),String(format:"%.3f",$0.difference),lab($0.earlier),$0.earlierMembers.joined(separator:", "),$0.nowMembers.joined(separator:", ")]}
                var now=SwatchColumn(.lab(.d50),[2]),then=SwatchColumn(.lab(.d50),[4])
                now.reading={i in let l=shared.pairs[i].now;return [l.l,l.a,l.b]}
                then.reading={i in let l=shared.pairs[i].earlier;return [l.l,l.a,l.b]}
                display=Section(title:"Baseline comparison",detail:detail,columns:["Patch","Printer \(deviceName) (%)","Measured Lab","ΔE00 vs. "+earlier.name,"Baseline Lab","Baseline patches (\(deviceName) %)","Comparison patches (\(deviceName) %)"],
                    rows:rows,swatches:[now,then],groups:[1,2,4],delta:3,referenceName:earlier.name)
            }
        }else if let map,let measured {
            var names=keys.map{readings.fields[$0]}
            let device=names.count
            names.append("Printer \(deviceName) (%)")
            let measuredIndex=names.count
            names.append((readings.simulated ? "Simulated ":"Measured ")+measured.name)
            let delta=reference == .chart ? names.count:nil
            let source: String
            var observation=SwatchColumn(measured.space,[measuredIndex])
            observation.reading={i in readings.values(readings.rows[i],measured.indices)}
            var groups=[device,measuredIndex],chips=[observation]
            switch reference {
            case .chart:
                names.append("ΔE00 vs. estimate")
                groups.append(names.count)
                if let estimate,let target,let match {
                    var chip=SwatchColumn(estimate.space,[names.count])
                    chip.reading={i in match.slots[i].flatMap{target.values(target.rows[$0],estimate.indices)}}
                    chips.append(chip)
                    names.append("Estimate "+estimate.name)
                }
                source="Chart estimates guide scanning. Use Validate to check the profile’s predictions."
            case .swatches:
                var chip=SwatchColumn(.rgb(100),[device])
                chip.reading={i in readings.values(readings.rows[i],map.device)}
                chips.append(chip)
                source="The sRGB swatch shows printer RGB for visual reference only. Use Validate to check a profile’s predictions."
            case .nothing:
                source=""
            }
            let rows=readings.rows.enumerated().map{i,row -> [String] in
                let observation=readings.values(row,measured.indices)
                var cells=keys.map{row[$0]}
                cells.append(Self.triple(readings.values(row,map.device) ?? []))
                cells.append(Self.triple(observation ?? []))
                var expected:Lab?,estimateText="—"
                if reference == .chart,let target,let estimate,let slot=match?.slots[i],let values=target.values(target.rows[slot],estimate.indices) {
                    expected=estimate.comparisonLab(values);estimateText=Self.triple(values)
                }
                if delta != nil {
                    if let observation,let expected {cells.append(String(format:"%.3f",workDE00(expected,measured.comparisonLab(observation))))}
                    else{cells.append("—")}
                }
                if reference == .chart {cells.append(estimateText)}
                return cells
            }
            display=Section(title:"Readings",detail:source,columns:names,rows:rows,swatches:chips,groups:groups,delta:delta)
        }
        let bar=picker ?? workStack([])
        for check in [colorToggle,deltaToggle] {check.target=self;check.action=#selector(columnsChanged)}
        colorToggle.state=display.swatches.isEmpty ? .off:.on
        deltaToggle.state=display.delta==nil ? .off:.on
        let gap=NSView();gap.setContentHuggingPriority(.init(1),for:.horizontal)
        for view in [gap,colorToggle,deltaToggle] as [NSView] {bar.addArrangedSubview(view)}
        wide(bar)
        explanation.font = .preferredFont(forTextStyle:.callout);explanation.textColor = .secondaryLabelColor
        explanation.isSelectable=true;wide(explanation)
        values.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
        values.isSelectable=true;values.maximumNumberOfLines=3;values.lineBreakMode = .byWordWrapping
        values.setContentCompressionResistancePriority(.required,for:.vertical)
        wide(values)
        wide(footer)
        showSection()
    }
    required init?(coder:NSCoder){fatalError()}
    deinit {repeatProgress.cancel()}

    private func showRepeats(_ pairs:[RepeatDifference],measured:PatchColorColumns,precision:PatchPrecision,summaryLabel:NSTextField){
        guard let worst=pairs.first,let map=ColumnMap.standard(observed) else{return}
        repeats=pairs
        let readings=observed,keys=["SAMPLE_ID","SAMPLE_LOC"].compactMap{readings.fields.firstIndex(of:$0)}
        func patch(_ i:Int)->String {keys.isEmpty ? "Row \(i+1)":keys.map{readings.rows[i][$0]}.joined(separator:" · ")}
        let count=pairs.count.formatted()+" repeated "+deviceName+(pairs.count==1 ? " value":" values")
        summaryLabel.stringValue=count+", max spread "+String(format:"%.2f\u{00a0}ΔE00",worst.delta)
        summaryLabel.toolTip=patch(worst.first)+" and "+patch(worst.second)
        repeatButton.title="Show repeat pairs";repeatButton.bezelStyle = .rounded;repeatButton.target=self;repeatButton.action=#selector(toggleRepeats)
        summary.addArrangedSubview(repeatButton)
        let rows=pairs.map{d in
            let codes=precision.printed((readings.values(readings.rows[d.first],map.device) ?? []).map{$0/map.maximum}).map{$0*map.maximum}
            return [Self.triple(codes),String(d.count),patch(d.first),patch(d.second),String(format:"%.3f",d.delta)]
        }
        var first=SwatchColumn(measured.space,[2]),second=SwatchColumn(measured.space,[3])
        first.reading={i in readings.values(readings.rows[pairs[i].first],measured.indices)}
        second.reading={i in readings.values(readings.rows[pairs[i].second],measured.indices)}
        repeatSection=Section(title:"Repeated patches",detail:"The two readings with the largest difference for each repeated \(deviceName) value. The table includes known TIFF rounding and calibration applied to the chart. Copy values preserves the source readings.",
            columns:[deviceName+" (%)","Count","First patch","Second patch","Max ΔE00 vs. repeat"],rows:rows,swatches:[first,second],groups:[0],delta:4)
    }

    @objc private func toggleRepeats() {
        repeatMode.toggle()
        if display.swatches.isEmpty {colorToggle.state=repeatMode ? .on:.off}
        if display.delta==nil {deltaToggle.state=repeatMode ? .on:.off}
        repeatButton.title=repeatMode ? "Show all readings":"Show repeat pairs"
        showSection()
    }
    private var section:Section {repeatMode ? repeatSection ?? display:display}
    private func sourceRows(_ index:Int)->[Int] {
        if repeatMode {return [repeats[index].first,repeats[index].second]}
        if let comparison {return comparison.sourceRows[index].now}
        return [index]
    }
    func copyText(for index:Int)->String {
        guard section.rows.indices.contains(index) else{return ""}
        func rows(_ table:WorkTable,_ indices:[Int])->String {
            ([table.fields]+indices.map{table.rows[$0]}).map{$0.joined(separator:"\t")}.joined(separator:"\n")
        }
        let current=rows(observed,sourceRows(index))
        guard !repeatMode,let baseline,let comparison else{return current}
        return current+"\n\n"+rows(baseline,comparison.sourceRows[index].earlier)
    }
    @objc private func columnsChanged() {
        guard let grid else{return}
        for column in grid.table.tableColumns {
            let key=column.identifier.rawValue
            if key.hasPrefix("swatch-") {column.isHidden=colorToggle.state != .on}
            else if let delta=section.delta,key==String(delta){column.isHidden=deltaToggle.state != .on}
        }
        if deltaToggle.state == .off,let delta=section.delta,grid.table.sortDescriptors.first?.key==String(delta) {
            grid.table.sortDescriptors=[]
        }
        grid.table.tile()
    }
    private func showSection(){
        if let grid {grid.removeFromSuperview()}
        for view in footer.arrangedSubviews {view.removeFromSuperview()}
        let data=section
        explanation.stringValue=data.detail;explanation.isHidden=data.detail.isEmpty
        deltaToggle.isEnabled=data.delta != nil
        colorToggle.isEnabled = !data.swatches.isEmpty
        let single = !repeatMode && baseline==nil
        let table=WorkGrid(data.columns,data.rows,title:data.title,swatches:data.swatches,locations:single ? observed:nil)
        table.table.intercellSpacing=NSSize(width:3,height:2)
        for column in table.table.tableColumns {
            let key=column.identifier.rawValue
            if key.hasPrefix("swatch-") {
                let title=column.title
                column.title="";column.headerCell.setAccessibilityLabel(title)
                column.minWidth=20;column.maxWidth=20;column.width=20
            }else if let index=Int(key),data.groups.contains(index) {
                let font=NSFont.monospacedSystemFont(ofSize:11.5,weight:.regular)
                (column.dataCell as? NSCell)?.font=font
                let count=data.rows.map{$0[index].utf8.count}.max() ?? 0
                let width=ceil(("0" as NSString).size(withAttributes:[.font:font]).width*CGFloat(count))+6
                column.minWidth=max(width,column.minWidth);column.width=column.minWidth
                column.sortDescriptorPrototype=nil
            }else if column.title=="Location" {
                column.title="Pos.";column.headerToolTip="Patch position";column.minWidth=54;column.width=column.minWidth
            }else if column.title=="ID" {
                column.width=max(39,column.minWidth)
            }else if let delta=data.delta,key==String(delta),let full=data.referenceName {
                let title="ΔE00 vs. "+full
                column.headerToolTip=title;column.headerCell.setAccessibilityLabel(title)
                if full.count>16 {column.title="ΔE00 vs. "+full.prefix(8)+"…"+full.suffix(5)}
                column.minWidth=ceil(column.headerCell.cellSize.width)+14;column.width=column.minWidth
            }
        }
        grid=table
        estimateColumn=single && reference == .chart ? table.table.tableColumn(withIdentifier:.init(String(data.columns.count-1))):nil
        minimumForEstimate=table.table.tableColumns.reduce(CGFloat(14)){$0+$1.width+3}
        insertArrangedSubview(table,at:arrangedSubviews.count-2)
        table.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
        columnsChanged()
        footer.isHidden=data.rows.isEmpty;values.isHidden=data.rows.isEmpty
        guard !data.rows.isEmpty else{return}
        let button=WorkButton("Copy values"){[weak self,weak table] in
            guard let self,let table else{return}
            self.copySelection(table.table.selectedSourceRow)
        }
        button.toolTip="Copy every source column and the full precision of each reading, including readings used in averages."
        let space=NSView();space.setContentHuggingPriority(.init(1),for:.horizontal)
        footer.addArrangedSubview(space)
        footer.addArrangedSubview(button)
        if single,let spotPatch {footer.addArrangedSubview(table.offerSpotRead(spotPatch))}
        let prior=table.table.actionsForRow
        table.table.actionsForRow={[weak self,weak table] row in
            guard let self,let table else{return []}
            let index=table.table.sourceRow(row)
            return [RowCommand("Copy values"){[weak self] in self?.copySelection(index)}]+(prior?(row) ?? [])
        }
        let change=table.selectionChanged
        table.selectionChanged={[weak self,weak table,weak button] in
            change?()
            guard let self,let table else{return}
            let index=table.table.selectedSourceRow
            button?.isEnabled=data.rows.indices.contains(index)
            guard data.rows.indices.contains(index) else{values.stringValue="Select a patch to see its values.";values.toolTip=nil;return}
            let source=sourceRows(index)
            if !repeatMode {selectedPatch=source.first}
            let parts=source.prefix(2).map{self.patchDescription($0)}
            var line=parts.joined(separator:"\n")
            if source.count>2 {line+=" + \(source.count-2) more"}
            if single,reference == .chart,let title=data.columns.last,let triple=data.rows[index].last {
                let estimate=triple.trimmingCharacters(in:.whitespaces).replacingOccurrences(of:" ",with:"\u{00a0}")
                line+="    "+title.replacingOccurrences(of:" ",with:"\u{00a0}")+"\u{00a0}\u{00a0}"+estimate
            }
            values.stringValue=line;values.toolTip=line;values.setAccessibilityLabel("Selected patch · "+line)
        }
        if !repeatMode,let selectedPatch,let index=data.rows.indices.first(where:{sourceRows($0).contains(selectedPatch)}) {
            table.table.selectSourceRow(index)
        }else if table.table.selectedRow<0 {table.table.selectRowIndexes([0],byExtendingSelection:false)}
        table.selectionChanged?()
    }
    override func layout(){
        super.layout()
        if let estimateColumn,bounds.width>0 {
            let hide=bounds.width<minimumForEstimate
            if estimateColumn.isHidden != hide {estimateColumn.isHidden=hide}
        }
    }
    private func copySelection(_ index:Int){
        let text=copyText(for:index)
        guard !text.isEmpty else{return}
        NSPasteboard.general.clearContents();NSPasteboard.general.setString(text,forType:.string)
    }
    private func patchDescription(_ index:Int)->String {
        let row=observed.rows[index]
        let id=["SAMPLE_ID","SAMPLE_LOC"].compactMap{field in observed.fields.firstIndex(of:field).map{row[$0]}}.joined(separator:" · ")
        var parts=[id.isEmpty ? "Row \(index+1)":"Patch "+id]
        if let map=ColumnMap.standard(observed){parts.append(deviceName+"  "+map.device.map{row[$0]}.joined(separator:"  "))}
        if let measured=PatchColorColumns(observed){parts.append(measured.name+"  "+measured.indices.map{row[$0]}.joined(separator:"  "))}
        return parts.joined(separator:"    ")
    }
}
