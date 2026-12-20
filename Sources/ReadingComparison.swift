import AppKit
import UniformTypeIdentifiers
import CryptoKit

struct ComparisonInput:Codable {
    var id:UUID,name:String,condition:String?,basis:String?,simulated:Bool
    var target:String?,digest:String?,precision:PatchPrecision?,url:URL?,table:WorkTable?,lab:Lab?,instrument:String?,paperWhite:String?
    struct Member:Codable,Equatable {
        let id:UUID,number:Int,used:Bool
        var label:String {"Reading "+String(number)+" ["+id.uuidString+"]"}
    }
    var members:[Member]?,paperWhiteID:UUID?
    var corrections:String?,fwaIlluminant:String?,relativeWhite:[Double]?,simulatedReference:Bool?
    var measurementBasis:String? {if let table{return table.comparisonBasis};return basis}
    var conditionTitle:String {
        var parts=[condition ?? "Unrecorded"]
        if let paper=SpotReading.paperLabel(paperWhite,id:paperWhiteID,illuminant:fwaIlluminant){parts.append(paper)}
        if let corrections {parts.append(corrections)}
        if let relativeWhite {parts.append("White XYZ "+relativeWhite.map{String($0)}.joined(separator:" "))}
        return parts.joined(separator:" · ")
    }
    var simulationLabel:String {
        if simulated {return " · simulated"}
        return simulatedReference==true ? " · simulated baseline":""
    }
    func differsInMethod(from other:Self)->Bool {
        if condition != other.condition || corrections != other.corrections || relativeWhite != other.relativeWhite {return true}
        guard paperWhite != nil || other.paperWhite != nil else{return false}
        return paperWhiteID==nil || paperWhiteID != other.paperWhiteID || fwaIlluminant==nil || fwaIlluminant != other.fwaIlluminant
    }
    func updates(_ existing:Self)->Bool {
        guard lab != nil,existing.lab != nil,id==existing.id else{return false}
        return digest != existing.digest || name != existing.name || members != existing.members || lab != existing.lab ||
            conditionTitle != existing.conditionTitle || paperWhiteID != existing.paperWhiteID || basis != existing.basis ||
            simulated != existing.simulated || simulatedReference != existing.simulatedReference || instrument != existing.instrument
    }
    fileprivate var usedMembers:[String] {members?.filter(\.used).map(\.label) ?? [name]}
    var observationCount:Int {members?.count ?? table?.rows.count ?? 1}

    init?(_ sample:SpotSample) {
        guard let lab=sample.lab,let first=sample.readings.first else{return nil}
        self.init(first)
        // Anchor sample identity to the first observation across renames, exclusions and repeats
        let bytes=SHA256.hash(data:Data(("Lightpress spot sample "+first.id.uuidString).utf8))
        var uuid=first.id.uuid
        withUnsafeMutableBytes(of:&uuid){buffer in for (index,byte) in bytes.prefix(16).enumerated(){buffer[index]=byte}}
        uuid.6=(uuid.6 & 0x0f) | 0x50;uuid.8=(uuid.8 & 0x3f) | 0x80
        id=UUID(uuid:uuid);name=sample.name;self.lab=lab
        members=sample.readings.map{Member(id:$0.id,number:$0.number,used:$0.used)}
    }
    static func samples(in file:URL,project:String?=nil)throws->[Self] {
        let bytes=try Data(contentsOf:file),archive=try JSONDecoder().decode(SpotReadPage.Archive.self,from:bytes)
        guard archive.version==1 else{throw WorkError("This Spot Read session uses format \(archive.version). Open it in the version of Lightpress that saved it.")}
        var state=SpotReadState();try state.restore(archive.readings,photometry:archive.photometry ?? [])
        let hash=SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
        return state.samples.compactMap{sample in
            guard var input=Self(sample) else{return nil}
            input.url=file;input.digest=hash
            input.name=[project,archive.name,input.name].compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ")
            return input
        }
    }
    func sourceMatches(_ file:URL)throws->Bool {
        if let digest {return try OpenWork.stream(file).digest==digest}
        guard lab != nil else{return false}
        let archive=try JSONDecoder().decode(SpotReadPage.Archive.self,from:Data(contentsOf:file))
        guard archive.version==1 else{return false}
        let ids=Set(archive.readings.map(\.id))
        return members.map{!$0.isEmpty && Set($0.map(\.id)).isSubset(of:ids)} ?? ids.contains(id)
    }
    init(_ file:WorkFile,table:WorkTable,url:URL,name:String,condition:String?,target:String?,precision:PatchPrecision?)throws {
        try ProjectChart.check(table,against:nil)
        id=file.id;self.name=name;self.url=url;self.table=table;self.target=target;self.precision=precision
        self.condition=condition ?? ChartAcquisition.declaredMode(table);simulated=table.simulated;digest=table.sourceDigest
        basis=table.comparisonBasis
    }
    init(_ reading:SpotReading) {
        id=reading.id;name=reading.sample+" · "+String(reading.number);condition=reading.condition;basis=reading.basis
        simulated=reading.simulated;lab=reading.lab;instrument=reading.device;paperWhite=reading.paperWhite;paperWhiteID=reading.paperWhiteID
        corrections=reading.corrections;fwaIlluminant=reading.fwaIlluminant;relativeWhite=reading.relativeWhite;simulatedReference=reading.simulatedReference
    }
}

