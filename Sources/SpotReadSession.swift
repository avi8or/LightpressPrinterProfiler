import Foundation
import Darwin
import CryptoKit

struct SpotReference {
    struct Patch:Hashable,Codable {
        let id:String,location:String?,rgb:[Double],lab:Lab
        var wanted=false
        /// Measurement condition or artist’s declaration for a wanted color
        var condition:String?
        /// Printed location for a wanted color whose name remains its identifier
        var place:String?
        var printedID:String?,suppliedByArtist:Bool?
        var sourceRow:Int?
        var estimate:Bool?
        var absoluteD50ProfileSHA256:String?
        var readOnlyComparison:Bool {estimate==true || absoluteD50ProfileSHA256 != nil}
        var label:String {absoluteD50ProfileSHA256 != nil ? "ICC prediction":estimate==true ? "Estimate":wanted ? "Wanted":"Baseline"}
        var description:String {absoluteD50ProfileSHA256 != nil ? "ICC prediction":estimate==true ? "Chart estimate":wanted ? "Wanted color":"Baseline reading"}
        mutating func recoverSource(key:String?,digest:String?) {
            if let digest,key?.hasSuffix("/absolute-D50/"+digest)==true {absoluteD50ProfileSHA256=digest}
            else if key?.hasSuffix("/estimate")==true {estimate=true}
        }
        var name:String {
            let label=location ?? id
            return sourceRow.map{"Row \($0) · "+label} ?? label
        }
    }
    let name:String,patches:[Patch]
    /// Reference grouping key paired with the digest to distinguish reused names
    let key:String
    /// SHA-256 of the reference file, which can be a chart, readings or a prediction profile
    let digest:String?
    let project:UUID?
    private(set) var occurrence:UUID?,purposeSHA256:String?,destination:String?
    let condition:String?
    fileprivate(set) var fileURL:URL?
    private(set) var printedLayout:PrintedPatchLayout?
    /// Mean ΔE00 to the group mean for patches with repeated device values
    let repeatSpread:Double?
    /// Simulated baselines permit review but cannot supply a project check
    private(set) var simulated=false
    init(patch:Patch,name:String,digest:String?,project:UUID?,key:String) {
        var patch=patch
        patch.recoverSource(key:key,digest:digest)
        patches=[patch];self.name=name;self.digest=digest;self.project=project;self.key=key
        condition=patch.condition;repeatSpread=nil
    }

    init(estimates table:WorkTable,url:URL,file:WorkFile?=nil,project:UUID?=nil)throws {
        guard table.kind=="CTI2",!table.rows.isEmpty,let id=table.fields.firstIndex(of:"SAMPLE_ID"),
              let rgb=table.indices(rgbFields),let hash=table.sourceDigest else{
            throw WorkError("Choose the RGB chart (.ti2) you printed. For a previous scan (.ti3), choose “Other Readings…” instead.")
        }
        guard file?.digest==nil || hash==file?.digest else{throw WorkError("The chart changed. Reopen the original TI2 for this print.")}
        guard let color=PatchColorColumns(table) else{
            throw WorkError("“"+url.lastPathComponent+"” has no Lab or XYZ estimates. To predict a patch from printer RGB, open the chart, Control-click the patch and choose “Spot read this patch…”, then choose the printer profile.")
        }
        let location=table.fields.firstIndex(of:"SAMPLE_LOC")
        var values=try table.rows.enumerated().map{index,row -> Patch in
            guard !row[id].isEmpty,let recipe=table.values(row,rgb),let triple=table.values(row,color.indices) else{
                throw WorkError("Row \(index+1) in “\(url.lastPathComponent)” needs a patch ID, printer RGB and a valid \(color.name) estimate. Check the original TI2.")
            }
            let place=location.map{row[$0]}.flatMap{$0.isEmpty ? nil:$0}
            return Patch(id:row[id],location:place,rgb:recipe.map{$0/100},lab:color.comparisonLab(triple),estimate:true)
        }
        if Set(values.map(\.name)).count != values.count {
            for i in values.indices {values[i].sourceRow=i+1}
        }
        patches=values;name="Chart estimate · "+(file?.name ?? url.lastPathComponent)
        digest=hash;self.project=project;occurrence=file?.id;fileURL=url
        let source=file.map{$0.id.uuidString+"/"+hash} ?? url.path
        key=(project.map{$0.uuidString+"/"} ?? "")+source+"/estimate"
        printedLayout=PrintedPatchLayout(table)
        condition=nil;repeatSpread=nil
    }

