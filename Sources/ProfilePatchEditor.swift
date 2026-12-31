import AppKit

struct ProfilePatchReview {
    struct Patch {
        let source:Int?,id:String,location:String
        let position:(Int,Int)?
        let estimate:Lab?,delta:Double?
        var label:String {location.isEmpty ? "#"+id:location}
    }
    struct Row {
        let label:String,patches:[Int]
        let mean:Double?,maximum:(index:Int,delta:Double)?

        init(_ label:String,_ indices:[Int],in items:[Patch]) {
            self.label=label;patches=indices
            var sum=0.0,count=0,peak:(index:Int,delta:Double)?
            for i in indices {
                guard let value=items[i].delta else{continue}
                sum+=value;count+=1
                if value > (peak?.delta ?? -1) {peak=(i,value)}
            }
            mean=count==0 ? nil:sum/Double(count)
            maximum=peak
        }
    }

    let plan:PatchPlan,subset:MeasuredSubset?
    let patches:[Patch],rows:[Row]
    let samples:[(rgb:[Double],lab:Lab)],channels:PrinterChannels
    let hasTarget:Bool
    private(set) var selection:ProfilePatchSelection
    private(set) var current:PatchPlan

    init(_ data:ProjectMeasurements,project:ProfileProject)throws {
        guard let input=data.selection,let mapping=ColumnMap.standard(input.table),let space=PrinterChannels(input.table) else{
            throw WorkError("Choose RGB, CMY or CMYK printer readings to select patches.")
        }
        let work=try data.work(for:project.id),partial=data.measuredSubset(input)
        let original=try work.patchPlan(input.file,table:input.table,subset:partial)
        let saved=project.profileSelections?[input.file.id.uuidString]
        current=try original.applying(saved)
        plan=original
        selection=try saved ?? ProfilePatchSelection(original)
        let samples=try mapping.samples(input.table)
        self.samples=samples
        channels=space
        subset=partial
        let chart=data.target?.table ?? input.table
        hasTarget=data.target != nil
        let layout=PrintedPatchLayout(chart)
        let source:[Int:Int]
        if data.target != nil {
            let match=ChartMatch.assess(input.table,chart)
            guard match.verified,Set(match.slots.values).count==input.table.rows.count,
                  match.total==original.targetCount else{throw WorkError("Choose the patch reference that matches this reading.")}
            source=Dictionary(uniqueKeysWithValues:match.slots.map{($1,$0)})
        }else{source=Dictionary(uniqueKeysWithValues:chart.rows.indices.map{($0,$0)})}
        let id=chart.fields.firstIndex(of:"SAMPLE_ID")
        let estimates=data.target.flatMap{PatchColorColumns($0.table)}
        let items=chart.rows.indices.map{i -> Patch in
            let expected=estimates.flatMap{columns in chart.values(chart.rows[i],columns.indices).map(columns.comparisonLab)}
            let estimate=expected?.supportsDE00==true ? expected:nil
            let delta=source[i].flatMap{reading in estimate.map{workDE00($0,samples[reading].lab)}}
            return Patch(source:source[i],id:id.map{chart.rows[i][$0]} ?? String(i+1),
                         location:layout.locations.isEmpty ? "":layout.locations[i],
                         position:layout.positions.isEmpty ? nil:layout.positions[i],
                         estimate:estimate,delta:delta?.isFinite==true ? delta:nil)
        }
        if items.allSatisfy({$0.position != nil}) {
            let ordered=items.sorted{$0.position! < $1.position!}
            patches=ordered
            let groups=Dictionary(grouping:ordered.indices,by:{ordered[$0].position!.0})
            rows=groups.keys.sorted().map{Row(layout.passLabels[$0],groups[$0]!,in:ordered)}
        }else{
            patches=items
            rows=[]
        }
    }

    mutating func change(_ edit:(inout ProfilePatchSelection)->Void,save:(ProfilePatchSelection)throws->Void)throws {
        var next=selection
        edit(&next)
        guard selection != next else{return}
        let updated=try plan.applying(next)
        try save(next)
        selection=next
        current=updated
    }

