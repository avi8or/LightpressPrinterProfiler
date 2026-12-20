import AppKit

extension SavedChartRecipes {
    func joiningCuts(from designs:[ImportedTargetDesign])throws->Self {
        guard cuts==nil else{return self}
        let match=designs.first{design in
            guard design.file.digest==digest,design.file.name==name else{return false}
            guard let inventory=splitInventory else{return fileID==nil || design.file.id==fileID}
            return design.companions.contains{$0.0.name=="SHA256SUMS" && $0.0.digest==inventory}
        }
        let missing=WorkError("Restore both cuts of this target with the original patch-roles.csv and SHA256SUMS files.")
        guard let match,try JoinedCutBundle.names(in:match).count>1 else{
            if splitInventory != nil || match==nil && ["-full.ti2","-final.ti2"].contains(where:name.hasSuffix) {throw missing}
            return self
        }
        let bundle=try JoinedCutBundle(match)
        guard splitInventory.map({$0==bundle.inventorySHA256}) ?? true,
              bundle.names.count==2,let full=bundle.names.first(where:{$0.hasSuffix("-full")}),
              bundle.names.contains(String(full.dropLast(5))+"-final"),
              bundle.targets[(name as NSString).deletingPathExtension]==digest else{throw missing}
        let base=String(full.dropLast(5))
        var calibration:[RGBPrintCalibration]?
        let charts=try [full,base+"-final"].map{stem->SavedChartRecipes in
            guard let source=try bundle.sources(for:stem,in:designs).first else{throw missing}
            let tables=try WorkTable.read(source.url)
            let chart=try SavedChartRecipes(source,reference:tables)
            guard chart.purpose==nil,chart.whitePoint==whitePoint,chart.name != name || chart.rows==rows else{throw missing}
            let curves=try tables.filter{$0.kind=="CAL"}.map{try RGBPrintCalibration(table:$0)}
            guard curves.count<=1,calibration==nil || calibration==curves else{
                throw WorkError("The cuts have different printer calibrations. Restore both references from the same target.")
            }
            calibration=curves
            return chart
        }
        let whole=try Self(cuts:charts,name:base,inventory:bundle.inventorySHA256)
        guard whole.valid else{throw WorkError("The combined target needs at most 100,000 patches with distinct IDs.")}
        return whole
    }
}

extension PatchSource {
    static func extending(_ selected:SavedChartRecipes,from designs:[ImportedTargetDesign])throws->PatchSource {
        let whole=try selected.joiningCuts(from:designs)
        guard whole.canExtend else{throw WorkError(whole.extensionHelp)}
        return try frozen(whole)
    }

    static func frozen(_ chart:SavedChartRecipes)throws->PatchSource {
        guard chart.splitInventory==nil || chart.cuts != nil else{
            throw WorkError("This draft contains only one cut. In Target Layout, choose Start with → Saved patches… and select either cut to restore the whole roll.")
        }
        guard chart.valid else{throw WorkError("Restore the original RGB reference and patch roles before reusing this target.")}
        let fitting=Set(chart.rows.filter(\.isBuildPatch).map(\.id))
        for row in chart.rows where row.role.lowercased().hasPrefix("repeat of ") {
            guard fitting.contains(String(row.role.dropFirst(10))) else {
                throw WorkError("Patch \(row.id) repeats a missing build patch. Restore the complete target or add only its build patches.")
            }
        }
        return PatchSource(name:chart.name,kind:.frozen,rows:chart.rows.map{$0.sourceRow()},saved:chart)
    }
}

extension SavedChartRecipes.Row {
    var isBuildPatch:Bool {(try? ChartPatchRole(manifestValue:role)) == .fit}
    fileprivate func sourceRow(id:String=UUID().uuidString)->PatchSourceRow {
        PatchSourceRow(id:id,rgb:normalized,originalID:self.id,tokens:rgb,xyz:xyz,role:role)
    }
}