    init(name:String,table:WorkTable,condition:String?,project:UUID?=nil,key:String?=nil,fileURL:URL?=nil,occurrence:UUID?=nil)throws {
        self.fileURL=fileURL;self.occurrence=occurrence
        guard table.metadata["DEVICE_CLASS"]=="OUTPUT",let map=ColumnMap.standard(table) else{throw WorkError("Choose a printer chart TI3 file with device values and measured Lab or XYZ values.")}
        try table.require(.standard)
        let samples=try map.samples(table),id=table.fields.firstIndex(of:"SAMPLE_ID"),location=table.fields.firstIndex(of:"SAMPLE_LOC")
        guard !samples.isEmpty else{throw WorkError("This file has no patch readings.")}
        self.name=name;self.key=key ?? name;digest=table.sourceDigest;self.project=project;simulated=table.simulated
        self.condition=try WorkRecord.checkedMode(of:nil,table:table,among:[],recorded:condition)
        printedLayout=PrintedPatchLayout(table)
        var imported=samples.enumerated().map{index,sample in
            let sampleID=id.map{table.rows[index][$0]}.flatMap{$0.isEmpty ? nil:$0} ?? String(index+1)
            let place=location.map{table.rows[index][$0]}.flatMap{$0.isEmpty ? nil:$0}
            return Patch(id:sampleID,location:place,rgb:sample.rgb,lab:sample.lab)
        }
        if Set(imported.map(\.name)).count != imported.count {
            // Duplicate labels need source rows for hit testing and repeat grouping
            for i in imported.indices {imported[i].sourceRow=i+1}
        }
        patches=imported
        let repeats=Dictionary(grouping:patches,by:\.rgb).values.filter{$0.count>1}
        let distances=repeats.flatMap{group->[Double] in
            let mean=Lab(l:group.map(\.lab.l).reduce(0,+)/Double(group.count),a:group.map(\.lab.a).reduce(0,+)/Double(group.count),b:group.map(\.lab.b).reduce(0,+)/Double(group.count))
            return group.map{workDE00(mean,$0.lab)}
        }
        repeatSpread=distances.isEmpty ? nil:distances.reduce(0,+)/Double(distances.count)
    }
    static let wantedName="Wanted Colors"
    // Saved sessions use this spelling as the list key
    static let wantedKey="Wanted Colours"
    init(wanted colors:[WantedColor]) {
        name=Self.wantedName;key=Self.wantedKey;digest=nil;project=nil;condition=nil;repeatSpread=nil
        patches=colors.map{Patch(id:$0.name,location:nil,rgb:[],lab:$0.lab,wanted:true,condition:$0.condition,suppliedByArtist:$0.suppliedByArtist)}
    }
    /// The same RGB chart can carry different wanted Lab values or belong to several projects
    init(wantedChart folder:URL,owner:SpotChartOwner?=nil)throws {
        let manifest=folder.appendingPathComponent("target-purpose.json")
        guard ProjectFolderExport.regularMember(manifest,in:folder) else{
            throw WorkError("The chart needs its original target-purpose.json file. Choose the complete wanted colors chart folder.")
        }
        let data=try Data(contentsOf:manifest),plan:SupplementalTarget
        do {plan=try JSONDecoder().decode(SupplementalTarget.self,from:data)}
        catch {throw WorkError(failureDetail(error,at:manifest))}
        let purpose=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
        let sums=folder.appendingPathComponent("SHA256SUMS")
        var hashes:[String:String]?
        if FileManager.default.fileExists(atPath:sums.path) {
            guard ProjectFolderExport.regularMember(sums,in:folder) else{throw WorkError("Restore the original SHA256SUMS file inside the chart folder.")}
            let recorded=try ChartAssets.manifestHashes(sums)
            guard recorded[manifest.lastPathComponent]==purpose else{throw WorkError("The wanted colors in target-purpose.json don’t match SHA256SUMS. Restore the original chart folder.")}
            hashes=recorded
        }
        let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter{
            $0.pathExtension.lowercased()=="ti2" && ProjectFolderExport.regularMember($0,in:folder) && (hashes==nil || hashes?[$0.lastPathComponent] != nil)
        }
        guard files.count<=1 else{throw WorkError("Several TI2 files could be this wanted colors chart. Open the folder containing the original chart and its file list.")}
        guard let file=files.first else{throw WorkError("No matching TI2 was found. Restore the original TI2 inside the wanted colors chart folder.")}
        guard let chart=try WorkTable.read(file,indexOnly:true).first,chart.kind=="CTI2",
              let id=chart.fields.firstIndex(of:"SAMPLE_ID"),let place=chart.fields.firstIndex(of:"SAMPLE_LOC") else{
            throw WorkError("“\(file.lastPathComponent)” needs a CTI2 table with SAMPLE_ID and SAMPLE_LOC. Restore the original chart file.")
        }
        if let hashes,hashes[file.lastPathComponent] != chart.sourceDigest {throw WorkError("“\(file.lastPathComponent)” doesn’t match SHA256SUMS. Restore the original chart folder.")}
        let rgb=chart.indices(rgbFields)
        fileURL=file
        patches=try chart.rows.compactMap{row in
            // SAMPLE_ID follows the one-based plan order even after layout
            guard let number=Int(row[id]),number>0,number<=plan.patches.count else{return nil}
            let index=number-1
            guard let name=plan.patches[index].name,let lab=plan.patches[index].wanted else{return nil}
            if let rgb {
                let recipe=plan.patches[index].rgb
                guard let actual=chart.values(row,rgb),recipe.count==actual.count,zip(actual,recipe).allSatisfy({abs($0-$1*100)<=0.00051}) else{
                    throw WorkError("The device RGB for "+name+" differs from the TI2 at "+row[place]+". Restore the TI2 and target-purpose.json from the same chart.")
                }
            }
            return Patch(id:name,location:nil,rgb:plan.patches[index].rgb,lab:lab,wanted:true,condition:plan.patches[index].condition,place:row[place],printedID:row[id],suppliedByArtist:plan.patches[index].suppliedByArtist)
        }
        guard !patches.isEmpty else{throw WorkError("No TI2 patches match named wanted colors in target-purpose.json. Choose a chart made from wanted colors.")}
        guard Set(patches.map(\.name)).count==patches.count,Set(patches.compactMap(\.place)).count==patches.count,
              !patches.contains(where:{$0.place?.isEmpty==true}) else{throw WorkError("Each wanted color needs a unique name and patch location. Restore the original chart folder.")}
        guard let hash=chart.sourceDigest else{throw WorkError("Couldn’t verify the TI2 file. Reopen the original chart folder.")}
        name=Self.wantedName+" · "+folder.lastPathComponent
        key=SpotChartOwner.key(file,digest:hash,purpose:purpose,owner:owner)
        digest=hash;purposeSHA256=purpose;project=owner?.project;occurrence=owner?.occurrence;destination=owner?.title
        condition=nil;repeatSpread=nil
    }
    var wanted:Bool {patches.first?.wanted==true}
    var estimated:Bool {patches.first?.estimate==true}
    var readOnlyComparison:Bool {patches.first?.readOnlyComparison==true}
    static func columnTitle(_ patches:[Patch])->String {
        guard let label=patches.first?.label else{return "Baseline"}
        return patches.allSatisfy{$0.label==label} ? label:"Against"
    }
    func contains(_ reading:SpotReading)->Bool {
        guard reading.reference==key,reading.referenceDigest==digest else{return false}
        return !wantedList || reading.patch.map(patches.contains)==true
    }
    var wantedList:Bool {key==Self.wantedKey}
    func closest(to lab:Lab)->Patch? {patches.min{workDE00($0.lab,lab)<workDE00($1.lab,lab)}}
}

struct SpotPhotometry:Codable,Equatable {
    let number:Int,y:Double,lightness:Double,condition:String,instrument:String,basis:String,simulated:Bool
    let corrections:String?,relativeWhite:[Double]?
}
struct SpotSpectrum:Codable,Equatable {
    let start:Double,end:Double,values:[Double]
    func bands(reading:Int)throws->[Int64:Double] {
        let invalid=WorkError("Reading #\(reading) has an invalid spectrum. Check its wavelength range and values before exporting.")
        let locale=Locale(identifier:"en_US_POSIX")
        guard start.isFinite,end.isFinite,end>=start,!values.isEmpty,values.allSatisfy(\.isFinite),
              let first=Decimal(string:String(start),locale:locale),let last=Decimal(string:String(end),locale:locale),
              first>=0,last<=Decimal(Int64.max)/1_000_000 else{throw invalid}
        var bands=[Int64:Double]()
        let denominator=Decimal(max(1,values.count-1))
        for (index,value) in values.enumerated() {
            var position=(first+(last-first)*Decimal(index)/denominator)*1_000_000,rounded=Decimal()
            NSDecimalRound(&rounded,&position,0,.plain)
            let key=NSDecimalNumber(decimal:rounded).int64Value
            guard bands.updateValue(value,forKey:key)==nil else{
                throw WorkError("Reading #\(reading) has two bands at \(Self.title(key)). Check its wavelength spacing before exporting.")
            }
        }
        return bands
    }
    static func title(_ key:Int64)->String {
        NSDecimalNumber(decimal:Decimal(key)/1_000_000).stringValue+" nm"
    }
}
struct SpotReading:Equatable,Codable {
    var id=UUID()
    let number:Int,xyz:[Double],lab:Lab,condition:String
    var spectrum:SpotSpectrum?
    var reportedSpace:String?,reportedCoordinates:[Double]?
    var sample:String
    /// Reference and capture context before device identity is added
    var group:String
    var reference:String?
    var patch:SpotReference.Patch?
    var referenceName:String?,referenceDigest:String?,referenceCondition:String?
    var basis=SpotOptions().basis,device="",paperWhite:String?,paperWhiteID:UUID?
    var unidentifiedConnection:UUID?
    var corrections:String?,fwaIlluminant:String?,relativeWhite:[Double]?,simulatedReference:Bool?
    var emissionFilterFailed:Bool?
    var labWhite:String {basis.components(separatedBy:" / ").last ?? ""}
    var whiteLabel:String {relativeWhite?.map{String($0)}.joined(separator:" ") ?? ""}
    static func paperLabel(_ name:String?,id:UUID?,illuminant:String?)->String? {
        guard let name else{return nil}
        let setup=id.map{" ["+String($0.uuidString.prefix(8))+"]"} ?? ""
        return name+setup+" · FWA "+(illuminant ?? "illuminant unknown")
    }
    var sampleGroup:String {
        let source=unidentifiedConnection?.uuidString ?? ""
        let context=[corrections ?? "",fwaIlluminant ?? "",whiteLabel,simulatedReference==true ? "simulated reference":""].joined(separator:"\u{1d}")
        return group+"\u{1d}"+String(device.utf8.count)+":"+device+source+"\u{1d}"+context
    }
    var used=true
    var simulated=false
}