struct ReadingComparison:Codable {
    var version=1
    var inputs:[ComparisonInput]
    var baseline:UUID?
    var savedResults:[ResultRow]?
    var nameValues:[String:String]?,sourceProject:UUID?
    mutating func include(_ items:[ComparisonInput])->(added:Int,updated:Int) {
        var seen=Set<UUID>(),updated=0
        let count=inputs.count
        for input in items where seen.insert(input.id).inserted {
            if let index=inputs.firstIndex(where:{$0.id==input.id}) {
                if input.updates(inputs[index]) {inputs[index]=input;updated+=1}
            }else if input.table==nil || input.url==nil || input.digest==nil ||
                        !inputs.contains(where:{$0.url?.standardizedFileURL==input.url?.standardizedFileURL && $0.digest==input.digest}) {
                inputs.append(input)
            }
        }
        if updated>0 || inputs.count>count {
            savedResults=nil
            if baseline==nil {baseline=inputs.first?.id}
        }
        return (inputs.count-count,updated)
    }
    func snapshot()->Self {
        var copy=self
        copy.savedResults=results()
        return copy
    }
    func write(to url:URL,csv export:Bool)throws {
        let data=try export ? Data(csv.utf8):JSONEncoder().encode(snapshot())
        try data.write(to:url,options:.atomic)
    }
    static func read(_ url:URL)throws->Self {
        let archive=try JSONDecoder().decode(Self.self,from:Data(contentsOf:url))
        guard archive.version==1 else{throw WorkError("This comparison uses format \(archive.version). Open it in the version of Lightpress that saved it.")}
        guard archive.inputs.contains(where:{$0.id==archive.baseline}) else{throw WorkError("The saved baseline is missing from this comparison. Recreate it from the original readings or restore a backup.")}
        var ids=Set<UUID>()
        for input in archive.inputs {
            guard ids.insert(input.id).inserted else{throw WorkError("“\(input.name)” repeats another reading’s identifier. Restore the original comparison file.")}
            if let table=input.table {
                if let row=table.rows.firstIndex(where:{$0.count != table.fields.count}) {
                    throw WorkError("“\(input.name)” has \(table.rows[row].count) values in measurement \(row+1), but \(table.fields.count) columns. Restore the original comparison file.")
                }
                do{try ProjectChart.check(table,against:nil)}
                catch{throw WorkError("“"+input.name+"” · "+failureDetail(error))}
            }else if input.lab==nil {throw WorkError("“\(input.name)” has no measurements. Recreate the comparison with the original readings.")}
        }
        return archive.snapshot()
    }
    struct ResultRow:Codable {
        let candidate:UUID,condition:String,method:String
        var pairs:[SharedPatches.Pair]=[],median:Double?,p95:Double?,components:[Double]?
        var displayedP95:Double? {pairs.count<RefineEvidence.percentileFloor ? nil:p95}
    }
    func results()->[ResultRow] {
        guard let base=inputs.first(where:{$0.id==baseline}) else{return []}
        if let savedResults,base.lab==nil {
            return savedResults.compactMap{row in
                guard let item=inputs.first(where:{$0.id==row.candidate}) else{return nil}
                guard let basis=base.measurementBasis,basis==item.measurementBasis else{return ResultRow(candidate:item.id,condition:row.condition,method:"Incompatible measurement bases")}
                return row
            }
        }
        return inputs.filter{$0.id != base.id}.map{item in
            let condition=[base.conditionTitle,item.conditionTitle].joined(separator:" → ")
            guard let basis=base.measurementBasis,basis==item.measurementBasis else{return ResultRow(candidate:item.id,condition:condition,method:"Incompatible measurement bases")}
            if let a=base.lab,let b=item.lab {
                let difference=workDE00(a,b)
                let pair=SharedPatches.Pair(name:item.name,rgb:[],earlier:a,now:b,difference:difference,earlierMembers:base.usedMembers,nowMembers:item.usedMembers)
                var method=base.members != nil || item.members != nil ? "Displayed sample colors":"Individual readings"
                if base.differsInMethod(from:item) {method+=" · Different or unconfirmed measurement conditions"}
                return ResultRow(candidate:item.id,condition:condition,method:method,pairs:[pair],median:difference,p95:difference,components:[b.l-a.l,b.a-a.a,b.b-a.b])
            }
            guard let a=base.table,let b=item.table else{return ResultRow(candidate:item.id,condition:condition,method:"Choose two individual colors or two chart sets")}
            guard let match=SharedPatches(now:b,earlier:a,nowPrecision:item.precision,earlierPrecision:base.precision,commonTarget:base.target != nil && base.target==item.target) else{return ResultRow(candidate:item.id,condition:condition,method:"No matching patches")}
            return ResultRow(candidate:item.id,condition:condition,method:match.matching,pairs:match.pairs,median:match.median,p95:match.p95)
        }
    }
    var csv:String {
        func cell(_ text:String)->String{"\""+text.replacingOccurrences(of:"\"",with:"\"\"")+"\""}
        guard let base=inputs.first(where:{$0.id==baseline}) else{return ""}
        var lines=[["Baseline","Comparison","Baseline ID","Comparison ID","Baseline SHA256","Comparison SHA256","Conditions","Matching","Matched","Median dE00","P95 dE00","Maximum dE00","Baseline excluded","Comparison excluded","Baseline basis","Comparison basis","Baseline target","Comparison target","Patch","Patch dE00","Baseline members","Comparison members","Baseline L*","Baseline a*","Baseline b*","Comparison L*","Comparison a*","Comparison b*","Simulated"]]
        let spot=inputs.contains{$0.lab != nil}
        if spot {lines[0] += ["Baseline sample observations","Comparison sample observations","Baseline paper white","Comparison paper white","Baseline simulated reference","Comparison simulated reference"]}
        for row in results(){
            guard let item=inputs.first(where:{$0.id==row.candidate}) else{continue}
            var head=[base.name,item.name,base.id.uuidString,item.id.uuidString,base.digest ?? "",item.digest ?? "",row.condition,row.method,String(row.pairs.count),row.median.map{String($0)} ?? "",row.displayedP95.map{String($0)} ?? ""]
            let usedBase=row.pairs.reduce(0){$0+$1.earlierMembers.count},usedCandidate=row.pairs.reduce(0){$0+$1.nowMembers.count}
            head += [row.pairs.first.map{String($0.difference)} ?? "",String(max(0,base.observationCount-usedBase)),String(max(0,item.observationCount-usedCandidate)),base.measurementBasis ?? "",item.measurementBasis ?? "",base.target ?? "",item.target ?? ""]
            let simulated=(base.simulated || item.simulated) ? "yes":"no"
            func memberChoices(_ input:ComparisonInput)->String {
                input.members?.map{$0.label+($0.used ? " included":" excluded")}.joined(separator:" | ") ?? ""
            }
            let provenance=spot ? [memberChoices(base),memberChoices(item),base.paperWhiteID?.uuidString ?? base.paperWhite ?? "",item.paperWhiteID?.uuidString ?? item.paperWhite ?? "",base.simulatedReference==true ? "yes":"",item.simulatedReference==true ? "yes":""]:[]
            if row.pairs.isEmpty {lines.append(head+Array(repeating:"",count:10)+[simulated]+provenance)}
            for pair in row.pairs {
                let colors=[pair.earlier.l,pair.earlier.a,pair.earlier.b,pair.now.l,pair.now.a,pair.now.b].map{String($0)}
                lines.append(head+[pair.name,String(pair.difference),pair.earlierMembers.joined(separator:" | "),pair.nowMembers.joined(separator:" | ")]+colors+[simulated]+provenance)
            }
        }
        return lines.map{$0.map(cell).joined(separator:",")}.joined(separator:"\n")+"\n"
    }
}

