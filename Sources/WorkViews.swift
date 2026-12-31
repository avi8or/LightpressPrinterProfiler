import AppKit

class WorkButton:NSButton {
    private let perform:()->Void
    init(_ title:String,_ perform:@escaping ()->Void) {
        self.perform=perform;super.init(frame:.zero)
        self.title=title;font = .preferredFont(forTextStyle:.body);bezelStyle = .rounded;target=self;action=#selector(invoke)
    }
    @objc private func invoke(){perform()}
    override func accessibilityPerformPress()->Bool {
        guard isEnabled,!isHiddenOrHasHiddenAncestor,let window,window.attachedSheet==nil,let action else{return false}
        return sendAction(action,to:target)
    }
    required init?(coder:NSCoder){fatalError()}
}

func workStack(_ views:[NSView],vertical:Bool=false)->NSStackView {
    let s=NSStackView(views:views);s.orientation=vertical ? .vertical:.horizontal;s.alignment=vertical ? .leading:.centerY;s.spacing=8
    s.detachesHiddenViews=false;return s
}

func workActivity(_ message:String)->NSStackView {
    let indicator=NSProgressIndicator()
    indicator.style = .spinning;indicator.controlSize = .regular;indicator.isIndeterminate=true
    indicator.setAccessibilityElement(false);indicator.startAnimation(nil)
    return workStack([indicator,NSTextField(wrappingLabelWithString:message)])
}

func finderButton(_ url:URL,title:String="Show in Finder",compactFor role:String?=nil)->NSButton {
    let linked=LinkedAsset.id(at:url) != nil
    let missing=linked && !FileManager.default.fileExists(atPath:LinkedAsset.resolved(url).path)
    func showAction(_ button:NSButton) {
        let file=LinkedAsset.resolved(url)
        button.title=title
        button.toolTip=file.path
        button.setAccessibilityLabel(title+" · "+url.lastPathComponent)
        if let role,let glass=NSImage(systemSymbolName:"magnifyingglass",accessibilityDescription:nil) {
            button.isBordered=false;button.controlSize = .small
            button.image=glass;button.imagePosition = .imageOnly
            button.toolTip="Show in Finder"
            button.setAccessibilityLabel("Show "+role+" in Finder · "+file.lastPathComponent)
            button.setAccessibilityHelp(file.path)
            button.widthAnchor.constraint(equalToConstant:22).isActive=true
            button.heightAnchor.constraint(equalToConstant:22).isActive=true
        }
    }
    weak var weakButton:NSButton?
    let button=WorkButton(missing ? "Locate…":title){
        let resolved=LinkedAsset.resolved(url)
        if linked,!FileManager.default.fileExists(atPath:resolved.path),let window=weakButton?.window {
            LinkedAsset.locate(url,in:window){
                if let button=weakButton {showAction(button)}
                NSWorkspace.shared.activateFileViewerSelecting([LinkedAsset.resolved(url)])
            }
        }else{NSWorkspace.shared.activateFileViewerSelecting([resolved])}
    }
    weakButton=button
    if missing {
        button.toolTip=LinkedAsset.resolved(url).path;button.setAccessibilityLabel("Locate "+url.lastPathComponent)
    }else{showAction(button)}
    button.isEnabled=linked || FileManager.default.fileExists(atPath:url.path)
    return button
}