struct SpotSample:Equatable {
    let group:String,name:String,patch:SpotReference.Patch?,readings:[SpotReading]
    var used:[SpotReading] {readings.filter(\.used)}
    /// A single reading keeps its reported Lab. Multiple readings are averaged in XYZ.
    var lab:Lab? {
        let used=used
        guard used.count != 1 else{return used[0].lab}
        guard !used.isEmpty else{return nil}
        if used[0].basis != SpotOptions().basis {
            // Invert Lab to average XYZ ratios relative to the same white without needing its absolute XYZ
            func inverse(_ f:Double)->Double {f>6.0/29 ? f*f*f:(116*f-16)*27/24389}
            var sum=SIMD3<Double>.zero
            for reading in used {
                let color=reading.lab,y=(color.l+16)/116
                sum += SIMD3(inverse(y+color.a/500),inverse(y),inverse(y-color.b/200))
            }
            let mean=sum/Double(used.count)
            return labFromRelativeXYZ(mean.x,mean.y,mean.z)
        }
        let mean=(0..<3).map{axis in used.map{$0.xyz[axis]}.reduce(0,+)/Double(used.count)}
        return labFromXYZ(mean[0]/100,mean[1]/100,mean[2]/100)
    }
    /// Mean and maximum ΔE00 from the sample mean
    var spread:(average:Double,most:Double)? {
        guard let lab,used.count>1 else{return nil}
        let distances=used.map{workDE00(lab,$0.lab)}
        return (distances.reduce(0,+)/Double(distances.count),distances.max()!)
    }
    var difference:Double? {
        guard let patch,let lab else{return nil}
        return workDE00(patch.lab,lab)
    }
}

struct SpotReadState {
    var basis=SpotOptions().basis,selectedPaper:String?,pendingPaper:(key:String,name:String)?,paperSlots=[String:String]()
    private(set) var corrections:String?,fwaIlluminant="D50",relativeWhite:[Double]?
    private(set) var emissionFilterFailed=false
    var includesSimulation:Bool {readings.contains{$0.simulated || $0.simulatedReference==true} || photometry.contains(where:\.simulated)}
    private var paperIDs=[String:UUID](),selectedPaperID:UUID?
    private var trigger:UInt8?,quitting=false,savingSpectrum=false,confirmed=false,requiresWhite=false
    private(set) var warning:SpotProblem?
    private mutating func clearTrigger() {
        trigger=nil;pendingPaper=nil;selectedPaper=nil;selectedPaperID=nil
        held=nil;aimed=nil;retrying=false
    }
    static let paperKeys="ABCDEGIJLMOPUVWXYZ".map(String.init)
    mutating func usePaperKey(_ key:String) {
        let slot=key.uppercased()
        guard Self.paperKeys.contains(slot) else{return}
        trigger=key.utf8.first;aimed=(target,reference);waiting = .working;warning=nil
        if key==slot {
            if pendingPaper?.key != slot {pendingPaper=(slot,paperSlots[slot] ?? "Paper "+slot)}
        }else{selectedPaper=paperSlots[slot];selectedPaperID=paperIDs[slot]}
    }
    var photometry=[SpotPhotometry]()
    struct Observations:Equatable {
        let readings:[SpotReading],photometry:[SpotPhotometry]
    }
    var observations:Observations {Observations(readings:readings,photometry:photometry)}
    var hasResults:Bool {!readings.isEmpty || !photometry.isEmpty}
    var observationCount:Int {readings.count+photometry.count}
    private var nextNumber:Int {max(readings.last?.number ?? 0,photometry.last?.number ?? 0)+1}
    mutating func restore(_ saved:[SpotReading],photometry:[SpotPhotometry]=[])throws{
        let numbers=saved.map(\.number)+photometry.map(\.number)
        var seen=Set<Int>(),ids=Set<UUID>()
        for number in numbers {
            guard number>0,number<Int.max-1 else{throw WorkError("Measurement number \(number) is out of range. Restore an intact Spot Read session.")}
            guard seen.insert(number).inserted else{throw WorkError("Measurement number \(number) occurs more than once. Restore an intact Spot Read session.")}
        }
        if let row=photometry.first(where:{!$0.y.isFinite || !$0.lightness.isFinite}) {
            throw WorkError("Measurement \(row.number) has invalid Y or L* values. Restore an intact Spot Read session.")
        }
        for row in saved {
            guard ids.insert(row.id).inserted else{throw WorkError("Measurement \(row.number) repeats an earlier reading’s ID. Restore an intact Spot Read session.")}
            guard row.xyz.count==3,row.xyz.allSatisfy(\.isFinite),[row.lab.l,row.lab.a,row.lab.b].allSatisfy(\.isFinite) else{
                throw WorkError("Measurement \(row.number) needs three finite XYZ and three finite Lab values. Restore an intact Spot Read session.")
            }
        }
        readings=saved.sorted{$0.number<$1.number};self.photometry=photometry.sorted{$0.number<$1.number};sampleNumber=(saved.map(\.number).max() ?? 0)+1
        for i in readings.indices {
            let row=readings[i]
            readings[i].patch?.recoverSource(key:row.reference,digest:row.referenceDigest)
        }
        reconcileArchivedPatches()
    }
    mutating func renameGroup(_ group:String,to name:String){for i in readings.indices where readings[i].sampleGroup==group {readings[i].sample=name}}

    enum Waiting:Equatable {
        case disconnected
        case working
        case calibrate(instruction:String),instrumentCalibration(String)
        case whiteReference
        case ready
        case problem(SpotProblem)
        case unknown(String)
        enum Response {case stored,key,file,none}
        var response:Response {
            guard case .unknown(let text)=self else{return .none}
            if text=="Use saved readings from the instrument?" {return .stored}
            return text.hasPrefix("Enter filename") ? .file:.key
        }
    }
    private(set) var waiting=Waiting.disconnected,calibrated=false
    var waitingForSpectrumFile:Bool {
        waiting.response == .file
    }
    /// Condition requested when starting spotread, retained after disconnect
    private(set) var condition="M0"
    private(set) var instrument=[(key:String,value:String)]()
    private(set) var readings=[SpotReading]()
    private var selectedReference:SpotReference?
    var reference:SpotReference? {
        get {selectedReference}
        set {selectedReference=newValue;target=nil;reconcileArchivedPatches()}
    }
    mutating func relocateReference(from old:URL,to folder:URL) {
        if let file=selectedReference?.fileURL {
            selectedReference?.fileURL=WorkspaceLocations.relocatedURL(file,from:old,to:folder)
        }
    }
    private mutating func reconcileArchivedPatches() {
        guard !readings.isEmpty,let reference else{return}
        if reference.simulated {
            for i in readings.indices where reference.contains(readings[i]) {readings[i].simulatedReference=true}
        }
        guard reference.patches.first?.sourceRow != nil else{return}
        // Older archives lack source rows, so accept only a unique full-patch match
        let candidates=Dictionary(grouping:reference.patches){patch in
            var original=patch;original.sourceRow=nil;return original
        }
        for i in readings.indices {
            let reading=readings[i]
            guard reference.contains(reading),let original=reading.patch,original.sourceRow==nil,
                  let matches=candidates[original],matches.count==1,let patch=matches.first else{continue}
            readings[i].patch=patch
            if reading.sample==original.name {readings[i].sample=patch.name}
            let base=Self.group(reading.reference,patch,reading.condition,digest:reading.referenceDigest,referenceCondition:reading.referenceCondition,simulated:reading.simulated)
            readings[i].group=Self.group(base,basis:reading.basis,paper:reading.paperWhite,paperID:reading.paperWhiteID)
        }
    }
    var target:SpotReference.Patch?
    /// A completed numbered sample stays closed when the repeat count increases
    var perSample=1 {didSet {if numberedReadings.count>=max(1,oldValue) {startNew=true}}}
    private(set) var simulated:String?
    private var connectionID:UUID?
    private var deviceLabel:String {[instrumentName ?? simulated,serial.map{"S/N "+$0}].compactMap{$0}.joined(separator:" · ")}
    private var unidentifiedConnection:UUID? {serial==nil ? connectionID:nil}
    // Some instruments reach the first prompt without printing a device banner
    private(set) var heard=false
    var commandFeedback:String?
    private(set) var highResolutionSupported:Bool?
    private var sampleNumber=1,retrying=false,startNew=false
    // The spectrum precedes its result line in spotread output
    private var held:(start:Double,end:Double,values:[Double])?
    // Keep the trigger-time selection for readings requested from this page
    private var aimed:(patch:SpotReference.Patch?,source:SpotReference?)?
    private static func numbered(_ number:Int)->String {"Sample \(number)"}
    private static func group(_ base:String,basis:String,paper:String?,paperID:UUID?)->String {
        guard basis != SpotOptions().basis || paper != nil else{return base}
        return base+"\u{1e}"+String(basis.utf8.count)+":"+basis+(paperID?.uuidString ?? paper ?? "")
    }
    private var numberedReadings:[SpotReading] {
        let base=Self.numbered(sampleNumber)
        return readings.filter{$0.patch==nil && ($0.group==base || $0.group.hasPrefix(base+"\u{1e}"))}
    }