extension SavedChartRecipes {
    // Legacy cuts can reuse SAMPLE_ID, so only colliding keys need a cut prefix
    fileprivate init(cuts:[Self],name:String,inventory:String)throws {
        self.name=name;digest=inventory;whitePoint=cuts[0].whitePoint
        self.cuts=cuts.map{Cut(name:$0.name,digest:$0.digest,ids:$0.rows.map(\.id),roles:$0.rows.map(\.role),fileID:$0.fileID)}
        let originals=cuts.flatMap(\.rows)
        let byID=Dictionary(grouping:originals.indices,by:{originals[$0].id})
        func key(_ i:Int)->String {
            let id=originals[i].id
            return byID[id]?.count==1 ? id:"\(i<cuts[0].rows.count ? 1:2)/"+id
        }
        rows=try originals.enumerated().map{i,row in
            var role=row.role
            if role.lowercased().hasPrefix("repeat of ") {
                let id=String(role.dropFirst(10))
                let matches=(byID[id] ?? []).filter{originals[$0].isBuildPatch && originals[$0].normalized==row.normalized}
                guard matches.count==1 else{throw WorkError("Patch \(row.id) has no unique matching original across these cuts. Add only the saved build patches instead.")}
                if key(matches[0]) != id {role="repeat of "+key(matches[0])}
            }
            return Row(id:key(i),rgb:row.rgb,xyz:row.xyz,role:role)
        }
    }

    // Offline edits need the full catalog, including unselected rows
    func subset(_ ids:Set<String>,name:String,editing:PatchSource?)throws->PatchSource {
        var existing=[String:String]()
        if let editing,editing.saved?.digest==digest {
            for row in editing.rows {if let key=row.originalID {existing[key]=row.id}}
        }
        let selected=rows.filter{ids.contains($0.id) && $0.isBuildPatch}
        guard !selected.isEmpty,selected.count==ids.count else{throw WorkError("Select one or more build patches from this target.")}
        let added=selected.map{$0.sourceRow(id:existing[$0.id] ?? UUID().uuidString)}
        return PatchSource(id:editing?.id ?? UUID().uuidString,name:name,kind:.saved,rows:added,saved:self)
    }

    static func verified(_ design:ImportedTargetDesign,revision:String?,progress:Progress)throws->Self {
        let assets=design.companions
        let names=Set(assets.map{$0.0.name})
        guard names.count==assets.count else{throw WorkError("This target has conflicting attachments. Choose a single saved revision.")}
        let sums=assets.first{$0.0.name=="SHA256SUMS"}
        let hashes=try sums.map{try ChartAssets.manifestHashes($0.1)} ?? [:]
        guard sums==nil || hashes[design.file.name]==design.file.digest && design.file.digest != nil else{
            throw WorkError("Restore the TI2 that matches this target’s SHA256SUMS file.")
        }
        if !names.contains("patch-roles.csv"),design.requiresRoles || names.contains("preset.json") || hashes["patch-roles.csv"] != nil {
            throw WorkError("Locate patch-roles.csv in the saved target folder before adding patches.")
        }
        let expected=Set(hashes.keys).intersection(ChartAssets.sidecars)
        let missing=expected.subtracting(names).union(design.printFiles.names.filter{!names.contains($0)})
        if !missing.isEmpty {throw WorkError("Restore the missing files for this target. "+missing.sorted().joined(separator:", "))}
        var condition:[String:String]?
        for (file,url) in assets {
            guard let digest=file.digest,(sums==nil || file.name=="SHA256SUMS" || hashes[file.name]==digest),
                  try OpenWork.stream(url,progress:progress).digest==digest else{
                throw WorkError("“\(file.name)” doesn’t match the saved target. Locate the original in Manage Files.")
            }
            if file.name=="print-condition.json" {condition=try readRecord([String:String].self,at:url)}
        }
        var chart=try Self(design)
        chart.revision=revision;chart.condition=condition
        return chart
    }
}

enum PatchSourcePicker {
    static func saved(in window:NSWindow,current:ProfileProject?,projects:[ProfileProject],
                      load:@escaping(ProfileProject)->[ImportedTargetDesign],editing:PatchSource?=nil,apply:@escaping(PatchSource)->Void) {
        let picker=SavedPatchPicker(editing:editing,load:load)
        picker.open(in:window,current:current,projects:projects,apply:apply)
    }

    static func custom(in window:NSWindow,editing:PatchSource?=nil,selected:Int?=nil,apply:@escaping(PatchSource)->Void) {
        let editor=CustomPatchEditor()
        editor.open(in:window,editing:editing,selected:selected,apply:apply)
    }
}