final class RowCommand:NSMenuItem {
    private let perform:()->Void
    init(_ title:String,_ perform:@escaping()->Void){
        self.perform=perform;super.init(title:title,action:#selector(invoke),keyEquivalent:"");target=self
    }
    @objc private func invoke(){perform()}
    required init(coder:NSCoder){fatalError()}
}

class StationarySelectionTable:NSTableView {
    private var pressedRow:Int?
    override func mouseDown(with event:NSEvent){
        pressedRow=row(at:convert(event.locationInWindow,from:nil))
        defer{pressedRow=nil}
        super.mouseDown(with:event)
    }
    override func scrollRowToVisible(_ row:Int){
        // AppKit tries to expose the entire clicked row, even when only its edge was clicked.
        guard row != pressedRow else{return}
        super.scrollRowToVisible(row)
    }
}

class RowActionTable:StationarySelectionTable {
    var actionsForRow:((Int)->[NSMenuItem])?
    var deleteSelection:(()->Void)?
    override func resize(withOldSuperviewSize oldSize:NSSize) {
        super.resize(withOldSuperviewSize:oldSize)
        // AppKit keeps an oversized restored layout until the clip view grows past it
        guard numberOfColumns>1,columnAutoresizingStyle != .noColumnAutoresizing,
              let clip=superview as? NSClipView,clip.bounds.width != oldSize.width,
              clip.bounds.width>0,rect(ofColumn:numberOfColumns-1).maxX>clip.bounds.width+0.5 else{return}
        sizeToFit()
    }
    override func hitTest(_ point:NSPoint)->NSView? {
        guard let hit=super.hitTest(point) else{return nil}
        // A wrapping text label can open the text menu instead of its row actions
        if actionsForRow != nil,let event=NSApp.currentEvent,
           event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            return self
        }
        return hit
    }
    override func rightMouseDown(with event:NSEvent){
        guard actionsForRow != nil,let menu=menu(for:event) else{super.rightMouseDown(with:event);return}
        NSMenu.popUpContextMenu(menu,with:event,for:self)
    }
    override func mouseDown(with event:NSEvent){
        if actionsForRow != nil,event.modifierFlags.contains(.control){rightMouseDown(with:event)}else{super.mouseDown(with:event)}
    }
    private func rowMenu(_ row:Int)->NSMenu? {
        guard (0..<numberOfRows).contains(row),let items=actionsForRow?(row),!items.isEmpty else{return nil}
        let menu=NSMenu();menu.items=items;return menu
    }
    override func menu(for event:NSEvent)->NSMenu? {
        guard actionsForRow != nil else{return super.menu(for:event)}
        return rowMenu(event.type == .keyDown ? selectedRow:row(at:convert(event.locationInWindow,from:nil)))
    }
    override func accessibilityPerformShowMenu()->Bool {
        guard actionsForRow != nil else{return super.accessibilityPerformShowMenu()}
        guard let menu=rowMenu(selectedRow) else{return false}
        scrollRowToVisible(selectedRow)
        let row=rect(ofRow:selectedRow).intersection(visibleRect)
        return menu.popUp(positioning:nil,at:NSPoint(x:row.minX+8,y:row.midY),in:self)
    }
    override func keyDown(with event:NSEvent) {
        if let deleteSelection,selectedRow>=0,event.modifierFlags.intersection([.control,.option,.shift]).isEmpty,
           event.charactersIgnoringModifiers=="\u{7F}" || event.keyCode==117 {
            if !event.isARepeat {deleteSelection()}
            return
        }
        if event.specialKey == .f10,event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function,.numericPad]) == .shift,
           actionsForRow != nil { _=accessibilityPerformShowMenu();return }
        super.keyDown(with:event)
    }
}

extension WorkTable {
    func patchSelectionKey(_ title:String)->String? {
        sourceDigest.map{"patchSelection.v2."+title+"."+$0+"."+String(sourceTableIndex ?? 0)}
    }
}