    func outputCondition(spectrum:Bool)->String? {
        if spectrum {return readings.last(where:{$0.spectrum != nil})?.condition}
        let values=Set(readings.map(\.condition)+photometry.map(\.condition))
        return values.isEmpty ? nil:values.sorted().joined(separator:" + ")
    }
    var connected:Bool {waiting != .disconnected}
    var instrumentName:String? {instrument.first{["Instrument Type","Product Name","Device"].contains($0.key)}?.value}
    var serial:String? {instrument.first{["Serial Number","Serial No"].contains($0.key)}?.value}
    /// Nil means no recognized polarization field was parsed
    var polarised:Bool? {
        switch instrument.first(where:{$0.key.lowercased().hasPrefix("polarized")})?.value.lowercased() {
        case "yes":return true
        case "no":return false
        default:return nil
        }
    }
    var last:SpotReading? {readings.last.flatMap{$0.number > (photometry.last?.number ?? 0) ? $0:nil}}
    var luminanceNotice:String? {
        guard last==nil,let reading=photometry.last else{return nil}
        return "Reading #\(reading.number) has luminance only. Select a color reading to compare."
    }

    /// Groups appear in reverse order of their first reading
    var samples:[SpotSample] {
        var order=[String](),groups=[String:[SpotReading]]()
        for reading in readings {
            let key=reading.sampleGroup
            if groups[key]==nil {order.append(key)}
            groups[key,default:[]].append(reading)
        }
        return order.reversed().map{SpotSample(group:$0,name:groups[$0]![0].sample,patch:groups[$0]!.last!.patch,readings:groups[$0]!)}
    }
    var current:SpotSample? {last.flatMap{reading in samples.first{$0.group==reading.sampleGroup}}}
    /// Counts distinct targets but averages sample differences across all references
    var comparison:(count:Int,mean:Double,largest:(name:String,value:Double))? {tally(samples)}
    /// Excludes simulated observations and checks the digest for the active reference
    func comparison(reference key:String)->(count:Int,mean:Double,largest:(name:String,value:Double))? {
        tally(samples.filter{$0.readings.first.map{matches($0,key)}==true})
    }
    var referenceSummary:String? {
        guard let reference else{return nil}
        let outside=reference.project != nil ? "":reference.wantedList ? " · Wanted Colors is outside a project.":" · Outside a project."
        guard let found=comparison(reference:reference.key) else{return "No eligible readings for this reference."+outside}
        let unit=reference.wanted ? (found.count==1 ? "color":"colors"):patchLabel(found.count)
        return "This reference · \(found.count.formatted()) \(unit)"+String(format:" · mean %.1f ΔE00",found.mean)+outside
    }
    func checkBreakdown(reference key:String)->SpotCheck.Breakdown? {
        let included=samples.filter{$0.patch != nil && $0.used.first.map{matches($0,key)}==true}
        guard let worst=included.max(by:{($0.difference ?? 0)<($1.difference ?? 0)}),let reading=worst.used.first else{return nil}
        let conditions=Set(included.compactMap{$0.used.first?.condition}).sorted().joined(separator:", ")
        let groups=Dictionary(grouping:included){sample in
            let first=sample.used[0]
            let source=first.patch?.absoluteD50ProfileSHA256 != nil ? "ICC prediction · Absolute D50":
                first.patch?.estimate==true ? "Chart estimate":"Reference "+(first.referenceCondition ?? "condition unknown")
            let paper=SpotReading.paperLabel(first.paperWhite,id:first.paperWhiteID,illuminant:first.fwaIlluminant)
            let method=[first.condition,first.basis,first.device,first.corrections,paper,source]
            return method.compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ")
        }
        let detail=groups.compactMap{label,samples -> String? in
            guard let summary=tally(samples) else{return nil}
            let patches=summary.count==1 ? "1 patch":"\(summary.count) patches"
            let count=samples.count==1 ? "1 sample":"\(samples.count) samples"
            return label+" · "+patches+" · "+count+String(format:" · mean %.2f ΔE00 · largest %.2f (%@)",summary.mean,summary.largest.value,summary.largest.name)
        }.sorted().joined(separator:"\n")
        return SpotCheck.Breakdown(conditions:conditions,samples:included.count,largestCondition:reading.condition,detail:detail)
    }
    struct CheckedPatch:Hashable {
        let reference:String?,digest:String?,patch:SpotReference.Patch
    }
    func checkedPatches(in samples:[SpotSample])->Set<CheckedPatch> {
        Set(samples.compactMap{sample in
            guard let patch=sample.patch,let first=sample.readings.first(where:\.used) else{return nil}
            return CheckedPatch(reference:first.reference,digest:first.referenceDigest,patch:patch)
        })
    }
    private func tally(_ samples:[SpotSample])->(count:Int,mean:Double,largest:(name:String,value:Double))? {
        let found=samples.compactMap{sample in sample.difference.map{(sample.name,$0)}}
        guard let largest=found.max(by:{$0.1<$1.1}) else{return nil}
        return (checkedPatches(in:samples).count,found.map(\.1).reduce(0,+)/Double(found.count),largest)
    }

    mutating func started(condition:String,simulated:String?=nil,options:SpotOptions?=nil) {
        if let options {basis=options.basis}
        corrections=options?.corrections;fwaIlluminant=options?.fwaIlluminant ?? "D50";relativeWhite=nil
        emissionFilterFailed=false
        connectionID=UUID();requiresWhite=options?.relative==true
        clearTrigger();warning=nil;quitting=false;savingSpectrum=false;confirmed=false
        if let last=readings.last,!numberedReadings.isEmpty,
           last.condition != condition || last.simulated != (simulated != nil) || last.basis != basis {startNew=true}
        self.simulated=simulated;heard=false;calibrated=false;commandFeedback=nil;highResolutionSupported=nil;paperSlots=[:];pendingPaper=nil;selectedPaper=nil
        paperIDs=[:];selectedPaperID=nil
        self.condition=condition;waiting = .working;instrument=[];retrying=false;held=nil;aimed=nil
    }
    mutating func ended() {waiting = .disconnected;clearTrigger();simulated=nil;warning=nil}

