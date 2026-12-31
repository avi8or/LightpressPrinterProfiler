import AppKit

final class ProjectFilesPanel:NSObject,NSTableViewDelegate,NSTableViewDataSource {
    struct Item {
        let group:ImportedFileEntry,slot:URL
        let state:ImportFileAvailability
        var name:String {slot.lastPathComponent}
        var relativePath:String {group.paths[slot] ?? name}
        var canLocate:Bool {group.source == .targetFolder ? state.isUnavailable && state.state != .checking:state.canLocate}
        var canAddVersion:Bool {
            state.state == .modified && group.source != .targetFolder && ProjectInputFiles([state.location])?.opensForInspection==false
        }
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
    private(set) var requestedOpen:Item?
    private(set) var requestedVersion:Item?
    private(set) var requestedCollect=false
    var filesChanged:(()->Void)?
    private(set) var items=[Item]()
    private let details=NSStackView(),summary=NSTextField(wrappingLabelWithString:""),count=NSTextField(wrappingLabelWithString:"")
    private let scroll=NSScrollView(),detailScroll=NSScrollView()
    private let empty=workStack([inspectorHeading("No imported files"),NSTextField(wrappingLabelWithString:"Choose File → Import to add a target, measurements, or a printer profile.")],vertical:true)
    private let remove=NSButton(title:"Remove File…",target:nil,action:nil)
    private let actions=NSPopUpButton(frame:.zero,pullsDown:true)
    private let folder:URL?
    private let entries:()->[ImportedFileEntry]
    private let removeSelection:([ImportedFileEntry],NSWindow,@escaping ()->Void)->Void
    private var observation:FileAvailabilityObservation?