class SortableDataTable:RowActionTable {
    var sortValue:((Int,String)->String?)?
    private var order:[Int]=[]
    var locationRanks:[Int:Int]=[:],locationColumn:String?
    private var preferenceKey:String?,columnNames=[String:String]()
    private var restoring=false
    static func columnKeys(_ fields:[String])->[String] {
        var counts=[String:Int]()
        return fields.map{name in
            let index=counts[name,default:0]
            counts[name]=index+1
            return String(index)+":"+name
        }
    }
    static func columnOrder(_ saved:[String],in available:[String])->[String] {
        var unused=Set(available)
        return saved.filter{unused.remove($0) != nil}
    }
    func rememberLayout(_ name:String,names:[String:String]=[:],location:String?=nil) {
        let key="workTable.v2."+name
        preferenceKey=key;locationColumn=location
        let ids=tableColumns.map{$0.identifier.rawValue}
        let keys=Self.columnKeys(ids.map{names[$0] ?? $0})
        columnNames=Dictionary(uniqueKeysWithValues:zip(ids,keys))
        var state=appPreferences.dictionary(forKey:key) ?? [:]
        if state.isEmpty,let legacy=appPreferences.dictionary(forKey:"workTable.v1."+name) {
            if let order=legacy["columns"] as? [String] {state["columns"]=Self.columnKeys(order)}
            if let widths=legacy["widths"] as? [String:Double] {
                state["widths"]=Dictionary(uniqueKeysWithValues:widths.map{("0:"+$0.key,$0.value)})
            }
            if let sort=legacy["sort"] as? [[String:Any]] {
                state["sort"]=sort.compactMap{entry->[String:Any]? in
                    guard let field=entry["field"] as? String,let asc=entry["ascending"] as? Bool else{return nil}
                    return ["field":"0:"+field,"ascending":asc]
                }
            }
            appPreferences.set(state,forKey:key)
        }
        func semantic(_ column:NSTableColumn)->String {columnNames[column.identifier.rawValue] ?? column.identifier.rawValue}
        restoring=true;defer{restoring=false}
        for column in tableColumns where column.minWidth<column.maxWidth {
            let header=ceil(column.headerCell.cellSize.width)+(column.sortDescriptorPrototype==nil ? 0:14)
            column.minWidth=max(column.minWidth,header)
        }
        if let order=state["columns"] as? [String] {
            for (slot,key) in Self.columnOrder(order,in:keys).enumerated() {
                guard let index=tableColumns.firstIndex(where:{semantic($0)==key}) else{continue}
                if index != slot{moveColumn(index,toColumn:slot)}
            }
        }
        if let widths=state["widths"] as? [String:Double] {
            for column in tableColumns {if let width=widths[semantic(column)]{column.width=max(column.minWidth,min(column.maxWidth,width))}}
        }
        let stored=state["sort"] as? [[String:Any]]
        let restored=(stored ?? []).compactMap{item -> NSSortDescriptor? in
            guard let key=item["field"] as? String,let asc=item["ascending"] as? Bool,
                  let column=tableColumns.first(where:{semantic($0)==key && $0.sortDescriptorPrototype != nil}) else{return nil}
            return NSSortDescriptor(key:column.identifier.rawValue,ascending:asc)
        }
        sortDescriptors=restored.isEmpty && location != nil && stored?.isEmpty != true ? [NSSortDescriptor(key:location,ascending:true)]:restored
        for event in [NSTableView.columnDidMoveNotification,NSTableView.columnDidResizeNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(didAdjustColumns),name:event,object:self)
        }
    }
    @objc private func didAdjustColumns(){
        guard !restoring,let preferenceKey,window != nil,NSApp.currentEvent?.type == .leftMouseDragged || NSApp.currentEvent?.type == .leftMouseUp else{return}
        var state=appPreferences.dictionary(forKey:preferenceKey) ?? [:],widths=[String:Double]()
        for c in tableColumns{widths[columnNames[c.identifier.rawValue] ?? c.identifier.rawValue]=c.width}
        state["columns"]=tableColumns.map{columnNames[$0.identifier.rawValue] ?? $0.identifier.rawValue}
        state["widths"]=widths;appPreferences.set(state,forKey:preferenceKey)
    }
    override init(frame:NSRect) {
        super.init(frame:frame)
        backgroundColor=WorkspacePalette.light(WorkspacePalette.table,otherwise:backgroundColor)
    }
    required init?(coder:NSCoder){fatalError()}
    override func drawBackground(inClipRect clipRect:NSRect) {
        if WorkspacePalette.isLight(effectiveAppearance) && usesAlternatingRowBackgroundColors {
            WorkspacePalette.table.setFill();clipRect.fill()
        }else{
            super.drawBackground(inClipRect:clipRect)
        }
    }
    func sourceRow(_ displayed:Int)->Int {order.isEmpty ? displayed:(order.indices.contains(displayed) ? order[displayed]:-1)}
    var selectedSourceRow:Int {sourceRow(selectedRow)}
    func selectSourceRow(_ source:Int){
        let row=order.isEmpty ? source:(order.firstIndex(of:source) ?? -1)
        guard row>=0 && row<numberOfRows else{return}
        selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false);scrollRowToVisible(row)
    }
    override func addTableColumn(_ column:NSTableColumn){
        if !column.title.isEmpty {
            let descending=column.title.contains("ΔE") || column.title=="Last activity"
            column.sortDescriptorPrototype=NSSortDescriptor(key:column.identifier.rawValue,ascending:!descending)
        }
        super.addTableColumn(column)
    }
    static func swatchRole(_ description:String)->String {
        let title=description.components(separatedBy:" · ")[0].components(separatedBy:",")[0]
        let name=title.lowercased()
        if name.hasPrefix("source "){return title}
        if name.contains("predicted"){return "Predicted"}
        if name.contains("estimate"){return "Estimated"}
        if name.contains("simulated"){return "Simulated"}
        if name.contains("device") || name.contains("rgb") || name.contains("cmyk"){return "Device"}
        if name.contains("measured") || name.hasPrefix("lab_") || name.hasPrefix("xyz_"){return "Measured"}
        return title
    }
    func addSwatchColumn(before key:String,description:String){
        let column=NSTableColumn(identifier:.init("swatch-"+key))
        let role=Self.swatchRole(description)
        column.title=role+" swatch"
        let spoken=role=="A" || role=="B" ? description.components(separatedBy:" · ").prefix(2).joined(separator:", "):role
        column.headerCell.setAccessibilityLabel(spoken+" swatch")
        column.headerToolTip=description
        column.width=ceil(column.headerCell.cellSize.width)+14
        column.minWidth=column.width;column.maxWidth=column.width
        addTableColumn(column);column.sortDescriptorPrototype=nil
    }
    override func reloadData(){
        let count=dataSource?.numberOfRows?(in:self) ?? 0
        order=[]
        if let sortValue,!sortDescriptors.isEmpty {
            let columns=sortDescriptors.compactMap{descriptor -> (ascending:Bool,values:[SortValue])? in
                guard let key=descriptor.key else{return nil}
                return (descriptor.ascending,(0..<count).map{row in
                    if key==locationColumn{return SortValue(String(locationRanks[row] ?? row))}
                    return SortValue(sortValue(row,key))
                })
            }
            order=(0..<count).sorted{a,b in
                for column in columns {
                    let left=column.values[a],right=column.values[b]
                    if left.missing != right.missing{return !left.missing}
                    let comparison=left.compare(right)
                    if comparison != .orderedSame{return comparison==(column.ascending ? .orderedAscending:.orderedDescending)}
                }
                return a<b
            }
        }
        super.reloadData()
    }
    func resort(){
        if !restoring,let preferenceKey {
            var state=appPreferences.dictionary(forKey:preferenceKey) ?? [:]
            state["sort"]=sortDescriptors.compactMap{d -> [String:Any]? in guard let key=d.key else{return nil};return ["field":columnNames[key] ?? key,"ascending":d.ascending]}
            appPreferences.set(state,forKey:preferenceKey)
        }
        let selected=Set(selectedRowIndexes.map(sourceRow))
        reloadData()
        if !selected.isEmpty {
            selectRowIndexes(IndexSet((0..<numberOfRows).filter{selected.contains(sourceRow($0))}),byExtendingSelection:false)
        }
    }
    private struct SortValue {
        let text:String,number:Double?
        var missing:Bool {text.isEmpty || text=="—"}
        init(_ value:String?){
            text=value?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            number=Double(text.hasSuffix("%") ? String(text.dropLast()):text).flatMap{$0.isFinite ? $0:nil}
        }
        func compare(_ other:Self)->ComparisonResult {
            switch (number,other.number) {
            case let (a?,b?):return a==b ? .orderedSame:(a<b ? .orderedAscending:.orderedDescending)
            case (_?,nil):return .orderedAscending
            case (nil,_?):return .orderedDescending
            default:return text.localizedStandardCompare(other.text)
            }
        }
    }
}

