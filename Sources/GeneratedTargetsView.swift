import AppKit

struct GeneratedTargetSelection:Equatable {
    let folder:URL
    let reference:String?
    let page:String?

    func index(in project:ProfileProject)->Int? {
        let path=folder.standardizedFileURL.path
        if let ref=project.activeGeneratedReference,project.targets.indices.contains(ref.folderIndex),
           ref.filename==reference,project.targets[ref.folderIndex].standardizedFileURL.path==path {
            return ref.folderIndex
        }
        return project.targets.lastIndex{$0.standardizedFileURL.path==path}
    }

    static func opening(_ project:ProfileProject,previous:Self?)->Self? {
        guard let ref=project.activeGeneratedReference else{return previous}
        guard project.targets.indices.contains(ref.folderIndex) else{return nil}
        let folder=project.targets[ref.folderIndex]
        let same=folder.standardizedFileURL.path==previous?.folder.standardizedFileURL.path && ref.filename==previous?.reference
        return Self(folder:folder,reference:ref.filename,page:same ? previous?.page:nil)
    }
}

private final class GeneratedFileList:NSScrollView,NSTableViewDataSource,NSTableViewDelegate {
    let table=RowActionTable()
    var changed:(()->Void)?
    var actions:((Int,URL)->[NSMenuItem])?
    private var files=[URL](),titles=[String](),updating=false
    private var measuredWidth:CGFloat=0
    private lazy var listHeight=heightAnchor.constraint(equalToConstant:28)
    private let font=NSFont.systemFont(ofSize:13)
    init(_ name:String){
        super.init(frame:.zero)
        let column=NSTableColumn(identifier:.init("name"));column.title=name;column.minWidth=30
        table.addTableColumn(column);table.headerView=nil;table.style = .fullWidth
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle;table.intercellSpacing = .zero
        table.allowsEmptySelection=false;table.allowsTypeSelect=true;table.setAccessibilityLabel(name)
        table.delegate=self;table.dataSource=self
        table.actionsForRow={[weak self] row in
            guard let self,files.indices.contains(row) else{return []}
            return actions?(row,files[row]) ?? []
        }
        hasVerticalScroller=true;autohidesScrollers=true;documentView=table;listHeight.isActive=true
    }
    required init?(coder:NSCoder){fatalError()}
    func show(_ files:[URL],titles:[String]?=nil,selected:Int=0){
        updating=true
        self.files=files;self.titles=titles ?? files.map(\.lastPathComponent)
        table.reloadData()
        if files.indices.contains(selected){table.selectRowIndexes(IndexSet(integer:selected),byExtendingSelection:false)}
        measure()
        if files.indices.contains(selected){table.scrollRowToVisible(selected)}
        updating=false
    }
    override func tile(){
        super.tile()
        let width=floor(contentView.bounds.width)
        guard width>0,width != measuredWidth else{return}
        measuredWidth=width;measure()
    }
    private func measure(){
        if !files.isEmpty {
            NSAnimationContext.runAnimationGroup{context in
                context.duration=0;table.noteHeightOfRows(withIndexesChanged:IndexSet(integersIn:files.indices))
            }
        }
        let shown=min(4,files.count)
        let height=shown==0 ? 0:table.rect(ofRow:shown-1).maxY
        listHeight.constant=min(180,max(28,ceil(height)))
    }
    private func height(for title:String)->CGFloat{
        let style=NSMutableParagraphStyle();style.lineBreakMode = .byCharWrapping
        let width=contentView.bounds.width>20 ? contentView.bounds.width-20:280
        let size=(title as NSString).boundingRect(with:NSSize(width:width,height:.greatestFiniteMagnitude),
            options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font,.paragraphStyle:style])
        return max(25,ceil(size.height)+8)
    }
    func numberOfRows(in tableView:NSTableView)->Int{files.count}
    func tableView(_ tableView:NSTableView,heightOfRow row:Int)->CGFloat{height(for:titles[row])}
    func tableView(_ tableView:NSTableView,objectValueFor tableColumn:NSTableColumn?,row:Int)->Any?{titles[row]}
    func tableView(_ tableView:NSTableView,typeSelectStringFor tableColumn:NSTableColumn?,row:Int)->String?{titles[row]}
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView?{
        let cell=NSTableCellView(),name=NSTextField(wrappingLabelWithString:titles[row])
        name.font=font;name.lineBreakMode = .byCharWrapping;name.translatesAutoresizingMaskIntoConstraints=false
        cell.textField=name;cell.addSubview(name);cell.toolTip=files[row].path
        NSLayoutConstraint.activate([name.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:6),name.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-6),
            name.centerYAnchor.constraint(equalTo:cell.centerYAnchor)])
        return cell
    }
    func tableViewSelectionDidChange(_ notification:Notification){if !updating && files.indices.contains(table.selectedRow){changed?()}}
}