private final class SavedPatchPicker:NSObject {
    private let panel=NSPanel(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
    private let editing:PatchSource?,load:(ProfileProject)->[ImportedTargetDesign]
    private let chart=LivePopUpButton(),name=LiveTextField(),details=NSTextField(wrappingLabelWithString:"")
    private let slot=NSView(),status=NSTextField(wrappingLabelWithString:"")
    private let confirm=NSButton(title:"Review Paper Use…",target:nil,action:nil)
    private lazy var scope=NSSegmentedControl(labels:["Build patches","Excluded"],trackingMode:.selectOne,target:self,action:#selector(showRows))
    private lazy var all=WorkButton("Select All Build Patches"){[weak self] in self?.grid?.table.selectAll(nil)}
    private var progress:Progress?,catalog:SavedChartRecipes?,grid:WorkGrid?
    private var included=Set<String>()

    init(editing:PatchSource?,load:@escaping(ProfileProject)->[ImportedTargetDesign]) {
        self.editing=editing;self.load=load
    }

    func open(in window:NSWindow,current:ProfileProject?,projects:[ProfileProject],apply:@escaping(PatchSource)->Void) {
        panel.title="Saved Patch Set"
        let title=inspectorHeading(panel.title)
        let others=projects.filter{$0.id != current?.id && $0.unfiled != true}
        let choices=[current].compactMap{$0}+others
        let browse=NSPopUpButton(frame:.zero,pullsDown:true)
        browse.addItem(withTitle:"Add from Another Project…")
        for p in choices {browse.menu?.addItem(RowCommand(p.title){[weak self] in self?.browse(p)})}
        browse.isEnabled = !others.isEmpty
        browse.toolTip=others.isEmpty ? "Open another project to browse its targets here.":nil
        chart.cell?.lineBreakMode = .byTruncatingMiddle;chart.setAccessibilityLabel("Saved target and revision")
        chart.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        name.setAccessibilityLabel("Source name");name.changed={[weak self] _ in self?.update()}
        details.font = .preferredFont(forTextStyle:.callout);details.maximumNumberOfLines=3;details.lineBreakMode = .byTruncatingTail
        scope.setAccessibilityLabel("Patch purpose")
        confirm.target=self;confirm.action=#selector(accept);confirm.keyEquivalent="\r"
        let cancel=WorkButton("Cancel"){[weak self] in guard let self else{return};panel.sheetParent?.endSheet(panel,returnCode:.cancel)}
        cancel.keyEquivalent="\u{1b}"
        let heading=workStack([title,NSView(),browse])
        let choose=workStack([label("Chart"),chart])
        let source=workStack([label("Source name"),name])
        let options=workStack([scope,NSView(),all])
        status.font = .preferredFont(forTextStyle:.callout);status.maximumNumberOfLines=3
        let footer=workStack([status,NSView(),cancel,confirm])
        let body=workStack([heading,choose,details,source,options,slot,footer],vertical:true)
        body.edgeInsets = .init(top:16,left:20,bottom:16,right:20)
        panel.contentView=body
        for view in body.arrangedSubviews {view.widthAnchor.constraint(equalTo:body.widthAnchor,constant:-40).isActive=true}
        slot.heightAnchor.constraint(greaterThanOrEqualToConstant:96).isActive=true
        if let saved=editing?.saved {
            choose.isHidden=true;browse.isHidden=true
            display(saved,project:nil,hasRoles:true)
        }else if let current {self.browse(current)}
        else {clear("Choose a project with a saved target.")}
        panel.contentMinSize=NSSize(width:570,height:405)
        panel.fitOpeningContent(NSSize(width:710,height:510),relativeTo:window)
        window.beginSheet(panel){[self] response in
            progress?.cancel()
            if response == .OK,let result {apply(result)}
        }
    }

    private func browse(_ project:ProfileProject) {
        let targets=load(project),groups=project.availableTargetGroups
        let revisions=targets.map{source->String? in
            guard let index=project.targets.firstIndex(where:{$0.standardizedFileURL.path==source.url.deletingLastPathComponent().standardizedFileURL.path}),
                  let group=groups.first(where:{$0.revisions[index] != nil}),let n=group.revisions[index] else{return nil}
            return group.name+" · revision "+String(n)
        }
        chart.removeAllItems()
        for (i,target) in targets.enumerated() {
            let title=[target.file.name,revisions[i]].compactMap{$0}.joined(separator:" · ")
            chart.menu?.addItem(withTitle:title,action:nil,keyEquivalent:"").toolTip=title
        }
        chart.isEnabled = !targets.isEmpty
        guard !targets.isEmpty else{clear("“\(project.title)” has no available targets. Choose another project or locate the original in Manage Files.");return}
        chart.selectItem(at:targets.firstIndex{$0.file.digest==project.activeTarget} ?? 0)
        chart.changed={[weak self] in
            guard let self,targets.indices.contains(chart.indexOfSelectedItem) else{return}
            let i=chart.indexOfSelectedItem,target=targets[i],revision=revisions[i],title=project.title
            clear("Checking the TI2 and its companion files…")
            let task=Progress(totalUnitCount:-1);progress=task
            DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                let result=Result{try SavedChartRecipes.verified(target,revision:revision,progress:task)}
                DispatchQueue.main.async{[weak self] in
                    guard let self,!task.isCancelled,progress === task else{return}
                    switch result {
                    case .success(let verified):display(verified,project:title,hasRoles:target.companions.contains{$0.0.name=="patch-roles.csv"})
                    case .failure(let error):clear(failureDetail(error,at:target.url))
                    }
                }
            }
        }
        chart.changed?()
    }

    private func clear(_ message:String) {
        progress?.cancel();catalog=nil;included=[];grid?.removeFromSuperview();grid=nil
        name.stringValue="";name.isEnabled=false;all.isEnabled=false;scope.isEnabled=false;confirm.isEnabled=false
        status.stringValue="";details.stringValue=message;details.toolTip=message
    }

    private func display(_ saved:SavedChartRecipes,project:String?,hasRoles:Bool) {
        catalog=saved;name.stringValue=editing?.name ?? saved.name;name.isEnabled=true
        let settings=ProjectRelationships.settings(saved.condition ?? [:]).map{$0+" · "+$1}
        let origin=[project,saved.revision ?? "Revision unknown",settings.isEmpty ? "Print condition unknown":settings.joined(separator:"  ·  ")]
        let counts=Dictionary(grouping:saved.rows,by:{try? ChartPatchRole(manifestValue:$0.role)}).mapValues(\.count)
        let controls=counts[.control] ?? 0
        let controlLabel=controls==1 ? "repeat or control":"repeats or controls"
        var roles="\(counts[.fit] ?? 0) build  ·  \(counts[.holdout] ?? 0) validation  ·  \(controls) \(controlLabel)  ·  \(counts[.diagnostic] ?? 0) diagnostic"
        if !hasRoles {roles+="  ·  No role file. Treating all rows as build patches."}
        details.stringValue=roles+"\n"+origin.compactMap{$0}.joined(separator:"  ·  ")
        details.toolTip=details.stringValue
        included=Set(editing?.rows.compactMap(\.originalID) ?? saved.rows.filter(\.isBuildPatch).map(\.id))
        scope.isEnabled=true;scope.selectedSegment=counts[.fit]==nil ? 1:0;showRows()
    }

    @objc private func showRows() {
        guard let catalog else{return}
        let eligible=scope.selectedSegment==0
        let rows=catalog.rows.filter{$0.isBuildPatch==eligible}
        grid?.removeFromSuperview()
        let values=rows.map{[$0.id,$0.role]+$0.rgb}
        let list=WorkGrid(["ID","Purpose","Red (%)","Green (%)","Blue (%)"],values,title:eligible ? "Saved build patches":"Excluded saved patches")
        grid=list;slot.addSubview(list);list.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([list.leadingAnchor.constraint(equalTo:slot.leadingAnchor),list.trailingAnchor.constraint(equalTo:slot.trailingAnchor),
            list.topAnchor.constraint(equalTo:slot.topAnchor),list.bottomAnchor.constraint(equalTo:slot.bottomAnchor)])
        list.layoutSubtreeIfNeeded();list.fillWidth()
        let table=list.table
        table.allowsMultipleSelection=true
        all.isEnabled=eligible && !rows.isEmpty
        if eligible {
            let indices=IndexSet(rows.indices.filter{included.contains(rows[table.sourceRow($0)].id)})
            table.selectRowIndexes(indices,byExtendingSelection:false)
            list.selectionChanged={[weak self,weak table] in
                guard let self,let table else{return}
                included=Set(table.selectedRowIndexes.map{rows[table.sourceRow($0)].id})
                update()
            }
        }
        update()
    }

    private var result:PatchSource?
    private var title:String {name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)}
    private func update() {
        confirm.isEnabled = !included.isEmpty && !title.isEmpty && catalog != nil
        if title.isEmpty {status.stringValue="Enter a source name."}
        else if included.isEmpty && catalog?.rows.contains(where:\.isBuildPatch)==false {status.stringValue="This target has no build patches. Choose another chart."}
        else if scope.selectedSegment==1 {status.stringValue="These patches stay out of the build. \(included.count) selected for the draft."}
        else {status.stringValue="\(included.count) selected. Command-click to add or remove rows."}
    }
    @objc private func accept() {
        do{
            result=try catalog?.subset(included,name:title,editing:editing)
            if result != nil {panel.sheetParent?.endSheet(panel,returnCode:.OK)}
        }catch{status.stringValue=failureDetail(error)}
    }
}