final class WorkGrid:NSScrollView,NSTableViewDelegate,NSTableViewDataSource {
    let table=SortableDataTable()
    private(set) var rows:[[String]]
    func updateValues(_ values:[String],at source:Int) {
        guard rows.indices.contains(source),values.count==rows[source].count else{return}
        rows[source]=values
        table.resort()
    }
    private var patchSelectionKey:String?,patchIdentities=[String]()
    let select:((Int)->Void)?
    /// Also fires when the selection clears
    var selectionChanged:(()->Void)?
    var valueLineBreakMode:NSLineBreakMode = .byTruncatingTail
    var libraryMetadataColumns:Range<Int>?
    var lockedFileRows:IndexSet?
    var relatedFileRows=IndexSet()
    private let swatches:[Int:SwatchColumn]
    private var numeric=Set<Int>()
    /// Keep full CGATS names when a short header would merge channels such as CMYK_Y and XYZ_Y
    static func displayTitles(_ fields:[String])->[String] {
        let named=["SAMPLE_ID":"ID","SAMPLE_LOC":"Location","SAMPLE_NAME":"Name","LAB_L":"L*","LAB_A":"a*","LAB_B":"b*"]
        let short=fields.map{field->String in
            if let title=named[field]{return title}
            let parts=field.split(separator:"_",maxSplits:1).map(String.init)
            guard parts.count==2 else{return field}
            if parts[0]=="SPEC",Int(parts[1]) != nil {return parts[1]+" nm"}
            if ["RGB","XYZ","CMYK","CMY"].contains(parts[0]),parts[1].count==1,parts[0].contains(parts[1]) {return parts[1]}
            return field
        }
        return zip(fields,short).map{field,title in short.filter{$0==title}.count>1 ? field:title}
    }
    private var pageLimit:NSLayoutConstraint?
    func fitHeight(in page:NSScrollView) {
        guard let document=page.documentView else{return}
        let natural=heightAnchor.constraint(equalToConstant:preferredViewport().height)
        natural.priority = .defaultLow
        let limit=document.heightAnchor.constraint(lessThanOrEqualTo:page.contentView.heightAnchor)
        limit.priority = .init(500)
        pageLimit=limit
        NSLayoutConstraint.activate([limit,natural,heightAnchor.constraint(greaterThanOrEqualToConstant:preferredViewport(maxRows:1).height)])
    }
    override func viewWillMove(toSuperview newSuperview:NSView?){
        if newSuperview==nil{pageLimit?.isActive=false;pageLimit=nil}
        super.viewWillMove(toSuperview:newSuperview)
    }
    var showsEveryColumn:Bool {
        layoutSubtreeIfNeeded()
        guard table.numberOfColumns>0 else{return true}
        return table.rect(ofColumn:table.numberOfColumns-1).maxX<=contentView.bounds.width+0.5
    }
    func fillWidth(){table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle;table.sizeToFit()}
    init(_ fields:[String],_ rows:[[String]],title:String,swatches:[SwatchColumn]?=nil,measureAll:Bool=false,locations:WorkTable?=nil,numericColumns:Set<Int>?=nil,select:((Int)->Void)?=nil) {
        self.rows=rows;self.select=select
        self.swatches=Dictionary(uniqueKeysWithValues:(swatches ?? SwatchColumn.standard(fields)).map{($0.column,$0)})
        super.init(frame:.zero)
        table.sortValue={[weak self] row,key in Int(key).flatMap{self?.rows[row][$0]}}
        let titles=Self.displayTitles(fields)
        for (i,name) in fields.enumerated() {
            if let swatch=self.swatches[i]{
                var names=swatch.channels.map{fields[$0]}.joined(separator:", ")
                if let locations,swatch.channels.map({fields[$0]}).contains(where:{labFields.contains($0) || xyzFields.contains($0)}) {
                    if locations.kind=="CTI2"{names="Target estimate · "+names}
                    else if locations.simulated{names="Simulated · "+names}
                }
                table.addSwatchColumn(before:String(i),description:names+" · "+swatch.space.hint)
            }
            let c=NSTableColumn(identifier:.init(String(i)));c.title=titles[i]
            if titles[i] != name {c.headerToolTip=name}
            let callout=NSFont.preferredFont(forTextStyle:.callout)
            let candidates=rows.prefix(measureAll ? rows.count:50)
            let sample=candidates.map{$0[i]}.filter{!$0.isEmpty && $0 != "—"}
            // Numeric identifiers are labels, so align them with text
            let inferred = !sample.isEmpty && sample.allSatisfy({Double($0) != nil}) && !["ID","Location","Name"].contains(titles[i])
            if numericColumns?.contains(i) ?? inferred {
                numeric.insert(i);c.headerCell.alignment = .right
                (c.dataCell as? NSCell)?.font = .monospacedDigitSystemFont(ofSize:callout.pointSize,weight:.regular)
            }else{(c.dataCell as? NSCell)?.font=callout}
            table.addTableColumn(c)
            let font=(c.dataCell as? NSCell)?.font ?? callout
            // The full-width table adds the sort chevron and its insets only after the first sort.
            let header=ceil(c.headerCell.cellSize.width)+(c.sortDescriptorPrototype==nil ? 0:18)
            let widest=candidates.map{($0[i] as NSString).size(withAttributes:[.font:font]).width}.max() ?? 0
            c.minWidth=header;c.width=min(430,max(header,ceil(widest)+12))
            if let swatch=self.swatches[i],swatch.channels.count==1,swatch.reading==nil,
               rows.first(where:{!$0[i].isEmpty && $0[i] != "—"})?[i].split(whereSeparator:\.isWhitespace).count==3 {
                c.sortDescriptorPrototype=nil
            }
        }
        table.columnAutoresizingStyle = .noColumnAutoresizing;table.rowHeight=24;table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors=true;table.delegate=self;table.dataSource=self;table.setAccessibilityLabel(title)
        hasVerticalScroller=true;hasHorizontalScroller=true;autohidesScrollers=true;documentView=table
        var semantics=[String:String]()
        for (index,field) in fields.enumerated(){semantics[String(index)]=field;semantics["swatch-"+String(index)]="swatch-"+field}
        if let locations,locations.rows.count==rows.count {table.locationRanks=PrintedPatchLayout(locations).ranks}
        table.rememberLayout(title,names:semantics,location:fields.firstIndex(of:"SAMPLE_LOC").map(String.init))
        if let locations,let key=locations.patchSelectionKey(title),locations.rows.count==rows.count,let id=locations.fields.firstIndex(of:"SAMPLE_ID") {
            let loc=locations.fields.firstIndex(of:"SAMPLE_LOC")
            patchIdentities=SortableDataTable.columnKeys(locations.rows.map{row in row[id]+"\u{1f}"+(loc.map{row[$0]} ?? "")})
            patchSelectionKey=key
            var chosen=appPreferences.string(forKey:key)
            if chosen==nil,(locations.sourceTableIndex ?? 0)==0,let digest=locations.sourceDigest {
                chosen=appPreferences.string(forKey:"patchSelection.v1."+title+"."+digest).map{"0:"+$0}
            }
            if let chosen,let index=patchIdentities.firstIndex(of:chosen){table.selectSourceRow(index)}
        }
    }
    required init?(coder:NSCoder){fatalError()}
    func offerSpotRead(_ action:@escaping(Int)->Void)->NSButton {
        let read:(Int)->Void={[weak self] source in
            guard let self,rows.indices.contains(source) else{return}
            table.selectSourceRow(source);action(source)
        }
        table.actionsForRow={[weak self] displayed in
            guard let self else{return []}
            let source=table.sourceRow(displayed)
            return [RowCommand("Spot read this patch…"){read(source)}]
        }
        let button=WorkButton("Spot read selected patch…"){[weak self] in if let self{read(table.selectedSourceRow)}}
        button.isEnabled=rows.indices.contains(table.selectedSourceRow)
        let prior=selectionChanged
        selectionChanged={[weak self,weak button] in prior?();if let self{button?.isEnabled=rows.indices.contains(table.selectedSourceRow)}}
        return button
    }
    func numberOfRows(in tableView:NSTableView)->Int {rows.count}
    func tableView(_ tableView:NSTableView,didAdd rowView:NSTableRowView,forRow row:Int){WorkspacePalette.shadeStripedRow(rowView,at:row)}
    func tableView(_ tableView:NSTableView,sortDescriptorsDidChange old:[NSSortDescriptor]){table.resort()}
    func tableView(_ tableView:NSTableView,selectionIndexesForProposedSelection proposed:IndexSet)->IndexSet {
        guard let lockedFileRows,!lockedFileRows.isEmpty else{return proposed}
        return proposed.union(IndexSet(rows.indices.filter{lockedFileRows.contains(table.sourceRow($0))}))
    }
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        guard let column else{return nil}
        let key=column.identifier.rawValue,displayed=row
        let row=table.sourceRow(displayed)
        if key.hasPrefix("swatch-"),let i=Int(key.dropFirst(7)),let swatch=swatches[i] {
            return SwatchCell.render(in:tableView,text:"",color:swatch.color(in:rows[row],at:row),hint:column.headerToolTip,font:nil)
        }
        guard let index=Int(key) else{return nil}
        let value=rows[row][index],font=(column.dataCell as? NSCell)?.font
        if index==0,let lockedFileRows {
            let locked=lockedFileRows.contains(row),included=table.isRowSelected(displayed)
            let title=locked ? value:included ? "Selected":relatedFileRows.contains(row) ? "Related":"Optional"
            let symbol=locked ? "lock.fill":included ? "checkmark":relatedFileRows.contains(row) ? "link":"circle"
            let status=NSTextField(labelWithString:title)
            status.font = .preferredFont(forTextStyle:.callout)
            let image=NSImageView()
            image.image=NSImage(systemSymbolName:symbol,accessibilityDescription:locked ? "Included":nil)
            image.widthAnchor.constraint(equalToConstant:16).isActive=true
            let row=workStack([image,status]);row.spacing=4
            row.setAccessibilityLabel(locked ? "Included. "+title:title)
            return row
        }
        let cell=SwatchCell.render(in:tableView,text:value,color:nil,hint:nil,font:font,alignment:numeric.contains(index) ? .right:.left)
        cell.textField?.lineBreakMode=valueLineBreakMode
        if let libraryMetadataColumns {
            let missing=libraryMetadataColumns.contains(index) && value=="Not recorded"
            cell.textField?.font = .preferredFont(forTextStyle:missing ? .callout:.body)
            cell.textField?.textColor=missing && !table.isRowSelected(displayed) ? .secondaryLabelColor:.labelColor
        }
        return cell
    }
    func tableView(_ tableView:NSTableView,objectValueFor column:NSTableColumn?,row:Int)->Any? {
        guard let key=column?.identifier.rawValue,let i=Int(key) else{return nil}
        return rows[table.sourceRow(row)][i]
    }
    func tableViewSelectionDidChange(_ notification:Notification){
        if let lockedFileRows,!lockedFileRows.isEmpty {
            let required=IndexSet(rows.indices.filter{lockedFileRows.contains(table.sourceRow($0))})
            if !required.isSubset(of:table.selectedRowIndexes) {
                table.selectRowIndexes(required,byExtendingSelection:true)
                return
            }
        }
        if let libraryMetadataColumns {
            let positions=libraryMetadataColumns.map{table.column(withIdentifier:.init(String($0)))}.filter{$0>=0}
            table.enumerateAvailableRowViews{[self] view,index in
                for column in positions {
                    guard let cell=view.view(atColumn:column) as? NSTableCellView,let field=cell.textField else{continue}
                    field.textColor=field.stringValue=="Not recorded" && !table.isRowSelected(index) ? .secondaryLabelColor:.labelColor
                }
            }
        }
        let i=table.selectedSourceRow
        if rows.indices.contains(i){
            if let patchSelectionKey,patchIdentities.indices.contains(i){appPreferences.set(patchIdentities[i],forKey:patchSelectionKey)}
            select?(i)
        }
        selectionChanged?()
    }
}

