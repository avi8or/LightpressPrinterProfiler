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
        if condition==nil || condition != other.condition || corrections != other.corrections || relativeWhite != other.relativeWhite {return true}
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
    var originalSummary:[ResultRow]?
    var nameValues:[String:String]?,sourceProject:UUID?
    var displayNames:[UUID:String] {
        var names=[UUID:String]()
        for group in Dictionary(grouping:inputs,by:{$0.name.lowercased()}).values {
            let folders=group.map{$0.url?.deletingLastPathComponent().pathComponents.filter{$0 != "/"} ?? []}
            for (index,input) in group.enumerated() {
                var label=input.name
                if group.count>1 {
                    let parent=folders[index]
                    let peers=folders.indices.filter{$0 != index}
                    let length=parent.indices.map{$0+1}.first{count in
                        peers.allSatisfy{folders[$0].suffix(count) != parent.suffix(count)}
                    }
                    if let length {label+=" · "+parent.suffix(length).joined(separator:"/")}
                    else {
                        let id=input.id.uuidString
                        var width=6
                        while width<id.count,peers.contains(where:{group[$0].id.uuidString.prefix(width)==id.prefix(width)}) {width+=1}
                        label+=" · "+id.prefix(width)
                    }
                }
                names[input.id]=label+input.simulationLabel
            }
        }
        return names
    }
    /// Saving a sample again under another name leaves an older copy with the same ID and fewer readings
    static func fullest(_ copies:[ComparisonInput])->[ComparisonInput] {
        var chosen=[ComparisonInput]()
        for copy in copies {
            guard let index=chosen.firstIndex(where:{$0.id==copy.id}) else{chosen.append(copy);continue}
            if copy.members?.count ?? 0>chosen[index].members?.count ?? 0 {chosen[index]=copy}
        }
        return chosen
    }
    /// Describes how many readings each changed sample averages, with samples that would lose readings first
    func refreshSummary(from current:Self)->String {
        let changes=inputs.compactMap{input in
            current.inputs.first{input.updates($0)}.map{(name:input.name,now:$0.usedMembers.count,next:input.usedMembers.count)}
        }.enumerated().sorted{($0.element.next-$0.element.now,$0.offset)<($1.element.next-$1.element.now,$1.offset)}.map(\.element)
        func readings(_ count:Int)->String {"\(count) reading"+(count==1 ? "":"s")}
        let shown=changes.prefix(8).map{"“\($0.name)” averages \(readings($0.now)) now and \(readings($0.next)) after the refresh."}
        return (shown+(changes.count>8 ? ["\(changes.count-8) more changed."]:[])).joined(separator:"\n")
    }
    mutating func include(_ items:[ComparisonInput])->(added:Int,updated:Int) {
        var updated=0
        let count=inputs.count
        for input in Self.fullest(items) {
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
    static func read(_ url:URL)throws->Self {try checkedArchive(url).comparison}
    static func checkedArchive(_ url:URL)throws->(comparison:Self,recalculated:Bool) {
        var archive=try JSONDecoder().decode(Self.self,from:Data(contentsOf:url))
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
            if let lab=input.lab,!lab.supportsDE00 {throw WorkError("“\(input.name)” has an invalid color value. Check the Lab or XYZ units.")}
        }
        // The embedded readings are the snapshot. An older summary may predate the current matching rules.
        let stored=archive.savedResults
        archive.savedResults=nil
        let fresh=archive.results()
        if let stored,stored != fresh {archive.originalSummary=stored}
        archive.savedResults=fresh
        return (archive,(stored ?? []) != fresh)
    }
    struct ResultRow:Codable,Equatable {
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
    // A window in the Dock is still open but does not count as visible
    private var isOpen:Bool {window.isVisible || window.isMiniaturized}
    func nameValues(for project:UUID)->[String:String]? {isOpen && report.sourceProject==project ? report.nameValues:nil}
    func relocateFiles(in project:ProfileProject,from old:URL,to folder:URL) {
        guard isOpen else{return}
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
    private let footer=workStack([])
    private weak var resultsGrid:WorkGrid?
    override init(){super.init();window.title="Compare Readings";window.isReleasedWhenClosed=false;window.minSize=NSSize(width:620,height:360);window.center()
        content.orientation = .vertical;content.alignment = .leading;content.spacing=8;content.edgeInsets = .init(top:12,left:18,bottom:8,right:18)
        let scroll=SettingsViewport.scrolling(content),host=window.contentView!
        for item in [scroll,footer] as [NSView] {item.translatesAutoresizingMaskIntoConstraints=false;host.addSubview(item)}
        let fill=content.heightAnchor.constraint(equalTo:scroll.contentView.heightAnchor);fill.priority = .defaultHigh
        NSLayoutConstraint.activate([fill,scroll.leadingAnchor.constraint(equalTo:host.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:host.trailingAnchor),
            scroll.topAnchor.constraint(equalTo:host.topAnchor),scroll.bottomAnchor.constraint(equalTo:footer.topAnchor,constant:-6),
            footer.leadingAnchor.constraint(equalTo:host.leadingAnchor,constant:18),footer.trailingAnchor.constraint(equalTo:host.trailingAnchor,constant:-18),
            footer.bottomAnchor.constraint(equalTo:host.bottomAnchor,constant:-12)])
        window.delegate=self;baseline.target=self;baseline.action=#selector(changeBaseline)}
    func show(_ inputs:[ComparisonInput],values:[String:String]=[:],project:UUID?=nil){
        let replace={self.replace(ReadingComparison(inputs:inputs,baseline:inputs.first?.id,nameValues:values,sourceProject:project),url:nil)}
        if approveDiscard(then:replace){replace()}
    }
    private func replace(_ next:ReadingComparison,url:URL?,recalculated:Bool=false){
        discovery=UUID();lookingForSources=false;report=next;selected=nil;resultsGrid=nil;savedURL=url;exportURL=nil;dirty=url==nil && next.baseline != nil
        notice=recalculated ? "The saved summary differed from the readings. Showing recalculated results.":""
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
        withFileOperation(in:host,title:"Opening comparison…",work:{try ReadingComparison.checkedArchive(url)}){[weak self] result in
            guard let self else{return}
            do{
                let archive=try result.get()
                DispatchQueue.main.async{
                    let replace={self.replace(archive.comparison,url:url,recalculated:archive.recalculated)}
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
            if !issues.isEmpty{notice+="\n"+issues.joined(separator:"\n\n")}
            refresh()
        }
        guard changes.updated>0 else{finish();return}
        let alert=NSAlert()
        alert.messageText=changes.updated==1 ? "Refresh the changed sample?":"Refresh \(changes.updated) changed samples?"
        alert.informativeText="Names, included readings, or source files have changed. Refresh keeps the chosen baseline, adds any new samples and recalculates the comparison.\n\n"+proposed.refreshSummary(from:report)
        alert.addButton(withTitle:"Refresh");alert.addButton(withTitle:"Cancel")
        alert.beginSheetModal(for:window){reply in
            if reply == .alertFirstButtonReturn {finish()}
            else{self.notice="Comparison unchanged.";self.refresh()}
        }
    }
    private func addFiles(){
        let panel=NSOpenPanel();panel.allowsMultipleSelection=true;panel.allowedContentTypes=["ti3","lightpressspot"].compactMap{UTType(filenameExtension:$0)}
        panel.message="Add chart readings or Spot Read sessions to this comparison."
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
            guard let self,discovery==token,isOpen,report.baseline==base.id else{return}
            lookingForSources=false;showSources(listing,base:base)
        }
    }
    static func offered(_ listing:SourceListing,for report:ReadingComparison)->SourceListing {
        var result=SourceListing(issues:listing.issues),seen=Set<UUID>()
        for id in listing.sources.map(\.id) where seen.insert(id).inserted {
            let copies=listing.sources.filter{$0.id==id},prior=report.inputs.first{$0.id==id}
            guard prior==nil || prior?.lab != nil else{continue}
            if prior==nil,copies.count==1 {result.sources+=copies;continue}
            var loaded=[ComparisonInput]()
            for copy in copies {
                do{loaded.append(try copy.load())}
                catch{result.issues.append(copy.name+" · "+failureDetail(error))}
            }
            guard let input=ReadingComparison.fullest(loaded).first,prior.map({input.updates($0)}) ?? true else{continue}
            result.sources.append((id,input.name,{input}))
        }
        return result
    }
    private func showSources(_ listing:SourceListing,base:ComparisonInput){
        let token=discovery
        let offer=Self.offered(listing,for:report),sources=offer.sources,issues=offer.issues
        let problems=issues.joined(separator:"\n\n")
        notice=issues.isEmpty ? "":"Some readings couldn’t be opened.\n"+problems
        refresh()
        let spot=base.lab != nil,alert=NSAlert()
        guard !sources.isEmpty else{
            if !issues.isEmpty {
                let failure=NSAlert()
                failure.messageText="Some readings couldn’t be opened"
                failure.informativeText="Retry checks your projects again. Choose Add Files to select readings from another folder."
                failure.addButton(withTitle:"Retry");failure.addButton(withTitle:"Add Files…");failure.addButton(withTitle:"Cancel")
                failure.showLocations([],relativeTo:window,detail:problems)
                failure.beginSheetModal(for:window){if $0 == .alertFirstButtonReturn{self.chooseSources()}else if $0 == .alertSecondButtonReturn{self.addFiles()}}
                return
            }
            alert.messageText=spot ? "No additional spot readings in your projects":"No additional chart readings in your projects"
            alert.addButton(withTitle:"Add Files…");alert.addButton(withTitle:"Cancel")
            alert.beginSheetModal(for:window){if $0 == .alertFirstButtonReturn{self.addFiles()}};return
        }
        if !issues.isEmpty {alert.informativeText="Some readings couldn’t be opened. See Details in "+window.title+"."}
        let kind=spot ? "Spot reading":"Chart reading"
        let grid=WorkGrid([kind],sources.map{[$0.name]},title:kind);grid.table.allowsMultipleSelection=true
        alert.messageText=spot ? "Add spot readings":"Add chart readings"
        if issues.isEmpty {alert.informativeText="Select one or more readings to compare with the baseline."}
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
    private func readingsChanged(){
        discovery=UUID();lookingForSources=false;notice="";dirty=true;exportURL=nil
        report.savedResults=nil;report.originalSummary=nil
        refresh()
    }
    @objc private func changeBaseline(){
        guard report.inputs.indices.contains(baseline.indexOfSelectedItem) else{return}
        let id=report.inputs[baseline.indexOfSelectedItem].id
        guard report.baseline != id else{return}
        if selected==id {selected=report.baseline}
        report.baseline=id;readingsChanged()
    }
    var chooseDestination:(NSWindow,String,UTType,@escaping(URL?)->Void)->Void={window,name,type,reply in
        let panel=NSSavePanel();panel.allowedContentTypes=[type];panel.nameFieldStringValue=name
        if type == .commaSeparatedText {
            panel.message="Export the comparison results as a CSV file."
            panel.prompt="Export"
        }else{panel.message="Save the comparison so you can reopen it in Lightpress."}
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
    private func reveal(_ input:ComparisonInput,replacement:URL?=nil) {
        guard let original=input.url else{return}
        let url=replacement ?? original,token=discovery
        withFileOperation(in:window,title:"Checking the original readings…",work:{
            try input.sourceMatches(url)
        }){[weak self] result in
            guard let self,discovery==token,
                  let index=report.inputs.firstIndex(where:{$0.id==input.id && $0.url==original && $0.digest==input.digest && $0.members==input.members}) else{return}
            if case .failure(is FileOperationCancelled)=result {return}
            if (try? result.get())==true {
                if url != original {
                    report.inputs[index].url=url
                    discovery=UUID();lookingForSources=false;dirty=true
                    notice="Reconnected “"+input.name+"”.";refresh()
                }
                NSWorkspace.shared.activateFileViewerSelecting([url]);return
            }
            let alert=NSAlert()
            alert.messageText="Couldn’t verify “"+url.lastPathComponent+"”"
            alert.informativeText="The file is missing, unreadable or different from the saved readings. Locate the original to reconnect it. The comparison hasn’t changed."
            alert.addButton(withTitle:"Locate Original…");alert.addButton(withTitle:"Cancel")
            alert.beginSheetModal(for:window){[weak self] answer in
                guard let self,answer == .alertFirstButtonReturn,discovery==token else{return}
                let panel=NSOpenPanel();panel.prompt="Locate";panel.message="Locate the original “"+original.lastPathComponent+"”"
                panel.beginSheetModal(for:window){[weak self] response in
                    guard let self,response == .OK,let chosen=panel.url,discovery==token else{return}
                    reveal(input,replacement:chosen)
                }
            }
        }
    }
    private func refresh(){
        let prior=resultsGrid,origin=prior?.contentView.bounds.origin
        let focused=prior.map{window.firstResponder === $0.table} ?? false
        let previous=prior?.table.selectedRow ?? 0,candidate=selected
        let names=report.displayNames
        window.isDocumentEdited=dirty;window.representedURL=savedURL
        content.arrangedSubviews.forEach{$0.removeFromSuperview()};baseline.removeAllItems()
        footer.arrangedSubviews.forEach{$0.removeFromSuperview()}
        for item in report.inputs {
            let name=names[item.id] ?? item.name
            let entry=NSMenuItem(title:name,action:nil,keyEquivalent:"")
            entry.setAccessibilityLabel(name);entry.toolTip=name;baseline.menu?.addItem(entry)
        }
        if let i=report.inputs.firstIndex(where:{$0.id==report.baseline}){baseline.selectItem(at:i)}
        let library=WorkButton("Add from Projects…"){[weak self] in self?.chooseSources()};library.isEnabled = projectSources != nil && report.baseline != nil && !lookingForSources
        let files=WorkButton("Add Files…"){[weak self] in self?.addFiles()};files.isEnabled = !lookingForSources
        let results=report.results(),base=report.inputs.first{$0.id==report.baseline},spot=base?.lab != nil
        window.title=spot ? "Compare Samples":"Compare Readings"
        let reference=spot ? "Baseline sample":"Baseline"
        baseline.setAccessibilityLabel(reference)
        baseline.toolTip=baseline.titleOfSelectedItem;baseline.isEnabled=report.inputs.count>1
        baseline.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        func full(_ view:NSView) {
            content.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo:content.widthAnchor,constant:-36).isActive=true
        }
        let heading=label(reference,NSFont.preferredFont(forTextStyle:.title3).pointSize,.semibold)
        heading.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
        let header=workStack([heading,baseline])
        if base != nil {full(header)}
        func f(_ value:Double?)->String {value.map{String(format:"%.2f",$0)} ?? "—"}
        if let base,base.url != nil {
            let reveal=WorkButton("Show Baseline in Finder"){[weak self] in self?.reveal(base)}
            reveal.setAccessibilityLabel(reveal.title);reveal.toolTip=reveal.title
            reveal.image=NSImage(systemSymbolName:"magnifyingglass",accessibilityDescription:reveal.title)
            reveal.isBordered=false;reveal.imagePosition = .imageOnly
            header.addArrangedSubview(reveal)
        }
        let gap=NSView();gap.setContentHuggingPriority(.init(1),for:.horizontal)
        header.addArrangedSubview(gap);header.addArrangedSubview(library)
        if base != nil {header.addArrangedSubview(files)}
        var guidance=[String]()
        if let base,report.inputs.contains(where:{$0.id != base.id && $0.differsInMethod(from:base)}) {
            guidance.append("Different or unconfirmed measurement conditions can affect ΔE00.")
        }
        if !spot,results.contains(where:{!$0.pairs.isEmpty && $0.pairs.count<RefineEvidence.percentileFloor}) {
            guidance.append("The 95th percentile needs at least \(RefineEvidence.percentileFloor) matched patches. For smaller sets, check the maximum.")
        }
        if !guidance.isEmpty {
            let note=NSTextField(wrappingLabelWithString:guidance.joined(separator:" "))
            note.font = .preferredFont(forTextStyle:.callout);note.textColor = .secondaryLabelColor;full(note)
        }
        let columns=spot ? ["Comparison","Conditions","ΔL*","Δa*","Δb*","ΔE00 vs. baseline"]:["Comparison","Conditions","Matched","Median ΔE00 vs. baseline","95th percentile","Maximum","Worst patch"]
        let rows=results.map{row->[String] in
            var cells=[names[row.candidate] ?? "",row.condition]
            if spot {cells += (0..<3).map{i in f(row.components.flatMap{$0.indices.contains(i) ? $0[i]:nil})}+[f(row.median)]}
            else{cells += [String(row.pairs.count),f(row.median),f(row.displayedP95),f(row.pairs.first?.difference),row.pairs.first?.name ?? "—"]}
            return cells
        }
        let grid=WorkGrid(columns,rows,title:"Readings against baseline",measureAll:true,numericColumns:[2,3,4,5])
        resultsGrid=grid
        if let prior {grid.table.sortDescriptors=prior.table.sortDescriptors}
        let detail=NSTextField(wrappingLabelWithString:"")
        let patches=WorkButton("Show Matched Patches…"){[weak self] in
            guard let self,let base,let row=results.first(where:{$0.candidate==self.selected}),!row.pairs.isEmpty else{return}
            let view=WorkGrid(["Patch","Baseline Lab","Comparison Lab","ΔE00 vs. baseline"],row.pairs.map{[$0.name,$0.earlier.label,$0.now.label,f($0.difference)]},title:"Matched patches, largest differences first",measureAll:true,numericColumns:[1,2,3])
            let alert=NSAlert();alert.messageText="Matched patches"
            alert.informativeText="Baseline · "+(names[base.id] ?? base.name)+"\nCompared · "+(names[row.candidate] ?? "Unavailable")
            alert.addButton(withTitle:"Done");alert.fitAccessory(view,relativeTo:window,preferredWidth:610)
            // Automatic initial focus scrolls the largest differences above the table header.
            view.table.refusesFirstResponder=true
            alert.beginSheetModal(for:window)
            view.table.refusesFirstResponder=false
        }
        let actions=NSPopUpButton(frame:.zero,pullsDown:true)
        actions.setAccessibilityLabel("Row actions")
        grid.table.actionsForRow={[weak self,weak grid] displayed in
            guard let self,let grid else{return []}
            let index=grid.table.sourceRow(displayed)
            guard results.indices.contains(index),let input=report.inputs.first(where:{$0.id==results[index].candidate}) else{return []}
            var items:[NSMenuItem]=[RowCommand("Use as Baseline"){[weak self] in guard let self,let row=report.inputs.firstIndex(where:{$0.id==input.id}) else{return};baseline.selectItem(at:row);changeBaseline()}]
            if input.url != nil {items.append(RowCommand("Show in Finder"){[weak self] in self?.reveal(input)})}
            items.append(.separator())
            items.append(RowCommand("Remove from Comparison"){[weak self,weak grid] in
                guard let self,let grid,resultsGrid===grid,report.baseline != input.id else{return}
                grid.table.selectSourceRow(index)
                report.inputs.removeAll{$0.id==input.id};readingsChanged()
            })
            return items
        }
        grid.selectionChanged={[weak self,weak grid] in guard let self,let grid else{return};let i=grid.table.selectedSourceRow
            selected=results.indices.contains(i) ? results[i].candidate:nil;patches.isEnabled=results.indices.contains(i) && !results[i].pairs.isEmpty
            actions.isEnabled=selected != nil
            actions.removeAllItems();actions.addItem(withTitle:"Row Actions")
            for item in grid.table.actionsForRow?(grid.table.selectedRow) ?? [] {actions.menu?.addItem(item)}
            detail.stringValue=""
            if results.indices.contains(i){let row=results[i];let item=report.inputs.first{$0.id==row.candidate}
                actions.setAccessibilityLabel("Actions for "+(names[row.candidate] ?? "selected reading"))
                let matches=row.pairs.reduce(0){$0+$1.nowMembers.count},total=item?.observationCount ?? 1
                let excluded=max(0,total-matches)
                detail.stringValue=row.method+" · "+String(excluded)+(excluded==1 ? " reading excluded":" readings excluded")
                if row.method=="Incompatible measurement bases"{detail.stringValue+="\nBaseline · "+(base?.measurementBasis ?? "Unknown")+"\nComparison · "+(item?.measurementBasis ?? "Unknown")}
            }
        }
        if base != nil {
            full(grid);grid.heightAnchor.constraint(greaterThanOrEqualToConstant:110).isActive=true
        }
        grid.setContentHuggingPriority(.init(1),for:.vertical)
        grid.selectionChanged?()
        if !rows.isEmpty {
            let index=results.firstIndex{$0.candidate==candidate} ?? grid.table.sourceRow(min(rows.count-1,max(0,previous)))
            grid.table.selectSourceRow(index)
        }
        else if spot {detail.stringValue="Add another sample to compare the two. To check a chart estimate, choose the chart under “Compare with” in Spot Read."}
        else if base != nil {detail.stringValue="Add readings to compare with the baseline."}
        if base != nil {
            detail.font = .preferredFont(forTextStyle:.callout);detail.textColor = .secondaryLabelColor
            full(detail)
            if !rows.isEmpty {content.addArrangedSubview(workStack(spot ? [actions]:[patches,actions]))}
        }
        let save=WorkButton("Save Comparison…"){[weak self] in self?.save(false)},export=WorkButton("Export CSV…"){[weak self] in self?.save(true)}
        let open=WorkButton("Open…"){[weak self] in
            guard let self else{return}
            let p=NSOpenPanel();p.allowedContentTypes=[UTType(filenameExtension:"lightpresscomparison")!]
            p.message="Open a saved readings comparison."
            p.beginSheetModal(for:window){r in if r == .OK,let url=p.url{self.open(url,in:self.window)}}
        }
        save.isEnabled=report.baseline != nil;save.bezelColor = .controlAccentColor;export.isEnabled = !results.isEmpty
        footer.isHidden=base==nil
        if base==nil {
            let title=label("Choose readings to compare",NSFont.preferredFont(forTextStyle:.title2).pointSize,.semibold)
            title.setAccessibilityRole(NSAccessibility.Role(rawValue:"AXHeading"))
            let note=NSTextField(wrappingLabelWithString:"Add two or more readings with Lab values, or open a saved comparison.")
            note.textColor = .secondaryLabelColor;note.alignment = .center
            files.bezelColor = .controlAccentColor
            let options=workStack([files,open])
            let top=NSView(),bottom=NSView(),empty=workStack([title,note,options],vertical:true)
            empty.alignment = .centerX;empty.setCustomSpacing(14,after:note)
            content.addArrangedSubview(top);full(empty);content.addArrangedSubview(bottom)
            top.heightAnchor.constraint(equalTo:bottom.heightAnchor).isActive=true
        }else{footer.addArrangedSubview(open)}
        for view in [NSView(),export,save] {footer.addArrangedSubview(view)}
        if lookingForSources {content.addArrangedSubview(workActivity(notice))}
        else if let split=notice.firstIndex(of:"\n") {
            let details=String(notice[notice.index(after:split)...])
            let more=WorkButton("Details…"){[weak self] in
                guard let self else{return}
                let failure=NSAlert()
                failure.messageText="Some readings couldn’t be opened"
                failure.showLocations([],relativeTo:self.window,detail:details)
                failure.beginSheetModal(for:self.window)
            }
            content.addArrangedSubview(workStack([label(String(notice[..<split])),more]))
        }else if !notice.isEmpty {full(NSTextField(wrappingLabelWithString:notice))}
        var locations=[NSButton]()
        if let url=savedURL {locations.append(finderButton(url,title:"Show Comparison in Finder"))}
        if let url=exportURL {locations.append(finderButton(url,title:"Show CSV in Finder"))}
        if !locations.isEmpty {content.addArrangedSubview(workStack(locations))}
        window.layoutIfNeeded()
        if let origin {
            let clip=grid.contentView
            let bounds=clip.constrainBoundsRect(NSRect(origin:origin,size:clip.bounds.size))
            clip.scroll(to:bounds.origin);grid.reflectScrolledClipView(clip)
        }
        if grid.table.selectedRow>=0 {grid.table.scrollRowToVisible(grid.table.selectedRow)}
        // Restoring a clip view programmatically leaves the separate header at its old offset.
        grid.table.headerView?.scroll(NSPoint(x:grid.contentView.bounds.minX,y:0))
        if focused {window.makeFirstResponder(grid.table)}
    }
}
