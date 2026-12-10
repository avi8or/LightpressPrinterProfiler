import AppKit
import CryptoKit
import UniformTypeIdentifiers

struct PrintJobSnapshot:Codable,Equatable,Identifiable {
    struct Page:Codable,Equatable {let name:String,sha256:String}
    let id:UUID, printed:Date, targetSHA256:String
    var name:String, condition:[String:String], pages:[Page], inspection:String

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
    // Historical receipts store the hash of these fields. Compare a recorded paper manufacturer separately.
    private static let identityFields=fields.filter{$0.0 != "paperManufacturer"}
    static let compared=fields+details.filter{["printerMake","inkSet"].contains($0.0)}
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
            if Self.known(condition[key]),condition[key] != value {throw WorkError("A changed print setting needs a new printed job.")}
            copy.condition[key]=value
        }
        if !pages.isEmpty && !proposed.isEmpty && pages != proposed {throw WorkError("The print files differ from the recorded print.")}
        if pages.isEmpty {copy.pages=proposed}
        copy.inspection=note
        return copy
    }
}

final class PrintableFileRow:NSStackView {
    let pages:[URL],unlocated:[String]
    private let text=NSTextField(wrappingLabelWithString:""),button=NSButton()
    init(_ pages:[URL],unlocated:[String]) {
        self.pages=pages;self.unlocated=unlocated
        super.init(frame:.zero);orientation = .horizontal;alignment = .centerY;spacing=8
        text.font = .systemFont(ofSize:13,weight:.medium);text.preferredMaxLayoutWidth=480
        text.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        button.bezelStyle = .rounded;button.target=self;button.action=#selector(reveal)
        addArrangedSubview(text);addArrangedSubview(button);_=refresh()
    }
    required init?(coder:NSCoder){fatalError()}
    @discardableResult func refresh()->[URL] {
        let files=ChartAssets.availablePrintFiles(pages),present=Set(files)
        let missing=unlocated+pages.filter{!present.contains($0)}.map(\.lastPathComponent)
        let names=files.map(\.lastPathComponent)
        if !missing.isEmpty {
            text.stringValue="\(files.count) of \(files.count+missing.count) print files available. Missing "+missing.map{"“"+$0+"”"}.joined(separator:", ")+"."
        }else if let first=names.first {
            text.stringValue=names.count==1 ? "File to print · "+first:"\(names.count) files to print · "+first+" … "+names[names.count-1]
        }else{text.stringValue="No printable file is available for this chart."}
        text.toolTip=text.stringValue
        button.title=files.count==1 ? "Show File in Finder":"Show Files in Finder";button.isHidden=files.isEmpty
        button.toolTip=files.map(\.path).joined(separator:"\n")
        button.setAccessibilityLabel(button.title+" · "+names.joined(separator:", "))
        return files
    }
    @objc private func reveal(){
        let files=refresh()
        if !files.isEmpty {NSWorkspace.shared.activateFileViewerSelecting(files)}
    }
}