final class WorkPlot:NSView {
    let samples:[GamutSamples],names:[String]
    var slots=[Int]()
    var lightness:Double { didSet { needsDisplay=true;updateDescription() } }
    init(_ samples:[GamutSamples],names:[String],l:Double){
        self.samples=samples;self.names=names;lightness=l;super.init(frame:.zero)
        setAccessibilityElement(true);setAccessibilityRole(.image);updateDescription()
    }
    required init?(coder:NSCoder){fatalError()}
    /// Pass the comparison slot so a profile keeps its color when the panes move
    static func color(_ index:Int)->NSColor {
        let palette:[NSColor]=[.systemBlue,.systemOrange,.systemGreen,.systemPurple,.systemPink,.systemTeal]
        if index<palette.count {return palette[index]}
        return NSColor(calibratedHue:(Double(index)*0.61803398875).truncatingRemainder(dividingBy:1),saturation:0.76,brightness:0.79,alpha:1)
    }
    static func letter(_ index:Int)->String {
        var n=index+1,result=""
        while n>0 {n-=1;result=String(UnicodeScalar(65+n%26)!)+result;n/=26}
        return result
    }
    private func updateDescription(){
        let desc=zip(names,samples).map { name,g in
            let ring=g.slice(lightness)
            guard let first=ring.first else {return name+": no colors at this lightness"}
            if ring.count==1 {return String(format:"%@: one point at a* %.2f, b* %.2f",name,first.x,first.y)}
            if ring.count==2 {return String(format:"%@: line from a* %.2f, b* %.2f to a* %.2f, b* %.2f",name,first.x,first.y,ring[1].x,ring[1].y)}
            return name+": a* \(Int(ring.map(\.x).min()!)) to \(Int(ring.map(\.x).max()!)), b* \(Int(ring.map(\.y).min()!)) to \(Int(ring.map(\.y).max()!))"
        }.joined(separator:". ")
        setAccessibilityLabel("Gamut at L* \(Int(lightness)). "+desc)
    }
    override func draw(_ dirtyRect:NSRect) {
        WorkspacePalette.controlCanvas.setFill();bounds.fill()
        let left=NSRect(x:24,y:34,width:bounds.width-48,height:bounds.height-75)
        let s=min(left.width,left.height)/256
        func xy(_ p:NSPoint)->NSPoint {NSPoint(x:left.midX+s*p.x,y:left.midY+s*p.y)}
        line(xy(.init(x:-128,y:0)),xy(.init(x:128,y:0)),.gridColor)
        line(xy(.init(x:0,y:-128)),xy(.init(x:0,y:128)),.gridColor)
        let titleSize=NSFont.preferredFont(forTextStyle:.headline).pointSize
        write("a* × b* · L* \(Int(lightness))",.init(x:left.minX,y:bounds.height-24),titleSize,.labelColor)
        write("a*  −128 … +128     b*  −128 … +128",.init(x:left.minX,y:8))
        for (idx,g) in samples.enumerated() {
            let slot=slots.indices.contains(idx) ? slots[idx]:idx
            let color=Self.color(slot),outline=g.slice(lightness)
            guard let first=outline.first else{continue}
            let start=xy(first)
            if outline.count==1 {
                color.setFill();NSBezierPath(ovalIn:NSRect(x:start.x-3,y:start.y-3,width:6,height:6)).fill()
            }else{
                let path=NSBezierPath()
                path.move(to:start);for p in outline.dropFirst(){path.line(to:xy(p))}
                if outline.count>2 {path.close();color.withAlphaComponent(0.14).setFill();path.fill()}
                color.setStroke();path.lineWidth=slot==0 ? 2:1.3
                if slot==1 {path.setLineDash([6,3],count:2,phase:0)};path.stroke()
            }
            if samples.count>1 || slot>0 {write(Self.letter(slot),NSPoint(x:start.x+4,y:start.y+2),10,color)}
        }
    }
}