    func problem(_ partition:PatchPlan)->String? {
        if plan.individualCutOf>1 {return nil}
        if partition.fitCount==0 {
            return plan.fitCount>0 ? "Restore fitting patches to build a profile.":"This chart has no fitting patches. Choose a characterization chart."
        }
        do{try partition.requireFittingWhite(samples,channels:channels);return nil}
        catch{
            let white=patches.first{patch in
                guard let i=patch.source,plan.roles[i] == .fit else{return false}
                return channels.isDeviceWhite(samples[i].rgb.map(plan.precision.delivered))
            }
            if let white {return "Restore paper white at \(white.location.isEmpty ? "sample "+white.id:white.location) to build this profile."}
            return "A fitting paper white is missing. Measure a paper-white patch or choose another reading."
        }
    }

    func counts(includeMeasured:Bool)->String {
        let partition=current
        var details=includeMeasured ? [samples.count.formatted()+" measured"]:[]
        if let subset {details.append(subset.unreadSummary)}
        if includeMeasured || !selection.omitted.isEmpty {details.append(selection.omitted.count.formatted()+" omitted")}
        if partition.holdoutCount>0 {details.append(partition.holdoutCount.formatted()+" held out")}
        if partition.controlCount>0 {details.append(partition.controlCount.formatted()+(partition.controlCount==1 ? " control":" controls"))}
        let diagnostics=partition.roles.filter{$0 == .diagnostic}.count
        if diagnostics>0 {details.append(diagnostics.formatted()+" diagnostic")}
        return details.joined(separator:"  ·  ")
    }
}

final class ProfilePatchEditor:NSStackView,NSTableViewDataSource,NSTableViewDelegate,NSSearchFieldDelegate {
    private(set) var review:ProfilePatchReview
    private let save:(ProfilePatchSelection)throws->Void
    private let build:NSButton
    private let titleField=inspectorHeading("")
    private let detail=NSTextField(wrappingLabelWithString:"")
    private let note=NSTextField(wrappingLabelWithString:"")
    private lazy var finish=WorkButton("Finish Measuring"){[weak self] in
        self?.change{$0.finished.toggle()}
    }
    private let mode=NSSegmentedControl(labels:["Rows","Patches"],trackingMode:.selectOne,target:nil,action:nil)
    private let search=NSSearchField()
    private let filter=NSPopUpButton()
    private let comparison=NSTextField(wrappingLabelWithString:"")
    private var comparisonHint=""
    private let hasDifferences:Bool
    let table=StationarySelectionTable()
    private let empty=NSTextField(labelWithString:"No matches")
    private var visible=[ProfilePatchReview.Row]()
    private var showingRows:Bool {mode.selectedSegment==0}
    private lazy var omit=WorkButton("Omit Selected"){[weak self] in self?.editSelected(omitting:true)}
    private lazy var restore=WorkButton("Restore Selected"){[weak self] in self?.editSelected(omitting:false)}
    private lazy var restoreAll=WorkButton("Restore All"){[weak self] in self?.change{$0.omitted.removeAll()}}
    let patchList=NSStackView()
    private let showsTable:Bool
    private var swatches=[Int:NSColor]()
    var showsOnlyActions:Bool {!showsTable && titleField.isHidden && detail.isHidden && note.isHidden}