final class PrintJobEditor:NSObject {
    static func makeView(target:ProjectMeasurements.Input,condition:[String:String],jobs:[PrintJobSnapshot],
                         printFiles:TargetPrintFiles,openTarget:(()->Void)?=nil,readings:((UUID)->[(String,URL)])?=nil,openReading:((URL)->Void)?=nil,prepared:((PrintJobEditor)->Void)?=nil,save:@escaping(PrintJobSnapshot)throws->Void)->NSView {
        let editor=PrintJobEditor(target:target,condition:condition,jobs:jobs,files:printFiles,save:save)
        editor.openTarget=openTarget;editor.measurements=readings;editor.openReading=openReading
        let view=PrintJobPage();view.owner=editor;editor.populate(view);prepared?(editor);return view
    }
    private final class PrintJobPage:NSView {var owner:PrintJobEditor?}
    private let target:ProjectMeasurements.Input,planned:[String:String],save:(PrintJobSnapshot)throws->Void
    private var jobs:[PrintJobSnapshot],pages:[URL], fields=[String:NSTextField]()
    private let selector=NSPopUpButton(),name=FormTextField(),printed=NSDatePicker(),raster=NSPopUpButton(),inspection=FormTextField(),message=NSTextField(wrappingLabelWithString:"")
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
        self.printFiles.refresh()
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
    }
    private var original:Draft?
    private var draft:Draft {Draft(name:name.stringValue,date:printed.dateValue,condition:fields.mapValues(\.stringValue),inspection:inspection.stringValue,pages:pages)}

    func approveLeaving(in window:NSWindow,then:@escaping()->Void)->Bool {
        if isSaving {
            report("Saving this print and checking its files. You can leave when the record has been saved.")
            return false
        }
        guard let original,draft != original else{return true}
        guard window.attachedSheet==nil else{return false}
        let alert=NSAlert()
        alert.messageText="Save your changes to this print?"
        alert.informativeText="The print label, settings and inspection notes belong to this sheet."
        alert.addButton(withTitle:"Save");alert.addButton(withTitle:"Discard").hasDestructiveAction=true
        alert.addButton(withTitle:"Cancel").keyEquivalent="\u{1b}"
        alert.beginSheetModal(for:window){answer in
            if answer == .alertFirstButtonReturn {self.commit(afterSave:then)}
            else if answer == .alertSecondButtonReturn {self.loadJob();then()}
        }
        return false
    }
    private var openTarget:(()->Void)?,measurements:((UUID)->[(String,URL)])?,openReading:((URL)->Void)?
    private let related=NSPopUpButton(frame:.zero,pullsDown:true)
    private func relatedCommands(){
        func fill(_ menu:NSMenu){
            menu.removeAllItems()
            if let openTarget {menu.addItem(RowCommand("Open Target",openTarget))}
            guard let printID=selected?.id,let measurements else{return}
            let files=measurements(printID)
            if files.isEmpty {let empty=NSMenuItem(title:"No readings for this print",action:nil,keyEquivalent:"");empty.isEnabled=false;menu.addItem(empty)}
            for (name,url) in files {menu.addItem(RowCommand("Open "+name){[weak self] in self?.openReading?(url)});menu.addItem(RowCommand("Show "+name+" in Finder"){NSWorkspace.shared.activateFileViewerSelecting([url])})}
        }
        let menu=NSMenu();fill(menu);selector.menu?.items.forEach{$0.toolTip=$0.title}
        related.menu=menu;menu.insertItem(withTitle:"Print Actions",action:nil,keyEquivalent:"",at:0)
        related.isHidden=menu.items.count<2
    }
    private let printFiles:PrintableFileRow
    private let expectedPages:[URL:PrintJobSnapshot.Page]
    private var targetPages:[URL] {printFiles.pages}
    private init(target:ProjectMeasurements.Input,condition:[String:String],jobs:[PrintJobSnapshot],files:TargetPrintFiles,save:@escaping(PrintJobSnapshot)throws->Void){
        self.target=target;planned=condition;self.jobs=jobs.filter{$0.targetSHA256==target.file.digest}
        printFiles=PrintableFileRow(files.pages,unlocated:files.unlocated);pages=files.pages;expectedPages=files.expected;self.save=save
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
        body.addArrangedSubview(label("Identify this physical print",19,.semibold))
        body.addArrangedSubview(printFiles);printFiles.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        let source=NSTextField(labelWithString:"Patch reference · "+target.file.name+" · "+String((target.file.digest ?? "").prefix(12)))
        source.textColor = .secondaryLabelColor;source.lineBreakMode = .byTruncatingMiddle
        body.addArrangedSubview(workStack([source,finderButton(target.url,title:"Show Reference in Finder")]))
        let purpose=NSTextField(wrappingLabelWithString:"The sheet label links readings to a particular print, even when several sheets use the same target. Readings can also be saved without a print record.")
        purpose.preferredMaxLayoutWidth=560
        body.addArrangedSubview(purpose);purpose.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        body.addArrangedSubview(instructions)
        instructions.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        selector.addItem(withTitle:"New printed job")
        for j in jobs{selector.menu?.addItem(withTitle:j.name+" · "+String(j.id.uuidString.prefix(8)),action:nil,keyEquivalent:"")}
        selector.target=self;selector.action=#selector(chooseJob);selector.setAccessibilityLabel("Recorded print job")
        body.addArrangedSubview(workStack([selector,related]))
        printed.datePickerStyle = .textFieldAndStepper;printed.datePickerElements = [.yearMonthDay,.hourMinute];printed.setAccessibilityLabel("Printed at")
        raster.target=self;raster.action=#selector(chooseRaster);raster.setAccessibilityLabel("Printed files")
        // One grid keeps every section's labels and fields on the same two columns.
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
        section("Print job");row("Job / sheet identifier",name);row("Printed at",workStack([printed,printedAtInfo()]));row("Printed files",workStack([raster,revealPages]))
        section("Print condition");settings(PrintJobSnapshot.fields)
        section("Software and hardware");settings(PrintJobSnapshot.details)
        section("Inspection");inspection.placeholderString="Print defects, usable sheets, job evidence";row("Notes",inspection)
        inspection.setAccessibilityLabel("Inspection")
        let grid=NSGridView(views:rows);grid.rowAlignment = .firstBaseline;grid.rowSpacing=8;grid.columnSpacing=10
        grid.column(at:0).xPlacement = .trailing;grid.column(at:1).xPlacement = .fill;grid.column(at:1).width=340
        for index in headings {
            grid.mergeCells(inHorizontalRange:NSRange(location:0,length:2),verticalRange:NSRange(location:index,length:1))
            grid.cell(atColumnIndex:0,rowIndex:index).xPlacement = .leading
            if index>0 {grid.row(at:index).topPadding=14}
        }
        // Without this the stack stretches the grid and pushes the right-aligned labels across the page.
        grid.setContentHuggingPriority(.required,for:.horizontal)
        body.addArrangedSubview(grid)
        message.isSelectable=true;message.textColor = .secondaryLabelColor;body.addArrangedSubview(message)
        submit=WorkButton("Record printed job"){[weak self] in self?.commit()}
        // The commands stay in a footer below the scrolling form, so they are reachable at any scroll position.
        submit.keyEquivalent="\r"
        feedback.isSelectable=true;feedback.setAccessibilityLabel("Print status")
        feedback.setContentHuggingPriority(.defaultLow,for:.horizontal)
        let footer=workStack([feedback,submit]),divider=NSBox();divider.boxType = .separator
        for view in [divider,footer] as [NSView] {view.translatesAutoresizingMaskIntoConstraints=false;page.addSubview(view)}
        NSLayoutConstraint.activate([scroll.bottomAnchor.constraint(equalTo:divider.topAnchor),
            divider.leadingAnchor.constraint(equalTo:page.leadingAnchor),divider.trailingAnchor.constraint(equalTo:page.trailingAnchor),
            footer.topAnchor.constraint(equalTo:divider.bottomAnchor,constant:10),footer.leadingAnchor.constraint(equalTo:page.leadingAnchor,constant:20),
            footer.trailingAnchor.constraint(equalTo:page.trailingAnchor,constant:-20),footer.bottomAnchor.constraint(equalTo:page.bottomAnchor,constant:-12)])
        loadJob()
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
        let current=selected;name.stringValue=current?.name ?? "";name.placeholderString="Name or print-job ticket";name.isEnabled=current==nil
        printed.dateValue=current?.printed ?? Date();printed.isEnabled=current==nil
        inspection.stringValue=current?.inspection ?? "";pages=current==nil ? targetPages:[]
        for (key,field) in fields{field.stringValue=(current?.condition ?? planned)[key] ?? "";field.isEnabled=current==nil || !PrintJobSnapshot.known(current?.condition[key])}
        // Tags: 0 the target's pages, 1 other files, 2 not recorded. A saved job's pages never change, so it shows them as fixed.
        raster.removeAllItems();raster.isEnabled=current?.pages.isEmpty ?? true
        if !raster.isEnabled {raster.addItem(withTitle:"Recorded with the job")}
        else{
            let expected=targetPages.count+printFiles.unlocated.count
            if expected>0 {raster.addItem(withTitle:"Target’s pages (\(expected))");raster.lastItem?.tag=0}
            raster.addItem(withTitle:"Other Files…");raster.lastItem?.tag=1;raster.addItem(withTitle:"Not recorded");raster.lastItem?.tag=2
            raster.selectItem(withTag:current==nil && expected>0 ? 0:2)
        }
        rasterChoice=raster.indexOfSelectedItem;revealPages.isHidden=pages.isEmpty
        submit.title=current==nil ? "Record printed job":"Save job evidence"
        message.stringValue=current.map{j in
            let recorded=j.missing.isEmpty ? "Print condition recorded.":"Not yet recorded: "+j.missing.joined(separator:", ")+"."
            return recorded+"\n"+(j.pages.isEmpty ? "Print files not recorded.":j.pages.map{$0.name+" · "+$0.sha256.prefix(12)}.joined(separator:"\n"))
        } ?? (pages.isEmpty ? "Print files not yet recorded.":pages.map(\.lastPathComponent).joined(separator:" · "))
        original=draft;selectionChanged?()
    }
    @objc private func chooseRaster(){
        guard raster.selectedTag()==1 else{pages=raster.selectedTag()==0 ? targetPages:[];rasterChoice=raster.indexOfSelectedItem;showPages();return}
        guard let window=raster.window else{raster.selectItem(at:rasterChoice);return}
        let p=NSOpenPanel();p.title="Choose the files used for this print";p.allowsMultipleSelection=true;p.canChooseDirectories=false
        p.allowedContentTypes=[.tiff]+["ps","eps"].compactMap{UTType(filenameExtension:$0)};p.beginSheetModal(for:window){[weak self] result in
            guard let self else{return}
            if result == .OK {pages=p.urls;rasterChoice=raster.indexOfSelectedItem;showPages()}else{raster.selectItem(at:rasterChoice)}
        }
    }
    private func showPages(){revealPages.isHidden=pages.isEmpty;message.stringValue=pages.isEmpty ? "Print files not recorded.":pages.map(\.lastPathComponent).joined(separator:" · ")}
    private func commit(afterSave:(()->Void)?=nil){
        guard !isSaving else{return}
        guard let hash=target.file.digest else{report("Reopen the target so its print record can be verified.");return}
        let title=name.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty else{report("Enter a label in “Job / sheet identifier” so you can match these readings to the printed sheet.");name.window?.makeFirstResponder(name);return}
        let checkingTarget=raster.isEnabled && raster.selectedTag()==0
        if checkingTarget,printFiles.refresh().count != targetPages.count+printFiles.unlocated.count {
            report("The chart’s print files are incomplete. “Other Files…” identifies the files used for this print. “Not recorded” saves the print without file evidence.")
            return
        }
        let previous=selected,values=fields.mapValues{ $0.stringValue.trimmingCharacters(in:.whitespacesAndNewlines) },note=inspection.stringValue,urls=pages,date=printed.dateValue
        let controls:[NSControl]=[submit,selector,related,name,printed,raster,inspection]+Array(fields.values)
        let enabled=controls.map(\.isEnabled)
        isSaving=true;controls.forEach{$0.isEnabled=false};report("Saving “"+title+"” and checking its print files…")
        DispatchQueue.global(qos:.userInitiated).async{[self] in
            let result=Result{()->PrintJobSnapshot in
                guard try OpenWork.stream(target.url).digest==hash else{throw WorkError("The printed target has changed since import.")}
                let rasters=try PrintJobSnapshot.readPages(urls,targetPages:checkingTarget ? expectedPages:nil)
                if let previous{return try previous.fillingMissing(values,pages:rasters,inspection:note)}
                return PrintJobSnapshot(id:UUID(),printed:date,targetSHA256:hash,name:title,condition:values,pages:rasters,inspection:note)
            }
            DispatchQueue.main.async{self.isSaving=false
                for (control,state) in zip(controls,enabled){control.isEnabled=state}
                do{let job=try result.get();try self.save(job)
                    // The form moves to the saved job, so a second click fills in that job instead of recording another.
                    let index=self.jobs.firstIndex{$0.id==job.id} ?? self.jobs.count
                    if index==self.jobs.count {self.jobs.append(job);self.selector.menu?.addItem(withTitle:job.name+" · "+String(job.id.uuidString.prefix(8)),action:nil,keyEquivalent:"")}
                    else{self.jobs[index]=job}
                    self.displayedIndex=index+1;self.selector.selectItem(at:index+1);self.loadJob()
                    self.report("Recorded "+job.name+" · "+String(job.id.uuidString.prefix(8)))
                    afterSave?()}
                catch{self.report(error.localizedDescription)}
            }
        }
    }
}