/// Separate tint scales keep small a* and b* shifts visible beside lightness
final class NeutralAxisView:NSView {
    struct Curve {
        let slot:Int,name:String,ramp:[Lab]
        var legend:String {name+(slot==0 ? " solid":" dashed")}
    }
    let series:[Curve]
    private static let row:CGFloat=92,footer:CGFloat=18
    init(_ series:[Curve]){
        self.series=series;super.init(frame:.zero)
        heightAnchor.constraint(equalToConstant:Self.row*3+Self.footer).isActive=true
        setAccessibilityElement(true);setAccessibilityRole(.image);setAccessibilityLabel(Self.describe(series.map{($0.name,$0.ramp)}))
    }
    required init?(coder:NSCoder){fatalError()}
    /// Returns the signed deviation with greatest magnitude and its L*, or (0, 0) for an empty ramp
    static func drift(_ ramp:[Lab],_ channel:KeyPath<Lab,Double>)->(value:Double,lightness:Double) {
        guard let worst=ramp.max(by:{abs($0[keyPath:channel])<abs($1[keyPath:channel])}) else{return (0,0)}
        return (worst[keyPath:channel],worst.l)
    }
    static func describe(_ series:[(name:String,ramp:[Lab])])->String {
        "Neutral axis. "+series.map{item in
            let a=drift(item.ramp,\.a),b=drift(item.ramp,\.b)
            return String(format:"%@: a* reaches %.1f at L* %.0f, b* reaches %.1f at L* %.0f",item.name,a.value,a.lightness,b.value,b.lightness)
        }.joined(separator:". ")
    }
    // The ±5 minimum prevents tiny neutral deviations from looking noisy
    static func tintRange(_ series:[(name:String,ramp:[Lab])])->Double {
        max(5,(series.flatMap{$0.ramp.flatMap{[abs($0.a),abs($0.b)]}}.max() ?? 0).rounded(.up))
    }
    override func draw(_ dirtyRect:NSRect) {
        let tint=Self.tintRange(series.map{($0.name,$0.ramp)})
        let charts:[(title:String,value:KeyPath<Lab,Double>,low:Double,high:Double)]=[
            ("L*  lightness",\.l,0,100),("a*  green − · red +",\.a,-tint,tint),("b*  blue − · yellow +",\.b,-tint,tint)]
        // Draw dashes last so both profiles remain visible where the curves coincide.
        let layers=series.sorted{$0.slot<$1.slot}
        for (place,chart) in charts.enumerated() {
            let top=bounds.height-CGFloat(place)*Self.row
            let plot=NSRect(x:0,y:top-Self.row+12,width:bounds.width-30,height:Self.row-34)
            write(chart.title,NSPoint(x:0,y:top-16),11)
            func point(_ step:Int,_ count:Int,_ value:Double)->NSPoint {
                NSPoint(x:plot.minX+plot.width*Double(step)/Double(max(count-1,1)),y:plot.minY+plot.height*(min(max(value,chart.low),chart.high)-chart.low)/(chart.high-chart.low))
            }
            for value in [chart.low,(chart.low+chart.high)/2,chart.high] {
                let y=point(0,2,value).y
                line(NSPoint(x:plot.minX,y:y),NSPoint(x:plot.maxX,y:y),.gridColor)
                write(String(format:"%.0f",value),NSPoint(x:plot.maxX+5,y:y-6),9)
            }
            if place==0 {line(point(0,2,0),point(1,2,100),.tertiaryLabelColor)}
            for item in layers {
                let path=NSBezierPath()
                for (step,lab) in item.ramp.enumerated() {
                    let at=point(step,item.ramp.count,lab[keyPath:chart.value])
                    if step==0 {path.move(to:at)} else {path.line(to:at)}
                }
                if item.slot>0 {path.setLineDash([5,3],count:2,phase:0)}
                WorkPlot.color(item.slot).setStroke();path.lineWidth=1.6;path.stroke()
            }
        }
        let key=series.count>1 || series.first?.slot==1 ? "   ·   "+series.map(\.legend).joined(separator:" · "):""
        write("Black → white"+key,NSPoint(x:0,y:2),10)
    }
}