    init(review:ProfilePatchReview,build:NSButton,alternate:NSButton?,showsTable:Bool,save:@escaping(ProfilePatchSelection)throws->Void) {
        self.review=review
        self.build=build
        self.save=save
        self.showsTable=showsTable
        hasDifferences=review.patches.contains{$0.delta != nil}
        super.init(frame:.zero)
        orientation = .vertical;alignment = .leading;spacing=6
        titleField.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:showsTable ? .title1:.title3).pointSize,weight:.semibold)
        titleField.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        titleField.cell?.wraps=true
        full(titleField)
        detail.textColor = .secondaryLabelColor
        full(detail)
        note.font = .preferredFont(forTextStyle:.callout)
        full(note)
        build.bezelColor = .controlAccentColor
        if showsTable {build.controlSize = .large}
        build.setContentCompressionResistancePriority(.required,for:.horizontal)
        let actions=workStack([build])
        if review.subset != nil {actions.addArrangedSubview(finish)}
        if let alternate {actions.addArrangedSubview(alternate)}
        actions.spacing=10
        addArrangedSubview(actions)
        setCustomSpacing(10,after:note)
        if showsTable {setupTable()}
        refresh()
    }
    required init?(coder:NSCoder){fatalError("Programmatic view")}

    private func full(_ item:NSView){
        addArrangedSubview(item)
        item.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
    }

    private func refresh(){
        let plan=review.current,problem=review.problem(plan)
        let unit=review.hasTarget ? "patches":"measured patches"
        let scope=plan.individualCutOf>1 ? " on this cut":" in profile"
        titleField.stringValue="\(plan.fitCount.formatted()) of \(plan.targetCount.formatted()) \(unit)"+scope
        titleField.isHidden = !showsTable && plan.fitCount==review.samples.count
        detail.stringValue=review.counts(includeMeasured:showsTable)
        detail.isHidden=detail.stringValue.isEmpty
        build.isEnabled=problem==nil
        build.toolTip=problem ?? "Review the profile settings before building."
        let finished=review.selection.finished
        finish.title=finished ? "Undo Finish":"Finish Measuring"
        finish.toolTip=finished ? "Ask again before building with this partial reading.":"Accept this reading as it is. You can resume the scan later."
        finish.isEnabled=finished || problem==nil
        note.textColor=problem==nil ? .labelColor:.systemRed
        if let problem {note.stringValue=problem}
        else if review.subset != nil {
            note.stringValue=finished ? "Ready to build. Unread patches stay out. You can still resume this scan.":"You can build now without the unread patches. Missing colors may reduce accuracy."
        }else if plan.individualCutOf>1 {
            note.stringValue="Choose a reading for each cut to build the full profile."
        }else if showsTable && !review.hasTarget {
            note.stringValue="No patch reference. The count covers this reading only."
        }else{note.stringValue=""}
        note.isHidden=note.stringValue.isEmpty
        if showsTable {reloadList(keepSelection:true)}
    }

    private func change(_ edit:(inout ProfilePatchSelection)->Void){
        do{
            try review.change(edit,save:save)
            refresh()
            NSAccessibility.post(element:titleField,notification:.valueChanged)
        }catch{window?.presentError(error)}
    }

    private func setupTable(){
        patchList.orientation = .vertical;patchList.alignment = .leading;patchList.spacing=8
        func full(_ item:NSView){
            patchList.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo:patchList.widthAnchor).isActive=true
        }
        let heading=inspectorHeading(review.rows.isEmpty ? "Omit patches":"Omit rows or patches")
        heading.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
        for button in [omit,restore,restoreAll] {button.controlSize = .small}
        let tools=workStack([heading,NSView(),omit,restore,restoreAll])
        full(tools)
        comparison.font = .preferredFont(forTextStyle:.callout)
        comparison.textColor = .secondaryLabelColor
        full(comparison)
        mode.selectedSegment=review.rows.isEmpty ? 1:0
        mode.setEnabled(!review.rows.isEmpty,forSegment:0)
        mode.target=self;mode.action=#selector(modeChanged)
        mode.setAccessibilityLabel("Group patches by")
        filter.addItems(withTitles:["All","Omitted","Unread"])
        filter.setAccessibilityLabel("Show patches")
        filter.target=self;filter.action=#selector(filterChanged)
        search.placeholderString="Row, patch or sample ID"
        search.setAccessibilityLabel("Search by row, patch or sample ID")
        search.delegate=self
        search.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        search.setContentHuggingPriority(.defaultLow,for:.horizontal)
        full(workStack([mode,filter,search]))
        let scroller=NSScrollView()
        scroller.hasVerticalScroller=true;scroller.autohidesScrollers=true
        scroller.borderType = .bezelBorder
        table.style = .fullWidth
        table.intercellSpacing=NSSize(width:8,height:2)
        table.usesAlternatingRowBackgroundColors=true
        table.allowsMultipleSelection=true;table.allowsColumnReordering=false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        for (key,name,width) in [("keep","Keep",42),("name","Row",56),("colors","Measured colors",160),
                                 ("estimate","Estimated Lab",160),("mean","Mean ΔE00",90),("delta","Max ΔE00",118),("usage","In profile",81)] {
            let column=NSTableColumn(identifier:.init(key))
            column.title=name;column.width=CGFloat(width)
            let flexible=key=="colors" || key=="estimate"
            column.resizingMask=flexible ? [.autoresizingMask]:[]
            column.minWidth=flexible || key=="delta" ? 64:CGFloat(width)
            if key=="name" || key=="delta" || key=="mean" {
                column.sortDescriptorPrototype=NSSortDescriptor(key:key,ascending:key=="name")
            }
            table.addTableColumn(column)
        }
        table.setAccessibilityLabel("Profile patch selection")
        table.delegate=self;table.dataSource=self
        scroller.documentView=table
        full(scroller)
        scroller.setContentHuggingPriority(.defaultLow,for:.vertical)
        scroller.heightAnchor.constraint(greaterThanOrEqualToConstant:156).isActive=true
        empty.textColor = .secondaryLabelColor
        scroller.addSubview(empty);empty.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([empty.centerXAnchor.constraint(equalTo:scroller.centerXAnchor),empty.centerYAnchor.constraint(equalTo:scroller.centerYAnchor)])
        configureColumns()
    }

    private func configureColumns(){
        func column(_ key:String)->NSTableColumn {table.tableColumn(withIdentifier:.init(key))!}
        let rows=showingRows
        table.rowHeight=rows ? 28:36
        column("name").title=rows ? "Row":"Patch"
        column("name").headerToolTip="Sort by print order"
        column("colors").title=rows ? "Measured colors":"Measured Lab"
        column("estimate").isHidden=rows || !hasDifferences
        if !rows {column("estimate").width=column("colors").width}
        column("mean").isHidden = !rows || !hasDifferences
        column("mean").headerToolTip="Mean ΔE00 across all readings with a chart estimate, including omitted patches"
        column("delta").isHidden = !hasDifferences
        column("delta").title=rows ? "Max ΔE00":"ΔE00"
        column("delta").width=rows ? 118:72
        column("delta").headerToolTip=rows ? "Largest ΔE00 in each row, including omitted readings. Click the patch label to see its reading.":"CIEDE2000 difference between the measured color and the chart estimate"
        column("usage").title=rows ? "In profile":"Role"
        if hasDifferences {
            comparisonHint=rows
                ? "Point to a color for ΔE00 vs. the chart estimate. Click to omit or restore it."
                : "ΔE00 compares each reading with its chart estimate. Check the print before omitting a patch."
        }else{
            comparisonHint=review.hasTarget
                ? "ΔE00 is unavailable. This chart has no usable color estimates for the measured patches."
                : "Choose the matching TI2 patch reference to compare readings with chart estimates in ΔE00."
        }
        comparison.maximumNumberOfLines=rows && hasDifferences ? 1:0
        comparison.lineBreakMode=rows && hasDifferences ? .byTruncatingTail:.byWordWrapping
        table.sizeToFit()
    }

    private func preview(_ text:String?){
        comparison.stringValue=text ?? comparisonHint
        comparison.textColor=text==nil ? .secondaryLabelColor:.labelColor
    }

    @objc private func modeChanged(){
        configureColumns()
        if table.sortDescriptors.isEmpty {reloadList(keepSelection:false)}
        else{
            table.deselectAll(nil)
            table.sortDescriptors=[]
        }
    }

    @objc private func filterChanged(){reloadList(keepSelection:false)}
    func controlTextDidChange(_ obj:Notification){filterChanged()}

    private func reloadList(keepSelection:Bool){
        preview(nil)
        let prior=keepSelection ? Set(table.selectedRowIndexes.compactMap{visible.indices.contains($0) ? visible[$0].patches.first:nil}):[]
        let query=search.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let filterIndex=filter.indexOfSelectedItem
        let patches=review.patches,omitted=review.selection.omitted
        let entries=showingRows ? review.rows:patches.indices.map{i in
            ProfilePatchReview.Row(patches[i].label,[i],in:patches)
        }
        visible=entries.filter{row in
            let rowMatch=query.isEmpty || row.label.localizedCaseInsensitiveContains(query)
            return row.patches.contains{index in
                let patch=patches[index]
                if filterIndex==1,patch.source.map(omitted.contains) != true {return false}
                if filterIndex==2,patch.source != nil {return false}
                return rowMatch || patch.id==query || patch.location.localizedCaseInsensitiveContains(query)
            }
        }
        if let sort=table.sortDescriptors.first {
            func value(_ item:ProfilePatchReview.Row)->Double? {
                switch sort.key {
                case "mean":return item.mean
                case "delta":return item.maximum?.delta
                default:return Double(item.patches[0])
                }
            }
            visible.sort{a,b in
                let x=value(a),y=value(b)
                if x==y {return a.patches[0]<b.patches[0]}
                guard let x,let y else{return x != nil}
                return sort.ascending ? x<y:x>y
            }
        }
        table.reloadData()
        let selected=IndexSet(visible.indices.filter{prior.contains(visible[$0].patches[0])})
        table.selectRowIndexes(selected,byExtendingSelection:false)
        if !keepSelection,!visible.isEmpty {table.scrollRowToVisible(0)}
        empty.stringValue=query.isEmpty && filterIndex==1 ? "No omitted patches":query.isEmpty && filterIndex==2 ? "No unread patches":"No matches"
        empty.isHidden = !visible.isEmpty
        restoreAll.isEnabled = !omitted.isEmpty
        updateActions()
    }

    func tableView(_ tableView:NSTableView,sortDescriptorsDidChange oldDescriptors:[NSSortDescriptor]){
        reloadList(keepSelection:true)
        if table.selectedRow>=0 {table.scrollRowToVisible(table.selectedRow)}
        else if !visible.isEmpty {table.scrollRowToVisible(0)}
    }

    private func showPatch(_ index:Int){
        mode.selectedSegment=1
        search.stringValue=""
        filter.selectItem(at:0)
        modeChanged()
        table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
        table.scroll(NSPoint(x:0,y:table.rect(ofRow:index).midY-table.visibleRect.height/2))
        window?.makeFirstResponder(table)
    }

    private var selection:Set<Int> {
        var indices=Set<Int>()
        for row in table.selectedRowIndexes where visible.indices.contains(row) {
            for i in visible[row].patches {if let source=review.patches[i].source {indices.insert(source)}}
        }
        return indices
    }

    func tableViewSelectionDidChange(_ notification:Notification){updateActions()}
    private func updateActions(){
        let selected=selection
        omit.isEnabled = !selected.isSubset(of:review.selection.omitted)
        restore.isEnabled = !selected.isDisjoint(with:review.selection.omitted)
    }
    private func editSelected(omitting:Bool){
        let selected=selection
        change{if omitting {$0.omitted.formUnion(selected)}else{$0.omitted.subtract(selected)}}
    }

    func numberOfRows(in tableView:NSTableView)->Int {visible.count}
    @objc private func toggle(_ button:NSButton){
        guard visible.indices.contains(button.tag) else{return}
        let sources=visible[button.tag].patches.compactMap{review.patches[$0].source}
        let omit=sources.allSatisfy{!review.selection.omitted.contains($0)}
        change{if omit {$0.omitted.formUnion(sources)}else{$0.omitted.subtract(sources)}}
    }

    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
        guard visible.indices.contains(row),let column=tableColumn else{return nil}
        let entry=visible[row],indices=entry.patches
        let sources=indices.compactMap{review.patches[$0].source}
        let omitted=review.selection.omitted
        let kept=sources.filter{!omitted.contains($0)}
        let inFit=kept.filter{review.plan.roles[$0] == .fit}.count
        let name=(showingRows ? "Row ":"Patch ")+entry.label
        func text(_ value:String,secondary:Bool=false)->NSTextField {
            let field=NSTextField(labelWithString:value)
            field.lineBreakMode = .byTruncatingTail
            field.textColor=secondary ? .secondaryLabelColor:.labelColor
            field.toolTip=value
            return field
        }
        var digits:NSFont {.monospacedDigitSystemFont(ofSize:NSFont.systemFontSize,weight:.medium)}
        func valueCell(_ value:String,secondary:Bool=false,numeric:Bool=false)->SwatchCell {
            let cell=SwatchCell.render(in:tableView,text:value,color:nil,hint:value,
                                       font:numeric ? digits:.systemFont(ofSize:NSFont.systemFontSize),alignment:numeric ? .right:.left)
            cell.textField?.textColor=secondary ? .secondaryLabelColor:.labelColor
            cell.setAccessibilityLabel(nil)
            return cell
        }
        func unavailable()->SwatchCell {
            let field=valueCell("—",secondary:true)
            let reason=sources.isEmpty ? "Unread":"No chart estimate"
            field.toolTip=reason
            field.setAccessibilityLabel(reason)
            return field
        }
        let patch=review.patches[indices[0]]
        switch column.identifier.rawValue {
        case "keep":
            let box=NSButton(checkboxWithTitle:"",target:self,action:#selector(toggle(_:)))
            box.tag=row;box.isEnabled = !sources.isEmpty
            box.allowsMixedState=true
            box.state=kept.isEmpty ? .off:(kept.count==sources.count ? .on:.mixed)
            box.setAccessibilityLabel("Keep "+name)
            box.toolTip=sources.isEmpty ? "Unread":kept.count==sources.count ? "Omit "+name:"Restore "+name
            return box
        case "name":
            guard !showingRows,!patch.location.isEmpty else{return valueCell(entry.label)}
            let title=text(entry.label)
            let id=text("#"+patch.id,secondary:true)
            id.font = .preferredFont(forTextStyle:.caption1)
            let names=workStack([title,id],vertical:true);names.spacing=0
            return workStack([names])
        case "mean":
            guard let mean=entry.mean else{return unavailable()}
            let field=valueCell(String(format:"%.3f",mean),numeric:true)
            let count=indices.filter{review.patches[$0].delta != nil}.count
            field.toolTip="Mean ΔE00 for \(count) of \(indices.count) patches in row "+entry.label
            return field
        case "delta":
            guard let peak=entry.maximum else{return unavailable()}
            let value=String(format:"%.3f",peak.delta)
            guard showingRows else{return valueCell(value,numeric:true)}
            let field=text(value)
            field.font=digits;field.alignment = .right
            let label=review.patches[peak.index].label
            let link=WorkButton(label){[weak self] in self?.showPatch(peak.index)}
            link.isBordered=false;link.contentTintColor = .linkColor
            link.alignment = .left
            field.widthAnchor.constraint(equalToConstant:57).isActive=true
            link.toolTip="Show patch "+label+" in Patches"
            link.setAccessibilityLabel("Show patch "+label+", largest difference in row "+entry.label)
            link.widthAnchor.constraint(equalToConstant:51).isActive=true
            return workStack([field,link])
        case "colors","estimate":
            let expected=column.identifier.rawValue=="estimate"
            func color(_ source:Int)->NSColor? {
                if let color=swatches[source] {return color}
                let lab=review.samples[source].lab
                let color=TableColorSpace.lab(.d50).color([lab.l,lab.a,lab.b])
                swatches[source]=color
                return color
            }
            let strip=MeasuredStrip()
            if expected {
                guard let lab=patch.estimate else{return unavailable()}
                strip.items=[.init(color:TableColorSpace.lab(.d50).color([lab.l,lab.a,lab.b]),omitted:false,label:"Chart estimate · "+lab.label)]
                strip.setAccessibilityLabel("Chart estimate for "+patch.label)
            }else{
                strip.items=indices.map{index in
                    let patch=review.patches[index]
                    guard let source=patch.source else{return .init(color:nil,omitted:false,label:patch.label+" · Unread")}
                    let out=omitted.contains(source)
                    var label=patch.label+(out ? " · Omitted":"")
                    if let delta=patch.delta,let estimate=patch.estimate {
                        label+=String(format:"   %.3f ΔE00",delta)+"     Measured Lab  "+review.samples[source].lab.label+"     Chart Lab  "+estimate.label
                    }else{label+=" · No chart estimate"}
                    return .init(color:color(source),omitted:out,label:label)
                }
                strip.setAccessibilityLabel(name+" · \(sources.count) measured · \(sources.count-kept.count) omitted")
                strip.toggle={[weak self] offset in
                    guard let self,let source=self.review.patches[indices[offset]].source else{return}
                    self.change{if !$0.omitted.insert(source).inserted {$0.omitted.remove(source)}}
                }
                if showingRows {
                    if hasDifferences {strip.track{[weak self] text in self?.preview(text)}}
                    return strip
                }
            }
            let lab=expected ? patch.estimate:patch.source.map{review.samples[$0].lab}
            let info=text(lab.map{String(format:"%.1f  %.1f  %.1f",$0.l,$0.a,$0.b)} ?? "Unread")
            info.font = .monospacedDigitSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular)
            info.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            strip.widthAnchor.constraint(equalToConstant:24).isActive=true
            strip.heightAnchor.constraint(equalToConstant:24).isActive=true
            let pair=workStack([strip,info]);pair.spacing=5
            return pair
        default:
            if sources.isEmpty {return valueCell("Unread",secondary:true)}
            if kept.isEmpty {return valueCell("Omitted",secondary:true)}
            if showingRows {
                return valueCell("\(inFit) of \(indices.count)")
            }
            switch review.plan.roles[kept[0]] {
            case .fit:return valueCell(review.channels.isDeviceWhite(review.samples[kept[0]].rgb.map(review.plan.precision.delivered)) ? "Paper white":"Fit")
            case .holdout:return valueCell("Held out")
            case .control:return valueCell("Control")
            case .diagnostic:return valueCell("Diagnostic")
            case .omitted:return valueCell("Omitted",secondary:true)
            }
        }
    }
}