    mutating func apply(_ event:SpotEvent)->[UInt8] {
        if case .instrument=event {} else {heard=true}
        switch event {
        case .instrument(let key,let value):
            if !instrument.contains(where:{$0.key==key}) {instrument.append((key,value))}
            if key.localizedCaseInsensitiveContains("high resolution") || key.localizedCaseInsensitiveContains("high spectral resolution") {
                switch value.lowercased(){case "yes","supported":highResolutionSupported=true;case "no","unsupported":highResolutionSupported=false;default:break}
            }
        case .calibrate(let instruction):
            // Calibration can leave the instrument on its tile, so cancel automatic retry
            clearTrigger();warning=nil;waiting = .calibrate(instruction:instruction)
        case .instrumentCalibration(let instruction):
            clearTrigger();warning=nil;waiting = .instrumentCalibration(instruction)
        case .ready,.whitePrompt:
            held=nil
            if savingSpectrum {
                savingSpectrum=false
                if quitting {waiting = .working;return [113]}
            }
            if retrying {retrying=false;waiting = .working;return [trigger ?? 32]}
            clearTrigger()
            if event == .whitePrompt {requiresWhite=true}
            waiting = requiresWhite && relativeWhite==nil ? .whiteReference:.ready
        case .whiteReference(let xyz):
            relativeWhite=xyz;clearTrigger();waiting = .working
            commandFeedback="White reference recorded. Place the instrument on the sample."
        case .warning(let issue):
            clearTrigger();warning=issue;commandFeedback=issue.guidance.advice;waiting = .working
        case .reading(let xyz,let lab):
            retrying=false;waiting = .working;commandFeedback=nil;warning=nil
            // An instrument switch can trigger a reading without a target captured by the page
            let aim:(patch:SpotReference.Patch?,source:SpotReference?)=basis==SpotOptions().basis ? (aimed ?? (target,reference)):(nil,nil)
            let place=nextSample(aim.patch,aim.source)
            readings.append(SpotReading(number:nextNumber,xyz:xyz,lab:lab,condition:condition,spectrum:held.map{SpotSpectrum(start:$0.start,end:$0.end,values:$0.values)},sample:place.name,group:place.group,
                                        reference:aim.patch==nil ? nil:aim.source?.key,patch:aim.patch,referenceName:aim.patch==nil ? nil:aim.source?.name,referenceDigest:aim.patch==nil ? nil:aim.source?.digest,referenceCondition:aim.patch==nil ? nil:(aim.patch?.condition ?? aim.source?.condition)))
            let index=readings.count-1
            readings[index].simulated=simulated != nil;readings[index].basis=basis;readings[index].device=deviceLabel;readings[index].paperWhite=selectedPaper
            readings[index].unidentifiedConnection=unidentifiedConnection
            readings[index].paperWhiteID=selectedPaperID
            readings[index].simulatedReference=aim.patch==nil ? nil:aim.source?.simulated
            readings[index].corrections=corrections;readings[index].relativeWhite=relativeWhite
            if emissionFilterFailed {readings[index].emissionFilterFailed=true}
            readings[index].fwaIlluminant=selectedPaper==nil ? nil:fwaIlluminant
            if aim.patch != nil {keepSampleName(at:index)}
            clearTrigger()
        case .coordinates(let xyz,let space,let values):
            let converted:Lab
            let originalBasis=basis
            if space=="LCh" {
                let angle=values[2]*Double.pi/180
                converted=Lab(l:values[0],a:values[1]*cos(angle),b:values[1]*sin(angle))
            }else{
                converted=labFromXYZ(xyz[0]/100,xyz[1]/100,xyz[2]/100)
                var parts=basis.components(separatedBy:" / ")
                if parts.count==4 {parts[3]="D50";basis=parts.joined(separator:" / ")}
            }
            _=apply(.reading(xyz:xyz,lab:converted));basis=originalBasis
            readings[readings.count-1].reportedSpace=space;readings[readings.count-1].reportedCoordinates=values
        case .luminance(let y,let lightness):
            let number=nextNumber
            photometry.append(SpotPhotometry(number:number,y:y,lightness:lightness,condition:condition,instrument:deviceLabel,basis:basis,
                                             simulated:simulated != nil,corrections:corrections,relativeWhite:relativeWhite))
            commandFeedback=String(format:"Reading %d · Y %.4f · L* %.2f",number,y,lightness)
            clearTrigger();waiting = .working
        case .spectrum(let start,let end,let values):
            held=(start,end,values)
        case .problem(let problem):
            retrying=false;held=nil;warning=nil;waiting = .problem(problem)
            // spotread flushes its input before this prompt, so the first q is lost
            if quitting {waiting = .working;return [113]}
        case .calibrationComplete:
            // A retried calibration leaves the instrument on its tile, so its key must not also trigger a reading
            clearTrigger();calibrated=true;waiting = .working
        case .emissionFilterFailure:
            // spotread continues after a rejected -E and can still produce an uncorrected result
            if !emissionFilterFailed {
                emissionFilterFailed=true
                corrections=["Emission filter failed",corrections].compactMap{$0}.joined(separator:" · ")
            }
            commandFeedback="The instrument rejected the emission filter."
        case .feedback(let message):
            commandFeedback=message
            if message.hasPrefix("'H' Command ignored"){highResolutionSupported=false}
            if message.hasPrefix("Instrument set to "),message.localizedCaseInsensitiveContains("resolution"){highResolutionSupported=true}
            if message.hasPrefix("FWA content"),let pending=pendingPaper {paperSlots[pending.key]=pending.name;paperIDs[pending.key]=UUID();clearTrigger()}
            if message.hasPrefix("Unable to apply"){pendingPaper=nil;selectedPaper=nil;selectedPaperID=nil}
        case .stopped:
            waiting = .working
        case .confirmAbort:
            if quitting,!confirmed {confirmed=true;return [113]}
            if !quitting {waiting = .problem(.other("Reading stopped. Continue or disconnect."))}
        case .unknownPrompt(let words):
            if savingSpectrum,quitting,words.hasPrefix("Enter filename") {return [13]}
            waiting = .unknown(words)
        }
        return []
    }
    // Reusing a wanted color’s name with different Lab values must start a new sample
    private static func group(_ key:String?,_ patch:SpotReference.Patch,_ condition:String,digest:String?,referenceCondition:String?,simulated:Bool)->String {
        ([key ?? "",digest ?? "",patch.printedID ?? patch.id,patch.name,patch.suppliedByArtist==true ? "artist":"", "\(patch.lab)",condition,referenceCondition ?? ""]+(simulated ? ["simulated"]:[])).joined(separator:"\u{1f}")
    }
    private mutating func nextSample(_ patch:SpotReference.Patch?,_ source:SpotReference?)->(name:String,group:String) {
        func contextual(_ base:String)->String {Self.group(base,basis:basis,paper:selectedPaper,paperID:selectedPaperID)}
        if let patch {
            let key=Self.group(source?.key,patch,condition,digest:source?.digest,referenceCondition:patch.condition ?? source?.condition,simulated:simulated != nil)
            return (patch.name,contextual(key))
        }
        // Excluding a reading does not reopen a completed sample
        let members=numberedReadings
        let changed=members.last.map{$0.group != contextual(Self.numbered(sampleNumber)) || $0.condition != condition ||
            $0.simulated != (simulated != nil) || $0.device != deviceLabel || $0.unidentifiedConnection != unidentifiedConnection ||
            $0.corrections != corrections || $0.relativeWhite != relativeWhite || $0.fwaIlluminant != (selectedPaper==nil ? nil:fwaIlluminant)} ?? false
        if startNew || changed || members.count>=max(1,perSample) {sampleNumber+=1}
        startNew=false
        let key=contextual(Self.numbered(sampleNumber))
        return (members.first(where:{$0.group==key})?.sample ?? Self.numbered(sampleNumber),key)
    }

