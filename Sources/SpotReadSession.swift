import Foundation
import Darwin
import CryptoKit

/// Earlier readings to compare new ones with: one measured color per patch of a chart.
struct SpotReference {
    struct Patch:Hashable,Codable {
        let id:String,location:String?,rgb:[Double],lab:Lab
        /// A color the person asked for, not an earlier reading: the page says which it is showing.
        var wanted=false
        /// The condition a wanted color was read under, when it came from a reading.
        var condition:String?
        /// Where the patch for a wanted color lies on a printed chart of them.
        var place:String?
        var printedID:String?,suppliedByArtist:Bool?
        var sourceRow:Int?
        /// What the person sees on the chart: its place on the sheet when the readings record one.
        var name:String {
            let label=location ?? id
            return sourceRow.map{"Row \($0) · "+label} ?? label
        }
    }
    let name:String,patches:[Patch]
    /// What tells these readings from any others. Names repeat: two projects for one print condition share a
    /// title, and a project keeps its title when other readings are chosen in it.
    let key:String
    /// The SHA-256 of the file the readings were taken from, so a saved check names them beyond their title.
    let digest:String?
    /// The project the readings belong to, or that holds the printed chart: a check against them can be saved there.
    let project:UUID?
    /// The baseline condition stays with the source when the operator measures under a different condition.
    let condition:String?
    fileprivate(set) var fileURL:URL?
    private(set) var printedLayout:PrintedPatchLayout?
    /// How far the chart's own repeated patches lay from their mean, as a yardstick for a difference found now.
    let repeatSpread:Double?
    /// Readings a stand-in made up: they can still be compared with, but no check against them is kept with a project.
    private(set) var simulated=false
    init(patch:Patch,name:String,digest:String?,project:UUID?,key:String) {
        patches=[patch];self.name=name;self.digest=digest;self.project=project;self.key=key
        condition=patch.condition;repeatSpread=nil
    }