class ImportedChartCanvas:NavigationCanvas {
    override func scrollWheel(with event:NSEvent) {
        if zoom<=fitScale,event.hasPreciseScrollingDeltas,!event.modifierFlags.contains(.command),let scroll=enclosingScrollView {
            scroll.scrollWheel(with:event)
        }else{super.scrollWheel(with:event)}
    }
}

final class SpectrumView:NSView {
    let wavelengths:[Int]
    var values:[Double]=[]{didSet{needsDisplay=true;setAccessibilityLabel(zip(wavelengths,values).map{"\($0) nanometers, \(String(format:"%.2f",$1))"}.joined(separator:", "))}}
    init(wavelengths:[Int]){self.wavelengths=wavelengths;super.init(frame:.zero);setAccessibilityElement(true);setAccessibilityRole(.image)}
    required init?(coder:NSCoder){fatalError()}
    override func draw(_ dirtyRect:NSRect){
        guard values.count==wavelengths.count,let low=wavelengths.min(),let high=wavelengths.max(),high>low else{return}
        WorkspacePalette.controlCanvas.setFill();bounds.fill()
        let ceiling=max(100,ceil((values.max() ?? 100)/10)*10),floor=min(0,Foundation.floor(values.min() ?? 0))
        let rect=bounds.insetBy(dx:42,dy:22)
        for tick in [floor,(ceiling+floor)/2,ceiling]{
            let y=rect.minY+rect.height*(tick-floor)/(ceiling-floor)
            write(String(format:"%.0f",tick),.init(x:4,y:y-6));line(.init(x:rect.minX,y:y),.init(x:rect.maxX,y:y),.gridColor)
        }
        let path=NSBezierPath()
        for i in wavelengths.indices {
            let point=NSPoint(x:rect.minX+Double(wavelengths[i]-low)/Double(high-low)*rect.width,y:rect.minY+(values[i]-floor)/(ceiling-floor)*rect.height)
            if i==0{path.move(to:point)}else{path.line(to:point)}
        }
        NSColor.systemTeal.setStroke();path.lineWidth=2;path.stroke()
        write("\(low) nm",.init(x:rect.minX,y:2));write("\(high) nm",.init(x:rect.maxX-30,y:2));write("Recorded spectrum",.init(x:rect.midX-35,y:2))
    }
}