    // MARK: The person's commands
    mutating func read()->[UInt8] {
        switch waiting {
        case .ready,.whiteReference:
            clearTrigger();warning=nil;trigger=32;aimed=(target,reference);waiting = .working;return [32]
        // spotread consumes the first key at the retry prompt and needs another at the menu
        case .problem(let problem):
            retrying=problem != .needsCalibration
            // The patch chosen before Retry is the one under the instrument; a cleared choice keeps the original aim
            if retrying,aimed==nil || target != nil {aimed=(target,reference)}
            waiting = .working;return [32]
        case .calibrate:waiting = .working;return [32]
        default:return []
        }
    }
    mutating func calibrate()->[UInt8] {
        guard waiting == .ready else{return []}
        waiting = .working;return [107]
    }
    // Until the next menu, q can become a filename and a second Return can trigger a measurement
    mutating func waitForSpectrumMenu() {
        savingSpectrum=true;waiting = .working
    }
    mutating func quit()->[UInt8] {
        guard connected,!quitting else{return []}
        quitting=true;retrying=false
        if waitingForSpectrumFile {
            waitForSpectrumMenu();return [13]
        }
        waiting = .working;return savingSpectrum ? []:[113]
    }
    mutating func newSample() {if !numberedReadings.isEmpty {startNew=true}}
    mutating func setUsed(_ used:Bool,reading number:Int) {
        if let index=readings.firstIndex(where:{$0.number==number}) {readings[index].used=used}
    }
    mutating func assignClosest(readingID:UUID?=nil) {
        guard let reference,!reference.readOnlyComparison,let id=readingID ?? last?.id,
              let index=readings.firstIndex(where:{$0.id==id}) else{return}
        let reading=readings[index]
        guard reading.basis==SpotOptions().basis,let patch=reference.closest(to:reading.lab) else{return}
        readings[index].patch=patch;readings[index].sample=patch.name
        let base=Self.group(reference.key,patch,reading.condition,digest:reference.digest,referenceCondition:patch.condition ?? reference.condition,simulated:reading.simulated)
        readings[index].group=Self.group(base,basis:reading.basis,paper:reading.paperWhite,paperID:reading.paperWhiteID);readings[index].reference=reference.key;target=patch
        readings[index].referenceName=reference.name;readings[index].referenceDigest=reference.digest
        readings[index].referenceCondition=patch.condition ?? reference.condition
        readings[index].simulatedReference=reference.simulated
        keepSampleName(at:index)
    }
    struct Move {
        let before:SpotReading,after:SpotReading,previous:SpotReference.Patch?,project:UUID?
        var distance:Double {workDE00(before.lab,after.patch!.lab)}
    }
    func proposedMove(_ reading:SpotReading)->Move? {
        guard let reference,!reference.readOnlyComparison,reading.basis==SpotOptions().basis else{return nil}
        var revised=self
        revised.assignClosest(readingID:reading.id)
        guard let moved=revised.readings.first(where:{$0.id==reading.id}),moved.patch != nil else{return nil}
        return Move(before:reading,after:moved,previous:target,project:reference.project)
    }
    mutating func apply(_ move:Move,undo:Bool)->Bool {
        let expected=undo ? move.after:move.before
        guard let index=readings.firstIndex(where:{$0.id==expected.id}),readings[index]==expected else{return false}
        let sameReference=reference?.key==move.after.reference && reference?.project==move.project && reference?.contains(move.after)==true
        guard undo || sameReference && reference?.readOnlyComparison==false else{return false}
        readings[index]=undo ? move.before:move.after
        if sameReference {target=undo ? move.previous:move.after.patch}
        return true
    }
    // The sample's other readings can carry a name the person gave it
    private mutating func keepSampleName(at index:Int) {
        let group=readings[index].sampleGroup
        if let other=readings.indices.first(where:{$0 != index && readings[$0].sampleGroup==group}) {readings[index].sample=readings[other].sample}
    }

    // A name-only edit preserves earlier measurements of that wanted color
    mutating func renameWanted(_ old:WantedColor,to name:String) {
        for index in readings.indices {
            guard readings[index].reference==SpotReference.wantedKey,let was=readings[index].patch,was.wanted,was.name==old.name,was.lab==old.lab,was.condition==old.condition else{continue}
            let now=SpotReference.Patch(id:name,location:nil,rgb:was.rgb,lab:was.lab,wanted:true,condition:was.condition,suppliedByArtist:was.suppliedByArtist)
            let reading=readings[index],base=Self.group(reading.reference,now,reading.condition,digest:reading.referenceDigest,referenceCondition:reading.referenceCondition,simulated:reading.simulated)
            if reading.sample==was.name {readings[index].sample=name}
            readings[index].patch=now;readings[index].group=Self.group(base,basis:reading.basis,paper:reading.paperWhite,paperID:reading.paperWhiteID)
        }
    }

