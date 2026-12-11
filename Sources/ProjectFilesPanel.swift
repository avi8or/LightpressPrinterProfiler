import AppKit

/// A selection owns one set of actions even when several linked files are offline.
final class ProjectFilesPanel:NSObject,NSTableViewDelegate,NSTableViewDataSource {
    struct Item {
        let group:ImportedFileEntry,slot:URL
        let state:ImportFileAvailability
        var name:String {slot.lastPathComponent}
        var relativePath:String {group.paths[slot] ?? name}
        var kind:String {
            if group.source == .targetFolder {return "Target folder"}
            switch slot.pathExtension.lowercased() {
            case "icc","icm":return "ICC profile"
            case "ti1","ti2":return "Target"
            case "ti3":return "Measurements"
            case "tif","tiff","png","jpg","jpeg":return "Image"
            case "csv","tsv":return "Data table"
            case "cal":return "Calibration curve"
            default:return slot.pathExtension.isEmpty ? "File":slot.pathExtension.uppercased()+" file"
            }
        }
    }
    let window=NSPanel(contentRect:NSRect(x:0,y:0,width:760,height:430),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
    let table=RowActionTable()
    private(set) var requestedOverview:URL?
    private(set) var items=[Item]()
    private let details=NSStackView(),summary=NSTextField(wrappingLabelWithString:""),count=NSTextField(labelWithString:"")
    private let remove=NSButton(title:"Remove…",target:nil,action:nil)
    private let entries:()->[ImportedFileEntry]
    private let removeSelection:([ImportedFileEntry],NSWindow,@escaping ()->Void)->Void
    private var observation:FileAvailabilityObservation?

    init(project:String,entries:@escaping ()->[ImportedFileEntry],remove:@escaping ([ImportedFileEntry],NSWindow,@escaping ()->Void)->Void) {
        self.entries=entries;self.removeSelection=remove;super.init()
        window.title="Project Files";window.minSize=NSSize(width:548,height:310)
        let title=NSTextField(labelWithString:project)
        title.font = .systemFont(ofSize:17,weight:.semibold);title.lineBreakMode = .byTruncatingMiddle
        summary.font = .preferredFont(forTextStyle:.callout);summary.textColor = .secondaryLabelColor
        count.font = .preferredFont(forTextStyle:.callout);count.textColor = .secondaryLabelColor
        table.style = .inset;table.rowHeight=33;table.allowsMultipleSelection=true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle;table.allowsColumnReordering=false
        for (id,title,width) in [("name","File",266),("status","Availability",122)] {
            let column=NSTableColumn(identifier:.init(id));column.title=title;column.width=CGFloat(width)
            column.minWidth=id=="name" ? 92:110;table.addTableColumn(column)
        }
        table.delegate=self;table.dataSource=self;table.setAccessibilityLabel("Project files")
        table.actionsForRow={[weak self] row in
            guard let self,self.items.indices.contains(row) else{return []}
            let targets=self.table.selectedRowIndexes.contains(row) ? self.selected:[self.items[row]]
            let available=targets.filter{!$0.state.isUnavailable}.map(\.state.location)
            var actions=[NSMenuItem]()
            if !available.isEmpty {actions.append(RowCommand("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting(available)})}
            actions.append(RowCommand("Remove from Project…"){[weak self] in self?.removeItems(targets)})
            return actions
        }
        let scroll=NSScrollView();scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.documentView=table
        scroll.borderType = .bezelBorder
        details.orientation = .vertical;details.alignment = .leading;details.spacing=10
        let detailScroll=NSScrollView(),document=WorkFlippedView()
        detailScroll.hasVerticalScroller=true;detailScroll.autohidesScrollers=true;detailScroll.drawsBackground=false
        detailScroll.documentView=document;document.addSubview(details)
        document.translatesAutoresizingMaskIntoConstraints=false;details.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo:detailScroll.contentView.topAnchor),document.leadingAnchor.constraint(equalTo:detailScroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo:detailScroll.contentView.widthAnchor),details.leadingAnchor.constraint(equalTo:document.leadingAnchor),
            details.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-4),details.topAnchor.constraint(equalTo:document.topAnchor,constant:5),
            details.bottomAnchor.constraint(equalTo:document.bottomAnchor,constant:-6)])
        self.remove.target=self;self.remove.action=#selector(removeFiles);self.remove.setAccessibilityLabel("Remove selected project files")
        let done=NSButton(title:"Done",target:self,action:#selector(close));done.keyEquivalent="\u{1b}"
        let root=NSView();window.contentView=root
        for view in [title,summary,scroll,detailScroll,count,self.remove,done] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:20),title.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20),
            title.topAnchor.constraint(equalTo:root.topAnchor,constant:16),summary.topAnchor.constraint(equalTo:title.bottomAnchor,constant:6),
            summary.leadingAnchor.constraint(equalTo:title.leadingAnchor),summary.trailingAnchor.constraint(equalTo:title.trailingAnchor),
            scroll.topAnchor.constraint(equalTo:summary.bottomAnchor,constant:12),scroll.leadingAnchor.constraint(equalTo:title.leadingAnchor),
            detailScroll.topAnchor.constraint(equalTo:scroll.topAnchor),detailScroll.bottomAnchor.constraint(equalTo:scroll.bottomAnchor),
            detailScroll.leadingAnchor.constraint(equalTo:scroll.trailingAnchor,constant:16),detailScroll.trailingAnchor.constraint(equalTo:title.trailingAnchor),
            detailScroll.widthAnchor.constraint(equalTo:root.widthAnchor,multiplier:0.29),
            self.remove.topAnchor.constraint(equalTo:scroll.bottomAnchor,constant:11),self.remove.leadingAnchor.constraint(equalTo:scroll.leadingAnchor),
            self.remove.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-14),count.leadingAnchor.constraint(equalTo:self.remove.trailingAnchor,constant:10),
            count.centerYAnchor.constraint(equalTo:self.remove.centerYAnchor),done.trailingAnchor.constraint(equalTo:title.trailingAnchor),
            done.centerYAnchor.constraint(equalTo:self.remove.centerYAnchor),count.trailingAnchor.constraint(lessThanOrEqualTo:done.leadingAnchor,constant:-12)])
        refresh()
        observation=FileAvailabilityObservation{[weak self] in self?.refresh()}
    }

    func refresh() {
        let selected=Set(table.selectedRowIndexes.compactMap{items.indices.contains($0) ? items[$0].slot:nil})
        let volumes=LinkedAsset.mountedVolumeIDs()
        items=entries().flatMap{entry in entry.urls.map{Item(group:entry,slot:$0,state:LinkedAsset.availability(at:$0,mountedVolumeIDs:volumes))}}
            .sorted{$0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending}
        let offline=Dictionary(grouping:items.compactMap{$0.state.offlineVolume},by:{$0})
        if let disk=offline.keys.sorted().first,offline.count==1,let count=offline[disk]?.count {
            summary.stringValue="\(disk) is offline · \(count) linked "+(count==1 ? "file unavailable":"files unavailable")
        }else if offline.count>1 {summary.stringValue="\(offline.count) drives are offline"}
        else{summary.stringValue=items.isEmpty ? "No imported files":"Project files"}
        table.reloadData()
        let selection=IndexSet(items.indices.filter{selected.contains(items[$0].slot)})
        table.selectRowIndexes(selection,byExtendingSelection:false)
        updateSelection()
    }

    func numberOfRows(in tableView:NSTableView)->Int {items.count}
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        let item=items[row],isFile=column?.identifier.rawValue=="name"
        let text=NSTextField(labelWithString:isFile ? item.relativePath:item.state.title)
        text.lineBreakMode = .byTruncatingMiddle;text.font = .preferredFont(forTextStyle:isFile ? .body:.callout)
        var views=[NSView]()
        if !isFile,let symbol=item.state.symbol,let image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil) {
            let icon=NSImageView(image:image);icon.setAccessibilityElement(false)
            icon.contentTintColor=item.state.isUnavailable && item.state.offlineVolume==nil ? .systemOrange:.secondaryLabelColor
            icon.widthAnchor.constraint(equalToConstant:16).isActive=true;views.append(icon)
        }
        views.append(text)
        let cell=NSTableCellView(),stack=workStack(views);stack.spacing=5;cell.addSubview(stack);stack.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:3),stack.centerYAnchor.constraint(equalTo:cell.centerYAnchor),
                                     stack.trailingAnchor.constraint(lessThanOrEqualTo:cell.trailingAnchor,constant:-2)])
        cell.textField=text;cell.toolTip=isFile ? item.group.location+" · "+item.relativePath:item.state.title
        return cell
    }
    func tableViewSelectionDidChange(_ notification:Notification){updateSelection()}
    private var selected:[Item] {table.selectedRowIndexes.compactMap{items.indices.contains($0) ? items[$0]:nil}}
    private func updateSelection(){
        for v in details.arrangedSubviews{v.removeFromSuperview()}
        let selected=selected
        count.stringValue=selected.isEmpty ? "\(items.count) "+(items.count==1 ? "file":"files"):"\(selected.count) selected"
        remove.isEnabled = !selected.isEmpty
        func note(_ text:String,heading:Bool=false) {
            let field=NSTextField(wrappingLabelWithString:text);field.isSelectable=true
            field.font = .preferredFont(forTextStyle:heading ? .headline:.body)
            details.addArrangedSubview(field);field.widthAnchor.constraint(equalTo:details.widthAnchor).isActive=true
        }
        guard selected.count==1,let item=selected.first else {
            note(selected.isEmpty ? "File details":"\(selected.count) files selected",heading:true)
            if selected.isEmpty && !items.isEmpty{note("Select a file to see its location and available actions.")}
            return
        }
        note(item.name,heading:true);note(item.kind+" · "+item.state.title)
        if item.relativePath != item.name {note("Import path",heading:true);note(item.relativePath)}
        note(item.state.isUnavailable ? "Last known location":"Location",heading:true)
        let path=item.state.location.path
        let location=NSTextField(labelWithString:(path as NSString).abbreviatingWithTildeInPath)
        location.isSelectable=true;location.lineBreakMode = .byTruncatingMiddle
        location.toolTip=path;location.setAccessibilityValue(path)
        location.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        details.addArrangedSubview(location)
        location.widthAnchor.constraint(equalTo:details.widthAnchor).isActive=true
        if let volume=item.state.offlineVolume {note("Reconnect “"+volume+"” or locate the original on another drive.")}
        if item.state.canLocate {
            details.addArrangedSubview(WorkButton("Locate…"){[weak self] in
                guard let self else{return};LinkedAsset.locate(item.slot,in:window,expectedDigest:item.group.digests[item.slot]){[weak self] in self?.refresh()}
            })
        }else if !item.state.isUnavailable {
            details.addArrangedSubview(WorkButton("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting([item.state.location])})
        }
        if item.group.urls.count>1 {note("Removing this file also removes the other files in its "+(item.group.source == .project ? "target.":"import group."))}
        if case .library(let folder)=item.group.source {
            details.addArrangedSubview(WorkButton("Open Import Overview"){[weak self] in
                self?.requestedOverview=folder;self?.close()
            })
        }
    }
    @objc private func removeFiles() {
        removeItems(selected)
    }
    private func removeItems(_ items:[Item]){
        var groups=[ImportedFileEntry]()
        for item in items where !groups.contains(item.group) {groups.append(item.group)}
        if !groups.isEmpty{removeSelection(groups,window){[weak self] in self?.refresh()}}
    }
    @objc private func close(){window.sheetParent?.endSheet(window)}
}
