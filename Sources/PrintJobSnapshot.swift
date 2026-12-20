import AppKit
import CryptoKit
import UniformTypeIdentifiers

struct PrintJobSnapshot:Codable,Equatable,Identifiable {
    struct Page:Codable,Equatable {let name:String,sha256:String}
    let id:UUID, printed:Date, targetSHA256:String
    var name:String, condition:[String:String], pages:[Page], inspection:String
    // A missing automaticName preserves the operator’s mark even if it looks like “Print 1”
    var automaticName:Bool?,expectedFileNames:[String]?
    var mark:String {automaticName==true ? "":name}
    static func fallbackName(in jobs:[Self],for job:Self?=nil)->String {
        if let job,job.automaticName==true{return job.name}
        var number=(jobs.firstIndex{$0.id==job?.id} ?? jobs.count)+1
        let used=Set(jobs.filter{$0.id != job?.id}.map(\.name))
        while used.contains("Print \(number)"){number+=1}
        return "Print \(number)"
    }

    static func readPages(_ urls:[URL],targetPages:[URL:Page]?)throws->[Page] {
        try urls.map{url in
            let digest=try OpenWork.stream(url).digest
            guard let targetPages else{return Page(name:url.lastPathComponent,sha256:digest)}
            guard let expected=targetPages[url] else{throw WorkError("No saved checksum identifies "+url.lastPathComponent+" as a target page. Choose Other Files… to record the file used for this print.")}
            guard digest==expected.sha256 else{throw WorkError(expected.name+" differs from the saved target page. Restore the original or choose Other Files… to record a substitute.")}
            return expected
        }
    }