    private func matches(_ reading:SpotReading,_ key:String)->Bool {
        reading.reference==key && !reading.simulated && reading.simulatedReference != true && (reference?.key != key || reference?.contains(reading)==true && reference?.simulated != true)
    }
    func readings(reference only:String?)->[SpotReading] {only.map{key in readings.filter{matches($0,key)}} ?? readings}
    var csv:String {get throws{try export()}}
    /// A reference key limits export to physical observations of that reference
    func export(reference only:String?=nil)throws->String {
        let readings=readings(reference:only)
        let spectra=try readings.map{try $0.spectrum?.bands(reading:$0.number) ?? [:]}
        let wavelengths=Set(spectra.flatMap(\.keys)).sorted()
        let side=SpotReference.columnTitle(readings.compactMap(\.patch))
        let header=["Reading","Sample","Used","Condition","X","Y","Z","L*","a*","b*",side+" L*",side+" a*",side+" b*","Sample dE00","Reference","Reference SHA-256","Reference condition"]+wavelengths.map(SpotSpectrum.title)+["Printed patch ID","Chart location","Reference condition source","Reference simulated","Calibration and corrections","FWA simulated illuminant","Paper white ID","Relative white XYZ","Measurement basis","Instrument","Paper white","Reported coordinates","Reported values"]
        let samples=Dictionary(uniqueKeysWithValues:samples.map{($0.group,$0)})
        func cell(_ value:Double)->String {String(format:"%.4f",value)}
        func text(_ value:String,quoted:Bool=false)->String {
            guard quoted || value.contains(where:{",\r\n\"".contains($0)}) else{return value}
            return "\""+value.replacingOccurrences(of:"\"",with:"\"\"")+"\""
        }
        var lines=[(Int,String)]()
        for (reading,own) in zip(readings,spectra) {
            var row=[String(reading.number),text(reading.sample,quoted:true),reading.used ? "yes":"no",text(reading.condition+(reading.simulated ? " simulated":""))]
            row += reading.xyz.map(cell)+[reading.lab.l,reading.lab.a,reading.lab.b].map(cell)
            row += reading.patch.map{[$0.lab.l,$0.lab.a,$0.lab.b].map(cell)} ?? ["","",""]
            row.append(samples[reading.sampleGroup]?.difference.map(cell) ?? "")
            row += [reading.referenceName.map{text($0,quoted:true)} ?? "",text(reading.referenceDigest ?? ""),text(reading.referenceCondition ?? "")]
            row += wavelengths.map{band in own[band].map{String(format:"%g",$0)} ?? ""}
            let printedID=reading.patch.flatMap{patch in patch.printedID ?? (patch.wanted ? nil:patch.id)}
            let source:String
            if reading.simulatedReference==true {source="Simulated reference"}
            else if reading.patch?.absoluteD50ProfileSHA256 != nil {source="ICC prediction · Absolute D50"}
            else if reading.patch?.estimate==true {source="Chart estimate"}
            else if reading.referenceCondition==nil {source=""}
            else if reading.patch?.suppliedByArtist==true {source="Supplied by artist"}
            else {source=reading.simulatedReference==nil ? "Unverified reference":"Recorded measurement"}
            row += [text(printedID ?? ""),text(reading.patch?.place ?? reading.patch?.location ?? ""),source]
            row += [reading.simulatedReference.map{$0 ? "yes":"no"} ?? "",text(reading.corrections ?? ""),text(reading.fwaIlluminant ?? ""),reading.paperWhiteID?.uuidString ?? "",text(reading.whiteLabel)]
            row += [text(reading.basis),text(reading.device),text(reading.paperWhite ?? ""),text(reading.reportedSpace ?? ""),text(reading.reportedCoordinates?.map(cell).joined(separator:" ") ?? "")]
            lines.append((reading.number,row.joined(separator:",")))
        }
        if only==nil {
            for photo in photometry {
                var row=Array(repeating:"",count:header.count)
                row[0]=String(photo.number);row[1]="Luminance";row[2]="yes";row[3]=text(photo.condition+(photo.simulated ? " simulated":""))
                row[5]=cell(photo.y);row[7]=cell(photo.lightness);row[header.count-5]=text(photo.basis);row[header.count-4]=text(photo.instrument)
                row[header.count-9]=text(photo.corrections ?? "")
                row[header.count-6]=text(photo.relativeWhite?.map{String($0)}.joined(separator:" ") ?? "")
                row[header.count-2]="Y L*";row[header.count-1]=cell(photo.y)+" "+cell(photo.lightness)
                lines.append((photo.number,row.joined(separator:",")))
            }
        }
        if only==nil,!photometry.isEmpty {lines.sort{$0.0<$1.0}}
        return ([header.joined(separator:",")]+lines.map(\.1)).joined(separator:"\n")+"\n"
    }
}

struct SpotCheck:Codable,Equatable {
    let id:UUID,date:Date
    /// CSV filename relative to the project’s Spot checks folder
    var file:String
    let condition:String,patches:Int,mean:Double,largest:Double,largestPatch:String
    /// Older checks can lack the original reference name and digest
    var reference:String?=nil,referenceSHA256:String?=nil,name:String?=nil,fileSHA256:String?=nil
    struct Breakdown:Codable,Equatable {
        let conditions:String,samples:Int,largestCondition:String,detail:String
    }
    var breakdown:Breakdown?
    var referenceProject:UUID?,referenceOccurrence:UUID?,purposeSHA256:String?
    /// The user restored the project knowing its export lacked this file
    var restoredWithoutFile:Bool?
    enum FileStatus:Equatable {
        case verified,legacy,missing,changed
        var available:Bool {self == .verified || self == .legacy}
        var label:String {
            switch self {
            case .verified:return "Spot check"
            case .legacy:return "Spot check · filename only"
            case .missing:return "Spot check · missing CSV"
            case .changed:return "Spot check · CSV changed"
            }
        }
        var detail:String {
            switch self {
            case .verified:return "Show the verified readings in Finder."
            case .legacy:return "This older record identifies the readings by filename only."
            case .missing:return "Locate the original readings CSV."
            case .changed:return "Locate the original readings. Lightpress will keep the replacement and save the recovered CSV separately."
            }
        }
    }

    private var validName:Bool {!file.isEmpty && (file as NSString).lastPathComponent==file && (file as NSString).pathExtension.lowercased()=="csv"}

    func status(in project:URL)->FileStatus {
        guard validName else{return .missing}
        let url=project.appendingPathComponent("Spot checks/"+file)
        guard ProjectFolderExport.regularMember(url,in:project) else{
            return FileManager.default.fileExists(atPath:url.path) ? .changed:.missing
        }
        guard let fileSHA256 else{return .legacy}
        return (try? OpenWork.stream(url).digest)==fileSHA256 ? .verified:.changed
    }

    func restored(from source:URL,in project:URL)throws->SpotCheck {
        guard validName else{throw WorkError("The saved readings path is invalid.")}
        var result=self
        switch status(in:project) {
        case .missing:break
        case .changed:
            guard fileSHA256 != nil else{throw WorkError("Another file is using this older check’s name. Move it aside before locating the original.")}
            result.file="Recovered spot check "+UUID().uuidString.prefix(8)+".csv"
        case .verified,.legacy:return self
        }
        try result.recoverReadings(from:source,in:project)
        result.restoredWithoutFile=nil
        return result
    }

    func recoverReadings(from source:URL,in project:URL)throws {
        let root=project.resolvingSymlinksInPath().standardizedFileURL,folder=root.appendingPathComponent("Spot checks",isDirectory:true)
        guard validName,
              folder.resolvingSymlinksInPath().standardizedFileURL.path==folder.path else{throw WorkError("The saved readings path is invalid.")}
        if let fileSHA256 {
            guard try OpenWork.stream(source).digest==fileSHA256 else{throw WorkError("This CSV differs from the original readings. Choose the file originally saved for this check.")}
        }else if source.lastPathComponent != file {throw WorkError("Choose the original file named "+file+".")}
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let destination=folder.appendingPathComponent(file),staging=folder.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:staging)}
        try ProjectFolderExport.copyTree(source,to:staging)
        let copied=try OpenWork.stream(staging).digest,original=try OpenWork.stream(source).digest
        guard copied==original,fileSHA256.map({$0==copied}) ?? true else{throw WorkError("The readings changed while being copied.")}
        try FileManager.default.moveItem(at:staging,to:destination)
    }
    var title:String {
        let count=patches==1 ? "1 patch":"\(patches) patches"
        let samples=breakdown.map{$0.samples==1 ? " · 1 sample":" · \($0.samples) samples"} ?? ""
        return String(format:"%@ · %@ · %@ · average %.1f ΔE00",name ?? "Spot check",date.formatted(date:.abbreviated,time:.shortened),count+samples,mean)
    }
}

struct SpotSurface:Equatable {
    enum Brighteners:Int,CaseIterable {case yes,no,unsure
        var title:String {["Yes","No","Not sure"][rawValue]}
    }
    enum Texture:Int,CaseIterable {case smooth,textured
        var title:String {["Smooth","Fabric or canvas"][rawValue]}
    }
    var brighteners=Brighteners.unsure,texture=Texture.smooth
    var condition:String {brighteners == .no ? "M0":"M1"}
    var readingsPerSample:Int {texture == .textured ? 4:1}
    static let conditionSubtitles=["M0":"Legacy · no polarizer","M1":"D50 with UV · no polarizer",
                                   "M2":"UV cut · no polarizer","M3":"UV cut · polarizer required"]
    static func explain(_ condition:String)->String {
        switch condition {
        case "M0":return "Use M0 for legacy readings or unbrightened paper when UV control isn’t needed. UV varies by instrument. Leave the polarizer off."
        case "M1":return "M1 matches D50 daylight, including UV. Start here for D50 print profiles, especially on paper with optical brighteners. Leave the polarizer off."
        case "M2":return "M2 cuts UV. Use it for low-UV viewing or to match an M2 reference. Leave the polarizer off."
        case "M3":return "M3 cuts UV and reduces surface glare. Use it to match M3 readings or suppress reflections. Fit the polarizer before calibration and keep it on while reading."
        default:return "Use the reader’s own filter setting. Lightpress can’t assume an M condition. On an i1Pro 3 Plus, fit the polarizer only for M3."
        }
    }
}