struct DevicePatchEntry {
    let id:String
    var fields:[String]
    init(_ prior:PatchSourceRow?=nil) {
        id=prior?.id ?? UUID().uuidString
        fields=[prior?.name ?? ""]+(prior?.preview.map(String.init) ?? ["","",""])
    }
    var accepted:PatchSourceRow? {
        let values=fields.dropFirst().compactMap(Int.init)
        guard values.count==3,values.allSatisfy({(0...255).contains($0)}) else{return nil}
        let title=fields[0].trimmingCharacters(in:.whitespacesAndNewlines)
        return PatchSourceRow(id:id,rgb:values.map{Double($0)/255},name:title.isEmpty ? nil:title)
    }
}

private final class CustomPatchEditor:NSObject,NSTableViewDataSource,NSTableViewDelegate,NSTextFieldDelegate {
    private var rows=[DevicePatchEntry](),invalid=IndexSet()
    private let panel=NSPanel(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
    private let table=StationarySelectionTable(),name=LiveTextField(),status=NSTextField(wrappingLabelWithString:"")
    private let add=NSButton(title:"Add Row",target:nil,action:nil),remove=NSButton(title:"Remove Row",target:nil,action:nil)
    private let confirm=NSButton(title:"Review Paper Use…",target:nil,action:nil)

    func open(in window:NSWindow,editing:PatchSource?,selected:Int?,apply:@escaping(PatchSource)->Void) {
        rows=editing?.rows.map{DevicePatchEntry($0)} ?? [DevicePatchEntry()]
        if editing==nil {invalid.insert(0)}
        panel.title="Custom RGB";name.stringValue=editing?.name ?? panel.title
        name.setAccessibilityLabel("Source name");name.changed={[weak self] _ in self?.update()}
        table.style = .fullWidth;table.rowHeight=32;table.intercellSpacing=NSSize(width:6,height:0)
        table.allowsColumnReordering=false;table.usesAlternatingRowBackgroundColors=true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (i,title) in ["Patch name","Red","Green","Blue"].enumerated() {
            let col=NSTableColumn(identifier:.init(String(i)));col.title=title
            col.minWidth=i==0 ? 120:66;col.width=i==0 ? 256:85
            if i>0 {col.headerCell.alignment = .right}
            table.addTableColumn(col)
        }
        table.setAccessibilityLabel("Custom RGB patches");table.dataSource=self;table.delegate=self
        let scroll=NSScrollView();scroll.hasVerticalScroller=true;scroll.hasHorizontalScroller=true
        scroll.autohidesScrollers=true;scroll.documentView=table
        add.target=self;add.action=#selector(addRow)
        remove.target=self;remove.action=#selector(removeRow)
        confirm.target=self;confirm.action=#selector(accept);confirm.keyEquivalent="\r"
        let cancel=WorkButton("Cancel"){[weak self] in guard let self else{return};panel.sheetParent?.endSheet(panel,returnCode:.cancel)}
        cancel.keyEquivalent="\u{1b}"
        let source=workStack([label("Source name"),name])
        let tools=workStack([add,remove,NSView(),label("Device values from 0 to 255",12)])
        let footer=workStack([status,NSView(),cancel,confirm])
        status.font = .preferredFont(forTextStyle:.callout);status.maximumNumberOfLines=2
        let body=workStack([inspectorHeading(panel.title),source,tools,scroll,footer],vertical:true)
        body.edgeInsets = .init(top:16,left:20,bottom:16,right:20);panel.contentView=body
        for row in [source,tools,scroll,footer] {row.widthAnchor.constraint(equalTo:body.widthAnchor,constant:-40).isActive=true}
        panel.contentMinSize=NSSize(width:520,height:280)
        panel.fitOpeningContent(NSSize(width:600,height:390),relativeTo:window)
        table.reloadData();focus(selected ?? 0);update()
        window.beginSheet(panel){[self] response in
            guard response == .OK else{return}
            let accepted=rows.compactMap(\.accepted)
            guard accepted.count==rows.count,!accepted.isEmpty else{return}
            apply(PatchSource(id:editing?.id ?? UUID().uuidString,name:title,kind:.custom,rows:accepted))
        }
    }

    private var title:String {name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)}
    private func update() {
        add.isEnabled=rows.count<100_000;remove.isEnabled=rows.indices.contains(table.selectedRow)
        confirm.isEnabled = !rows.isEmpty && invalid.isEmpty && !title.isEmpty
        if title.isEmpty {status.stringValue="Enter a source name."}
        else if let i=invalid.first {status.stringValue="Row \(i+1) needs three whole numbers from 0 to 255."}
        else {status.stringValue=rows.isEmpty ? "Add a patch to continue.":"\(rows.count) "+(rows.count==1 ? "patch":"patches")}
    }
    private func focus(_ row:Int) {
        guard rows.indices.contains(row) else{return}
        table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false);table.scrollRowToVisible(row)
        if let cell=table.view(atColumn:1,row:row,makeIfNecessary:true) as? NSTableCellView {
            if panel.sheetParent==nil {panel.initialFirstResponder=cell.textField}
            else {panel.makeFirstResponder(cell.textField)}
        }
    }
    @objc private func accept() {if confirm.isEnabled {panel.sheetParent?.endSheet(panel,returnCode:.OK)}}
    @objc private func addRow() {
        panel.makeFirstResponder(table)
        invalid.insert(rows.count);rows.append(DevicePatchEntry())
        table.reloadData();focus(rows.count-1);update()
    }
    @objc private func removeRow() {
        let index=table.selectedRow
        guard rows.indices.contains(index) else{return}
        panel.makeFirstResponder(table);rows.remove(at:index)
        invalid.remove(index);invalid.shift(startingAt:index+1,by:-1)
        table.reloadData();focus(min(index,rows.count-1));update()
    }
    func numberOfRows(in tableView:NSTableView)->Int {rows.count}
    func tableViewSelectionDidChange(_ notification:Notification){update()}
    func controlTextDidBeginEditing(_ notification:Notification) {
        guard let field=notification.object as? LiveTextField else{return}
        table.selectRowIndexes(IndexSet(integer:field.tag),byExtendingSelection:false)
    }
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        guard let column,let i=Int(column.identifier.rawValue) else{return nil}
        let field=LiveTextField(string:rows[row].fields[i])
        field.tag=row;field.delegate=self
        field.setAccessibilityLabel("Row \(row+1), "+column.title+(i==0 ? "":", 0 to 255"))
        if i>0 {field.alignment = .right;field.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)}
        else {field.placeholderString="Optional"}
        field.changed={[weak self] text in
            guard let self else{return}
            rows[row].fields[i]=text
            if rows[row].accepted==nil {invalid.insert(row)}else{invalid.remove(row)}
            update()
        }
        let cell=NSTableCellView();cell.addSubview(field);cell.textField=field;field.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([field.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:2),field.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-2),
            field.centerYAnchor.constraint(equalTo:cell.centerYAnchor)])
        return cell
    }
}