    static let fields=[
        ("printerModel","Printer model"),("printerUnit","Printer unit"),("paperManufacturer","Paper manufacturer"),("paperName","Paper"),("paperSide","Printable side"),
        ("baseMedium","Media setting"),("inkUsage","Ink Usage"),("inkBehavior","Black ink / clear coat"),
        ("qualitySetting","Print quality"),("printDirection","Print direction"),("scale","Scale / actual size"),
        ("colorBypass","Color correction")]
    static let details=[("printerMake","Manufacturer"),("printApp","Application / version"),("inkSet","Ink set"),("printerCalibration","Calibration"),
                        ("firmware","Firmware"),("driverVersion","Driver / media database")]
    static func known(_ value:String?)->Bool {
        guard let text=value?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased(),!text.isEmpty else{return false}
        return !["unknown","not known","not recorded","not verified","not yet recorded","unspecified","?"].contains(text)
    }
    // Existing receipt hashes omit paperManufacturer, so check it separately for conflicts
    private static let identityFields=fields.filter{$0.0 != "paperManufacturer"}
    static let compared=fields+details.filter{["printerMake","inkSet","printerCalibration"].contains($0.0)}
    static func conflict(_ a:[String:String],_ b:[String:String])->Bool {
        compared.contains{key,_ in known(a[key]) && known(b[key]) && a[key]!.trimmingCharacters(in:.whitespacesAndNewlines) != b[key]!.trimmingCharacters(in:.whitespacesAndNewlines)}
    }
    var missing:[String]{Self.identityFields.filter{!Self.known(condition[$0.0])}.map(\.1)}
    var conditionID:String? {
        guard missing.isEmpty else{return nil}
        let locked=Dictionary(uniqueKeysWithValues:Self.identityFields.map{($0.0,condition[$0.0]!.trimmingCharacters(in:.whitespacesAndNewlines))})
        let encoder=JSONEncoder();encoder.outputFormatting = [.sortedKeys]
        guard let data=try? encoder.encode(locked) else{return nil}
        return SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    func fillingMissing(_ supplied:[String:String],pages proposed:[Page],inspection note:String)throws->Self {
        var copy=self
        for (key,value) in supplied where Self.known(value) {
            if Self.known(condition[key]),condition[key] != value {throw WorkError("If you changed a print setting, record a new print job.")}
            copy.condition[key]=value
        }
        if !pages.isEmpty && !proposed.isEmpty && pages != proposed {throw WorkError("The print files differ from the recorded print.")}
        if pages.isEmpty {copy.pages=proposed}
        copy.inspection=note
        return copy
    }
}

final class PrintableFileRow:NSStackView {
    private let inventory:TargetPrintFiles
    private(set) var verified=[URL]()
    private var refreshID=0
    private let text=NSTextField(wrappingLabelWithString:""),button=NSButton()
    init(_ files:TargetPrintFiles) {
        inventory=files
        super.init(frame:.zero);orientation = .horizontal;alignment = .centerY;spacing=8
        text.font = .systemFont(ofSize:13,weight:.medium);text.preferredMaxLayoutWidth=480
        text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        button.bezelStyle = .rounded;button.target=self;button.action=#selector(reveal)
        addArrangedSubview(text);addArrangedSubview(button)
        refresh()
    }
    required init?(coder:NSCoder){fatalError()}
    func refresh() {
        refreshID+=1
        text.stringValue="Checking print files…";text.toolTip=nil;button.isHidden=true
        DispatchQueue.global(qos:.userInitiated).async { [weak self,inventory,refreshID] in
            let result=inventory.checkedPages()
            DispatchQueue.main.async{[weak self] in
                guard let self,self.refreshID==refreshID else{return}
                self.show(result.files,unavailable:result.unavailable)
            }
        }
    }
    private func show(_ files:[URL],unavailable:[String]) {
        verified=files
        let names=files.map(\.lastPathComponent)
        if !unavailable.isEmpty {
            text.stringValue="\(files.count) of \(inventory.expectedCount) print files verified. Missing, changed or unverified · "+unavailable.joined(separator:", ")+"."
        }else if let first=names.first {
            text.stringValue=names.count==1 ? "File to print · "+first:"\(names.count) files to print · "+first+" … "+names[names.count-1]
        }else{text.stringValue="No printable file is available for this chart."}
        text.toolTip=text.stringValue
        button.title=files.count==1 ? "Show File in Finder":"Show Files in Finder";button.isHidden=files.isEmpty
        button.toolTip=files.map(\.path).joined(separator:"\n")
        button.setAccessibilityLabel(button.title+" · "+names.joined(separator:", "))
        NSAccessibility.post(element:text,notification:.valueChanged)
    }
    @objc private func reveal(){
        inventory.reveal(verified,in:window){[weak self] _ in self?.refresh()}
    }
}

final class PrintJobEditor:NSObject {
    static func makeView(target:ProjectMeasurements.Input,condition:[String:String],jobs:[PrintJobSnapshot],
                         printFiles:TargetPrintFiles,openTarget:(()->Void)?=nil,readings:((UUID)->[ProjectRelationships.PrintReading])?=nil,openReading:((ProjectRelationships.PrintReading,Bool)->Void)?=nil,prepared:((PrintJobEditor)->Void)?=nil,save:@escaping(PrintJobSnapshot)throws->Void)->NSView {
        let editor=PrintJobEditor(target:target,condition:condition,jobs:jobs,files:printFiles,save:save)
        editor.openTarget=openTarget;editor.measurements=readings;editor.openReading=openReading
        let view=PrintJobPage();view.owner=editor;editor.populate(view);prepared?(editor);return view
    }
    private final class PrintJobPage:NSView {var owner:PrintJobEditor?}
    private let target:ProjectMeasurements.Input,planned:[String:String],save:(PrintJobSnapshot)throws->Void
    private var jobs:[PrintJobSnapshot],pages=[URL](),fields=[String:NSTextField]()
    private let selector=NSPopUpButton(),name=FormTextField(),printed=NSDatePicker(),raster=NSPopUpButton(),inspection=FormTextField(),message=NSTextField(wrappingLabelWithString:"")
    private let choices=workStack([],vertical:true),markHint=NSTextField(wrappingLabelWithString:"")
    private var pageChecks=[NSButton]()
    private var checkingTarget:Bool {raster.isEnabled && raster.selectedTag()==0}
    private var selectedCount:Int {pageChecks.filter{$0.state == .on}.count}
    private var submit:NSButton!,rasterChoice=0
    private let feedback=NSTextField(wrappingLabelWithString:"")
    private func report(_ text:String){
        feedback.stringValue=text
        if let window=feedback.window {
            NSAccessibility.post(element:window,notification:.announcementRequested,userInfo:[.announcement:text,.priority:NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
    private lazy var revealPages=WorkButton("Show in Finder"){[weak self] in
        guard let self else{return}
        if self.checkingTarget {
            self.targetFiles.reveal(self.pages,in:self.raster.window){[weak self] error in
                self?.report(failureDetail(error));self?.printFiles.refresh()
            }
            return
        }
        let available=ChartAssets.availablePrintFiles(self.pages)
        let missing=self.pages.filter{!available.contains($0)}.map(\.lastPathComponent)
        if !missing.isEmpty {self.report("Missing print files · "+missing.joined(separator:", "))}
        if !available.isEmpty {NSWorkspace.shared.activateFileViewerSelecting(available)}
    }
    private(set) var isSaving=false
    private var displayedIndex=0
    var selected:PrintJobSnapshot? {jobs.indices.contains(displayedIndex-1) ? jobs[displayedIndex-1]:nil}
    var selectionChanged:(()->Void)?
    private struct Draft:Equatable {
        let name:String,date:Date,condition:[String:String],inspection:String,pages:[URL]
        let selections:[Bool]?
    }
    private var original:Draft?
    private var draft:Draft {Draft(name:name.stringValue,date:printed.dateValue,condition:fields.mapValues(\.stringValue),inspection:inspection.stringValue,pages:pages,selections:checkingTarget ? pageChecks.map{$0.state == .on}:nil)}

    func uses(_ slots:[URL])->Bool {
        let inputs=([target.url]+pages).map{$0.standardizedFileURL.path}
        return slots.contains{slot in
            let path=LinkedAsset.availability(at:slot,deferHash:true).location.standardizedFileURL.path
            return inputs.contains{$0==path || $0.hasPrefix(path+"/")}
        }
    }
    func approveLeaving(in window:NSWindow,then:@escaping()->Void)->Bool {
        if isSaving {
            report("Wait for Lightpress to check the files and save this print.")
            return false
        }
        guard let original,draft != original else{return true}
        guard window.attachedSheet==nil else{return false}
        let alert=NSAlert()
        alert.messageText="Save your changes to this print?"
        alert.informativeText="Discarding changes will lose your edits to this sheet’s label, settings and inspection notes."
        alert.addButton(withTitle:"Save");alert.addButton(withTitle:"Discard").hasDestructiveAction=true
        alert.addButton(withTitle:"Cancel").keyEquivalent="\u{1b}"
        alert.beginSheetModal(for:window){answer in
            if answer == .alertFirstButtonReturn {self.commit(afterSave:then)}
            else if answer == .alertSecondButtonReturn {self.loadJob();DispatchQueue.main.async(execute:then)}
        }
        return false
    }
    private var openTarget:(()->Void)?,measurements:((UUID)->[ProjectRelationships.PrintReading])?,openReading:((ProjectRelationships.PrintReading,Bool)->Void)?
    private let related=NSPopUpButton(frame:.zero,pullsDown:true)
    private func relatedCommands(){
        func fill(_ menu:NSMenu){
            menu.removeAllItems()
            if let openTarget {menu.addItem(RowCommand("Open Target",openTarget))}
            guard let printID=selected?.id,let measurements else{return}
            let files=measurements(printID)
            if files.isEmpty {let empty=NSMenuItem(title:"No readings for this print",action:nil,keyEquivalent:"");empty.isEnabled=false;menu.addItem(empty)}
            let labels=Dictionary(grouping:files,by:\.label)
            for reading in files {
                let label=(labels[reading.label]?.count ?? 0)>1 ? reading.label+" · "+reading.file.id.uuidString.prefix(8):reading.label
                menu.addItem(RowCommand("Open "+label){[weak self] in self?.openReading?(reading,false)})
                menu.addItem(RowCommand("Show "+label+" in Finder"){[weak self] in self?.openReading?(reading,true)})
            }
        }
        let menu=NSMenu();fill(menu);selector.menu?.items.forEach{$0.toolTip=$0.title}
        related.menu=menu;menu.insertItem(withTitle:"Print Actions",action:nil,keyEquivalent:"",at:0)
        related.isHidden=menu.items.count<2
    }
    private let printFiles:PrintableFileRow
    private let targetFiles:TargetPrintFiles
    private init(target:ProjectMeasurements.Input,condition:[String:String],jobs:[PrintJobSnapshot],files:TargetPrintFiles,save:@escaping(PrintJobSnapshot)throws->Void){
        self.target=target;planned=condition;self.jobs=jobs.filter{$0.targetSHA256==target.file.digest}
        printFiles=PrintableFileRow(files);targetFiles=files;self.save=save
    }
    private func jobTitle(_ job:PrintJobSnapshot)->String {
        job.name+" · "+job.printed.formatted(date:.abbreviated,time:.shortened)+" · "+String(job.id.uuidString.prefix(8))
    }
    private func populate(_ page:NSView){
        let scroll=NSScrollView()
        scroll.hasVerticalScroller=true;scroll.drawsBackground=false
        scroll.translatesAutoresizingMaskIntoConstraints=false;page.addSubview(scroll)
        NSLayoutConstraint.activate([scroll.topAnchor.constraint(equalTo:page.topAnchor),scroll.leadingAnchor.constraint(equalTo:page.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:page.trailingAnchor)])
        let body=workStack([],vertical:true),doc=WorkFlippedView()
        scroll.documentView=doc;doc.addSubview(body);body.alignment = .leading;body.spacing=12;body.edgeInsets = .init(top:4,left:20,bottom:20,right:20)
        doc.translatesAutoresizingMaskIntoConstraints=false;body.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([doc.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),doc.topAnchor.constraint(equalTo:scroll.contentView.topAnchor),
                                     doc.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),body.leadingAnchor.constraint(equalTo:doc.leadingAnchor),
                                     body.topAnchor.constraint(equalTo:doc.topAnchor),body.widthAnchor.constraint(equalTo:doc.widthAnchor),body.bottomAnchor.constraint(equalTo:doc.bottomAnchor)])
        let instructions=NSTextField(wrappingLabelWithString:WorkflowHelp.printSheet.text)
        instructions.preferredMaxLayoutWidth=560
        let title=inspectorHeading("Record print")
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        body.addArrangedSubview(title)
        do {try PrintedPatchLayout.requireReadableLabels(target.table)}catch{
            let warning=NSTextField(wrappingLabelWithString:failureDetail(error))
            body.addArrangedSubview(warning);warning.widthAnchor.constraint(equalTo:body.widthAnchor,constant:-40).isActive=true
        }
        body.addArrangedSubview(printFiles);printFiles.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        let source=NSTextField(labelWithString:"Measurement reference · "+target.file.name+" · "+String((target.file.digest ?? "").prefix(12)))
        source.textColor = .secondaryLabelColor;source.lineBreakMode = .byTruncatingMiddle
        source.toolTip=source.stringValue;source.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let reference=workStack([source,finderButton(target.url,title:"Show Reference in Finder")])
        body.addArrangedSubview(reference);reference.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        selector.addItem(withTitle:"New printed job")
        for j in jobs{selector.menu?.addItem(withTitle:jobTitle(j),action:nil,keyEquivalent:"")}
        selector.target=self;selector.action=#selector(chooseJob);selector.setAccessibilityLabel("Recorded print job")
        selector.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let history=workStack([inspectorHeading("Print history"),selector,related])
        body.addArrangedSubview(history);history.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        name.placeholderString="Name or print-job ticket";name.setAccessibilityLabel("Print name or mark (optional)")
        markHint.textColor = .secondaryLabelColor;markHint.preferredMaxLayoutWidth=338
        printed.datePickerStyle = .textFieldAndStepper;printed.datePickerElements = [.yearMonthDay,.hourMinute];printed.setAccessibilityLabel("Printed at")
        raster.target=self;raster.action=#selector(chooseRaster);raster.setAccessibilityLabel("Printed files")
        for (index,filename) in targetFiles.names.enumerated() {
            let box=NSButton(checkboxWithTitle:filename,target:self,action:#selector(showPages))
            box.lineBreakMode = .byTruncatingMiddle;box.toolTip=filename
            box.widthAnchor.constraint(lessThanOrEqualToConstant:338).isActive=true
            if targetFiles.expectedCount>1 {
                let menu=NSMenu()
                menu.addItem(RowCommand("Select Only This File"){[weak self] in self?.selectFiles(only:index)})
                menu.addItem(RowCommand("Select All Target Files"){[weak self] in self?.selectFiles(only:nil)})
                box.menu=menu
            }
            choices.addArrangedSubview(box);pageChecks.append(box)
        }
        var rows=[[NSView]](),headings=[Int]()
        func section(_ title:String){headings.append(rows.count);rows.append([inspectorHeading(title),NSGridCell.emptyContentView])}
        func row(_ title:String,_ control:NSView){
            let caption=NSTextField(labelWithString:title);caption.textColor = .secondaryLabelColor;rows.append([caption,control])
        }
        func settings(_ list:[(String,String)]){
            for (key,title) in list {
                let f=FormTextField();f.placeholderString="Not recorded";f.setAccessibilityLabel(title);fields[key]=f;row(title,f)
            }
        }
        row("Print name or mark",name);row("",markHint)
        row("Printed at",workStack([printed,printedAtInfo()]))
        section("Which files did you print?")
        row("Printed files",workStack([raster,revealPages]))
        message.isSelectable=true;message.textColor = .secondaryLabelColor;message.preferredMaxLayoutWidth=338
        let fileDetails=workStack([choices,message],vertical:true);fileDetails.detachesHiddenViews=true
        row("",fileDetails)
        section("Print condition");settings(PrintJobSnapshot.fields)
        section("Software and hardware");settings(PrintJobSnapshot.details)
        section("Inspection");inspection.placeholderString="Print defects, usable sheets or job notes";row("Notes",inspection)
        inspection.setAccessibilityLabel("Inspection")
        let grid=NSGridView(views:rows);grid.rowAlignment = .firstBaseline;grid.rowSpacing=8;grid.columnSpacing=10
        grid.column(at:0).xPlacement = .trailing;grid.column(at:1).xPlacement = .fill;grid.column(at:1).width=340
        for index in headings {
            grid.mergeCells(inHorizontalRange:NSRange(location:0,length:2),verticalRange:NSRange(location:index,length:1))
            grid.cell(atColumnIndex:0,rowIndex:index).xPlacement = .leading
            if index>0 {grid.row(at:index).topPadding=14}
        }
        // Prevent the stack from stretching the label column beside the fixed-width fields
        grid.setContentHuggingPriority(.required,for:.horizontal)
        body.addArrangedSubview(grid)
        body.addArrangedSubview(instructions)
        instructions.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        submit=WorkButton("Record printed job"){[weak self] in self?.commit()}
        submit.keyEquivalent="\r"
        feedback.isSelectable=true;feedback.setAccessibilityLabel("Print status")
        feedback.setContentHuggingPriority(.defaultLow,for:.horizontal)
        let footer=workStack([feedback]),divider=NSBox();divider.boxType = .separator
        footer.distribution = .gravityAreas;footer.addView(submit,in:.trailing)
        for view in [divider,footer] as [NSView] {view.translatesAutoresizingMaskIntoConstraints=false;page.addSubview(view)}
        NSLayoutConstraint.activate([scroll.bottomAnchor.constraint(equalTo:divider.topAnchor),
            divider.leadingAnchor.constraint(equalTo:page.leadingAnchor),divider.trailingAnchor.constraint(equalTo:page.trailingAnchor),
            footer.topAnchor.constraint(equalTo:divider.bottomAnchor,constant:10),footer.leadingAnchor.constraint(equalTo:page.leadingAnchor,constant:20),
            footer.trailingAnchor.constraint(equalTo:page.trailingAnchor,constant:-20),footer.bottomAnchor.constraint(equalTo:page.bottomAnchor,constant:-12)])
        loadJob()
    }
    func showRecord(_ id:UUID) {
        guard let index=jobs.firstIndex(where:{$0.id==id}) else{return}
        selector.selectItem(at:index+1)
        chooseJob()
    }
    @objc private func chooseJob(){
        let next=selector.indexOfSelectedItem
        guard next != displayedIndex else{return}
        selector.selectItem(at:displayedIndex)
        let choose={self.displayedIndex=next;self.selector.selectItem(at:next);self.loadJob()}
        if original==draft {choose();return}
        guard let window=selector.window else{return}
        if approveLeaving(in:window,then:choose){choose()}
    }
    private func loadJob(){
        feedback.stringValue=""
        relatedCommands()
        let current=selected;name.stringValue=current?.mark ?? ""
        markHint.stringValue="Enter the mark on the sheets or leave blank for “"+PrintJobSnapshot.fallbackName(in:jobs,for:current)+"”."
        name.setAccessibilityHelp(markHint.stringValue)
        printed.dateValue=current?.printed ?? Date();printed.isEnabled=current==nil
        inspection.stringValue=current?.inspection ?? "";pages=[]
        for box in pageChecks{box.state = .on}
        for (key,field) in fields{field.stringValue=(current?.condition ?? planned)[key] ?? "";field.isEnabled=current==nil || !PrintJobSnapshot.known(current?.condition[key])}
        raster.removeAllItems();raster.isEnabled=current?.pages.isEmpty ?? true
        if !raster.isEnabled {raster.addItem(withTitle:"Recorded with the job")}
        else{
            let expected=targetFiles.expectedCount
            if expected>0 {raster.addItem(withTitle:"Target’s pages (\(expected))");raster.lastItem?.tag=0}
            raster.addItem(withTitle:"Other Files…");raster.lastItem?.tag=1;raster.addItem(withTitle:"Not recorded");raster.lastItem?.tag=2
            raster.selectItem(withTag:current==nil && expected>0 ? 0:2)
        }
        rasterChoice=raster.indexOfSelectedItem
        submit.title=current==nil ? "Record printed job":"Save changes"
        showPages()
        original=draft;selectionChanged?()
    }
    @objc private func chooseRaster(){
        guard raster.selectedTag()==1 else{pages=[];rasterChoice=raster.indexOfSelectedItem;showPages();return}
        guard let window=raster.window else{raster.selectItem(at:rasterChoice);return}
        let p=NSOpenPanel();p.title="Choose the files used for this print";p.allowsMultipleSelection=true;p.canChooseDirectories=false
        p.allowedContentTypes=[.tiff]+["ps","eps"].compactMap{UTType(filenameExtension:$0)};p.beginSheetModal(for:window){[weak self] result in
            guard let self else{return}
            if result == .OK {pages=p.urls;rasterChoice=raster.indexOfSelectedItem;showPages()}else{raster.selectItem(at:rasterChoice)}
        }
    }
    private func selectFiles(only index:Int?){
        guard checkingTarget,!isSaving else{return}
        for (i,box) in pageChecks.enumerated(){box.state = index==nil || i==index ? .on:.off}
        showPages()
    }
    @objc private func showPages(){
        choices.isHidden = !checkingTarget
        submit.isEnabled = !checkingTarget || selectedCount>0
        var lines=[String]()
        if let job=selected {
            lines.append(job.missing.isEmpty ? "Print condition recorded.":"Not yet recorded: "+job.missing.joined(separator:", ")+".")
            if let names=job.expectedFileNames,!names.isEmpty {lines.append("Expected for this target · "+names.joined(separator:", "))}
        }
        if checkingTarget {
            pages=targetFiles.pages.enumerated().compactMap{pageChecks[$0.offset].state == .on ? $0.element:nil}
            feedback.stringValue=selectedCount==0 ? "Select a file or choose “Not recorded”.":"\(selectedCount) of \(targetFiles.expectedCount) files selected"
        }else if let job=selected,!job.pages.isEmpty {
            lines.append("Printed files · SHA-256")
            lines.append(contentsOf:job.pages.map{$0.name+" · "+$0.sha256.prefix(12)})
            feedback.stringValue="\(job.pages.count) print file\(job.pages.count==1 ? "":"s") recorded"
        }else{
            lines.append(pages.isEmpty ? "Print files not recorded.":pages.map(\.lastPathComponent).joined(separator:" · "))
            feedback.stringValue=pages.isEmpty ? "No print files selected":"\(pages.count) other file\(pages.count==1 ? "":"s") selected"
        }
        revealPages.isHidden=pages.isEmpty
        message.stringValue=lines.joined(separator:"\n");message.isHidden=lines.isEmpty
    }
    private func commit(afterSave:(()->Void)?=nil){
        guard !isSaving else{return}
        guard let hash=target.file.digest else{report("Reopen the target to verify its print record.");return}
        let mark=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let title=mark.isEmpty ? PrintJobSnapshot.fallbackName(in:jobs,for:selected):mark
        if checkingTarget {
            guard selectedCount>0 else{report("Select a file or choose “Not recorded”.");return}
            let available=Set(ChartAssets.availablePrintFiles(pages))
            guard pages.count==selectedCount,pages.allSatisfy(available.contains) else{
                printFiles.refresh()
                report("Some print files are missing. Restore them or uncheck any you didn’t print. You can also choose “Other Files…” or “Not recorded”.")
                return
            }
        }
        let checksums=checkingTarget ? targetFiles.expected:nil
        let previous=selected,values=fields.mapValues{ $0.stringValue.trimmingCharacters(in:.whitespacesAndNewlines) },note=inspection.stringValue,urls=pages,date=printed.dateValue
        let controls:[NSControl]=[submit,selector,related,name,printed,raster,revealPages,inspection]+Array(fields.values)+pageChecks
        let enabled=controls.map(\.isEnabled)
        isSaving=true;controls.forEach{$0.isEnabled=false};report("Saving “"+title+"” and checking its print files…")
        DispatchQueue.global(qos:.userInitiated).async{[self] in
            let result=Result{()->PrintJobSnapshot in
                guard try OpenWork.stream(target.url).digest==hash else{throw WorkError("The printed target has changed since import.")}
                let rasters=try PrintJobSnapshot.readPages(urls,targetPages:checksums)
                var job:PrintJobSnapshot
                if let previous {
                    job=try previous.fillingMissing(values,pages:rasters,inspection:note)
                    job.name=title
                }else{
                    job=PrintJobSnapshot(id:UUID(),printed:date,targetSHA256:hash,name:title,condition:values,pages:rasters,inspection:note,expectedFileNames:targetFiles.names)
                }
                job.automaticName=mark.isEmpty ? true:nil
                return job
            }
            DispatchQueue.main.async{self.isSaving=false
                for (control,state) in zip(controls,enabled){control.isEnabled=state}
                do{let job=try result.get();try self.save(job)
                    if checksums != nil,!urls.allSatisfy(self.printFiles.verified.contains) {self.printFiles.refresh()}
                    // Select the saved job so another click edits it instead of recording a second print
                    let index=self.jobs.firstIndex{$0.id==job.id} ?? self.jobs.count
                    if index==self.jobs.count {self.jobs.append(job);self.selector.menu?.addItem(withTitle:self.jobTitle(job),action:nil,keyEquivalent:"")}
                    else{self.jobs[index]=job;self.selector.item(at:index+1)?.title=self.jobTitle(job)}
                    self.displayedIndex=index+1;self.selector.selectItem(at:index+1);self.loadJob()
                    self.report("Recorded "+job.name+" · "+String(job.id.uuidString.prefix(8)))
                    afterSave?()}
                catch{
                    if checksums != nil {self.printFiles.refresh()}
                    self.report("Couldn’t save print record “"+title+"”. "+failureDetail(error))
                }
            }
        }
    }
}