final class SpotReadSession {
    private(set) var state:SpotReadState
    private let task=Process()
    var onOutput:((String)->Void)?
    var onChange:(()->Void)?
    private var master:FileHandle?,reader=SpotreadReader()
    let options:SpotOptions
    let readerCapabilities:InstrumentCapabilities
    private let folder:URL
    // The temporary folder can hold the only copy of an earlier reading's spectrum, so each failure lasts until that reading is saved
    private var pendingSpectrum:(name:String,url:URL)?,failedExports=[Int:String]()
    private var measured:Int {state.readings.count+state.photometry.count}
    var signaled:Bool {task.terminationReason == .uncaughtSignal}

    /// The main queue delivers `ended` after all queued output callbacks
    init(state:SpotReadState,condition:String,executable:URL?=nil,simulating:SimulatedInstrument?=nil,options:SpotOptions,context:SpotOptions.Context,ended:@escaping(SpotReadState,Int32,String?)->Void)throws {
        try options.validateInputs()
        let outputs=try SpotOutputs(options.values)
        self.options=options;self.state=state
        readerCapabilities=context.capabilities(override:options.values["-c"])
        task.executableURL=try simulating?.program("spotread") ?? executable ?? argyllTool("spotread")
        task.arguments=try options.command(condition:condition,context:context)
        if let simulating {
            var environment=ProcessInfo.processInfo.environment.merging(simulating.environment){_,chosen in chosen}
            environment["LIGHTPRESS_MOCK_LOG"]=options.values["log"]==nil ? nil:SpotOutputs.staged["log"]
            task.environment=environment
        }
        folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        task.currentDirectoryURL=folder
        var m:Int32 = -1,s:Int32 = -1
        guard openpty(&m,&s,nil,nil,nil)==0 else {throw WorkError("Couldn’t open the spotread console. "+String(cString:strerror(errno))+". Close other instrument sessions and try again.")}
        let output=FileHandle(fileDescriptor:m,closeOnDealloc:true), terminal=FileHandle(fileDescriptor:s,closeOnDealloc:true)
        master=output;task.standardInput=terminal;task.standardOutput=terminal;task.standardError=terminal
        let fm=FileManager.default
        try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {try ArgyllFailure.start(task)}catch{try? fm.removeItem(at:folder);throw error}
        try? terminal.close()
        self.state.started(condition:options.measurementCondition(condition),simulated:simulating?.name,options:options)
        let initial=state.readings.count+state.photometry.count
        DispatchQueue.global(qos:.userInitiated).async{[self] in
            var buffer=[UInt8](repeating:0,count:8192),decoder=ConsoleTextDecoder()
            while true{
                let n=Darwin.read(output.fileDescriptor,&buffer,buffer.count)
                if n<0 && errno==EINTR{continue}
                let text=decoder.append(Data(buffer.prefix(max(0,n))),final:n<=0)
                if !text.isEmpty {DispatchQueue.main.async{self.receive(text)}}
                if n<=0 {break}
            }
            task.waitUntilExit()
            DispatchQueue.main.async{
                self.master=nil;self.state.ended()
                let calibrationOnly=options.oneShot && self.task.terminationStatus==0 && self.state.calibrated && self.state.readings.count+self.state.photometry.count==initial
                var problems=[String]()
                do {try outputs.publish(from:self.folder,calibrationOnly:calibrationOnly)}
                catch {problems.append(failureDetail(error))}
                problems += self.failedExports.sorted{$0.key<$1.key}.map(\.value)
                if let pending=self.pendingSpectrum {problems.append("spotread didn’t confirm the spectrum for “\(pending.url.path)”.")}
                if problems.isEmpty {try? fm.removeItem(at:self.folder)}
                else {problems.append("Check any files left in the temporary folder “\(self.folder.path)” before closing Lightpress.")}
                self.onChange?();ended(self.state,self.task.terminationStatus,problems.isEmpty ? nil:problems.joined(separator:"\n"))
            }
        }
    }
    private func receive(_ text:String){
        onOutput?(text)
        for event in reader.feed(text) {
            write(state.apply(event))
            if let pending=pendingSpectrum,case .feedback(let message)=event {
                if message=="Writing file '"+pending.name+"' succeeded" {
                    pendingSpectrum=nil
                    do {
                        let file=folder.appendingPathComponent(pending.name)
                        try SpotOptions.validateFile(file,key:"-R")
                        try FileManager.default.copyItem(at:file,to:pending.url)
                        failedExports[measured]=nil
                        state.commandFeedback="Writing file '"+pending.url.path+"' succeeded"
                    }catch{
                        fail(pending.url,failureDetail(error))
                    }
                }else if message.hasPrefix("Writing file '") || message.hasPrefix("No previous ") || message.hasPrefix("No filename") {
                    fail(pending.url,message.replacingOccurrences(of:pending.name,with:pending.url.lastPathComponent))
                    pendingSpectrum=nil
                }
            }
        }
        onChange?()
    }
    private func fail(_ file:URL,_ detail:String) {
        let message="Writing file '"+file.path+"' failed. "+detail
        failedExports[measured]=message;state.commandFeedback=message
    }
    @discardableResult private func write(_ keys:[UInt8])->Bool {
        guard !keys.isEmpty else{return true}
        do {
            guard let master,task.isRunning else{throw WorkError("The connection has closed.")}
            try master.write(contentsOf:Data(keys))
            return true
        }catch{
            let message="Couldn’t send the command to spotread. "+failureDetail(error)+" Reconnect the instrument before trying again."
            state.commandFeedback=message;onOutput?("\n"+message+"\n")
            return false
        }
    }
    @discardableResult private func act(_ change:(inout SpotReadState)->[UInt8])->Bool {
        var next=state
        let sent=write(change(&next))
        if sent {state=next}
        onChange?()
        return sent
    }
    func read(){act{$0.read()}}
    func calibrate(){act{$0.calibrate()}}
    @discardableResult func quit()->Bool {act{$0.quit()}}
    func change(_ change:(inout SpotReadState)->Void){change(&state);onChange?()}
    @discardableResult func send(_ text:String)->Bool {
        guard text.utf8.count==1,pendingSpectrum==nil else{return false}
        if state.waitingForSpectrumFile,text != "\r" {return false}
        guard write(Array(text.utf8)) else{onChange?();return false}
        if state.waitingForSpectrumFile || (state.waiting == .ready && text=="s") {change{$0.waitForSpectrumMenu()}}
        return true
    }
    func saveSpectrum(to file:URL)throws {
        guard state.waitingForSpectrumFile,pendingSpectrum==nil,let master else{throw WorkError("The instrument is no longer asking for a file.")}
        _=try SpotOutputs(options.values,interactive:file)
        // A short local basename keeps long destination paths out of spotread’s 500-byte prompt buffer
        let name=UUID().uuidString+".sp"
        try master.write(contentsOf:Data((name+"\r").utf8))
        pendingSpectrum=(name,file)
        change{$0.waitForSpectrumMenu()}
    }
    /// Requesting termination can lose a reading still in progress
    func stop(){if task.isRunning {task.terminate()}}
}