private struct GeneratedReference {
    let name:String
    let design:ImportedTargetDesign?
    let pages:[URL]
    let detail:String
    var printFiles=TargetPrintFiles()
    var layoutLimitation:String?
    var patchCount:Int=0
    var fileCount:Int=0

    static func load(folder:URL,project:UUID,index:Int,slot:GeneratedSlot)throws->[Self] {
        let designs=try ChartAssets.designs(in:folder,project:project,index:index,slot:slot)
        let manifest=folder.appendingPathComponent("SHA256SUMS")
        let inventory=ProjectFolderExport.regularMember(manifest,in:folder) ? try ChartAssets.manifestHashes(manifest):[:]
        let names=inventory.keys.sorted()
        let references=Set(names.filter{($0 as NSString).pathExtension.lowercased()=="ti2" && $0==($0 as NSString).lastPathComponent})
            .union(designs.map(\.file.name))
        let ambiguous=ChartAssets.ambiguousPageStems(Array(references))
        return references.sorted{a,b in
            let full=a.hasSuffix("-full.ti2"),other=b.hasSuffix("-full.ti2")
            return full != other ? full:a.localizedStandardCompare(b) == .orderedAscending
        }.map{name in
            let reference=folder.appendingPathComponent(name)
            let design=designs.first{$0.file.name==name}
            let recorded=names.filter{$0==($0 as NSString).lastPathComponent}.map{folder.appendingPathComponent($0)}
                .filter{ChartAssets.printedPage($0,for:reference,excluding:ambiguous)}
            let pages=Set(((design?.pages ?? [])+recorded).map{$0.resolvingSymlinksInPath().standardizedFileURL}).sorted{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
            var known=TargetPrintFiles(pages:pages)
            for page in pages {
                if let hash=inventory[page.lastPathComponent] {known.expected[page] = .init(name:page.lastPathComponent,sha256:hash)}
            }
            guard let design else{return Self(name:name,design:nil,pages:pages,detail:"Measurement reference missing.",printFiles:known)}
            guard let table=try? WorkTable.read(reference,indexOnly:true).first,table.kind=="CTI2",table.sourceDigest==design.file.digest else{
                return Self(name:name,design:nil,pages:pages,detail:"Couldn’t verify this measurement reference.",printFiles:known)
            }
            var facts=[table.rows.count==1 ? "1 patch in this reference":"\(table.rows.count) patches in this reference"]
            facts.append(design.stockSummary(table))
            let limit=SavedChartRecipes.layoutLimitation(table)
            if let limit {facts.append(limit)}
            let files=design.printFiles
            return Self(name:name,design:design,pages:files.pages,detail:facts.joined(separator:" · "),printFiles:files,layoutLimitation:limit,
                        patchCount:table.rows.count,fileCount:files.expectedCount)
        }
    }
}

final class GeneratedTargetsView:NSScrollView {
    private let projectID:UUID,folders:[URL],slots:[GeneratedSlot]
    private let targetActions=NSPopUpButton(frame:.zero,pullsDown:true)
    private let selectionChanged:((GeneratedTargetSelection)->Void)?,open:(ImportedTargetDesign,Int)->Void
    private let selectDesign:((ImportedTargetDesign)->Void)?,remove:((URL)->Void)?
    private let newLayout:((ImportedTargetDesign,[ImportedTargetDesign])->Void)?
    private let exports=GeneratedFileList("Saved target"),references=NSPopUpButton(),pages=GeneratedFileList("Print file")
    private let referenceDetails=NSStackView()
    private let referenceName=NSTextField(wrappingLabelWithString:""),pageName=NSTextField(wrappingLabelWithString:"")
    private let facts=NSTextField(wrappingLabelWithString:""),notice=NSTextField(wrappingLabelWithString:"")
    private let canvas=ImportedPageCanvas(),proof=NSView()
    private let loader=OperationQueue()
    private var request=0,contents=[GeneratedReference]()
    private var wide=[NSLayoutConstraint](),compact=[NSLayoutConstraint]()
    private lazy var record=WorkButton("Record Print…"){[weak self] in self?.openReference(3)}
    private lazy var measure=WorkButton("Measure…"){[weak self] in self?.openReference(4)}
    private lazy var layoutButton=RowCommand("New Layout from This Target"){[weak self] in
        guard let self,let source=reference?.design else{return}
        newLayout?(source,contents.compactMap(\.design))
    }
    private lazy var removeButton=RowCommand("Remove Target…"){[weak self] in
        guard let self,let index=folderIndex else{return}
        remove?(folders[index])
    }
    private lazy var revealTarget=RowCommand("Show Target in Finder"){[weak self] in
        guard let self,let index=folderIndex else{return}
        NSWorkspace.shared.activateFileViewerSelecting([folders[index]])
    }
    private lazy var reveal=WorkButton("Show in Finder"){[weak self] in
        guard let self,let url=revealURL else{return}
        reference?.printFiles.reveal([url],in:window)
    }
    private var folderIndex:Int? {
        let index=folders.count-1-exports.table.selectedRow
        return folders.indices.contains(index) ? index:nil
    }
    private var reference:GeneratedReference? {
        contents.indices.contains(references.indexOfSelectedItem) ? contents[references.indexOfSelectedItem]:nil
    }
    private var page:URL? {
        guard let files=reference?.pages,files.indices.contains(pages.table.selectedRow) else{return nil}
        return files[pages.table.selectedRow]
    }
    private var revealURL:URL? {
        guard let index=folderIndex,let page,ProjectFolderExport.regularMember(page,in:folders[index]) else{return nil}
        return page
    }