    init(project:String,folder:URL?=nil,entries:@escaping ()->[ImportedFileEntry],remove:@escaping ([ImportedFileEntry],NSWindow,@escaping ()->Void)->Void) {
        self.folder=folder?.resolvingSymlinksInPath();self.entries=entries;self.removeSelection=remove;super.init()
        window.title="Project Files";window.minSize=NSSize(width:610,height:310)
        let title=inspectorHeading(project)
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        title.lineBreakMode = .byTruncatingMiddle;title.toolTip=project
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        summary.font = .preferredFont(forTextStyle:.callout);summary.textColor = .secondaryLabelColor
        count.font = .preferredFont(forTextStyle:.callout);count.textColor = .secondaryLabelColor
        table.style = .inset;table.rowHeight=33;table.allowsMultipleSelection=true
        table.columnAutoresizingStyle = .reverseSequentialColumnAutoresizingStyle;table.allowsColumnReordering=false
        table.intercellSpacing=NSSize(width:6,height:0)
        for (id,title,width) in [("name","File",225),("kind","Kind",120),("status","Availability",122)] {
            let column=NSTableColumn(identifier:.init(id));column.title=title;column.width=CGFloat(width)
            column.minWidth=id=="name" ? 92:110;table.addTableColumn(column)
        }
        table.delegate=self;table.dataSource=self;table.setAccessibilityLabel("Project files")
        table.actionsForRow={[weak self] row in
            guard let self,self.items.indices.contains(row) else{return []}
            let targets=self.table.selectedRowIndexes.contains(row) ? self.selected:[self.items[row]]
            let title=ImportedFileEntry.removalTitle(self.groups(targets))
            return self.commands(targets)+[.separator(),RowCommand(title){[weak self] in self?.removeItems(targets)}]
        }
        scroll.hasVerticalScroller=true;scroll.hasHorizontalScroller=true;scroll.autohidesScrollers=true;scroll.documentView=table
        scroll.borderType = .bezelBorder
        details.orientation = .vertical;details.alignment = .leading;details.spacing=8
        let document=WorkFlippedView()
        detailScroll.hasVerticalScroller=true;detailScroll.autohidesScrollers=true;detailScroll.drawsBackground=false
        detailScroll.documentView=document;document.addSubview(details)
        document.translatesAutoresizingMaskIntoConstraints=false;details.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo:detailScroll.contentView.topAnchor),document.leadingAnchor.constraint(equalTo:detailScroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo:detailScroll.contentView.widthAnchor),details.leadingAnchor.constraint(equalTo:document.leadingAnchor),
            details.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-4),details.topAnchor.constraint(equalTo:document.topAnchor,constant:5),
            details.bottomAnchor.constraint(equalTo:document.bottomAnchor,constant:-6)])
        self.remove.target=self;self.remove.action=#selector(removeFiles)
        empty.alignment = .centerX;empty.spacing=4
        if let hint=empty.arrangedSubviews.last as? NSTextField {
            hint.preferredMaxLayoutWidth=360;hint.alignment = .center;hint.textColor = .secondaryLabelColor
        }
        actions.setAccessibilityLabel("File actions")
        let done=NSButton(title:"Done",target:self,action:#selector(close));done.keyEquivalent="\u{1b}"
        let root=NSView();window.contentView=root
        for view in [title,summary,scroll,detailScroll,empty,count,actions,self.remove,done] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:20),title.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-20),
            title.topAnchor.constraint(equalTo:root.topAnchor,constant:16),summary.topAnchor.constraint(equalTo:title.bottomAnchor,constant:6),
            summary.leadingAnchor.constraint(equalTo:title.leadingAnchor),summary.trailingAnchor.constraint(equalTo:title.trailingAnchor),
            empty.centerXAnchor.constraint(equalTo:root.centerXAnchor),empty.centerYAnchor.constraint(equalTo:root.centerYAnchor),
            scroll.topAnchor.constraint(equalTo:summary.bottomAnchor,constant:12),scroll.leadingAnchor.constraint(equalTo:title.leadingAnchor),
            detailScroll.topAnchor.constraint(equalTo:scroll.topAnchor),detailScroll.bottomAnchor.constraint(equalTo:scroll.bottomAnchor),
            detailScroll.leadingAnchor.constraint(equalTo:scroll.trailingAnchor,constant:16),detailScroll.trailingAnchor.constraint(equalTo:title.trailingAnchor),
            detailScroll.widthAnchor.constraint(equalTo:root.widthAnchor,multiplier:0.29),
            actions.leadingAnchor.constraint(equalTo:scroll.leadingAnchor),actions.centerYAnchor.constraint(equalTo:self.remove.centerYAnchor),
            count.topAnchor.constraint(equalTo:scroll.bottomAnchor,constant:8),count.leadingAnchor.constraint(equalTo:title.leadingAnchor),
            count.trailingAnchor.constraint(equalTo:title.trailingAnchor),
            self.remove.topAnchor.constraint(equalTo:count.bottomAnchor,constant:8),self.remove.leadingAnchor.constraint(equalTo:actions.trailingAnchor,constant:16),
            self.remove.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-14),done.trailingAnchor.constraint(equalTo:title.trailingAnchor),
            done.centerYAnchor.constraint(equalTo:self.remove.centerYAnchor),self.remove.trailingAnchor.constraint(lessThanOrEqualTo:done.leadingAnchor,constant:-12)])
        refresh()
        observation=FileAvailabilityObservation{[weak self] in self?.refresh()}
    }

    func refresh() {
        let selected=Set(table.selectedRowIndexes.compactMap{items.indices.contains($0) ? items[$0].slot:nil})
        let volumes=LinkedAsset.mountedVolumeIDs()
        items=entries().flatMap{entry in entry.urls.map{slot -> Item in
            let state=entry.source == .targetFolder
                ? LinkedTargetFolders.availability(slot,project:entry.project,in:folder,volumes:volumes)
                : LinkedAsset.availability(at:slot,mountedVolumeIDs:volumes,deferHash:true)
            return Item(group:entry,slot:slot,state:state)
        }}
            .sorted{$0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending}
        let offline=Dictionary(grouping:items.compactMap{$0.state.offlineVolume},by:{$0})
        if let disk=offline.keys.sorted().first,offline.count==1,let count=offline[disk]?.count {
            summary.stringValue="\(disk) is offline · \(count) linked "+(count==1 ? "file unavailable":"files unavailable")
        }else if offline.count>1 {summary.stringValue="\(offline.count) drives are offline"}
        else{
            let unavailable=items.filter(\.state.isUnavailable).count
            summary.stringValue=unavailable==0 ? "Project files":"Project files · \(unavailable) unavailable"
        }
        empty.isHidden = !items.isEmpty
        for view in [scroll,detailScroll,count,actions,remove] as [NSView] {view.isHidden=items.isEmpty}
        table.reloadData()
        let selection=IndexSet(items.indices.filter{selected.contains(items[$0].slot)})
        table.selectRowIndexes(selection,byExtendingSelection:false)
        updateSelection()
    }

    func numberOfRows(in tableView:NSTableView)->Int {items.count}
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        let item=items[row],isFile=column?.identifier.rawValue=="name"
        let status=column?.identifier.rawValue=="status"
        let text=NSTextField(labelWithString:isFile ? item.name:status ? item.state.title:item.kind)
        text.lineBreakMode = .byTruncatingMiddle;text.font = .preferredFont(forTextStyle:isFile ? .body:.callout)
        var views=[NSView]()
        if status,let symbol=item.state.symbol,let image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil) {
            let icon=NSImageView(image:image);icon.setAccessibilityElement(false)
            icon.contentTintColor=item.state.isUnavailable && item.state.offlineVolume==nil ? .systemOrange:.secondaryLabelColor
            icon.widthAnchor.constraint(equalToConstant:16).isActive=true;views.append(icon)
        }
        views.append(text)
        let cell=NSTableCellView(),stack=workStack(views);stack.spacing=5;cell.addSubview(stack);stack.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:3),stack.centerYAnchor.constraint(equalTo:cell.centerYAnchor),
                                     stack.trailingAnchor.constraint(lessThanOrEqualTo:cell.trailingAnchor,constant:-2)])
        cell.textField=text;cell.toolTip=isFile ? item.group.location+" · "+item.relativePath:text.stringValue
        return cell
    }
    func tableViewSelectionDidChange(_ notification:Notification){updateSelection()}
    private var selected:[Item] {table.selectedRowIndexes.compactMap{items.indices.contains($0) ? items[$0]:nil}}
    private func commands(_ targets:[Item])->[NSMenuItem] {
        var commands=[NSMenuItem]()
        if targets.count==1,let item=targets.first {
            if !item.state.isUnavailable,item.group.source != .targetFolder {
                commands.append(RowCommand("Open"){[weak self] in self?.requestedOpen=item;self?.close()})
            }
            commands.append(RowCommand("Get Info"){[weak self] in self?.info(item)})
            if item.group.urls.count>1 {
                commands.append(RowCommand("Show Related Files"){[weak self] in
                    guard let self else{return}
                    let indexes=IndexSet(items.indices.filter{self.items[$0].group==item.group})
                    table.selectRowIndexes(indexes,byExtendingSelection:false)
                    if let first=indexes.first {table.scrollRowToVisible(first)}
                })
            }
            if item.canAddVersion {
                commands.append(RowCommand("Add as New Version…"){[weak self] in self?.requestedVersion=item;self?.close()})
            }
        }
        let visible=targets.filter{!$0.state.isUnavailable || [.modified,.trashed].contains($0.state.state)}.map(\.state.location)
        if !visible.isEmpty {commands.append(RowCommand("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting(visible)})}
        if targets.contains(where:{$0.group.source == .targetFolder}) {
            commands.append(RowCommand("Collect Files into Project…"){[weak self] in self?.requestedCollect=true;self?.close()})
        }else if targets.contains(where:{$0.state.isLinked}) {
            commands.append(RowCommand("Copy into Project…"){[weak self] in
                guard let self else{return}
                let chosen=groups(targets)
                let grants=Set(chosen.flatMap(\.urls).compactMap{LinkedAsset.original(at:$0)?.grant})
                let linked=items.filter{item in LinkedAsset.original(at:item.slot).map{grants.contains($0.grant)}==true}
                LinkedAsset.copyIntoProject(groups(targets+linked),in:window){[weak self] in self?.changed()}
            })
        }
        if targets.count==1,let first=targets.first,first.canLocate {
            let title=first.group.source == .targetFolder ? "Relink Folder…":"Relink File…"
            commands.append(RowCommand(title){[weak self] in self?.locate(first)})
        }
        return commands
    }
    private func info(_ item:Item) {
        let alert=NSAlert();alert.messageText=item.name
        alert.informativeText=item.kind+" · "+item.state.title
        let path=NSTextField(wrappingLabelWithString:item.state.location.path)
        path.isSelectable=true;path.preferredMaxLayoutWidth=430
        let title=inspectorHeading(item.state.isUnavailable ? "Last known location":"Location")
        let fields=workStack([title,path],vertical:true)
        fields.spacing=4
        if !item.state.isUnavailable,let attributes=try? item.state.location.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]) {
            var facts=[String]()
            if let size=attributes.fileSize {facts.append(ByteCountFormatter.string(fromByteCount:Int64(size),countStyle:.file))}
            if let date=attributes.contentModificationDate {facts.append("Modified "+date.formatted())}
            let metadata=NSTextField(labelWithString:facts.joined(separator:" · "))
            metadata.isSelectable=true;metadata.font = .preferredFont(forTextStyle:.callout);metadata.textColor = .secondaryLabelColor
            fields.addArrangedSubview(metadata)
        }
        if let digest=item.group.digests[item.slot] {
            let hash=NSTextField(wrappingLabelWithString:digest)
            hash.font = .monospacedSystemFont(ofSize:11,weight:.regular);hash.isSelectable=true;hash.lineBreakMode = .byCharWrapping
            if let last=fields.arrangedSubviews.last {fields.setCustomSpacing(16,after:last)}
            fields.addArrangedSubview(inspectorHeading("Saved SHA-256"));fields.addArrangedSubview(hash)
        }
        alert.fitAccessory(fields,relativeTo:window,preferredWidth:440)
        alert.beginSheetModal(for:window)
    }
    private func locate(_ item:Item) {
        guard let index=items.firstIndex(where:{$0.slot==item.slot && $0.canLocate}) else{return}
        table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
        table.scrollRowToVisible(index)
        if item.group.source == .targetFolder,let project=item.group.project {
            LinkedTargetFolders.locate(item.slot,project:project,in:window){[weak self] in self?.changed()}
        }else{
            LinkedAsset.locateMissing(entries(),in:window,first:item.slot){[weak self] in self?.changed()}
        }
    }
    private func changed(){filesChanged?();refresh()}
    private func updateSelection(){
        for v in details.arrangedSubviews{v.removeFromSuperview()}
        let selected=selected
        let affected=groups(selected),files=Set(affected.flatMap(\.urls)).count
        count.stringValue=selected.isEmpty ? "\(items.count) "+(items.count==1 ? "file":"files"):"\(selected.count) selected"
        if files>selected.count {count.stringValue+=" · Removing this selection also removes related files (\(files) files in total)."}
        remove.title=ImportedFileEntry.removalTitle(affected);remove.setAccessibilityLabel(remove.title)
        remove.isEnabled = !selected.isEmpty
        var choices=commands(selected)
        let missing=items.filter(\.canLocate)
        if !missing.isEmpty {
            let locate=NSMenuItem(title:"Locate Missing Files in Project…",action:nil,keyEquivalent:"")
            let menu=NSMenu()
            for item in missing {
                let command=RowCommand("Locate "+item.name+"…"){[weak self] in self?.locate(item)}
                command.toolTip=item.state.location.path;menu.addItem(command)
            }
            locate.submenu=menu
            if !choices.isEmpty {choices.append(.separator())}
            choices.append(locate)
        }
        actions.removeAllItems();actions.addItem(withTitle:"File Actions")
        for choice in choices{actions.menu?.addItem(choice)}
        actions.isEnabled = !choices.isEmpty
        func note(_ text:String,heading:Bool=false) {
            let field=NSTextField(wrappingLabelWithString:text);field.isSelectable=true
            field.font = .preferredFont(forTextStyle:heading ? .headline:.body)
            if heading {
                field.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
                if let preceding=details.arrangedSubviews.last {details.setCustomSpacing(16,after:preceding)}
            }else{field.textColor = .secondaryLabelColor}
            details.addArrangedSubview(field);field.widthAnchor.constraint(equalTo:details.widthAnchor).isActive=true
            if heading {details.setCustomSpacing(4,after:field)}
        }
        guard selected.count==1,let item=selected.first else {
            note(selected.isEmpty ? "File details":"\(selected.count) files selected",heading:true)
            if selected.isEmpty && !items.isEmpty{note("Select a file to see its location and available actions.")}
            if !selected.isEmpty {
                let statuses=Dictionary(grouping:selected,by:{$0.state.title})
                note(statuses.sorted{$0.key<$1.key}.map{"\($0.key) · \($0.value.count)"}.joined(separator:"\n"))
            }
            let available=selected.filter{!$0.state.isUnavailable}.map(\.state.location)
            if !available.isEmpty {
                details.addArrangedSubview(WorkButton("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting(available)})
            }
            return
        }
        let projects=LinkedAsset.projects(using:item.slot)
        let storage=item.state.isUnavailable && item.state.isLinked ? "Linked · ":""
        note(item.name,heading:true);note(item.kind+" · "+storage+item.state.title+(projects.count>1 ? " · Shared":""))
        if item.relativePath != item.name {note("Import path",heading:true);note(item.relativePath)}
        note(item.state.isUnavailable && ![.modified,.trashed].contains(item.state.state) ? "Last known location":"Location",heading:true)
        let path=item.state.location.path
        let location=NSTextField(labelWithString:(path as NSString).abbreviatingWithTildeInPath)
        location.isSelectable=true;location.lineBreakMode = .byTruncatingMiddle
        location.toolTip=path;location.setAccessibilityValue(path)
        location.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        details.addArrangedSubview(location)
        location.widthAnchor.constraint(equalTo:details.widthAnchor).isActive=true
        if let volume=item.state.offlineVolume {note("Reconnect “"+volume+"” or locate the original on another drive.")}
        if item.state.state == .trashed {note("The original is in the Trash. Put it back or choose “Copy into Project…” before you empty the Trash.")}
        if item.state.state == .modified {
            if item.group.source == .targetFolder {note("A target file is missing or has changed. Choose the folder with the original files.")}
            else{
                note("This file has changed. Locate the original to use this version again. You can still review saved results.")
                if item.canAddVersion {
                    details.addArrangedSubview(WorkButton("Add as New Version…"){[weak self] in self?.requestedVersion=item;self?.close()})
                }else{note("To add an updated chart, import its TI2 together with the chart’s original companion files.")}
            }
        }
        if item.canLocate {
            let relink=WorkButton(item.group.source == .targetFolder ? "Relink Folder…":"Relink File…"){[weak self] in self?.locate(item)}
            relink.bezelColor = .controlAccentColor
            details.addArrangedSubview(relink)
        }else if !item.state.isUnavailable {
            details.addArrangedSubview(WorkButton("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting([item.state.location])})
        }
        if let source=item.group.sources[item.slot] {note("Source",heading:true);note(source)}
        if !projects.isEmpty {note("Used by",heading:true);note(projects.joined(separator:"\n"))}
        if item.group.urls.count>1 {
            note("Related files",heading:true)
            note(item.group.urls.filter{$0 != item.slot}.map(\.lastPathComponent).joined(separator:"\n"))
            note("Lightpress keeps these files together when you copy or remove them.")
        }
        if case .library(let folder)=item.group.source {
            details.addArrangedSubview(WorkButton("Open Import Overview"){[weak self] in
                self?.requestedOverview=folder;self?.close()
            })
        }
    }
    @objc private func removeFiles() {
        removeItems(selected)
    }
    private func groups(_ items:[Item])->[ImportedFileEntry] {
        var groups=[ImportedFileEntry]()
        for item in items where !groups.contains(item.group) {groups.append(item.group)}
        return groups
    }
    private func removeItems(_ items:[Item]){
        let selected=groups(items)
        if !selected.isEmpty{removeSelection(selected,window){[weak self] in self?.changed()}}
    }
    @objc private func close(){window.sheetParent?.endSheet(window)}
}