    init(name:String,table:WorkTable,condition:String?,project:UUID?=nil,key:String?=nil,fileURL:URL?=nil)throws {
        self.fileURL=fileURL
        guard table.metadata["DEVICE_CLASS"]=="OUTPUT",let map=ColumnMap.standard(table) else{throw WorkError("Choose printer chart readings: a .ti3 with device values and measured Lab or XYZ.")}
        try table.require(.standard)
        let samples=try map.samples(table),id=table.fields.firstIndex(of:"SAMPLE_ID"),location=table.fields.firstIndex(of:"SAMPLE_LOC")
        guard !samples.isEmpty else{throw WorkError("These readings hold no patches.")}
        self.name=name;self.key=key ?? name;digest=table.sourceDigest;self.project=project;self.condition=condition ?? ChartAcquisition.declaredMode(table);simulated=table.simulated
        printedLayout=PrintedPatchLayout(table)
        var imported=samples.enumerated().map{index,sample in
            let sampleID=id.map{table.rows[index][$0]}.flatMap{$0.isEmpty ? nil:$0} ?? String(index+1)
            let place=location.map{table.rows[index][$0]}.flatMap{$0.isEmpty ? nil:$0}
            return Patch(id:sampleID,location:place,rgb:sample.rgb,lab:sample.lab)
        }
        if Set(imported.map(\.name)).count != imported.count {
            // Duplicate names cannot identify a source row for hit testing or a repeated reading.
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
    /// What saved readings hold for the list. It keeps the spelling it was first stored with.
    static let wantedKey="Wanted Colours"
    /// The person's wanted colors as a reference: each is a patch a reading can be compared with. They belong
    /// to no project and fix no condition: each carries the one it was read under, if it was read.
    init(wanted colors:[WantedColor]) {
        name=Self.wantedName;key=Self.wantedKey;digest=nil;project=nil;condition=nil;repeatSpread=nil
        patches=colors.map{Patch(id:$0.name,location:nil,rgb:[],lab:$0.lab,wanted:true,condition:$0.condition,suppliedByArtist:$0.suppliedByArtist)}
    }
    /// A printed chart of wanted colors, from its folder: each patch is named for the color it was made for and
    /// compared with the values wanted. Readings against it are kept apart from those against the list.
    /// `owner` names the project holding a chart of this digest, if any, so a check against it can be kept there.
    init(wantedChart folder:URL,owner:((String)->UUID?)?=nil)throws {
        let unreadable=WorkError("Choose the folder of a chart made from wanted colors.")
        let manifest=folder.appendingPathComponent("target-purpose.json")
        guard ProjectFolderExport.regularMember(manifest,in:folder),let data=try? Data(contentsOf:manifest),
              let plan=try? JSONDecoder().decode(SupplementalTarget.self,from:data) else{throw unreadable}
        let sums=folder.appendingPathComponent("SHA256SUMS")
        var hashes:[String:String]?
        if FileManager.default.fileExists(atPath:sums.path) {
            guard ProjectFolderExport.regularMember(sums,in:folder) else{throw unreadable}
            let recorded=try ChartAssets.manifestHashes(sums)
            guard recorded[manifest.lastPathComponent]==SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined() else{throw WorkError("The wanted colors differ from the chart’s saved file list.")}
            hashes=recorded
        }
        let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter{
            $0.pathExtension.lowercased()=="ti2" && ProjectFolderExport.regularMember($0,in:folder) && (hashes==nil || hashes?[$0.lastPathComponent] != nil)
        }
        guard files.count<=1 else{throw WorkError("Several TI2 files could be this wanted colors chart. Open the folder containing the original chart and its file list.")}
        guard let file=files.first,let chart=try WorkTable.read(file,indexOnly:true).first,chart.kind=="CTI2",
              let id=chart.fields.firstIndex(of:"SAMPLE_ID"),let place=chart.fields.firstIndex(of:"SAMPLE_LOC") else{throw unreadable}
        if let hashes,hashes[file.lastPathComponent] != chart.sourceDigest {throw WorkError("The TI2 differs from the chart’s saved file list.")}
        let rgb=chart.indices(rgbFields)
        fileURL=file
        patches=try chart.rows.compactMap{row in
            // The chart numbers its patches from one, in the order they were planned.
            guard let number=Int(row[id]),number>0,number<=plan.patches.count else{return nil}
            let index=number-1
            guard let name=plan.patches[index].name,let lab=plan.patches[index].wanted else{return nil}
            if let rgb {
                let recipe=plan.patches[index].rgb
                guard let actual=chart.values(row,rgb),recipe.count==actual.count,zip(actual,recipe).allSatisfy({abs($0-$1*100)<=0.00051}) else{
                    throw WorkError("The device RGB for "+name+" differs from the TI2 at "+row[place]+".")
                }
            }
            return Patch(id:name,location:nil,rgb:plan.patches[index].rgb,lab:lab,wanted:true,condition:plan.patches[index].condition,place:row[place],printedID:row[id],suppliedByArtist:plan.patches[index].suppliedByArtist)
        }
        guard !patches.isEmpty,Set(patches.map(\.name)).count==patches.count,Set(patches.compactMap(\.place)).count==patches.count,
              !patches.contains(where:{$0.place?.isEmpty==true}) else{throw unreadable}
        name=Self.wantedName+" · "+folder.lastPathComponent;key="wanted-chart/"+(chart.sourceDigest ?? folder.path);digest=chart.sourceDigest;project=chart.sourceDigest.flatMap{owner?($0)};condition=nil;repeatSpread=nil
    }
    var wanted:Bool {patches.first?.wanted==true}
    func contains(_ reading:SpotReading)->Bool {reading.reference==key && reading.referenceDigest==digest}
    /// The person's own list of wanted colors, which can be added to and changed, and not a chart printed from it.
    var wantedList:Bool {key==Self.wantedKey}
    /// The patch whose earlier reading is nearest a color, for when the person is unsure which they read.
    func closest(to lab:Lab)->Patch? {patches.min{workDE00($0.lab,lab)<workDE00($1.lab,lab)}}
}

/// One reading as spotread reported it. Nothing here is changed afterwards except whether it counts.
struct SpotPhotometry:Codable {
    let number:Int,y:Double,lightness:Double,condition:String,instrument:String,basis:String,simulated:Bool
}
struct SpotSpectrum:Codable {let start:Double,end:Double,values:[Double]}
struct SpotReading:Equatable,Codable {
    var id=UUID()
    let number:Int,xyz:[Double],lab:Lab,condition:String
    var spectrum:SpotSpectrum?
    var reportedSpace:String?,reportedCoordinates:[Double]?
    /// The sample it belongs to, as the page names it: a patch of the reference, or a numbered sample of the person's own.
    var sample:String
    /// What makes readings one sample. Two charts can both have a patch A2, and one patch can be read under two
    /// conditions; those are different samples with the same name.
    var group:String
    /// The key of the earlier readings its patch came from.
    var reference:String?
    var patch:SpotReference.Patch?
    var referenceName:String?,referenceDigest:String?,referenceCondition:String?
    /// Left out of its sample's average when false. The reading itself is always kept.
    var basis=SpotOptions().basis,device="",paperWhite:String?,paperWhiteID:UUID?
    var unidentifiedConnection:UUID?
    var sampleGroup:String {
        let source=unidentifiedConnection?.uuidString ?? ""
        return group+"\u{1d}"+String(device.utf8.count)+":"+device+source
    }
    var used=true
    /// Returned by a stand-in, not measured. It is never kept with a project.
    var simulated=false
    static func ==(a:Self,b:Self)->Bool {a.number==b.number && a.sample==b.sample && a.used==b.used && a.lab==b.lab}
}

/// The readings of one sample, taken together.
struct SpotSample:Equatable {
    let group:String,name:String,patch:SpotReference.Patch?,readings:[SpotReading]
    var used:[SpotReading] {readings.filter(\.used)}
    /// The mean of the readings that count, averaged as XYZ because that is what the instrument measures.
    var lab:Lab? {
        let used=used
        guard used.count != 1 else{return used[0].lab}
        guard !used.isEmpty else{return nil}
        if used[0].basis != SpotOptions().basis {
            // Argyll's reported Lab includes the observer and reference white, including custom whites.
            // Linearize it to XYZ relative to that white before averaging.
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
    /// How far the readings that count lie from their mean: on average, and at most.
    var spread:(average:Double,most:Double)? {
        guard let lab,used.count>1 else{return nil}
        let distances=used.map{workDE00(lab,$0.lab)}
        return (distances.reduce(0,+)/Double(distances.count),distances.max()!)
    }
    /// ΔE00 from the patch's earlier reading to this sample.
    var difference:Double? {
        guard let patch,let lab else{return nil}
        return workDE00(patch.lab,lab)
    }
}

/// Where a spot-reading session stands and what spotread is waiting for, worked out from its events and the
/// person's answers alone. Each change returns the keys to send spotread, so a scripted sequence can check it.
struct SpotReadState {
    var basis=SpotOptions().basis,selectedPaper:String?,pendingPaper:(key:String,name:String)?,paperSlots=[String:String]()
    private var paperIDs=[String:UUID](),selectedPaperID:UUID?
    static let paperKeys="ABCDEGIJLMOPUVWXYZ".map(String.init)
    mutating func usePaperKey(_ key:String) {
        let slot=key.uppercased()
        guard Self.paperKeys.contains(slot) else{return}
        if key==slot {
            if pendingPaper?.key != slot {pendingPaper=(slot,paperSlots[slot] ?? "Paper "+slot)}
        }else{selectedPaper=paperSlots[slot];selectedPaperID=paperIDs[slot]}
    }
    var photometry=[SpotPhotometry]()
    var hasResults:Bool {!readings.isEmpty || !photometry.isEmpty}
    private var nextNumber:Int {max(readings.last?.number ?? 0,photometry.last?.number ?? 0)+1}
    mutating func restore(_ saved:[SpotReading],photometry:[SpotPhotometry]=[])throws{
        let numbers=saved.map(\.number)+photometry.map(\.number)
        guard numbers.allSatisfy({$0>0 && $0<Int.max-1}),Set(numbers).count==numbers.count,photometry.allSatisfy({$0.y.isFinite && $0.lightness.isFinite}) else{throw WorkError("The session contains invalid measurement numbers.")}
        guard Set(saved.map(\.number)).count==saved.count,Set(saved.map(\.id)).count==saved.count,saved.allSatisfy({$0.xyz.count==3 && $0.xyz.allSatisfy(\.isFinite) && [$0.lab.l,$0.lab.a,$0.lab.b].allSatisfy(\.isFinite)}) else{throw WorkError("The spot session has invalid readings.")}
        readings=saved.sorted{$0.number<$1.number};self.photometry=photometry.sorted{$0.number<$1.number};sampleNumber=(saved.map(\.number).max() ?? 0)+1
        reconcileArchivedPatches()
    }
    mutating func renameGroup(_ group:String,to name:String){for i in readings.indices where readings[i].sampleGroup==group {readings[i].sample=name}}

    enum Waiting:Equatable {
        case disconnected
        /// Nothing is asked of the person: spotread is starting, or working on a key just sent.
        case working
        case calibrate(instruction:String)
        case ready
        case problem(SpotProblem)
        case unknown(String)
    }
    private(set) var waiting=Waiting.disconnected
    /// The condition spotread was started with. It cannot change while the instrument is connected.
    private(set) var condition="M0"
    /// What the instrument said of itself, in its own words and order.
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
        guard !readings.isEmpty,let reference,reference.patches.first?.sourceRow != nil else{return}
        // Archives written before source rows were recorded can still identify a unique patch by its full contents.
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
    /// The patch the next reading is of.
    var target:SpotReference.Patch?
    /// How many readings make a sample when no patch is chosen. Further readings start the next sample.
    /// A sample already full at the old count is finished: readings at the new count start the next one.
    var perSample=1 {didSet {if numberedReadings.count>=max(1,oldValue) {startNew=true}}}
    /// The stand-in's name while one is connected in place of an instrument.
    private(set) var simulated:String?
    private var connectionID:UUID?
    private var deviceLabel:String {[instrumentName ?? simulated,serial.map{"S/N "+$0}].compactMap{$0}.joined(separator:" · ")}
    private var unidentifiedConnection:UUID? {serial==nil ? connectionID:nil}
    /// Whether spotread has asked for anything yet. Some instruments print nothing about themselves before it does.
    private(set) var heard=false
    var commandFeedback:String?
    private(set) var highResolutionSupported:Bool?
    private var sampleNumber=1,retrying=false,startNew=false
    /// spotread prints a reading's spectrum before its result line, so it is held for the reading that follows.
    private var held:(start:Double,end:Double,values:[Double])?
    /// The patch and reference chosen when a reading was asked for. Either can move on while the instrument is
    /// still measuring; the reading belongs to the patch and reference it was asked of.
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

    var connected:Bool {waiting != .disconnected}
    var instrumentName:String? {instrument.first{["Instrument Type","Product Name","Device"].contains($0.key)}?.value}
    var serial:String? {instrument.first{["Serial Number","Serial No"].contains($0.key)}?.value}
    /// Whether the instrument said it can take polarised (M3) readings; nil when it did not say.
    var polarised:Bool? {instrument.first{$0.key.lowercased().hasPrefix("polarized")}.map{$0.value.lowercased().hasPrefix("y")}}
    var last:SpotReading? {readings.last}

    /// Newest first, as the page lists them.
    var samples:[SpotSample] {
        var order=[String](),groups=[String:[SpotReading]]()
        for reading in readings {
            let key=reading.sampleGroup
            if groups[key]==nil {order.append(key)}
            groups[key,default:[]].append(reading)
        }
        return order.reversed().map{SpotSample(group:$0,name:groups[$0]![0].sample,patch:groups[$0]!.last!.patch,readings:groups[$0]!)}
    }
    /// The sample the latest reading belongs to.
    var current:SpotSample? {last.flatMap{reading in samples.first{$0.group==reading.sampleGroup}}}
    /// The differences found so far against the reference: how many patches, their mean, and the largest.
    var comparison:(count:Int,mean:Double,largest:(name:String,value:Double))? {tally(samples)}
    /// The same, for the patches read against one set of earlier readings only: the check kept with their project,
    /// so a stand-in's samples are left out.
    func comparison(reference key:String)->(count:Int,mean:Double,largest:(name:String,value:Double))? {
        tally(samples.filter{$0.readings.first.map{matches($0,key)}==true})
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

    mutating func started(condition:String,simulated:String?=nil) {
        connectionID=UUID()
        // A reference-patch reading can intervene before the next numbered sample.
        if let last=readings.last,!numberedReadings.isEmpty,
           last.condition != condition || last.simulated != (simulated != nil) || last.basis != basis {startNew=true}
        self.simulated=simulated;heard=false;commandFeedback=nil;highResolutionSupported=nil;paperSlots=[:];pendingPaper=nil;selectedPaper=nil
        paperIDs=[:];selectedPaperID=nil
        self.condition=condition;waiting = .working;instrument=[];retrying=false;held=nil;aimed=nil
    }
    mutating func ended() {waiting = .disconnected;retrying=false;aimed=nil;simulated=nil}

    mutating func apply(_ event:SpotEvent)->[UInt8] {
        if case .instrument=event {} else {heard=true}
        switch event {
        case .instrument(let key,let value):
            if !instrument.contains(where:{$0.key==key}) {instrument.append((key,value))}
            if key.localizedCaseInsensitiveContains("high resolution") || key.localizedCaseInsensitiveContains("high spectral resolution") {
                switch value.lowercased(){case "yes","supported":highResolutionSupported=true;case "no","unsupported":highResolutionSupported=false;default:break}
            }
        case .calibrate(let instruction):
            // After a calibration the instrument is on its tile, not on the sample: nothing is read unasked.
            retrying=false;waiting = .calibrate(instruction:instruction)
        case .ready:
            held=nil
            if retrying {retrying=false;waiting = .working;return [32]}
            aimed=nil;waiting = .ready
        case .reading(let xyz,let lab):
            retrying=false;waiting = .working;commandFeedback=nil
            // A reading from the instrument's own switch was asked of no patch in particular: it is of the one chosen now.
            let aim:(patch:SpotReference.Patch?,source:SpotReference?)=basis==SpotOptions().basis ? (aimed ?? (target,reference)):(nil,nil)
            let place=nextSample(aim.patch,aim.source)
            readings.append(SpotReading(number:nextNumber,xyz:xyz,lab:lab,condition:condition,spectrum:held.map{SpotSpectrum(start:$0.start,end:$0.end,values:$0.values)},sample:place.name,group:place.group,
                                        reference:aim.patch==nil ? nil:aim.source?.key,patch:aim.patch,referenceName:aim.patch==nil ? nil:aim.source?.name,referenceDigest:aim.patch==nil ? nil:aim.source?.digest,referenceCondition:aim.patch==nil ? nil:(aim.patch?.condition ?? aim.source?.condition)))
            let index=readings.count-1
            readings[index].simulated=simulated != nil;readings[index].basis=basis;readings[index].device=deviceLabel;readings[index].paperWhite=selectedPaper
            readings[index].unidentifiedConnection=unidentifiedConnection
            readings[index].paperWhiteID=selectedPaperID
            selectedPaper=nil;selectedPaperID=nil
            held=nil;aimed=nil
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
            photometry.append(SpotPhotometry(number:number,y:y,lightness:lightness,condition:condition,instrument:deviceLabel,basis:basis,simulated:simulated != nil))
            commandFeedback=String(format:"Reading %d · Y %.4f · L* %.2f",number,y,lightness)
            held=nil;aimed=nil;retrying=false;waiting = .working
        case .spectrum(let start,let end,let values):
            held=(start,end,values)
        case .problem(let problem):
            retrying=false;held=nil;selectedPaper=nil;selectedPaperID=nil;pendingPaper=nil;waiting = .problem(problem)
        case .feedback(let message):
            commandFeedback=message
            if message.hasPrefix("'H' Command ignored"){highResolutionSupported=false}
            if message.hasPrefix("Instrument set to "),message.localizedCaseInsensitiveContains("resolution"){highResolutionSupported=true}
            if message.hasPrefix("FWA content"),let pending=pendingPaper {paperSlots[pending.key]=pending.name;paperIDs[pending.key]=UUID();pendingPaper=nil}
            if message.hasPrefix("Unable to apply"){pendingPaper=nil;selectedPaper=nil;selectedPaperID=nil}
        case .stopped:
            waiting = .working
        case .unknownPrompt(let words):
            waiting = .unknown(words)
        }
        return []
    }
    // The color is part of it: a wanted color deleted and added again under its name with other values is another sample.
    // So is a stand-in: its readings of a patch are never averaged with measured ones.
    private static func group(_ key:String?,_ patch:SpotReference.Patch,_ condition:String,digest:String?,referenceCondition:String?,simulated:Bool)->String {
        ([key ?? "",digest ?? "",patch.printedID ?? patch.id,patch.name,patch.suppliedByArtist==true ? "artist":"", "\(patch.lab)",condition,referenceCondition ?? ""]+(simulated ? ["simulated"]:[])).joined(separator:"\u{1f}")
    }
    private mutating func nextSample(_ patch:SpotReference.Patch?,_ source:SpotReference?)->(name:String,group:String) {
        func contextual(_ base:String)->String {Self.group(base,basis:basis,paper:selectedPaper,paperID:selectedPaperID)}
        if let patch {
            let key=Self.group(source?.key,patch,condition,digest:source?.digest,referenceCondition:patch.condition ?? source?.condition,simulated:simulated != nil)
            return (patch.name,contextual(key))
        }
        // A sample is full at its count, however many of its readings are later left out.
        let members=numberedReadings
        let changed=members.last.map{$0.group != contextual(Self.numbered(sampleNumber)) || $0.condition != condition ||
            $0.simulated != (simulated != nil) || $0.device != deviceLabel || $0.unidentifiedConnection != unidentifiedConnection} ?? false
        if startNew || changed || members.count>=max(1,perSample) {sampleNumber+=1}
        startNew=false
        let key=contextual(Self.numbered(sampleNumber))
        return (members.first(where:{$0.group==key})?.sample ?? Self.numbered(sampleNumber),key)
    }

    // MARK: The person's commands
    /// Takes a reading, or answers the question spotread is waiting on so that a reading follows.
    mutating func read()->[UInt8] {
        switch waiting {
        case .ready:aimed=(target,reference);waiting = .working;return [32]
        // A problem's question takes any key; spotread then returns to its menu, where the reading is asked for.
        case .problem(let problem):
            retrying=problem != .needsCalibration;aimed=retrying ? (target,reference):nil;waiting = .working;return [32]
        case .calibrate:waiting = .working;return [32]
        default:return []
        }
    }
    mutating func calibrate()->[UInt8] {
        guard waiting == .ready else{return []}
        waiting = .working;return [107]
    }
    mutating func quit()->[UInt8] {
        guard connected else{return []}
        waiting = .working;return [113]
    }
    /// The next reading starts a sample of its own, even if the present one is not full.
    mutating func newSample() {if !numberedReadings.isEmpty {startNew=true}}
    mutating func setUsed(_ used:Bool,reading number:Int) {
        if let index=readings.firstIndex(where:{$0.number==number}) {readings[index].used=used}
    }
    /// Puts the latest reading on the reference patch nearest its color, and makes that the patch being read.
    mutating func assignClosest() {
        guard let reference,let reading=readings.last,reading.basis==SpotOptions().basis,let patch=reference.closest(to:reading.lab) else{return}
        readings[readings.count-1].patch=patch;readings[readings.count-1].sample=patch.name
        let base=Self.group(reference.key,patch,reading.condition,digest:reference.digest,referenceCondition:patch.condition ?? reference.condition,simulated:reading.simulated)
        readings[readings.count-1].group=Self.group(base,basis:reading.basis,paper:reading.paperWhite,paperID:reading.paperWhiteID);readings[readings.count-1].reference=reference.key;target=patch
        readings[readings.count-1].referenceName=reference.name;readings[readings.count-1].referenceDigest=reference.digest
        readings[readings.count-1].referenceCondition=patch.condition ?? reference.condition
    }

    /// A wanted color renamed with its values as they were is still that color: what was read against it goes
    /// under the new name, so its sample and its tick stay with it.
    mutating func renameWanted(_ old:WantedColor,to name:String) {
        for index in readings.indices {
            guard readings[index].reference==SpotReference.wantedKey,let was=readings[index].patch,was.wanted,was.name==old.name,was.lab==old.lab,was.condition==old.condition else{continue}
            let now=SpotReference.Patch(id:name,location:nil,rgb:was.rgb,lab:was.lab,wanted:true,condition:was.condition,suppliedByArtist:was.suppliedByArtist)
            let reading=readings[index],base=Self.group(reading.reference,now,reading.condition,digest:reading.referenceDigest,referenceCondition:reading.referenceCondition,simulated:reading.simulated)
            readings[index].patch=now;readings[index].sample=name;readings[index].group=Self.group(base,basis:reading.basis,paper:reading.paperWhite,paperID:reading.paperWhiteID)
        }
    }

    /// The measured readings made against one set of earlier readings, or every reading, a stand-in's included.
    private func matches(_ reading:SpotReading,_ key:String)->Bool {
        reading.reference==key && !reading.simulated && (reference?.key != key || reading.referenceDigest==reference?.digest)
    }
    func readings(reference only:String?)->[SpotReading] {only.map{key in readings.filter{matches($0,key)}} ?? readings}
    /// Every reading with its sample's figures, for a spreadsheet. Spectra follow when the instrument gave them.
    var csv:String {export()}
    /// With `only`, just the readings made against those earlier readings: the check that is saved with their project.
    func export(reference only:String?=nil)->String {
        let readings=readings(reference:only)
        // Readings outlive a connection, so two instruments' spectra can differ: each value goes under its own wavelength.
        func bands(_ spectrum:SpotSpectrum)->[Double] {
            let step=spectrum.values.count>1 ? (spectrum.end-spectrum.start)/Double(spectrum.values.count-1):0
            return spectrum.values.indices.map{spectrum.start+step*Double($0)}
        }
        func title(_ band:Double)->String {String(format:"%g nm",band)}
        let wavelengths=Set(readings.compactMap(\.spectrum).flatMap(bands)).sorted()
        // Named for what the readings were compared with, and for neither when the file holds both.
        let against=readings.compactMap(\.patch),side=against.isEmpty || !against.contains(where:\.wanted) ? "Baseline":against.allSatisfy(\.wanted) ? "Wanted":"Against"
        let header=["Reading","Sample","Used","Condition","X","Y","Z","L*","a*","b*",side+" L*",side+" a*",side+" b*","Sample dE00","Reference","Reference SHA-256","Reference condition"]+wavelengths.map(title)+["Printed patch ID","Chart location","Reference condition source","Measurement basis","Instrument","Paper white","Reported coordinates","Reported values"]
        let samples=Dictionary(uniqueKeysWithValues:samples.map{($0.group,$0)})
        func cell(_ value:Double)->String {String(format:"%.4f",value)}
        func text(_ value:String,quoted:Bool=false)->String {
            guard quoted || value.contains(where:{",\r\n\"".contains($0)}) else{return value}
            return "\""+value.replacingOccurrences(of:"\"",with:"\"\"")+"\""
        }
        var lines=[header.joined(separator:",")]
        for reading in readings {
            var row=[String(reading.number),text(reading.sample,quoted:true),reading.used ? "yes":"no",text(reading.condition+(reading.simulated ? " simulated":""))]
            row += reading.xyz.map(cell)+[reading.lab.l,reading.lab.a,reading.lab.b].map(cell)
            row += reading.patch.map{[$0.lab.l,$0.lab.a,$0.lab.b].map(cell)} ?? ["","",""]
            row.append(samples[reading.sampleGroup]?.difference.map(cell) ?? "")
            row += [reading.referenceName.map{text($0,quoted:true)} ?? "",text(reading.referenceDigest ?? ""),text(reading.referenceCondition ?? "")]
            let own=reading.spectrum.map{Dictionary(zip(bands($0).map(title),$0.values.map{String(format:"%g",$0)}),uniquingKeysWith:{first,_ in first})} ?? [:]
            row += wavelengths.map{own[title($0)] ?? ""}
            let printedID=reading.patch.flatMap{patch in patch.printedID ?? (patch.wanted ? nil:patch.id)}
            row += [text(printedID ?? ""),text(reading.patch?.place ?? reading.patch?.location ?? ""),reading.referenceCondition==nil ? "":reading.patch?.suppliedByArtist==true ? "Supplied by artist":"Recorded measurement"]
            row += [text(reading.basis),text(reading.device),text(reading.paperWhite ?? ""),text(reading.reportedSpace ?? ""),text(reading.reportedCoordinates?.map(cell).joined(separator:" ") ?? "")]
            lines.append(row.joined(separator:","))
        }
        if only==nil {
            for photo in photometry {
                var row=Array(repeating:"",count:header.count)
                row[0]=String(photo.number);row[1]="Luminance";row[2]="yes";row[3]=text(photo.condition+(photo.simulated ? " simulated":""))
                row[5]=cell(photo.y);row[7]=cell(photo.lightness);row[header.count-5]=text(photo.basis);row[header.count-4]=text(photo.instrument)
                row[header.count-2]="Y L*";row[header.count-1]=cell(photo.y)+" "+cell(photo.lightness)
                lines.append(row.joined(separator:","))
            }
        }
        return lines.joined(separator:"\n")+"\n"
    }
}

/// A check of a print against a project's earlier readings, kept with that project.
struct SpotCheck:Codable,Equatable {
    let id:UUID,date:Date
    /// The readings, as exported, in the project's Spot checks folder.
    let file:String
    let condition:String,patches:Int,mean:Double,largest:Double,largestPatch:String
    /// The readings it was compared with and their file's SHA-256: a project's chosen readings change with each import.
    /// Checks saved before these were recorded have neither.
    var reference:String?=nil,referenceSHA256:String?=nil,name:String?=nil,fileSHA256:String?=nil
    func recoverReadings(from source:URL,in project:URL)throws {
        let root=project.resolvingSymlinksInPath().standardizedFileURL,folder=root.appendingPathComponent("Spot checks",isDirectory:true)
        guard !file.isEmpty,(file as NSString).lastPathComponent==file,(file as NSString).pathExtension.lowercased()=="csv",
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
        String(format:"%@ · %@ · %@ · average %.1f ΔE00",name ?? "Spot check",date.formatted(date:.abbreviated,time:.shortened),patches==1 ? "1 patch":"\(patches) patches",mean)
    }
}

/// The questions about a surface that change how it should be measured, and what they lead to.
struct SpotSurface:Equatable {
    enum Brighteners:Int,CaseIterable {case yes,no,unsure
        var title:String {["Yes","No","Not sure"][rawValue]}
    }
    enum Texture:Int,CaseIterable {case smooth,textured
        var title:String {["Smooth","Fabric or canvas"][rawValue]}
    }
    var brighteners=Brighteners.unsure,texture=Texture.smooth
    /// Gloss needs no choice: these instruments light the surface at an angle that keeps its shine out of the reading.
    var condition:String {brighteners == .no ? "M0":"M1"}
    /// Fabric and canvas vary from spot to spot, so several readings are averaged.
    var readingsPerSample:Int {texture == .textured ? 4:1}
    static func explain(_ condition:String)->String {
        switch condition {
        case "M0":return "“M0” uses the instrument’s lamp. Its UV content can change readings on papers with optical brighteners."
        case "M1":return "“M1” targets D50 daylight, including the UV light that makes optical brighteners fluoresce."
        case "M2":return "“M2” limits UV light. A difference between “M1” and “M2” can reveal fluorescence in the paper."
        default:return "“M3” uses polarization to reduce surface reflections. Its effect depends on the instrument and material."
        }
    }
}

/// Runs spotread on a pseudo-terminal, as it requires, and keeps `state` in step with what it prints. It has no
/// window: the page shows `state`, and the console shows the text passed to `onOutput`.
final class SpotReadSession {
    private(set) var state:SpotReadState
    private let task=Process()
    /// spotread's own words, as they arrive.
    var onOutput:((String)->Void)?
    var onChange:(()->Void)?
    private var master:FileHandle?,reader=SpotreadReader()
    let options:SpotOptions

    /// `ended` is given the readings and settings as they stood, and spotread's exit status.
    init(state:SpotReadState,condition:String,executable:URL?=nil,simulating:SimulatedInstrument?=nil,port:Int?=nil,options:SpotOptions=SpotOptions(),resolvedArguments:[String]?=nil,ended:@escaping(SpotReadState,Int32)->Void)throws {
        guard let choice=ChartAcquisition.modes.first(where:{$0.0==condition}) else{throw WorkError("Select a supported reflective measurement condition.")}
        self.options=options;self.state=state;self.state.basis=options.basis
        // -v has the instrument describe itself; -s gives each reading's spectrum, so nothing measured is thrown away.
        task.executableURL=try simulating?.program("spotread") ?? executable ?? argyllTool("spotread");task.arguments=try resolvedArguments ?? options.command(condition:choice.0,context:SpotOptions.Context(),defaultPort:port)
        if let simulating {task.environment=ProcessInfo.processInfo.environment.merging(simulating.environment){_,chosen in chosen}}
        task.currentDirectoryURL=FileManager.default.temporaryDirectory
        var m:Int32 = -1,s:Int32 = -1
        guard openpty(&m,&s,nil,nil,nil)==0 else {throw WorkError("Cannot open an instrument console.")}
        let output=FileHandle(fileDescriptor:m,closeOnDealloc:true), terminal=FileHandle(fileDescriptor:s,closeOnDealloc:true)
        master=output;task.standardInput=terminal;task.standardOutput=terminal;task.standardError=terminal
        try task.run()
        try terminal.close()
        self.state.started(condition:options.values["filter"]=="D65" ? "D65 filter":options.reflective ? choice.0:SpotOptions.capture[options.mode],simulated:simulating?.name)
        // Read to terminal EOF before reporting the end: spotread's last words may follow its exit.
        DispatchQueue.global(qos:.userInitiated).async{[self] in
            var buffer=[UInt8](repeating:0,count:8192),carry=Data()
            while true{
                let n=Darwin.read(output.fileDescriptor,&buffer,buffer.count)
                if n<0 && errno==EINTR{continue};if n<=0{break}
                // A character can arrive split across two reads; hold its first bytes for the next.
                carry.append(Data(buffer.prefix(n)))
                var text:String?
                for held in 0...min(3,carry.count) {
                    if let whole=String(data:carry.dropLast(held),encoding:.utf8) {text=whole;carry=Data(carry.suffix(held));break}
                }
                if text==nil {text=String(decoding:carry,as:UTF8.self);carry=Data()}
                if let text,!text.isEmpty {DispatchQueue.main.async{self.receive(text)}}
            }
            task.waitUntilExit()
            DispatchQueue.main.async{
                self.master=nil;self.state.ended()
                self.onChange?();ended(self.state,self.task.terminationStatus)
            }
        }
    }
    private func receive(_ text:String){
        onOutput?(text)
        for event in reader.feed(text) {write(state.apply(event))}
        onChange?()
    }
    private func write(_ keys:[UInt8]){if !keys.isEmpty {try? master?.write(contentsOf:Data(keys))}}
    private func act(_ change:(inout SpotReadState)->[UInt8]){write(change(&state));onChange?()}
    func read(){act{$0.read()}}
    func calibrate(){act{$0.calibrate()}}
    /// Asks spotread to leave by its own key, so the instrument is released cleanly.
    func quit(){act{$0.quit()}}
    func change(_ change:(inout SpotReadState)->Void){change(&state);onChange?()}
    /// The person's own answer, typed in the console.
    func send(_ text:String){try? master?.write(contentsOf:Data(text.utf8))}
    /// Ends spotread at once, for when it is not at its menu to be asked.
    func stop(){if task.isRunning {task.terminate()}}
}
