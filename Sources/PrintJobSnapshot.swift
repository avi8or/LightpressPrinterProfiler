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
    func historyID(among jobs:[Self])->String {
        let short=String(id.uuidString.prefix(8))
        return jobs.contains{$0.id != id && $0.id.uuidString.hasPrefix(short)} ? id.uuidString:short
    }
    var runDetails:String {
        let timestamp="Printed · "+printed.formatted(date:.abbreviated,time:.standard)
        if !["printerUnit","baseMedium","qualitySetting"].contains(where:{Self.known(condition[$0])}) {
            return timestamp+"\nPrinter unit, media setting and print quality weren’t recorded."
        }
        func value(_ key:String)->String {
            guard let value=condition[key],Self.known(value) else{return "Not recorded"}
            return value
        }
        return "Printer unit · "+value("printerUnit")+"\nMedia setting · "+value("baseMedium")+"\nPrint quality · "+value("qualitySetting")+"\n"+timestamp
    }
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
        button.isBordered=false;button.contentTintColor = .linkColor;button.controlSize = .small
        button.target=self;button.action=#selector(reveal)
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
    private final class PrintJobPage:NSView {
        var owner:PrintJobEditor?
        let columns=workStack([],vertical:true)
        override func layout(){
            // Reflow in place so resizing keeps the field editor and its selection.
            let wide=bounds.width>=1090
            if wide != (columns.orientation == .horizontal) {
                columns.orientation=wide ? .horizontal:.vertical
                columns.alignment=wide ? .top:.leading
                columns.spacing=wide ? 36:18
            }
            super.layout()
        }
    }
    private let target:ProjectMeasurements.Input,planned:[String:String],save:(PrintJobSnapshot)throws->Void
    private var jobs:[PrintJobSnapshot],pages=[URL](),fields=[String:NSTextField]()
    private let selector=NSPopUpButton(),name=LiveTextField(),printed=NSDatePicker(),raster=NSPopUpButton(),inspection=LiveTextField(),message=NSTextField(wrappingLabelWithString:"")
    private let recordedAt=NSTextField(labelWithString:"")
    private var fileNote:NSGridRow?
    private let conditionHelp=NSTextField(wrappingLabelWithString:"")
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
    var continueEmphasis:((Bool)->Void)?
    private var recorded:UUID?
    private lazy var returnButton=WorkButton(""){[weak self] in
        guard let self,let selected,selected.id==recorded,original==draft else{return}
        returnToReading?.action(selected.id)
    }
    var returnToReading:(name:String,action:(UUID)->Void)? {
        didSet {
            returnButton.title=returnToReading.map{"Return to "+$0.name+"…"} ?? ""
            returnButton.setAccessibilityLabel(returnButton.title);returnButton.toolTip=returnButton.title
            updatePriority()
        }
    }
    private struct Draft:Equatable {
        let name:String,date:Date,condition:[String:String],inspection:String,pages:[URL]
        let selections:[Bool]?
    }
    private var original:Draft?
    private var draft:Draft {Draft(name:name.stringValue,date:printed.dateValue,condition:fields.mapValues(\.stringValue),inspection:inspection.stringValue,pages:pages,selections:checkingTarget ? pageChecks.map{$0.state == .on}:nil)}
    @objc private func updatePriority() {
        let clean=selected != nil && original==draft
        submit.bezelColor=clean ? nil:.controlAccentColor
        returnButton.isHidden = !clean || returnToReading==nil || selected?.id != recorded
        continueEmphasis?(clean)
    }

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
        job.name+" · "+job.printed.formatted(date:.numeric,time:.shortened)+" · "+job.historyID(among:jobs)
    }
    private func populate(_ page:PrintJobPage){
        let scroll=NSScrollView()
        scroll.hasVerticalScroller=true;scroll.drawsBackground=false
        scroll.translatesAutoresizingMaskIntoConstraints=false;page.addSubview(scroll)
        NSLayoutConstraint.activate([scroll.topAnchor.constraint(equalTo:page.topAnchor),scroll.leadingAnchor.constraint(equalTo:page.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:page.trailingAnchor)])
        let body=workStack([],vertical:true),doc=WorkFlippedView()
        scroll.documentView=doc;doc.addSubview(body);body.alignment = .leading;body.spacing=8;body.edgeInsets = .init(top:8,left:20,bottom:20,right:20)
        doc.translatesAutoresizingMaskIntoConstraints=false;body.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([doc.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),doc.topAnchor.constraint(equalTo:scroll.contentView.topAnchor),
                                     doc.widthAnchor.constraint(equalTo:scroll.contentView.widthAnchor),body.leadingAnchor.constraint(equalTo:doc.leadingAnchor),
                                     body.topAnchor.constraint(equalTo:doc.topAnchor),body.widthAnchor.constraint(equalTo:doc.widthAnchor),body.bottomAnchor.constraint(equalTo:doc.bottomAnchor)])
        let instructions=NSTextField(wrappingLabelWithString:WorkflowHelp.printSheet.text)
        instructions.preferredMaxLayoutWidth=560;instructions.textColor = .secondaryLabelColor
        let title=inspectorHeading("Record print")
        title.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title2).pointSize,weight:.semibold)
        body.addArrangedSubview(title);body.setCustomSpacing(4,after:title)
        do {try PrintedPatchLayout.requireReadableLabels(target.table)}catch{
            let warning=NSTextField(wrappingLabelWithString:failureDetail(error))
            body.addArrangedSubview(warning);warning.widthAnchor.constraint(equalTo:body.widthAnchor,constant:-40).isActive=true
        }
        body.addArrangedSubview(instructions)
        instructions.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        body.addArrangedSubview(printFiles);printFiles.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        let source=NSTextField(labelWithString:"Measurement reference · "+target.file.name+" · "+String((target.file.digest ?? "").prefix(12)))
        source.textColor = .secondaryLabelColor;source.lineBreakMode = .byTruncatingMiddle
        source.toolTip=source.stringValue;source.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let reveal=finderButton(target.url,title:"Show Reference in Finder")
        for button in [reveal,revealPages] {button.isBordered=false;button.contentTintColor = .linkColor;button.controlSize = .small}
        let reference=workStack([source,reveal])
        body.addArrangedSubview(reference);reference.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,constant:-40).isActive=true
        body.setCustomSpacing(16,after:reference)
        selector.addItem(withTitle:"New printed job")
        for j in jobs{selector.menu?.addItem(withTitle:jobTitle(j),action:nil,keyEquivalent:"")}
        selector.target=self;selector.action=#selector(chooseJob);selector.setAccessibilityLabel("Recorded print job")
        selector.cell?.lineBreakMode = .byTruncatingMiddle
        selector.setContentHuggingPriority(.defaultLow,for:.horizontal)
        selector.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        func heading(_ title:String)->NSTextField {
            let field=inspectorHeading(title)
            field.font = .systemFont(ofSize:NSFont.preferredFont(forTextStyle:.title3).pointSize,weight:.semibold)
            return field
        }
        let history=workStack([heading("Print history"),selector,related])
        history.detachesHiddenViews=true
        history.widthAnchor.constraint(equalToConstant:494).isActive=true
        related.controlSize = .small;selector.controlSize = .small
        name.placeholderString="Name or print-job ticket";name.setAccessibilityLabel("Print name or mark (optional)")
        for field in [name,inspection] {field.changed={[weak self] _ in self?.updatePriority()}}
        markHint.textColor = .secondaryLabelColor;markHint.preferredMaxLayoutWidth=338;markHint.font = .preferredFont(forTextStyle:.callout)
        printed.datePickerStyle = .textFieldAndStepper;printed.datePickerElements = [.yearMonthDay,.hourMinute];printed.setAccessibilityLabel("Printed at")
        printed.target=self;printed.action=#selector(updatePriority)
        recordedAt.isSelectable=true;recordedAt.font = .preferredFont(forTextStyle:.body);recordedAt.setAccessibilityLabel("Printed at")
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
        var rows=[[history,NSGridCell.emptyContentView]],headings=[0]
        func section(_ title:String){headings.append(rows.count);rows.append([heading(title),NSGridCell.emptyContentView])}
        func row(_ title:String,_ control:NSView){
            let caption=NSTextField(labelWithString:title);caption.textColor = .secondaryLabelColor;rows.append([caption,control])
        }
        func settings(_ list:[(String,String)]){
            for (key,title) in list {
                let f=LiveTextField();f.setAccessibilityLabel(title);fields[key]=f
                f.changed={[weak self] _ in self?.updatePriority()}
                row(title,f)
            }
        }
        row("Print name or mark",name);row("",markHint)
        let dateRow=workStack([printed,recordedAt,printedAtInfo(),NSView()])
        dateRow.detachesHiddenViews=true
        row("Printed at",dateRow)
        section("Printed files")
        row("Source",workStack([raster,revealPages,NSView()]))
        message.isSelectable=true;message.textColor = .secondaryLabelColor;message.preferredMaxLayoutWidth=338
        message.font = .preferredFont(forTextStyle:.callout)
        let fileDetails=workStack([choices,message],vertical:true);fileDetails.detachesHiddenViews=true
        let fileIndex=rows.count
        row("",fileDetails)
        section("Printer and paper")
        conditionHelp.font = .preferredFont(forTextStyle:.callout);conditionHelp.textColor = .secondaryLabelColor
        conditionHelp.preferredMaxLayoutWidth=338;row("",conditionHelp)
        func column()->NSGridView {
            let grid=NSGridView(views:rows);grid.rowAlignment = .firstBaseline;grid.rowSpacing=8;grid.columnSpacing=10
            grid.column(at:0).width=144;grid.column(at:1).xPlacement = .fill;grid.column(at:1).width=340
            for index in headings {
                grid.mergeCells(inHorizontalRange:NSRange(location:0,length:2),verticalRange:NSRange(location:index,length:1))
                grid.cell(atColumnIndex:0,rowIndex:index).xPlacement = .leading
                if index>0 {grid.row(at:index).topPadding=10}
            }
            rows=[];headings=[]
            return grid
        }
        let device=PrintJobSnapshot.fields.prefix(while:{$0.0 != "baseMedium"})
        settings(Array(device))
        let job=column();fileNote=job.row(at:fileIndex)
        section("Print settings");settings(Array(PrintJobSnapshot.fields.dropFirst(device.count)))
        section("Software and hardware");settings(PrintJobSnapshot.details)
        inspection.placeholderString="Print defects, usable sheets or job notes"
        rows.append([heading("Inspection notes"),inspection])
        inspection.setAccessibilityLabel("Inspection")
        let settingsGrid=column()
        settingsGrid.row(at:settingsGrid.numberOfRows-1).topPadding=10
        page.columns.spacing=18
        for grid in [job,settingsGrid] {
            let stack=workStack([grid,NSView()],vertical:true);stack.spacing=0
            stack.widthAnchor.constraint(equalTo:grid.widthAnchor).isActive=true
            page.columns.addArrangedSubview(stack)
        }
        body.addArrangedSubview(page.columns)
        submit=WorkButton("Record printed job"){[weak self] in self?.commit()}
        feedback.isSelectable=true;feedback.setAccessibilityLabel("Print status")
        feedback.setContentHuggingPriority(.defaultLow,for:.horizontal)
        feedback.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        returnButton.lineBreakMode = .byTruncatingMiddle;returnButton.isBordered=false;returnButton.contentTintColor = .linkColor
        returnButton.widthAnchor.constraint(lessThanOrEqualToConstant:230).isActive=true
        let footer=workStack([feedback]),divider=NSBox();divider.boxType = .separator
        footer.distribution = .gravityAreas;footer.addView(returnButton,in:.trailing);footer.addView(submit,in:.trailing)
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
        markHint.stringValue="Use the mark on the sheets or leave blank for “"+PrintJobSnapshot.fallbackName(in:jobs,for:current)+"”."
        name.setAccessibilityHelp(markHint.stringValue)
        printed.dateValue=current?.printed ?? Date();printed.isHidden=current != nil
        recordedAt.isHidden=current==nil
        recordedAt.stringValue=current?.printed.formatted(date:.abbreviated,time:.standard) ?? ""
        if let current {
            let missing=current.missing
            conditionHelp.stringValue=missing.isEmpty ? "You can fill in blank fields. Recorded settings are fixed.":
                "\(missing.count) print \(missing.count==1 ? "detail is":"details are") missing. Fill in blank fields to complete the record."
            conditionHelp.toolTip=missing.isEmpty ? nil:missing.joined(separator:", ")
        }else{
            conditionHelp.stringValue="Enter the settings you used for this print. Leave unknown values blank."
            conditionHelp.toolTip=nil
        }
        conditionHelp.setAccessibilityHelp(conditionHelp.toolTip)
        inspection.stringValue=current?.inspection ?? "";pages=[]
        for box in pageChecks{box.state = .on}
        for (key,field) in fields {
            let fixed=current != nil && PrintJobSnapshot.known(current?.condition[key])
            field.stringValue=(current?.condition ?? planned)[key] ?? ""
            field.isEditable = !fixed;field.isSelectable=true
            field.isBezeled = !fixed;field.drawsBackground = !fixed
            field.font = .preferredFont(forTextStyle:.body);field.textColor = .labelColor
        }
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
        original=draft;updatePriority();selectionChanged?()
    }
    @objc private func chooseRaster(){
        guard raster.selectedTag()==1 else{pages=[];rasterChoice=raster.indexOfSelectedItem;showPages();return}
        guard let window=raster.window else{raster.selectItem(at:rasterChoice);return}
        let p=NSOpenPanel();p.title="Choose the files used for this print";p.allowsMultipleSelection=true;p.canChooseDirectories=false
        p.message="Choose the TIFF, PostScript, or EPS files used for this print."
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
            if !pages.isEmpty {lines.append(pages.map(\.lastPathComponent).joined(separator:" · "))}
            feedback.stringValue=pages.isEmpty ? "Print files not recorded.":"\(pages.count) other file\(pages.count==1 ? "":"s") selected"
        }
        revealPages.isHidden=pages.isEmpty
        message.stringValue=lines.joined(separator:"\n");message.isHidden=lines.isEmpty
        fileNote?.isHidden = !checkingTarget && lines.isEmpty
        updatePriority()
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
                    self.recorded=job.id
                    for (i,entry) in self.jobs.enumerated() {self.selector.item(at:i+1)?.title=self.jobTitle(entry)}
                    self.displayedIndex=index+1;self.selector.selectItem(at:index+1);self.loadJob()
                    self.report("Recorded "+job.name+" · "+job.historyID(among:self.jobs)+"\n"+self.feedback.stringValue)
                    afterSave?()}
                catch{
                    if checksums != nil {self.printFiles.refresh()}
                    self.report("Couldn’t save print record “"+title+"”. "+failureDetail(error))
                }
            }
        }
    }
}