private final class MeasuredStrip:NSView {
    struct Item {let color:NSColor?,omitted:Bool,label:String}
    var items=[Item]()
    var toggle:((Int)->Void)?
    private var width:CGFloat {min(64,bounds.width/CGFloat(max(items.count,1)))}
    private func index(_ point:NSPoint)->Int? {
        guard width>0,bounds.contains(point) else{return nil}
        let i=Int(point.x/width)
        return items.indices.contains(i) ? i:nil
    }
    private var preview:((String?)->Void)?
    func track(_ action:@escaping(String?)->Void){
        preview=action
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseMoved,.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil))
    }
    override func mouseEntered(with event:NSEvent){mouseMoved(with:event)}
    override func mouseExited(with event:NSEvent){preview?(nil)}
    override func mouseMoved(with event:NSEvent){
        let i=index(convert(event.locationInWindow,from:nil))
        preview?(i.map{items[$0].label})
    }
    override func hitTest(_ point:NSPoint)->NSView? {
        guard toggle != nil,index(convert(point,from:superview)) != nil else{return nil}
        return super.hitTest(point)
    }
    override func mouseDown(with event:NSEvent){
        if let i=index(convert(event.locationInWindow,from:nil)){toggle?(i)}
    }
    override func resetCursorRects(){
        super.resetCursorRects()
        removeAllToolTips()
        for i in items.indices {
            let rect=NSRect(x:CGFloat(i)*width,y:0,width:width,height:bounds.height)
            if toggle != nil,items[i].color != nil {addCursorRect(rect,cursor:.pointingHand)}
            addToolTip(rect,owner:self,userData:nil)
        }
    }
    @objc func view(_ view:NSView,stringForToolTip tag:NSView.ToolTipTag,point:NSPoint,userData:UnsafeMutableRawPointer?)->String {
        index(point).map{items[$0].label} ?? ""
    }
    override func draw(_ dirtyRect:NSRect){
        let step=width
        for (i,item) in items.enumerated(){
            let rect=NSRect(x:CGFloat(i)*step,y:0,width:step,height:bounds.height).insetBy(dx:min(1,step/8),dy:3)
            guard dirtyRect.intersects(rect) else{continue}
            let path=NSBezierPath(roundedRect:rect,xRadius:2,yRadius:2)
            if let color=item.color {
                color.withAlphaComponent(item.omitted ? 0.25:1).setFill()
                path.fill()
            }
            NSColor.separatorColor.setStroke();path.stroke()
            if item.omitted || item.color==nil {
                let line=NSBezierPath()
                if item.omitted {
                    line.move(to:NSPoint(x:rect.minX,y:rect.minY));line.line(to:NSPoint(x:rect.maxX,y:rect.maxY))
                }else{
                    line.move(to:NSPoint(x:rect.minX+2,y:rect.midY));line.line(to:NSPoint(x:rect.maxX-2,y:rect.midY))
                }
                NSColor.secondaryLabelColor.setStroke();line.lineWidth=1.5;line.stroke()
            }
        }
    }
}