final class ComparisonWindow:NSObject,NSWindowDelegate {
    typealias Source=(id:UUID,name:String,load:()throws->ComparisonInput)
    struct SourceListing {var sources:[Source]=[];var issues:[String]=[]}
    var projectSources:((ComparisonInput,@escaping(SourceListing)->Void)->Void)?
    let window=NSWindow(contentRect:NSRect(x:0,y:0,width:850,height:540),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
    private var report=ReadingComparison(inputs:[],baseline:nil),selected:UUID?,savedURL:URL?,exportURL:URL?
    private var dirty=false,notice="",discovery=UUID(),lookingForSources=false
    var nameContextChanged:(()->Void)?
    func nameValues(for project:UUID)->[String:String]? {window.isVisible && report.sourceProject==project ? report.nameValues:nil}
    func relocateFiles(in project:ProfileProject,from old:URL,to folder:URL) {
        guard window.isVisible else{return}
        let moved=WorkspaceLocations.fileRelocation(from:old,to:folder)
        var changed=false
        for i in report.inputs.indices {
            if let url=report.inputs[i].url,moved(url) != url {report.inputs[i].url=moved(url);changed=true}
        }
        if report.sourceProject==project.id,report.nameValues?["Project"] != project.title {
            report.nameValues=report.nameValues ?? [:];report.nameValues?["Project"]=project.title;changed=true
        }
        if changed {dirty=true;nameContextChanged?()}
        let saved=savedURL.map(moved),exported=exportURL.map(moved)
        let redraw=changed || savedURL != saved || exportURL != exported || lookingForSources
        savedURL=saved;exportURL=exported;discovery=UUID()
        if lookingForSources {lookingForSources=false;notice="A project folder changed. Choose the readings again."}
        if redraw {refresh()}
    }
    private let content=NSStackView(),baseline=NSPopUpButton()
    override init(){super.init();window.title="Compare Readings";window.isReleasedWhenClosed=false;window.minSize=NSSize(width:620,height:360);window.center()
        content.orientation = .vertical;content.alignment = .leading;content.spacing=10;content.edgeInsets = .init(top:16,left:18,bottom:16,right:18)
        window.contentView=content;window.delegate=self;baseline.target=self;baseline.action=#selector(changeBaseline)}
    func show(_ inputs:[ComparisonInput],values:[String:String]=[:],project:UUID?=nil){
        let replace={self.replace(ReadingComparison(inputs:inputs,baseline:inputs.first?.id,nameValues:values,sourceProject:project),url:nil)}
        if approveDiscard(then:replace){replace()}
    }
    private func replace(_ next:ReadingComparison,url:URL?){
        discovery=UUID();lookingForSources=false;report=next;selected=nil;savedURL=url;exportURL=nil;dirty=url==nil && next.baseline != nil;notice=""
        refresh();window.makeKeyAndOrderFront(nil);nameContextChanged?()
    }
    func approveDiscard(then:@escaping()->Void)->Bool {
        if window.attachedSheet != nil {window.makeKeyAndOrderFront(nil);return false}
        guard dirty else{return true}
        window.makeKeyAndOrderFront(nil)
        let alert=NSAlert();alert.messageText="Save changes to this comparison?"
        alert.informativeText="Save the baseline, readings, and matches so you can reopen them later."
        alert.addButton(withTitle:"Save…");alert.addButton(withTitle:"Discard Changes").hasDestructiveAction=true;alert.addButton(withTitle:"Cancel")
        alert.beginSheetModal(for:window){response in
            // AppKit can still have the alert attached here and ignore a second close request.
            DispatchQueue.main.async {
                if response == .alertFirstButtonReturn{self.save(false,completed:then)}
                if response == .alertSecondButtonReturn{self.dirty=false;then()}
            }
        }
        return false
    }
    func windowShouldClose(_ sender:NSWindow)->Bool {approveDiscard{sender.performClose(nil)}}
    func windowWillClose(_ notification:Notification){discovery=UUID();DispatchQueue.main.async{[weak self] in self?.nameContextChanged?()}}
    func open(_ url:URL,in host:NSWindow){
        withFileOperation(in:host,title:"Opening comparison…",work:{try ReadingComparison.read(url)}){[weak self] result in
            guard let self else{return}
            do{
                let archive=try result.get()
                DispatchQueue.main.async{
                    let replace={self.replace(archive,url:url)}
                    if self.approveDiscard(then:replace){replace()}
                }
            }catch is FileOperationCancelled {}catch{failureAlert(error,operation:"Couldn’t open the readings comparison",at:url).beginSheetModal(for:host)}
        }
    }
    private func add(_ items:[ComparisonInput],issues:[String]=[]){
        var proposed=report
        let changes=proposed.include(items)
        let token=discovery
        func finish() {
            guard discovery==token else{return}
            if changes.added>0 || changes.updated>0 {
                discovery=UUID();report=proposed;dirty=true;exportURL=nil
                notice="Added \(changes.added) · refreshed \(changes.updated)"
            }else{
                notice=items.isEmpty ? "No readings were added.":"These readings are already in the comparison."
            }
            if !issues.isEmpty{notice+="\n"+issues.joined(separator:"\n")}
            refresh()
        }
        guard changes.updated>0 else{finish();return}
        let alert=NSAlert()
        alert.messageText=changes.updated==1 ? "Refresh the changed sample?":"Refresh \(changes.updated) changed samples?"
        alert.informativeText="Names, included readings, or source files have changed. Refresh keeps the chosen baseline, adds any new samples and recalculates the comparison."
        alert.addButton(withTitle:"Refresh");alert.addButton(withTitle:"Cancel")
        alert.beginSheetModal(for:window){reply in
            if reply == .alertFirstButtonReturn {finish()}
            else{self.notice="Comparison unchanged.";self.refresh()}
        }
    }
    private func addFiles(){
        let panel=NSOpenPanel();panel.allowsMultipleSelection=true;panel.allowedContentTypes=["ti3","lightpressspot"].compactMap{UTType(filenameExtension:$0)}
        panel.beginSheetModal(for:window){answer in
            guard answer == .OK else{return}
            let token=UUID(),urls=panel.urls
            self.discovery=token;self.lookingForSources=true;self.notice="Reading selected files…";self.refresh()
            DispatchQueue.global(qos:.userInitiated).async {
                var inputs=[ComparisonInput](),issues=[String]()
                for url in urls {
                    do {
                        if url.pathExtension.lowercased()=="lightpressspot" {
                            let samples=try ComparisonInput.samples(in:url)
                            if samples.isEmpty{issues.append(url.lastPathComponent+" has no Lab readings selected for comparison.")}
                            inputs+=samples
                        }else{
                            guard let table=try WorkTable.read(url).first else{throw WorkError("This file contains no measurements.")}
                            inputs.append(try ComparisonInput(WorkFile(id:UUID(),path:url.lastPathComponent,digest:table.sourceDigest),table:table,url:url,name:url.lastPathComponent,condition:nil,target:nil,precision:nil))
                        }
                    }catch{issues.append(failureDetail(error,at:url))}
                }
                let found=inputs,problems=issues
                DispatchQueue.main.async{
                    guard self.discovery==token else{return}
                    self.lookingForSources=false;self.add(found,issues:problems)
                }
            }
        }
    }
    private func chooseSources(){
        guard let base=report.inputs.first(where:{$0.id==report.baseline}),let projectSources else{return}
        guard !lookingForSources else{return}
        let token=UUID();discovery=token;lookingForSources=true;notice="Looking for readings in your projects…";refresh()
        projectSources(base){[weak self] listing in
            guard let self,discovery==token,window.isVisible,report.baseline==base.id else{return}
            lookingForSources=false;showSources(listing,base:base)
        }
    }
    private func showSources(_ listing:SourceListing,base:ComparisonInput){
        let token=discovery
        var issues=listing.issues
        var seen=Set<UUID>()
        let sources=listing.sources.filter{source in
            if let prior=report.inputs.first(where:{$0.id==source.id}) {
                guard prior.lab != nil else{return false}
                do{guard try source.load().updates(prior) else{return false}}
                catch{issues.append(source.name+" · "+failureDetail(error));return false}
            }
            return seen.insert(source.id).inserted
        }
        let problems=issues.joined(separator:"\n")
        notice=issues.isEmpty ? "":"Some readings couldn’t be opened.\n"+problems
        refresh()
        let spot=base.lab != nil,alert=NSAlert()
        guard !sources.isEmpty else{
            if !issues.isEmpty {
                let failure=failureAlert(WorkError(problems),operation:"Some readings couldn’t be opened")
                failure.addButton(withTitle:"Retry");failure.addButton(withTitle:"Add Files…");failure.addButton(withTitle:"Cancel")
                failure.beginSheetModal(for:window){if $0 == .alertFirstButtonReturn{self.chooseSources()}else if $0 == .alertSecondButtonReturn{self.addFiles()}}
                return
            }
            alert.messageText=spot ? "No additional spot readings in your projects":"No additional measurement sets in your projects"
            alert.addButton(withTitle:"Add Files…");alert.addButton(withTitle:"Cancel")
            alert.beginSheetModal(for:window){if $0 == .alertFirstButtonReturn{self.addFiles()}};return
        }
        if !issues.isEmpty {alert.informativeText="Some readings couldn’t be opened. See Details in Compare Readings."}
        let kind=spot ? "Spot reading":"Measurement set"
        let grid=WorkGrid([kind],sources.map{[$0.name]},title:kind);grid.table.allowsMultipleSelection=true
        alert.messageText=spot ? "Add spot readings":"Add measurement sets"
        let add=alert.addButton(withTitle:"Add");alert.addButton(withTitle:"Cancel")
        add.isEnabled=false;grid.selectionChanged={[weak grid,weak add] in add?.isEnabled=grid?.table.selectedRowIndexes.isEmpty==false}
        alert.fitAccessory(grid,relativeTo:window,preferredWidth:540)
        alert.beginSheetModal(for:window){r in
            guard r == .alertFirstButtonReturn else{return}
            guard self.discovery==token else{self.chooseSources();return}
            var selected=[ComparisonInput]()
            for index in grid.table.selectedRowIndexes {
                let source=sources[grid.table.sourceRow(index)]
                do{selected.append(try source.load())}
                catch{failureAlert(error,operation:"Couldn’t add “"+source.name+"” to the comparison").beginSheetModal(for:self.window);return}
            }
            self.add(selected,issues:issues)
        }
    }
    @objc private func changeBaseline(){guard report.inputs.indices.contains(baseline.indexOfSelectedItem) else{return};discovery=UUID();lookingForSources=false;notice="";dirty=true;report.savedResults=nil;report.baseline=report.inputs[baseline.indexOfSelectedItem].id;selected=nil;refresh()}
    var chooseDestination:(NSWindow,String,UTType,@escaping(URL?)->Void)->Void={window,name,type,reply in
        let panel=NSSavePanel();panel.allowedContentTypes=[type];panel.nameFieldStringValue=name
        panel.beginSheetModal(for:window){reply($0 == .OK ? panel.url:nil)}
    }
    private func save(_ csv:Bool,completed:(()->Void)?=nil){
        guard report.baseline != nil else{return}
        let type=csv ? UTType.commaSeparatedText:UTType(filenameExtension:"lightpresscomparison")!
        let name=FileNameKind.comparison.name(report.nameValues ?? [:])+(csv ? ".csv":".lightpresscomparison")
        chooseDestination(window,name,type){[weak self] url in
            guard let self,let url else{return}
            let saved=report,token=discovery
            withFileOperation(in:window,title:csv ? "Exporting comparison CSV…":"Saving comparison…",work:{
                try saved.write(to:url,csv:csv)
            }){[weak self] result in
                guard let self else{return}
                do{
                    try result.get()
                    guard discovery==token else{return}
                    if csv{exportURL=url}else{savedURL=url;dirty=false}
                    notice=(csv ? "Exported ":"Saved ")+url.lastPathComponent;refresh()
                    if let completed {DispatchQueue.main.async(execute:completed)}
                }catch is FileOperationCancelled {}catch{
                    failureAlert(error,operation:csv ? "Couldn’t export the comparison CSV":"Couldn’t save the readings comparison",at:url).beginSheetModal(for:self.window)
                }
            }
        }
    }
    private func reveal(_ input:ComparisonInput) {
        guard let url=input.url else{return}
        if FileManager.default.fileExists(atPath:url.path){NSWorkspace.shared.activateFileViewerSelecting([url]);return}
        let panel=NSOpenPanel();panel.prompt="Locate";panel.message="Locate "+url.lastPathComponent
        panel.beginSheetModal(for:window){response in
            guard response == .OK,let chosen=panel.url,let index=self.report.inputs.firstIndex(where:{$0.id==input.id}) else{return}
            do{
                guard try input.sourceMatches(chosen) else{throw WorkError("Choose the original measurement file or the saved session with these readings.")}
                self.dirty=true;self.report.inputs[index].url=chosen;self.refresh();NSWorkspace.shared.activateFileViewerSelecting([chosen])
            }catch{failureAlert(error,operation:"Couldn’t reconnect “"+input.name+"”",at:chosen).beginSheetModal(for:self.window)}
        }
    }
    private func refresh(){
        window.isDocumentEdited=dirty;window.representedURL=savedURL
        content.arrangedSubviews.forEach{$0.removeFromSuperview()};baseline.removeAllItems()
        for item in report.inputs{baseline.menu?.addItem(withTitle:item.name+item.simulationLabel,action:nil,keyEquivalent:"")}
        if let i=report.inputs.firstIndex(where:{$0.id==report.baseline}){baseline.selectItem(at:i)}
        let library=WorkButton("Add from Projects…"){[weak self] in self?.chooseSources()};library.isEnabled = projectSources != nil && report.baseline != nil && !lookingForSources
        let files=WorkButton("Add Files…"){[weak self] in self?.addFiles()};files.isEnabled = !lookingForSources
        content.addArrangedSubview(workStack([label("Baseline"),baseline,library,files]))
        let results=report.results(),base=report.inputs.first{$0.id==report.baseline},spot=base?.lab != nil
        func f(_ value:Double?)->String {value.map{String(format:"%.2f",$0)} ?? "—"}
        if let base,let url=base.url {
            let title=FileManager.default.fileExists(atPath:url.path) ? "Show Baseline in Finder":"Locate Baseline…"
            content.addArrangedSubview(WorkButton(title){[weak self] in self?.reveal(base)})
        }
        if let base,report.inputs.contains(where:{$0.id != base.id && $0.differsInMethod(from:base)}) {
            content.addArrangedSubview(label("Different or unconfirmed measurement conditions can affect ΔE00.",12))
        }
        if !spot,results.contains(where:{!$0.pairs.isEmpty && $0.pairs.count<RefineEvidence.percentileFloor}) {
            content.addArrangedSubview(label("The 95th percentile needs at least \(RefineEvidence.percentileFloor) matched patches. For smaller sets, check the maximum.",12))
        }
        let columns=spot ? ["Comparison","Conditions","ΔL*","Δa*","Δb*","ΔE00 vs. baseline"]:["Comparison","Conditions","Matched","Median ΔE00 vs. baseline","95th percentile","Maximum","Worst patch"]
        let rows=results.map{row->[String] in
            let item=report.inputs.first{$0.id==row.candidate}
            var cells=[(item?.name ?? "")+(item?.simulationLabel ?? ""),row.condition]
            if spot {cells += (0..<3).map{i in f(row.components.flatMap{$0.indices.contains(i) ? $0[i]:nil})}+[f(row.median)]}
            else{cells += [String(row.pairs.count),f(row.median),f(row.displayedP95),f(row.pairs.first?.difference),row.pairs.first?.name ?? "—"]}
            return cells
        }
        let grid=WorkGrid(columns,rows,title:"Readings against baseline",measureAll:true)
        let detail=NSTextField(wrappingLabelWithString:"")
        let patches=WorkButton("Show Matched Patches…"){[weak self] in
            guard let self,let row=results.first(where:{$0.candidate==self.selected}) else{return}
            let view=WorkGrid(["Patch","Baseline Lab","Comparison Lab","ΔE00 vs. baseline"],row.pairs.map{[$0.name,$0.earlier.label,$0.now.label,f($0.difference)]},title:"Matched patches, largest differences first",measureAll:true)
            let alert=NSAlert();alert.messageText="Matched patches";alert.informativeText="Baseline · "+(base?.name ?? "Unavailable");alert.addButton(withTitle:"Done");alert.fitAccessory(view,relativeTo:window,preferredWidth:610);alert.beginSheetModal(for:window)
        }
        let remove=WorkButton("Remove"){[weak self] in guard let self,let id=selected else{return};dirty=true;report.savedResults=nil;report.inputs.removeAll{$0.id==id};selected=nil;refresh()}
        grid.table.actionsForRow={[weak self,weak grid] displayed in
            guard let self,let grid else{return []}
            let index=grid.table.sourceRow(displayed)
            guard results.indices.contains(index),let input=report.inputs.first(where:{$0.id==results[index].candidate}) else{return []}
            var items:[NSMenuItem]=[RowCommand("Use as Baseline"){[weak self] in guard let self,let row=report.inputs.firstIndex(where:{$0.id==input.id}) else{return};baseline.selectItem(at:row);changeBaseline()}]
            if let url=input.url {items.append(RowCommand(FileManager.default.fileExists(atPath:url.path) ? "Show in Finder":"Locate…"){[weak self] in self?.reveal(input)})}
            items.append(RowCommand("Remove from Comparison"){grid.table.selectSourceRow(index);remove.performClick(nil)})
            return items
        }
        grid.selectionChanged={[weak self,weak grid] in guard let self,let grid else{return};let i=grid.table.selectedSourceRow
            selected=results.indices.contains(i) ? results[i].candidate:nil;patches.isEnabled=results.indices.contains(i) && !results[i].pairs.isEmpty;remove.isEnabled=selected != nil
            if results.indices.contains(i){let row=results[i];let item=report.inputs.first{$0.id==row.candidate}
                let matches=row.pairs.reduce(0){$0+$1.nowMembers.count},total=item?.observationCount ?? 1
                let excluded=max(0,total-matches)
                detail.stringValue=row.method+" · "+String(excluded)+(excluded==1 ? " reading excluded":" readings excluded")
                if row.method=="Incompatible measurement bases"{detail.stringValue+="\nBaseline · "+(base?.measurementBasis ?? "Unknown")+"\nComparison · "+(item?.measurementBasis ?? "Unknown")}
            }
        }
        content.addArrangedSubview(grid);grid.widthAnchor.constraint(equalTo:content.widthAnchor,constant:-36).isActive=true;grid.heightAnchor.constraint(greaterThanOrEqualToConstant:140).isActive=true
        patches.isEnabled=false;remove.isEnabled=false
        if !rows.isEmpty {grid.table.selectSourceRow(0)}else{detail.stringValue=report.baseline==nil ? "Click “Add Files…” and choose readings with valid Lab values.":"Add readings to compare with the baseline."}
        content.addArrangedSubview(detail)
        var buttons:[NSButton]=[patches,remove,WorkButton("Save Comparison…"){[weak self] in self?.save(false)},WorkButton("Export CSV…"){[weak self] in self?.save(true)}]
        buttons += [WorkButton("Open…"){[weak self] in guard let self else{return};let p=NSOpenPanel();p.allowedContentTypes=[UTType(filenameExtension:"lightpresscomparison")!];p.beginSheetModal(for:window){r in if r == .OK,let url=p.url{self.open(url,in:self.window)}}}]
        buttons[2].isEnabled=report.baseline != nil;buttons[3].isEnabled = !results.isEmpty
        if lookingForSources {content.addArrangedSubview(workActivity(notice))}
        else if let split=notice.firstIndex(of:"\n") {
            let details=String(notice[notice.index(after:split)...])
            let more=WorkButton("Details…"){[weak self] in
                guard let self else{return}
                failureAlert(WorkError(details),operation:"Some readings couldn’t be opened").beginSheetModal(for:self.window)
            }
            content.addArrangedSubview(workStack([label(String(notice[..<split])),more]))
        }else if !notice.isEmpty {content.addArrangedSubview(NSTextField(wrappingLabelWithString:notice))}
        content.addArrangedSubview(workStack(buttons))
        var locations=[NSButton]()
        if let url=savedURL {locations.append(finderButton(url,title:"Show Comparison in Finder"))}
        if let url=exportURL {locations.append(finderButton(url,title:"Show CSV in Finder"))}
        if !locations.isEmpty {content.addArrangedSubview(workStack(locations))}
    }
}
