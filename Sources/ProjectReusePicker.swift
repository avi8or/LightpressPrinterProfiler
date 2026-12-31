import AppKit

final class ProjectReusePicker:NSObject {
    private let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:840,height:500),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
    private let destinationName:String
    private let destination:ProjectRelationships,sources:[ProfileProject],load:(ProfileProject)->ProjectRelationships
    private let source=NSPopUpButton(),search=FormSearchField(),holder=NSView()
    private static let kinds:[ProjectInventoryItem.Kind]=[.target,.measurement,.profile]
    private lazy var filter=NSSegmentedControl(labels:["All"]+Self.kinds.map(\.rawValue),trackingMode:.selectOne,target:self,action:#selector(filterChanged))
    private let details=NSTextView.scrollableTextView(),summary=NSTextField(wrappingLabelWithString:"")
    private let comparison=NSStackView()
    private let copy=NSButton(checkboxWithTitle:"Copy files into project folder",target:nil,action:nil)
    private let use=NSPopUpButton(),confirm=NSButton(title:"Add",target:nil,action:nil)
    private var inventory:ProjectRelationships?
    private var request=UUID(),proposal:ProjectReuseBatch?,existing:String?
    private var size=""
    private var grid:WorkGrid?
    private let empty=inspectorHeading("")

    static func present(in window:NSWindow,destination:ProjectRelationships,sources:[ProfileProject],name:(ProfileProject)->String,
                        initialSource:UUID?=nil,initialItem:String?=nil,load:@escaping(ProfileProject)->ProjectRelationships,
                        show:@escaping(String)->Void,add:@escaping(ProjectReuseBatch)->Void) {
        let choices=sources.filter{$0.id != destination.project.id && $0.unfiled != true}
        guard !choices.isEmpty else{
            let alert=NSAlert()
            alert.messageText="No other projects to browse"
            alert.informativeText="Create or open another project to share its targets, measurements, or profiles."
            alert.addButton(withTitle:"OK")
            alert.beginSheetModal(for:window);return
        }
        let picker=ProjectReusePicker(destination:destination,sources:choices,name:name,load:load)
        picker.source.selectItem(at:choices.firstIndex{$0.id==initialSource} ?? 0)
        picker.browse(selected:initialItem)
        window.beginSheet(picker.panel){response in
            picker.request=UUID()
            guard response == .OK else{return}
            if let existing=picker.existing {show(existing)}
            else if var batch=picker.proposal {
                batch.ownership=picker.copy.state == .on ? .copy:.link
                batch.useReadings = !picker.use.isHidden && picker.use.indexOfSelectedItem==1
                add(batch)
            }
        }
    }

    static func preview(in window:NSWindow,inventory:ProjectRelationships,name:String,id:String,open:@escaping()->Void) {
        let alert=NSAlert()
        guard let row=inventory.item(id) else{
            alert.messageText="This item is no longer in “"+name+"”."
            alert.addButton(withTitle:"OK");alert.beginSheetModal(for:window);return
        }
        alert.messageText=row.title
        alert.informativeText=name+"\n"+row.detail
        if !row.fields.isEmpty {
            let fields=NSGridView(views:row.fields.prefix(7).map{key,value -> [NSView] in
                let title=inspectorHeading(key),text=NSTextField(wrappingLabelWithString:value)
                text.isSelectable=true;text.preferredMaxLayoutWidth=348
                return [title,text]
            })
            fields.rowSpacing=8;fields.columnSpacing=12
            fields.xPlacement = .leading;fields.yPlacement = .top
            alert.fitAccessory(fields,relativeTo:window,preferredWidth:464)
        }
        alert.addButton(withTitle:"Done");alert.addButton(withTitle:"Open Project")
        alert.beginSheetModal(for:window){answer in if answer == .alertSecondButtonReturn {open()}}
    }

    private init(destination:ProjectRelationships,sources:[ProfileProject],name:(ProfileProject)->String,load:@escaping(ProfileProject)->ProjectRelationships) {
        destinationName=name(destination.project)
        self.destination=destination;self.sources=sources;self.load=load
        super.init()
        panel.title="Add from Another Project";panel.minSize=NSSize(width:624,height:420)
        empty.translatesAutoresizingMaskIntoConstraints=false;empty.isHidden=true
        holder.addSubview(empty)
        NSLayoutConstraint.activate([empty.centerXAnchor.constraint(equalTo:holder.centerXAnchor),
                                     empty.centerYAnchor.constraint(equalTo:holder.centerYAnchor)])
        let title=inspectorHeading("Add to "+destinationName)
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        title.lineBreakMode = .byTruncatingMiddle;title.toolTip=title.stringValue
        source.setAccessibilityLabel("Source project");source.cell?.lineBreakMode = .byTruncatingMiddle
        source.target=self;source.action=#selector(sourceChanged)
        for project in sources {
            let label=name(project)
            source.menu?.addItem(withTitle:label,action:nil,keyEquivalent:"")
            source.lastItem?.toolTip=label+"\n"+Self.settings(project)
        }
        search.setAccessibilityLabel("Search project files");search.placeholderString="Search files and print settings"
        search.target=self;search.action=#selector(filterChanged);search.sendsSearchStringImmediately=true
        filter.selectedSegment=0;filter.setAccessibilityLabel("File type")
        let choose=workStack([inspectorHeading("From"),source,NSView(),search])
        let detail=details.documentView as! NSTextView
        detail.isEditable=false;detail.isRichText=false;detail.drawsBackground=false
        detail.textContainerInset=NSSize(width:6,height:4)
        detail.setAccessibilityLabel("Source and included files")
        details.drawsBackground=false;details.hasVerticalScroller=true;details.autohidesScrollers=true
        summary.font = .preferredFont(forTextStyle:.callout);summary.textColor = .secondaryLabelColor
        let heading=inspectorHeading("For comparison only")
        let reason=NSTextField(wrappingLabelWithString:"These print settings differ. You can’t use these readings to build, refine, or verify a profile.")
        reason.font = .preferredFont(forTextStyle:.body)
        comparison.orientation = .vertical;comparison.alignment = .leading;comparison.spacing=3
        comparison.addArrangedSubview(heading);comparison.addArrangedSubview(reason);comparison.isHidden=true
        for field in [reason,summary] {
            field.setContentCompressionResistancePriority(.required,for:.vertical)
            field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        }
        summary.setContentHuggingPriority(.defaultLow,for:.horizontal)
        copy.target=self;copy.action=#selector(updateSummary)
        use.setAccessibilityLabel("After adding readings")
        let options=workStack([copy,use,NSView()]);options.detachesHiddenViews=true
        let explanation=workStack([comparison,options,summary],vertical:true)
        explanation.detachesHiddenViews=true;explanation.spacing=5
        for item in [comparison,options,summary] as [NSView] {item.widthAnchor.constraint(equalTo:explanation.widthAnchor).isActive=true}
        reason.widthAnchor.constraint(equalTo:comparison.widthAnchor).isActive=true
        confirm.target=self;confirm.action=#selector(accept);confirm.keyEquivalent="\r"
        let cancel=WorkButton("Cancel"){[weak self] in self?.close(.cancel)}
        cancel.keyEquivalent="\u{1b}"
        let buttons=workStack([NSView(),cancel,confirm])
        let content=NSView();panel.contentView=content
        let views:[NSView]=[title,choose,filter,holder,details,explanation,buttons]
        for view in views {content.addSubview(view);view.translatesAutoresizingMaskIntoConstraints=false}
        for view in [title,choose,filter,holder,explanation,buttons] {
            view.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:20).isActive=true
        }
        for view in [title,choose,details,explanation,buttons] {
            view.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-20).isActive=true
        }
        for control in [source,search,title] as [NSView] {
            control.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo:content.topAnchor,constant:18),
            choose.topAnchor.constraint(equalTo:title.bottomAnchor,constant:16),
            source.widthAnchor.constraint(equalTo:choose.widthAnchor,multiplier:0.46),
            search.widthAnchor.constraint(equalTo:choose.widthAnchor,multiplier:0.41),
            filter.topAnchor.constraint(equalTo:choose.bottomAnchor,constant:12),
            holder.topAnchor.constraint(equalTo:filter.bottomAnchor,constant:10),
            details.topAnchor.constraint(equalTo:holder.topAnchor),details.bottomAnchor.constraint(equalTo:holder.bottomAnchor),
            details.leadingAnchor.constraint(equalTo:holder.trailingAnchor,constant:16),
            details.widthAnchor.constraint(equalTo:content.widthAnchor,multiplier:0.34),
            explanation.topAnchor.constraint(equalTo:holder.bottomAnchor,constant:16),
            buttons.topAnchor.constraint(equalTo:explanation.bottomAnchor,constant:8),
            buttons.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-16)
        ])
    }

    private static func settings(_ project:ProfileProject)->String {
        let settings=ProjectRelationships.settings(project.condition)
        return settings.isEmpty ? "No print settings recorded.":settings.map{$0+" · "+$1}.joined(separator:"\n")
    }

    private func describe(_ text:String) {
        guard let field=details.documentView as? NSTextView else{return}
        let result=NSMutableAttributedString()
        for line in text.components(separatedBy:"\n") {
            let heading=line.hasPrefix("# ")
            let content=heading ? String(line.dropFirst(2)):line
            let style:NSFont.TextStyle=heading ? .headline:.callout
            let paragraph=NSMutableParagraphStyle()
            paragraph.paragraphSpacing=heading ? 4:2
            result.append(NSAttributedString(string:content+"\n",attributes:[.font:NSFont.preferredFont(forTextStyle:style),
                                                                           .paragraphStyle:paragraph,.foregroundColor:heading ? NSColor.labelColor:NSColor.secondaryLabelColor]))
        }
        field.textStorage?.setAttributedString(result)
        field.scrollToBeginningOfDocument(nil)
    }

    @objc private func sourceChanged() {browse(selected:nil)}
    private func browse(selected:String?) {
        search.stringValue="";filter.selectedSegment=0
        guard sources.indices.contains(source.indexOfSelectedItem) else{return}
        let token=UUID(),project=sources[source.indexOfSelectedItem],load=self.load
        request=token;proposal=nil;existing=nil;inventory=nil
        confirm.title="Add";confirm.isEnabled=false;copy.isEnabled=false;use.isHidden=true;comparison.isHidden=true
        grid?.removeFromSuperview();grid=nil;empty.isHidden=true
        let label=source.titleOfSelectedItem ?? project.title
        source.setAccessibilityValue(label)
        summary.stringValue="Checking files in “"+label+"”…"
        describe("# Source project\n"+Self.settings(project))
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let found=load(project)
            DispatchQueue.main.async{[weak self] in
                guard let self,self.request==token,found.project.id==project.id else{return}
                self.inventory=found
                self.display(selected:selected)
            }
        }
    }
    @objc private func filterChanged() {display(selected:nil)}
    static func matches(_ inventory:ProjectRelationships,query:String,kind:ProjectInventoryItem.Kind?)->[(item:ProjectInventoryItem,defaultsOnly:Bool)] {
        let projectMatch = !query.isEmpty && Self.settings(inventory.project).localizedCaseInsensitiveContains(query)
        return inventory.items.compactMap{row in
            guard kinds.contains(row.kind),kind==nil || kind==row.kind else{return nil}
            let direct=query.isEmpty || ([row.title,row.detail]+row.fields.map{$0.0+" · "+$0.1}).contains{$0.localizedCaseInsensitiveContains(query)}
            return direct || projectMatch ? (row,!direct):nil
        }
    }
    private func display(selected:String?) {
        guard let inventory else{return}
        let query=search.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let kind=filter.selectedSegment>0 ? Self.kinds[filter.selectedSegment-1]:nil
        let results=Self.matches(inventory,query:query,kind:kind)
        let rows=results.map(\.item)
        let matches=rows.map{destination.existingUse(of:$0.id,from:inventory)}
        let values=rows.enumerated().map{index,row in
            let prefix=results[index].defaultsOnly ? "Source project setting · ":""
            return [row.title,row.kind.rawValue,prefix+(matches[index] != nil ? "In project":row.detail)]
        }
        grid?.removeFromSuperview()
        let list=WorkGrid(["Name","Type","Details"],values,title:"Files in source project")
        grid=list;holder.addSubview(list);list.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([list.leadingAnchor.constraint(equalTo:holder.leadingAnchor),list.trailingAnchor.constraint(equalTo:holder.trailingAnchor),
                                    list.topAnchor.constraint(equalTo:holder.topAnchor),list.bottomAnchor.constraint(equalTo:holder.bottomAnchor)])
        list.table.allowsMultipleSelection=true;list.valueLineBreakMode = .byTruncatingMiddle
        list.table.tableColumns[1].minWidth=104
        list.table.tableColumns[2].minWidth=110
        list.layoutSubtreeIfNeeded();list.fillWidth()
        list.selectionChanged={[weak self,weak list] in
            guard let self,let list else{return}
            let indexes=list.table.selectedRowIndexes.map(list.table.sourceRow).filter{rows.indices.contains($0)}
            self.review(indexes.map{rows[$0]},matches:indexes.compactMap{matches[$0]})
        }
        if let selected,let index=rows.firstIndex(where:{$0.id==selected}) {list.table.selectSourceRow(index)}
        else {list.selectionChanged?()}
        list.isHidden=rows.isEmpty;empty.isHidden = !rows.isEmpty
        if rows.isEmpty {
            empty.stringValue=query.isEmpty ? "No files of this type":"No matching files"
            summary.stringValue=query.isEmpty ? "Choose another file type or source project.":"Clear the search or try another name."
        }
    }

    private func review(_ rows:[ProjectInventoryItem],matches:[String]) {
        guard let inventory else{return}
        let token=UUID();request=token
        confirm.title="Add";confirm.isEnabled=false;comparison.isHidden=true
        proposal=nil;existing=nil;use.isHidden=true;copy.isEnabled=false
        let sections=rows.map{row in
            let fields=row.fields.filter{!($0.0=="File" && $0.1==row.title)}.map{$0+" · "+$1}
            let origin=row.kind == .measurement ? ["Print source · "+row.origin]:[]
            return (["# "+row.title,row.detail]+origin+fields).joined(separator:"\n")
        }
        let defaults="# Source project defaults\n"+Self.settings(inventory.project)
        let preview=(sections+[defaults]).joined(separator:"\n\n")
        describe(preview)
        guard !rows.isEmpty else{summary.stringValue="Select one or more items to review the files they include.";return}
        guard matches.isEmpty else{
            if rows.count==1 {
                existing=matches.first;confirm.title="Show in Project";confirm.isEnabled=true
                summary.stringValue="This item is already in “"+destinationName+"”."
            }else{summary.stringValue="Deselect items marked “In project” to add the other files."}
            return
        }
        guard rows.allSatisfy(\.reusable) else{
            summary.stringValue="Choose available targets, profiles, or complete measurements. You can review earlier scans and simulated readings in the source project."
            return
        }
        summary.stringValue="Checking the selected files…"
        let project=destination.project
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result=Result{
                let plan=try inventory.reuse(rows.map(\.id),in:project)
                return (plan,try plan.size())
            }
            DispatchQueue.main.async{[weak self] in
                guard let self,self.request==token else{return}
                switch result {
                case .failure(let error):
                    self.summary.stringValue="Couldn’t add the selection from “"+inventory.project.title+"”. Review the problem in the file details."
                    self.describe("# Couldn’t verify the selected files\n"+failureDetail(error)+"\n\n"+preview)
                case .success(let (plan,bytes)):
                    self.size=ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
                    self.proposal=ProjectReuseBatch(destination:project,plan:plan)
                    let files=plan.work.record.files.map(\.name).joined(separator:"\n")
                    self.describe((sections+["# Included files\n"+files,defaults]).joined(separator:"\n\n"))
                    self.copy.isEnabled=true;self.confirm.isEnabled=true
                    if plan.input != nil && !plan.comparisonOnly {
                        self.use.removeAllItems()
                        let action=plan.revisions.isEmpty ? "Use These Readings":"Use These Readings in Validate"
                        self.use.addItems(withTitles:["Keep Current Selection",action])
                        self.use.selectItem(at:0);self.use.isHidden=false
                    }
                    self.updateSummary()
                }
            }
        }
    }

    @objc private func updateSummary() {
        guard let plan=proposal?.plan else{return}
        let count=plan.work.record.files.count
        let verb=copy.state == .on ? "Copy":"Link"
        comparison.isHidden = !plan.comparisonOnly
        confirm.title=plan.comparisonOnly ? "Add for Comparison":"Add"
        let space=copy.state == .on ? " ("+size+")":""
        let location=count==1 ? "The original stays where it is.":"The originals stay where they are."
        summary.stringValue="\(verb) \(count) "+(count==1 ? "file":"files")+space+". "+location
    }
    @objc private func accept() {close(.OK)}
    private func close(_ result:NSApplication.ModalResponse) {panel.sheetParent?.endSheet(panel,returnCode:result)}
}
