import AppKit
import ImageIO
import UniformTypeIdentifiers

extension WorkRecord {
    static let measurementFormats=["ti3","csv","tsv","cgats"]
    var measurementChoices:[WorkFile] {files.filter{Self.measurementFormats.contains($0.ext)}}
}

extension WorkTable {
    var inspectionGroups:(space:String,white:[Int],repeats:[[Int]],neutral:[Int])? {
        guard let mapping=ColumnMap.standard(self),mapping.device.count==3,
              let space=mapping.printerSpace(in:self),let channels=PrinterChannels(rawValue:space),
              let samples=try? mapping.samples(self) else{return nil}
        let white=samples.indices.filter{channels.isDeviceWhite(samples[$0].rgb)}
        let repeats=Dictionary(grouping:samples.indices,by:{samples[$0].rgb}).values.filter{$0.count>1}.sorted{$0[0]<$1[0]}
        let neutral=samples.indices.filter{let c=samples[$0].rgb;return c[0]==c[1] && c[1]==c[2]}.sorted{samples[$0].lab.l<samples[$1].lab.l}
        return (space,white,repeats,neutral)
    }

    var orderedBands:[(column:Int,nm:Int)] {
        var bands=[(column:Int,nm:Int)](),seen=Set<Int>()
        for i in fields.indices where fields[i].hasPrefix("SPEC_") {
            guard let nm=Int(fields[i].dropFirst(5)),nm>0,seen.insert(nm).inserted else{return []}
            bands.append((i,nm))
        }
        return bands.sorted{$0.nm<$1.nm}
    }
}