    init(project:ProfileProject,revise:@escaping(Int)->Void,regroup:@escaping(Int)->Void,selection:GeneratedTargetSelection?=nil,
         selectionChanged:((GeneratedTargetSelection)->Void)?=nil,selectDesign:((ImportedTargetDesign)->Void)?=nil,
         newLayout:((ImportedTargetDesign,[ImportedTargetDesign])->Void)?=nil,remove:((URL)->Void)?=nil,open:@escaping(ImportedTargetDesign,Int)->Void) {
        let folders=project.targets,grouping=project.targetGroups
        self.projectID=project.id;self.folders=folders;slots=folders.indices.map(project.generatedSlot(at:))
        self.selectionChanged=selectionChanged;self.open=open
        self.selectDesign=selectDesign;self.newLayout=newLayout;self.remove=remove
        super.init(frame:.zero)
        loader.maxConcurrentOperationCount=1;loader.qualityOfService = .userInitiated
        drawsBackground=false;hasVerticalScroller=true;autohidesScrollers=true
        let document=WorkFlippedView();documentView=document
        func section(_ control:NSView,_ title:String,action:NSView?=nil)->NSStackView {
            let name=inspectorHeading(title)
            name.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
            let heading=workStack([name,NSView()])
            if let action {heading.addArrangedSubview(action)}
            let section=workStack([heading,control],vertical:true);section.spacing=6
            for child in [heading,control] {child.widthAnchor.constraint(equalTo:section.widthAnchor).isActive=true}
            return section
        }
        references.target=self;references.action=#selector(selectReference);references.setAccessibilityLabel("Measurement reference")
        references.cell?.lineBreakMode = .byTruncatingMiddle;references.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        exports.changed={[weak self] in self?.selectFolder()};pages.changed={[weak self] in self?.selectPage()}
        targetActions.identifier = .init("targetActions")
        targetActions.setAccessibilityLabel("Target actions");targetActions.controlSize = .small
        targetActions.addItem(withTitle:"Target Actions");targetActions.menu?.autoenablesItems=false
        targetActions.menu?.addItem(RowCommand("Revise Target…"){[weak self] in if let index=self?.folderIndex {revise(index)}})
        targetActions.menu?.addItem(RowCommand("Change Grouping…"){[weak self] in if let index=self?.folderIndex {regroup(index)}})
        if newLayout != nil {targetActions.menu?.addItem(layoutButton)}
        targetActions.menu?.addItem(revealTarget)
        if remove != nil {
            targetActions.menu?.addItem(.separator())
            targetActions.menu?.addItem(removeButton)
        }
        exports.actions={[weak self] row,folder in
            let index=folders.count-1-row
            var items:[NSMenuItem]=[RowCommand("Revise Target…"){revise(index)},RowCommand("Change Grouping…"){regroup(index)},.separator(),
                                     RowCommand("Show Target in Finder"){NSWorkspace.shared.activateFileViewerSelecting([folder])}]
            if let remove=self?.remove {items.append(.separator());items.append(RowCommand("Remove Target…"){remove(folder)})}
            return items
        }
        pages.actions={[weak self] _,file in
            guard let files=self?.reference?.printFiles,ProjectFolderExport.regularMember(file,in:file.deletingLastPathComponent()) else{return []}
            return [RowCommand("Show Print File in Finder"){[weak self] in files.reveal([file],in:self?.window)}]
        }
        record.identifier = .init("recordReference");measure.identifier = .init("measureReference")
        record.bezelColor = .controlAccentColor;record.font = .preferredFont(forTextStyle:.headline)
        measure.isBordered=false
        reveal.controlSize = .small;reveal.font = .preferredFont(forTextStyle:.callout)
        reveal.isBordered=false;reveal.contentTintColor = .linkColor
        reveal.setAccessibilityLabel("Show selected print file in Finder")
        let target=section(exports,"Saved targets",action:targetActions)
        let ref=section(references,"Measurement reference"),file=section(pages,"Print files",action:reveal)
        for field in [referenceName,pageName,facts,notice] {
            field.font = .preferredFont(forTextStyle:.body);field.lineBreakMode = .byWordWrapping;field.isSelectable=true
            field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            field.setContentCompressionResistancePriority(.required,for:.vertical)
        }
        pageName.textColor = .secondaryLabelColor
        facts.textColor = .secondaryLabelColor;facts.font = .preferredFont(forTextStyle:.callout)
        notice.preferredMaxLayoutWidth=420;notice.alignment = .center
        referenceDetails.orientation = .vertical;referenceDetails.alignment = .leading;referenceDetails.spacing=6
        for child in [ref,referenceName,facts,file,record,measure] {
            referenceDetails.addArrangedSubview(child)
            child.widthAnchor.constraint(equalTo:referenceDetails.widthAnchor).isActive=true
        }
        for child in [facts,file] {referenceDetails.setCustomSpacing(18,after:child)}
        let details=workStack([target,referenceDetails],vertical:true);details.spacing=18
        for child in [target,referenceDetails] {child.widthAnchor.constraint(equalTo:details.widthAnchor).isActive=true}
        let title=inspectorHeading("Print preview")
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        let preview=workStack([title,pageName,proof,canvas.toolbar],vertical:true)
        preview.spacing=6
        for child in [pageName,proof,canvas.toolbar] {child.widthAnchor.constraint(equalTo:preview.widthAnchor).isActive=true}
        for child in [canvas,notice] {child.translatesAutoresizingMaskIntoConstraints=false;proof.addSubview(child)}
        NSLayoutConstraint.activate([canvas.topAnchor.constraint(equalTo:proof.topAnchor),canvas.bottomAnchor.constraint(equalTo:proof.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo:proof.leadingAnchor),canvas.trailingAnchor.constraint(equalTo:proof.trailingAnchor),
            notice.centerXAnchor.constraint(equalTo:proof.centerXAnchor),notice.centerYAnchor.constraint(equalTo:proof.centerYAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualTo:proof.widthAnchor,constant:-24),proof.heightAnchor.constraint(greaterThanOrEqualToConstant:200)])
        document.translatesAutoresizingMaskIntoConstraints=false
        for child in [preview,details] {child.translatesAutoresizingMaskIntoConstraints=false;document.addSubview(child)}
        let clip=contentView
        let fill=document.heightAnchor.constraint(equalTo:clip.heightAnchor);fill.priority = .defaultLow
        NSLayoutConstraint.activate([document.topAnchor.constraint(equalTo:clip.topAnchor),document.leadingAnchor.constraint(equalTo:clip.leadingAnchor),document.widthAnchor.constraint(equalTo:clip.widthAnchor),
            fill,preview.leadingAnchor.constraint(equalTo:document.leadingAnchor,constant:20),preview.bottomAnchor.constraint(equalTo:document.bottomAnchor,constant:-16),
            details.trailingAnchor.constraint(equalTo:document.trailingAnchor,constant:-20),details.topAnchor.constraint(equalTo:document.topAnchor,constant:8)])
        wide=[details.widthAnchor.constraint(equalTo:document.widthAnchor,multiplier:0.33),preview.trailingAnchor.constraint(equalTo:details.leadingAnchor,constant:-24),
            preview.topAnchor.constraint(equalTo:details.topAnchor),details.bottomAnchor.constraint(lessThanOrEqualTo:preview.bottomAnchor)]
        compact=[details.leadingAnchor.constraint(equalTo:preview.leadingAnchor),preview.trailingAnchor.constraint(equalTo:details.trailingAnchor),
            preview.topAnchor.constraint(equalTo:details.bottomAnchor,constant:18)]
        clip.postsFrameChangedNotifications=true
        NotificationCenter.default.addObserver(self,selector:#selector(reflow),name:NSView.frameDidChangeNotification,object:clip)
        reflow()
        let ordered=Array(folders.reversed()),names=Dictionary(grouping:folders,by:\.lastPathComponent)
        let titles=folders.indices.reversed().map{index -> String in
            let url=folders[index],file=names[url.lastPathComponent]?.count==1 ? url.lastPathComponent:url.path
            guard let group=grouping?.first(where:{$0.revisions[index] != nil}),let n=group.revisions[index] else{return file}
            let title="\(group.name) · revision \(n)"
            return file==group.name ? title:title+"\n"+file
        }
        let selected=selection?.index(in:project).map{folders.count-1-$0}
        exports.show(ordered,titles:titles,selected:selected ?? 0)
        loadFolder(restoring:selected==nil ? nil:selection)
    }
    required init?(coder:NSCoder){fatalError()}
    deinit{loader.cancelAllOperations()}

    @objc private func reflow(){
        let small=contentView.bounds.width<760,requested=small ? compact:wide
        guard let first=requested.first,!first.isActive else{return}
        NSLayoutConstraint.deactivate(small ? wide:compact);NSLayoutConstraint.activate(requested)
    }
    override func layout(){
        super.layout()
        fitReferenceName()
    }
    private func fitReferenceName(){
        let expectedWidth=(referenceName.stringValue as NSString).size(withAttributes:[.font:references.font ?? NSFont.systemFont(ofSize:13)]).width+44
        let hide=reference==nil || references.bounds.width>=expectedWidth
        if hide != referenceName.isHidden {referenceName.isHidden=hide}
    }
    @objc private func selectFolder(){
        if let index=folderIndex {selectionChanged?(GeneratedTargetSelection(folder:folders[index],reference:nil,page:nil))}
        loadFolder(restoring:nil,activate:true)
    }
    private func loadFolder(restoring selection:GeneratedTargetSelection?,activate:Bool=false){
        request+=1;loader.cancelAllOperations()
        contents=[];references.removeAllItems();pages.show([])
        guard let index=folderIndex else{update(message:"No generated targets yet.");return}
        update(message:"Opening saved target…")
        let folder=folders[index],project=projectID,generation=request,slot=slots[index]
        loader.addOperation{[weak self] in
            let result=Result{try GeneratedReference.load(folder:folder,project:project,index:index,slot:slot)}
            DispatchQueue.main.async{[weak self] in
                guard let self,self.request==generation else{return}
                switch result {
                case .failure(let error):
                    let exists=FileManager.default.fileExists(atPath:folder.path)
                    self.update(message:exists ? failureDetail(error,at:folder):
                        "Can’t find “"+folder.lastPathComponent+"”. Reconnect the drive or restore the target folder at "+folder.path+".")
                case .success(let found):
                    self.contents=found;self.references.addItems(withTitles:found.map(\.name))
                    if let name=selection?.reference {
                        guard let index=found.firstIndex(where:{$0.name==name}) else{
                            self.references.select(nil)
                            self.update(message:"The saved reference “"+name+"” is unavailable. Locate the original or choose another reference.")
                            return
                        }
                        self.references.selectItem(at:index)
                    }
                    self.loadPages(restoring:selection?.page,activate:activate)
                }
            }
        }
    }
    @objc private func selectReference(){loadPages(restoring:nil,activate:true)}
    private func loadPages(restoring name:String?,activate:Bool){
        // Restoring the gallery must preserve an imported chart selection
        if activate,let source=reference?.design {selectDesign?(source)}
        let files=reference?.pages ?? []
        let selected=files.firstIndex{$0.lastPathComponent==name} ?? 0
        pages.show(files,selected:selected)
        selectPage()
    }
    @objc private func selectPage(){
        update(message:reference==nil ? "No measurement reference available.":"No print file is available for this reference.")
        if let index=folderIndex {selectionChanged?(GeneratedTargetSelection(folder:folders[index],reference:reference?.name,page:page?.lastPathComponent))}
    }
    private func update(message:String){
        referenceDetails.isHidden=contents.isEmpty
        references.isEnabled = !contents.isEmpty;pages.isHidden=reference?.pages.isEmpty ?? true
        let count=reference?.fileCount ?? 0,patches=reference?.patchCount ?? 0
        record.title=count==0 ? "Record print…" : "Record print for "+count.formatted()+(count==1 ? " file…":" files…")
        measure.title=patches==0 ? "Measure…" : "Measure "+patches.formatted()+(patches==1 ? " patch…":" patches…")
        record.isEnabled=reference?.design != nil;measure.isEnabled=record.isEnabled
        measure.contentTintColor=measure.isEnabled ? .linkColor:.disabledControlTextColor
        layoutButton.isEnabled=record.isEnabled && reference?.layoutLimitation==nil
        layoutButton.toolTip=reference?.layoutLimitation;removeButton.isEnabled=folderIndex != nil
        revealTarget.isEnabled=folderIndex.map{FileManager.default.fileExists(atPath:folders[$0].path)} ?? false
        targetActions.isEnabled=folderIndex != nil
        targetActions.menu?.item(withTitle:"Revise Target…")?.isEnabled=reference?.design != nil
        targetActions.menu?.item(withTitle:"Change Grouping…")?.isEnabled=folderIndex != nil
        reveal.isEnabled=revealURL != nil;reveal.toolTip=revealURL?.path
        referenceName.stringValue=reference?.name ?? "";fitReferenceName()
        facts.stringValue=reference?.detail ?? "";facts.isHidden=reference==nil
        pageName.stringValue=page?.lastPathComponent ?? "";pageName.isHidden=page==nil
        let present=page.flatMap{url in folderIndex.map{ProjectFolderExport.regularMember(url,in:folders[$0])}}==true
        canvas.isHidden = !present;canvas.toolbar.isHidden = !present;notice.isHidden=present
        notice.stringValue=page.map{"Can’t open “"+$0.lastPathComponent+"”. Restore the original print file at "+$0.path+"."} ?? message
        notice.toolTip=notice.stringValue
        if present,let page {
            canvas.open(page,position:"File \(pages.table.selectedRow+1) of \(pages.table.numberOfRows)",clearImmediately:true,checking:reference?.printFiles)
        }
    }
    private func openReference(_ stage:Int){
        guard let source=reference?.design,let index=folderIndex,ProjectFolderExport.regularMember(source.url,in:folders[index]) else{loadFolder(restoring:nil);return}
        open(source,stage)
    }
}