final class WorkInspector:NSObject {
    let window:NSWindow
    var present:((WorkInspector)->Void)?
    var placeChanged:((String,String)->Void)?
    var showProfiles:((OpenWork,ProfileBrowser.ViewMode)->WorkInspector?)?
    var didPublishProfile:((URL,UUID)->Void)?
    var register:((LibraryRegistration,String?)throws->Void)?
    var projectForBuild:((UUID)throws->ProfileProject)?
    var buildSetup:NSView?
    // Restore this inspector’s previous mode before the Profiles callback can trigger a redraw
    private func handOver()->WorkInspector? {
        if ["Compare","Gamut","Overlay"].contains(work.record.mode) {work.record.mode="Proof"}
        guard let showProfiles,isEvaluating else{return nil}
        let handed=work
        if let shown,!["Check","Proof"].contains(shown.mode){work.record.mode=shown.mode}
        else{work.record.mode=(work.record.selected ?? work.record.a)==nil ? "Overview":"File"}
        if work.record.selected==nil {work.record.selected=work.record.a}
        return showProfiles(handed,handed.record.mode=="Proof" ? .proof:.readings)
    }
    /// Fires after the page and its commands have been refreshed
    var changed:(()->Void)?
    var physicalProofEdited=false {
        didSet {
            if !physicalProofEdited {priorPrintedResults=nil}
            else if !oldValue {priorPrintedResults=work.record.proofPair}
        }
    }
    var priorPrintedResults:ProofPair?
    var dismiss:(()->Void)?
    private var visibleSpectrum:(file:UUID?,table:Int)?
    /// When set, the host displays commands outside the scrolling page
    var commandsChanged:(([NSControl])->Void)?
    private(set) var commands=[NSControl]()
    func placed<Command:NSControl>(_ command:Command)->Command? {
        guard commandsChanged != nil else{return command}
        commands.append(command);return nil
    }
    // Keep the verification scaffold alive while its callbacks hold weak references
    var hostObject:AnyObject?
    var initialImportOwnership:ImportOwnership = .link
    var prepareWorkspace:(@escaping ()->Void)->Void = {$0()}
    var newProjectLibrary:((UUID,String,WorkRecord)throws->URL)?
    var projectLibrary:((UUID,WorkRecord)->URL)?
    var currentWorkID:(()throws->UUID)?
    var printCondition:(()->[String:String])?
    var recordPhysicalPrint:((PrintJobSnapshot)throws->Void)?
    var nameContext:()->[String:String]={[:]}
    var renamedReading:((UUID)->String?)?
    var existingReadingNames:()->Set<String>={[]}
    var outputNamePreview:((FileNameKind,OutputNameContext?)->Void)?
    var preferredPrint:()->UUID?={nil}
    var spotPatch:((WorkFile,WorkTable,Int)->Void)?
    let library:URL
    let projects:()->[(UUID,String,String)],didKeep:(URL,WorkRecord,String?)throws->Void
    var work:OpenWork
    let body=NSStackView(),outer=NSScrollView()
    let page=NSStackView()
    let header=NSStackView()
    private let headerRule=NSBox()
    private(set) var context=ContextInspector()
    var onDiagnosticTarget: ((WorkFile,[[Double]]) -> Void)?
    var onChooseProjectEvidence: ((WorkFile,@escaping ()->Void)->Void)?
    var openRelatedFile:((WorkFile)->Void)?
    var measure:((WorkFile,WorkFile?)->Void)?
    /// Read and save the spectral basis for the inspected record’s project, even if another is active
    var projectBasis:ProjectBasisPreference?
    var isEvaluating:Bool{["Proof","Check"].contains(work.record.mode)}
    var canAddImport:Bool{!kept && !isEvaluating && work.record.b==nil}
    let status=NSTextField(wrappingLabelWithString:"")
    var parsed:[UUID:Result<[WorkTable],Error>]=[:], profiles:[UUID:WorkICC]=[:]
    let scratch=FileManager.default.temporaryDirectory.appendingPathComponent("LightpressPrinterProfiler-"+UUID().uuidString)
    var chartIndex:[UUID:Result<WorkTable,Error>]=[:],previewsLoading=Set<UUID>()
    var overviewChart:UUID?
    private var availabilityObservation:FileAvailabilityObservation?
    private var fileLoadGeneration=0,inspectorFile:UUID?
    var kept=false, job:Progress?, onClose:(()->Void)?
    var registeringCheck:LibraryRegistration?
    var lastSavedCheck:Date?
    private typealias Place=(mode:String,selected:UUID?,a:UUID?,b:UUID?,table:Int)
    private var shown:Place?,history=[Place](),returning=false
    private var place:Place {(work.record.mode,work.record.selected,work.record.a,work.record.b,work.record.tableIndex)}
    static let backID=NSToolbarItem.Identifier("inspection-back")
    var canGoBack:Bool {!history.isEmpty}
    func replaceFiles(afterRemoval remaining:OpenWork){
        work=remaining;shown=nil;history.removeAll();go("Overview")
    }
    @objc func goBack(_ sender:Any?){
        guard let last=history.popLast() else{return}
        work.record.mode=last.mode;work.record.selected=last.selected;work.record.a=last.a;work.record.b=last.b;work.record.tableIndex=last.table
        returning=true;render();returning=false
    }
    @objc func validateToolbarItem(_ item:NSToolbarItem)->Bool {item.itemIdentifier != Self.backID || canGoBack}
    var useTarget:((URL)throws->Void)?
    var targets:[WorkFile]{work.record.files.filter{$0.ext=="ti2"}}
    var readings:[WorkFile]{work.record.files.filter{$0.ext=="ti3"}}
    var iccs:[WorkFile]{work.record.files.filter(\.isProfile)}
    func file(_ id:UUID?)->WorkFile? {work.record.files.first{$0.id==id}}
    init(work:OpenWork,library:URL,projects:@escaping()->[(UUID,String,String)],didKeep:@escaping(URL,WorkRecord,String?)throws->Void,window:NSWindow)throws {
        self.work=work;self.library=library;self.projects=projects;self.didKeep=didKeep;self.window=window
        super.init()
        try FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:false)
        body.orientation = .vertical;body.alignment = .leading
        let doc=WorkFlippedView();outer.documentView=doc;outer.hasVerticalScroller=true;outer.drawsBackground=false
        doc.translatesAutoresizingMaskIntoConstraints=false;body.translatesAutoresizingMaskIntoConstraints=false;doc.addSubview(body)
        outer.allowHorizontalOverflow(of:doc)
        NSLayoutConstraint.activate([doc.leadingAnchor.constraint(equalTo:outer.contentView.leadingAnchor),doc.topAnchor.constraint(equalTo:outer.contentView.topAnchor),body.topAnchor.constraint(equalTo:doc.topAnchor,constant:18),body.bottomAnchor.constraint(equalTo:doc.bottomAnchor,constant:-20),body.leadingAnchor.constraint(equalTo:doc.leadingAnchor,constant:20),body.trailingAnchor.constraint(equalTo:doc.trailingAnchor,constant:-20)])
        header.edgeInsets=NSEdgeInsets(top:10,left:20,bottom:10,right:20);header.setHuggingPriority(.defaultHigh,for:.vertical)
        headerRule.boxType = .separator
        page.orientation = .vertical;page.alignment = .leading;page.spacing=0
        for part in [header,headerRule,outer] as [NSView] {page.addArrangedSubview(part);part.widthAnchor.constraint(equalTo:page.widthAnchor).isActive=true}
        context.populate={[weak self] pane,files in self?.inspectContext(pane,files:files)}
        status.textColor = .secondaryLabelColor
        availabilityObservation=FileAvailabilityObservation{[weak self] in self?.refreshLinkedFiles()}
    }
    func use(inspector:ContextInspector){
        context=inspector
        inspector.populate={[weak self] pane,files in self?.inspectContext(pane,files:files)}
    }
    /// The host can refuse dismissal, so only finish() should cancel the job
    func close(){dismiss?()}
    func finish(){job?.cancel();onClose?()}
    private func inspectContext(_ pane:ContextInspector,files:Bool){
        let record=work.record
        if files{
            let items=record.files
            let detail=NSTextField(wrappingLabelWithString:"");detail.isSelectable=true
            detail.font = .preferredFont(forTextStyle:.callout);detail.textColor = .secondaryLabelColor
            let states=items.map{file in
                (work.linkSlots[file.id] ?? work.urls[file.id]).map{LinkedAsset.availability(at:$0,deferHash:true)}
            }
            let grid=WorkGrid(["File","Availability"],zip(items,states).map{file,state in
                [file.name,state.map{!kept && $0.state == .stored ? "Available":$0.title} ?? "File unavailable"]
            },title:"Source files")
            pane.add(grid,full:true)
            if let scroll=grid.superview?.enclosingScrollView {grid.fitHeight(in:scroll)}
            func command(_ index:Int)->String? {
                guard items.indices.contains(index),let state=states[index] else{return nil}
                if state.canLocate{return "Locate…"}
                return state.isUnavailable ? nil:"Open file"
            }
            let open:(Int)->Void={[weak self] index in
                guard let self,command(index) != nil,let file=self.file(items[index].id) else{return}
                if states[index]?.canLocate==true,let slot=work.linkSlots[file.id] {
                    LinkedAsset.locate(slot,in:window,expectedDigest:file.digest)
                }else{openRelatedFile?(file)}
            }
            let action=WorkButton("Open file"){[weak grid] in
                if let grid {open(grid.table.selectedSourceRow)}
            }
            grid.table.actionsForRow={[weak grid] row in
                guard let index=grid?.table.sourceRow(row),let title=command(index) else{return []}
                return [RowCommand(title){open(index)}]
            }
            grid.selectionChanged={[weak grid,weak action,weak self] in
                guard let i=grid?.table.selectedSourceRow,items.indices.contains(i) else{action?.isEnabled=false;return}
                self?.inspectorFile=items[i].id
                detail.stringValue=[items[i].path,items[i].digest].compactMap{$0}.joined(separator:"\n")
                let title=command(i)
                action?.title=title ?? "Open file";action?.isEnabled=title != nil
                action?.setAccessibilityLabel((title ?? "Open file")+" · "+items[i].name)
            }
            action.isEnabled=false
            pane.add(action);pane.add(detail,full:true)
            if !items.isEmpty{grid.table.selectSourceRow(items.firstIndex(where:{$0.id==(inspectorFile ?? record.selected)}) ?? 0)}
        }else{
            if let a=file(record.a){pane.field(record.b==nil ? "Profile":"Profile A",a.name)}
            if let b=file(record.b){pane.field("Profile B",b.name)}
            if let image=file(record.image){pane.field("Proof image",image.name)}
            if let readings=file(record.evidence){pane.field("Measurements",readings.name)}
            if let chosen=file(record.selected),chosen.id != record.a{pane.field("Selected file",chosen.name)}
            if let project=projects().first(where:{$0.0==record.project}){pane.field("Project",project.1)}
            pane.field("Source files",String(record.files.count))
            if canAddImport{pane.add(button("Add files to library…"){$0.keepDialog()})}
        }
    }
    deinit{try? FileManager.default.removeItem(at:scratch)}
    func start(){
        if shown==nil,handOver() != nil {finish();return}
        present?(self)
        render()
        indexCharts()
    }
    private func refreshLinkedFiles() {
        let changed=work.refreshLinkedFiles()
        guard !changed.isEmpty else{
            // Reconnecting a drive can change availability while the file path stays unresolved
            if page.window != nil,work.linkSlots.contains(where:{work.urls[$0.key]==$0.value}) {render()}
            return
        }
        reloadFiles(changed)
    }
    @discardableResult func relocateFiles(from old:URL,to folder:URL)->Bool {
        let original=work.urls,slots=work.linkSlots
        let moved=WorkspaceLocations.fileRelocation(from:old,to:folder)
        work.urls=original.mapValues(moved)
        work.linkSlots=slots.mapValues(moved)
        let changed=Set(original.keys.filter{original[$0] != work.urls[$0] || slots[$0] != work.linkSlots[$0]})
        guard !changed.isEmpty else{return false}
        reloadFiles(changed)
        return true
    }
    private func reloadFiles(_ changed:Set<UUID>) {
        fileLoadGeneration+=1
        previewsLoading.removeAll()
        for id in changed{parsed[id]=nil;profiles[id]=nil;chartIndex[id]=nil}
        indexCharts()
        if page.window != nil {render()}
    }
    private func indexCharts(){
        let inputs=(targets+readings).compactMap{ f in work.urls[f.id].map{(f.id,$0)} }
        guard !inputs.isEmpty else{return}
        let generation=fileLoadGeneration
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            var index:[UUID:Result<WorkTable,Error>]=[:]
            for (id,url) in inputs {
                index[id]=Result{guard let t=try WorkTable.read(url,indexOnly:true).first else{throw WorkError("The file contains no tables. Choose a complete target or measurement file.")};return t}
            }
            DispatchQueue.main.async {guard let self,self.fileLoadGeneration==generation else{return};self.chartIndex=index;for (id,result) in index{self.bindDigest(try? result.get().sourceDigest,to:id)};if self.work.record.mode=="Overview",self.page.window != nil{self.render()}}

        }
    }
    func bindDigest(_ digest:String?,to id:UUID){
        if let digest,let i=work.record.files.firstIndex(where:{$0.id==id}),work.record.files[i].digest==nil{work.record.files[i].digest=digest}
    }
    func tableList(_ f:WorkFile)throws->[WorkTable] {
        if let v=parsed[f.id]{return try v.get()}
        let result=Result{try WorkTable.read(work.url(f))};parsed[f.id]=result;let tables=try result.get();bindDigest(tables.first?.sourceDigest,to:f.id);return tables
    }
    func profile(_ f:WorkFile)throws->WorkICC {
        if let p=profiles[f.id]{return p};let p=try WorkICC(work.url(f));profiles[f.id]=p;bindDigest(p.digest,to:f.id);return p
    }
    func add(_ v:NSView,full:Bool=false,height:CGFloat?=nil){
        if let command=v as? WorkButton,placed(command)==nil {return}
        body.addArrangedSubview(v)
        if full{v.widthAnchor.constraint(equalTo:body.widthAnchor).isActive=true}
        if let height{v.heightAnchor.constraint(equalToConstant:height).isActive=true}
    }
    func note(_ text:String){let v=NSTextField(wrappingLabelWithString:text);v.font = .preferredFont(forTextStyle:.body);v.isSelectable=true;add(v,full:true)}
    @discardableResult func metadata(_ text:String)->NSTextField{
        let v=NSTextField(wrappingLabelWithString:text);v.font = .preferredFont(forTextStyle:.callout)
        v.textColor = .secondaryLabelColor;v.isSelectable=true;add(v,full:true);return v
    }
    /// Continue with the returned inspector because Proof or Check can hand the record to Profiles
    @discardableResult func go(_ mode:String)->WorkInspector {
        work.record.mode=mode
        if let keeper=handOver() {return keeper}
        render();return self
    }
    func choose(_ f:WorkFile){if f.isProfile{work.record.b=nil};work.record.selected=f.id;work.record.tableIndex=0;go("File")}
    func button(_ title:String,_ action:@escaping(WorkInspector)throws->Void)->WorkButton {
        WorkButton(title){[weak self] in guard let self else{return};do{try action(self)}catch{self.error(error,operation:"Couldn’t complete “"+title+"”")}}
    }
    func error(_ e:Error,operation:String?=nil,at url:URL?=nil){
        guard !(e is FileOperationCancelled || e is CancellationError) else{return}
        let title=operation ?? "Couldn’t complete the action in "+work.record.mode
        if window.attachedSheet==nil {failureAlert(e,operation:title,at:url).beginSheetModal(for:window)}
        else {
            status.stringValue=title+"\n"+failureDetail(e,at:url)
            status.isSelectable=true
            if status.superview==nil {add(status,full:true)}
            status.scrollToVisible(status.bounds)
        }
    }
    func row(_ views:[NSView]){
        let kept=views.filter{view in (view as? WorkButton).map{placed($0) != nil} ?? true}
        if !kept.isEmpty {add(workStack(kept))}
    }
    func render(){
        _=handOver()
        for v in body.arrangedSubviews+header.arrangedSubviews{v.removeFromSuperview()}
        commands=[]
        // An asynchronous table refresh should leave Back history unchanged
        let now=place
        if let shown,shown != now,!returning {history.append(shown)}
        shown=now
        let r=work.record,kind=["File":"File inspection"][r.mode] ?? r.mode
        do {
            switch r.mode {
            case "File":if let f=file(r.selected){
                let url=try work.url(f)
                if let slot=work.linkSlots[f.id],url==slot {
                    let availability=LinkedAsset.availability(at:slot,deferHash:true)
                    if let drive=availability.offlineVolume {note("Reconnect “"+drive+"” or locate "+f.name+".")}
                    else{note("Locate "+f.name+" to resume inspecting its contents.")}
                    body.addArrangedSubview(WorkButton("Locate…"){[weak self] in
                        guard let self else{return}
                        LinkedAsset.locate(slot,in:window,expectedDigest:f.digest)
                    })
                    break
                }
                body.addArrangedSubview(finderButton(work.linkSlots[f.id] ?? url))
                if f.isTable && parsed[f.id]==nil {
                    if f.name != r.name{add(inspectorHeading(f.name))}
                    add(workActivity("Reading table…"))
                    if previewsLoading.insert(f.id).inserted {
                        let url=try work.url(f)
                        let generation=fileLoadGeneration
                        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                            let result=Result{try WorkTable.read(url)}
                            DispatchQueue.main.async {guard let self,self.fileLoadGeneration==generation else{return};self.previewsLoading.remove(f.id);self.parsed[f.id]=result;self.bindDigest(try? result.get().first?.sourceDigest,to:f.id);if self.work.record.selected==f.id && self.work.record.mode=="File"{self.render()}}
                        }
                    }
                }else{try show(f)}
            }
            // Profiles renders proof and check views while this inspector holds their record
            case "Proof","Check":break
            case "Build setup":if let buildSetup {add(buildSetup,full:true)}else{overview()}
            case "Details":
                for problem in work.problems{note(problem)}
                let files=r.files
                let grid=WorkGrid(["File","Relative path","SHA-256"],files.map{[$0.name,$0.path,$0.digest ?? "Available after adding to library"]},title:"Files and supporting material")
                add(button("Inspect selected file"){s in let i=grid.table.selectedSourceRow;if files.indices.contains(i){s.choose(files[i])}})
                add(grid,full:true);grid.fitHeight(in:outer)
                if !files.isEmpty {grid.table.selectSourceRow(0)}
            default:overview()
            }
        }catch{
            let current=r.mode=="File" ? file(r.selected):nil
            let title=current.map{"Couldn’t inspect “"+$0.name+"”."} ?? "Couldn’t display "+kind+"."
            note(title+" "+failureDetail(error,at:current.flatMap{work.urls[$0.id]}))
        }
        if !status.stringValue.isEmpty{add(status,full:true)}
        header.isHidden=header.arrangedSubviews.isEmpty;headerRule.isHidden=header.isHidden
        if !context.item.isCollapsed{context.refresh()}
        window.recalculateKeyViewLoop()
        placeChanged?(work.record.name,kind)
        commandsChanged?(commands)
        changed?()
    }
    private func printedPages(for chart:WorkFile)->[WorkFile] {
        ChartAssets.attachments(for:chart,in:work.record.files,url:work.url).pages.filter(\.isPage)
    }
    private func printedPageCount(for chart:WorkFile)->Int {
        PrintedChartPages(chartName:chart.name,files:printedPages(for:chart).map{($0.name,URL(fileURLWithPath:$0.name))}).count
    }
    func overview(){
        let pages=work.record.files.filter(\.isPage)
        var chartPages=[UUID:[WorkFile]]()
        for target in targets{chartPages[target.id]=printedPages(for:target)}
        if !targets.isEmpty {showChartInventory(pages:chartPages)}
        func section(_ title:String,_ rows:[(WorkFile,String)]){
            guard !rows.isEmpty else{return}
            if !body.arrangedSubviews.isEmpty {let line=NSBox();line.boxType = .separator;add(line,full:true)}
            add(inspectorHeading(title))
            if rows.count<=6 {
                for (f,summary) in rows {body.addArrangedSubview(button(f.name){$0.choose(f)});if !summary.isEmpty{metadata(summary)}}
            }else{
                body.addArrangedSubview(button("Browse "+title.lowercased()+" (\(rows.count))…"){owner in
                    owner.gridSheet(title,["File","Details"],rows.map{[$0.0.path,$0.1]},selectAction:("Inspect file",{[weak owner] i in owner?.choose(rows[i].0)}))
                })
            }
        }
        var sessions:[(WorkFile,String)]=[],unmatched:[(WorkFile,String)]=[]
        for f in readings {
            guard let index=chartIndex[f.id] else{unmatched.append((f,"Reading table…"));continue}
            do{
                let t=try index.get()
                if let (target,_,m)=match(f,t){sessions.append((f,"\(m.slots.count) / \(m.total) patches · "+target.path))}
                else{unmatched.append((f,"\(t.rows.count) \(t.rows.count==1 ? "reading":"readings") · coverage unknown"))}
            }catch{unmatched.append((f,failureDetail(error,at:work.urls[f.id])))}
        }
        let used=Set(chartPages.values.flatMap{$0.map(\.id)})
        section(targets.isEmpty ? "Pages":"Other TIFF files",pages.filter{!used.contains($0.id)}.map{($0,$0.path)})
        section("Reading sessions",sessions+unmatched)
        section("Profiles",iccs.map{f in
            do {return (f,try profile(f).purpose)}
            catch {return (f,failureDetail(error,at:work.urls[f.id]))}
        })
        if targets.isEmpty && readings.isEmpty && iccs.isEmpty {section("Files",work.record.files.filter{!$0.isPage}.map{($0,$0.path)})}
    }
    func match(_ f:WorkFile,_ t:WorkTable)->(WorkFile,WorkTable,ChartMatch)? {
        let override=work.record.targets[f.id.uuidString]
        if override=="none"{return nil}
        let matches=targets.compactMap { target->(WorkFile,WorkTable,ChartMatch)? in
            guard override==nil || override==target.id.uuidString,let candidate=(try? chartIndex[target.id]?.get()) ?? (try? tableList(target).first) else{return nil}
            let m=ChartMatch.assess(t,candidate)
            return m.verified ? (target,candidate,m):nil
        }
        return matches.count==1 ? matches[0]:nil
    }
    func pick(_ title:String,_ options:[String],_ current:Int=0,detail:String?=nil,_ action:@escaping(Int)->Void){
        let a=NSAlert();a.messageText=title;a.addButton(withTitle:"Choose");a.addButton(withTitle:"Cancel")
        if let detail {a.informativeText=detail}
        let p=NSPopUpButton();for option in options{p.menu?.addItem(NSMenuItem(title:option,action:nil,keyEquivalent:""))}
        p.selectItem(at:max(0,min(current,options.count-1)));p.lineBreakMode = .byTruncatingMiddle
        a.fitAccessory(p,relativeTo:window,preferredWidth:180)
        a.beginSheetModal(for:window){if $0 == .alertFirstButtonReturn{action(p.indexOfSelectedItem)}}
    }
    func openPanel(_ title:String,ext:[String],_ action:@escaping(URL)throws->Void){
        let p=NSOpenPanel();p.title=title;p.prompt="Import";p.allowedContentTypes=ext.compactMap{UTType(filenameExtension:$0)}
        p.beginSheetModal(for:window){[weak self] res in if res == .OK,let url=p.url{do{try action(url)}catch{self?.error(error,operation:"Couldn’t import “"+url.lastPathComponent+"”",at:url)}}}
    }
    @discardableResult func include(_ url:URL)->WorkFile {
        if let f=work.record.files.first(where:{work.urls[$0.id]?.standardizedFileURL==url.standardizedFileURL}){return f}
        return work.add(url)
    }
    func show(_ f:WorkFile)throws {
        if f.name != work.record.name{add(inspectorHeading(f.name))}
        if f.path != f.name{metadata(f.path)}
        if f.isProfile{
            let p=try profile(f);metadata("\(p.name) · \(p.purpose) · \(p.space) · ICC \(p.version)")
            if let fit=work.record.candidateFits?[f.id.uuidString],let retained=file(fit.actual),let table=try tableList(retained).first,!CandidateBuild.spectral(table) {
                do {try table.require(work.basis(of:f))} catch {note("“"+retained.name+"” doesn’t match the build record. "+failureDetail(error))}
            }
            work.record.a=f.id;if work.record.b==f.id{work.record.b=nil}
            row([button("Soft proof"){$0.go("Proof")},button("Check against readings…"){$0.checkPicker()}])
            return
        }
        if f.name=="Drift comparison.json" {
            let url=try work.url(f),data=try Data(contentsOf:url)
            let report:DriftComparisonReceipt
            do {report=try readRecord(DriftComparisonReceipt.self,at:url,from:data)}
            catch {note("Couldn’t load the drift comparison. "+failureDetail(error));try textPreview(f);return}
            if report.simulated {note("Simulated readings · practice comparison")}
            note(report.summary);metadata(report.matching)
            for (role,input) in zip(["Current","Earlier"],report.inputs){
                note([role+" · "+input.name,input.condition,input.printJob?.name].compactMap{$0}.joined(separator:" · "))
                metadata("SHA-256 "+input.sha256)
            }
            let prior=report.inputs.dropFirst().first?.name ?? "earlier reading"
            let grid=WorkGrid(["Patch","ΔE00 vs. "+prior,"Earlier patches (device %)","Current patches (device %)"],report.pairs.map{
                [$0.name,String(format:"%.3f",$0.difference),$0.earlierMembers.joined(separator:", "),$0.nowMembers.joined(separator:", ")]
            },title:"Saved drift comparison")
            add(grid,full:true);grid.fitHeight(in:outer);return
        }
        if f.isPage {
            let page=ImportedPageCanvas()
            let url=try work.url(f)
            add(page.toolbar,full:true);add(page,full:true,height:420)
            page.open(url,checking:work.pageCheck(f,at:url))
            return
        }
        if ["jpg","png","jpeg"].contains(f.ext){
            let url=try work.url(f)
            guard let src=CGImageSourceCreateWithURL(url as CFURL,nil),let cg=CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1400] as CFDictionary) else{throw WorkError("macOS couldn’t decode a preview. Check the original in Preview or export the image again.")}
            let img=NSImageView();img.image=NSImage(cgImage:cg,size:.zero);img.imageScaling = .scaleProportionallyUpOrDown;img.setAccessibilityLabel(f.name);add(img,full:true,height:420);return
        }
        if f.isTable{
            if f.ext=="txt", (try? tableList(f))==nil {try textPreview(f);return}
            let list=try tableList(f),idx=work.record.tableIndex
            guard list.indices.contains(idx) else{throw WorkError("The selected table is missing. Reopen the file.")}
            let t=list[idx],key=f.id.uuidString+"/\(idx)"
            if list.count>1 {add(button("Table \(idx+1) of \(list.count)…"){s in s.pick("Table",list.enumerated().map{"\($0.offset+1) · \($0.element.kind) · \($0.element.rows.count) \($0.element.rows.count==1 ? "row":"rows")"},idx){s.work.record.tableIndex=$0;s.render()}})}
            metadata("\(t.kind) · \(t.rows.count) \(t.rows.count==1 ? "row":"rows") · \(t.fields.count) \(t.fields.count==1 ? "column":"columns")")
            if !t.metadata.isEmpty {add(button("Table details…"){s in s.gridSheet("Table metadata",["Field","Value"],t.metadata.keys.sorted().map{[$0,t.metadata[$0]!]})})}
            if t.kind=="CTI3"{
                let association=match(f,t)
                if t.indices(labFields) != nil,t.indices(xyzFields) != nil {
                    if let selected=ColumnMap.standard(t) {
                        metadata("This table includes Lab and XYZ. COLOR_REP selects recorded "+(selected.xyz ? "XYZ":"Lab")+". Spectral builds recalculate from the spectrum.")
                    }else{note("This table includes Lab and XYZ. Check COLOR_REP to identify the recorded measurement columns.")}
                }
                note(association.map{"\($0.2.slots.count) / \($0.2.total) patches · \($0.0.path)\nMatched sample IDs and RGB values"+($0.2.comparedLocations ? " and chart locations.":".")} ?? "\(t.rows.count) \(t.rows.count==1 ? "reading":"readings") · coverage unknown")
                var tools:[NSView]=[button("Associate target…"){s in s.associate(f,t)}]
                if ColumnMap.standard(t) != nil {
                    tools.append(button("Check profile…"){s in s.chooseProfile(for:f,index:idx)})
                    if idx==0,PrinterChannels(t) != nil,association?.2.slots.count == association?.2.total {tools.append(button("Build profile…"){s in s.buildDialog(f,t)})}
                    else if idx>0,PrinterChannels(t) != nil{note("ArgyllCMS builds from the first table. Save this table first in a separate TI3 with its calibration to build from it.")}
                }
                row(tools)
                if let (target,chart,m)=association {
                    if m.comparedLocations,kept,work.record.project != nil,measure != nil {add(button(m.observed<m.total ? "Continue in Measure & review":"Reread in Measure & review"){s in s.measure?(target,f)})}
                    let map=ChartCoverage(chart,covered:Set(m.slots.values),pageCount:printedPageCount(for:target))
                    if map.positions.contains(where:{$0 != nil}) {add(map.withZoomControls("Measurement coverage"),full:true,height:260)}
                    let missing=Set(chart.rows.indices).subtracting(m.slots.values)
                    if !missing.isEmpty{add(button("Missing patches (\(missing.count))"){s in s.gridSheet("Missing patches",chart.fields,missing.sorted().map{chart.rows[$0]},swatches:SwatchColumn.imported(chart,mapping:nil))})}
                    showRows(t,map:map,slots:m.slots);return
                }
            }else if t.kind=="CTI2" {
                if t.fields.contains("SAMPLE_LOC"),kept,work.record.project != nil,measure != nil {add(button("Scan in Measure & review"){$0.measure?(f,nil)})}
                if useTarget != nil {
                    add(button(work.record.project==nil ? "Start project with target":"Use target in project"){s in try s.useTarget?(s.work.url(f))})
                }
                let map=ChartCoverage(t,pageCount:printedPageCount(for:f))
                if map.positions.contains(where:{$0 != nil}) {add(map.withZoomControls("Patch locations"),full:true,height:260)}
                else if !map.locations.isEmpty{metadata("See the table for patch locations. Lightpress couldn’t map them to the sheet.")}
                showRows(t,map:map,slots:Dictionary(uniqueKeysWithValues:t.rows.indices.map{($0,$0)}));return
            }
            else if t.kind=="Delimited" {
                row([button("Interpret columns…"){$0.mapDialog(f,t,index:idx)},button("Join tables…"){$0.joinDialog(f,t,index:idx)}])
                if work.record.mappings[key] != nil{add(button("Check profile…"){$0.chooseProfile(for:f,index:idx)})}
            }
            showRows(t,mapping:work.record.mappings[key]);return
        }
        try textPreview(f)
    }
    func textPreview(_ f:WorkFile)throws {
        let url=try work.url(f),h=try FileHandle(forReadingFrom:url);defer{try? h.close()}
        guard let data=try h.read(upToCount:32000),!data.isEmpty else{note("The file is empty. Check the original before adding it.");return}
        if let str=String(data:data,encoding:.utf8),!str.contains("\0"){note(str)}
        else{note("Lightpress can preview UTF-8 text here. Use Show in Finder to open this file in its original application.")}
    }
    func showRows(_ t:WorkTable,map:ChartCoverage?=nil,slots:[Int:Int]=[:],mapping:ColumnMap?=nil){
        let detail=NSTextField(wrappingLabelWithString:""),bands=t.orderedBands
        let spec=bands.map(\.column)
        let spectrum=bands.count>1 ? SpectrumView(wavelengths:bands.map(\.nm)):nil
        if bands.isEmpty,t.fields.contains(where:{$0.hasPrefix("SPEC_")}) {
            metadata("Check the spectral headings. A plot needs distinct positive wavelengths in nanometers.")
        }
        let swatches=SwatchColumn.imported(t,mapping:mapping)
        let grid=WorkGrid(t.fields,t.rows,title:"Patch and data table",swatches:swatches,locations:t){i in
            map?.selected=slots[i]
            let row=t.rows[i]
            spectrum?.values=t.values(row,spec) ?? []
            var text=["SAMPLE_ID","SAMPLE_LOC"].compactMap{key in t.fields.firstIndex(of:key).map{"\(key) \(row[$0])"}}.joined(separator:" · ")
            if let first=spec.first,let last=spec.last{text += " · \(spec.count) spectral \(spec.count==1 ? "band":"bands") · \(t.fields[first]) \(row[first]) · \(t.fields[last]) \(row[last])"}
            detail.stringValue=text
        }
        let reverse=Dictionary(uniqueKeysWithValues:slots.map{($0.value,$0.key)})
        if ["CTI2","CTI3"].contains(t.kind),let file=file(work.record.selected),let spotPatch {
            let read:(Int)->Void={row in spotPatch(file,t,row)}
            add(grid.offerSpotRead(read));map?.spotRead={slot in if let row=reverse[slot]{read(row)}}
        }
        map?.onPatch={ [weak grid] slot in guard let i=reverse[slot] else{return};grid?.table.selectSourceRow(i)}
        if let groups=t.inspectionGroups {
            let repeated="Repeated "+groups.space+" values"
            row([button("Paper white (\(groups.white.count))"){$0.gridSheet("Paper white",t.fields,groups.white.map{t.rows[$0]},swatches:swatches)},
                 button(repeated+" (\(groups.repeats.count))"){$0.gridSheet(repeated,t.fields,groups.repeats.flatMap{$0.map{t.rows[$0]}},swatches:swatches)},
                 button("Neutral progression (\(groups.neutral.count))"){$0.gridSheet("Dark to light",t.fields,groups.neutral.map{t.rows[$0]},swatches:swatches)}])
        }
        add(grid,full:true);grid.fitHeight(in:outer);add(detail,full:true)
        if let spectrum{
            weak var toggle:NSButton?
            let selection=(file:work.record.selected,table:work.record.tableIndex)
            let visible=visibleSpectrum.map{$0==selection} ?? false
            let show=button(visible ? "Hide spectrum":"Show spectrum"){s in
                if spectrum.superview==nil{s.add(spectrum,full:true,height:125);spectrum.scrollToVisible(spectrum.bounds)}else{spectrum.removeFromSuperview()}
                let title=spectrum.superview==nil ? "Show spectrum":"Hide spectrum"
                s.visibleSpectrum=spectrum.superview==nil ? nil:selection
                toggle?.title=title;toggle?.setAccessibilityLabel(title);s.commandsChanged?(s.commands)
            }
            toggle=show;show.setAccessibilityLabel(show.title)
            add(show)
            if visible{add(spectrum,full:true,height:125)}
        }
        if !t.rows.isEmpty,!t.rows.indices.contains(grid.table.selectedSourceRow){grid.table.selectSourceRow(map?.firstSelectableSlot.flatMap{reverse[$0]} ?? 0)}
    }
    func gridSheet(_ title:String,_ fields:[String],_ rows:[[String]],swatches:[SwatchColumn]=[],showsRowDetail:Bool=false,selectAction:(title:String,perform:(Int)->Void)?=nil){
        let sheet=NSPanel(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        sheet.title=title
        let detail=NSTextField(wrappingLabelWithString:"Select a row to see its values.")
        let grid=WorkGrid(fields,rows,title:title,swatches:swatches){i in
            guard showsRowDetail else{return}
            detail.stringValue=zip(fields,rows[i]).map{"\($0)  \($1)"}.joined(separator:"   ·   ")
            detail.toolTip=detail.stringValue
        }
        let done=WorkButton(selectAction==nil ? "Done":"Cancel"){[weak sheet] in if let sheet{sheet.sheetParent?.endSheet(sheet)}}
        done.keyEquivalent=selectAction==nil ? "\r":"\u{1b}"
        let footer=workStack([NSView(),done])
        var primary=done
        if let selectAction {
            let inspect=WorkButton(selectAction.title){[weak sheet] in
                let index=grid.table.selectedSourceRow
                guard let sheet,rows.indices.contains(index) else{return}
                sheet.sheetParent?.endSheet(sheet)
                selectAction.perform(index)
            }
            inspect.keyEquivalent="\r";inspect.isEnabled = !rows.isEmpty
            grid.table.allowsEmptySelection=false
            if !rows.isEmpty{grid.table.selectSourceRow(0)}
            grid.table.target=inspect;grid.table.doubleAction=#selector(NSButton.performClick(_:))
            footer.addArrangedSubview(inspect);primary=inspect
        }
        let heading=inspectorHeading(title)
        heading.lineBreakMode = .byTruncatingTail;heading.toolTip=title
        heading.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let body=workStack(showsRowDetail ? [heading,grid,detail,footer]:[heading,grid,footer],vertical:true)
        if showsRowDetail {
            detail.widthAnchor.constraint(equalTo:grid.widthAnchor).isActive=true
            detail.heightAnchor.constraint(equalToConstant:60).isActive=true
        }
        body.edgeInsets = .init(top:16,left:16,bottom:16,right:16);sheet.contentView=body
        NSLayoutConstraint.activate([grid.widthAnchor.constraint(equalTo:body.widthAnchor,constant:-32),footer.widthAnchor.constraint(equalTo:grid.widthAnchor)])
        let viewport=grid.preferredViewport()
        let chrome=32+2*body.spacing+heading.fittingSize.height+footer.fittingSize.height+(showsRowDetail ? 60+body.spacing:0)
        let width=32+max(heading.intrinsicContentSize.width,footer.fittingSize.width,viewport.width)
        sheet.contentMinSize=NSSize(width:min(340,width),height:chrome+grid.preferredViewport(maxRows:1).height)
        sheet.fitOpeningContent(NSSize(width:width,height:chrome+viewport.height),relativeTo:window)
        sheet.initialFirstResponder=grid.table;window.beginSheet(sheet)
        sheet.makeFirstResponder(grid.table);sheet.defaultButtonCell=primary.cell as? NSButtonCell
    }
    func associate(_ f:WorkFile,_ t:WorkTable){
        let candidates=targets
        let labels=candidates.map{ c->String in
            guard let chart=try? tableList(c).first else{return c.path+" · unreadable"}
            let m=ChartMatch.assess(t,chart)
            return "\(c.path) · \(m.slots.count)/\(t.rows.count) IDs and RGB values"
        }
        pick("Chart association",["Automatic","Unassigned","Import target…"]+labels){[weak self] i in guard let self else{return}
            if i==2{self.openPanel("Import target",ext:["ti2"]){url in let target=self.include(url);self.work.record.targets[f.id.uuidString]=target.id.uuidString;self.render()}}
            else {self.work.record.targets[f.id.uuidString]=i==0 ? nil : i==1 ? "none":candidates[i-3].id.uuidString;self.render()}
        }
    }
    var contextImport:(title:String,perform:()->Void)? {
        switch work.record.mode {
        case "File" where file(work.record.selected)?.isProfile==true:return ("Import a second profile…",{[weak self] in
            self?.openPanel("Import a second profile",ext:["icc","icm"]){url in
                guard let self else{return}
                _=try WorkICC(url);self.work.record.b=self.include(url).id;self.go("Proof")
            }
        })
        default:return nil
        }
    }
    func selectFile(_ title:String,importTitle:String,candidates:[WorkFile],ext:[String],_ action:@escaping(WorkFile)->Void){
        func browse(){openPanel(importTitle,ext:ext){[weak self] url in guard let self else{return};action(self.include(url))}}
        if candidates.isEmpty{browse();return}
        let paths=Dictionary(grouping:candidates,by: \.path)
        let names=candidates.map{f in (paths[f.path]?.count ?? 0)>1 ? f.path+" · "+String(f.id.uuidString.prefix(8)):f.path}
        pick(title,names+[importTitle+"…"]){i in if i<candidates.count{action(candidates[i])}else{browse()}}
    }
    func chooseProfile(for f:WorkFile,index:Int){
        selectFile("Check profile",importTitle:"Import ICC profile",candidates:iccs,ext:["icc","icm"]){[weak self] p in self?.work.record.a=p.id;self?.work.record.evidence=f.id;self?.work.record.evidenceTable=index;self?.go("Check")}
    }
    func chooseReadings(){
        selectFile("Measurements",importTitle:"Import measurements",candidates:work.record.measurementChoices,ext:WorkRecord.measurementFormats){[weak self] f in self?.useReadings(f){self?.go("Check")}}
    }
    func useReadings(_ f:WorkFile,then:@escaping()->Void){
        let list=(try? tableList(f)) ?? [],standard=list.indices.filter{ColumnMap.standard(list[$0]) != nil}
        if list.count<2 || standard.count==1 {work.record.evidence=f.id;work.record.evidenceTable=standard.first ?? 0;then();return}
        pick("Table",list.enumerated().map{"\($0.offset+1) · \($0.element.kind) · \($0.element.rows.count) \($0.element.rows.count==1 ? "row":"rows")"},standard.first ?? 0){[weak self] i in
            self?.work.record.evidence=f.id;self?.work.record.evidenceTable=i;then()
        }
    }
    func checkPicker(){
        let fs=work.record.measurementChoices
        if fs.count==1,fs[0].ext=="ti3",let t=try? tableList(fs[0]).first,ColumnMap.standard(t) != nil {
            useReadings(fs[0]){[weak self] in self?.go("Check")};return
        }
        chooseReadings()
    }
}
final class WorkFlippedView:NSView {override var isFlipped:Bool{true}}
class WorkDropWindow:NSWindow {
    var openURLs:(([URL])->Void)? {didSet{registerForDraggedTypes([.fileURL])}}
    @objc func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {sender.draggingPasteboard.canReadObject(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) ? .copy:[]}
    @objc func performDragOperation(_ sender:NSDraggingInfo)->Bool {acceptDrop(sender.draggingPasteboard)}
    func acceptDrop(_ board:NSPasteboard)->Bool{
        guard let urls=board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],!urls.isEmpty,let openURLs else{return false}
        openURLs(urls);return true
    }
}
