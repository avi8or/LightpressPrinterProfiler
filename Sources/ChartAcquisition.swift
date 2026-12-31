import Foundation

struct ScanInputs:Equatable {
    static let changed="The chart or reading changed. Start the scan again."
    let project:UUID,chart:UUID,chartDigest:String
    let reading:UUID?,readingDigest:String?
    init?(project:UUID,target:WorkFile?,selection:WorkFile?) {
        guard let target,let hash=target.digest,selection==nil || selection?.digest != nil else{return nil}
        self.project=project;chart=target.id;chartDigest=hash
        reading=selection?.id;readingDigest=selection?.digest
    }
}

struct AcquisitionAttempt:Codable,Equatable {
    enum Outcome:String,Codable {case partial,complete,unchanged,interrupted,invalid}
    let id:UUID, date:Date, targetSHA256:String, printJobID:UUID?, mode:String
    let priorReadingsSHA256:String?, rawSHA256:String?, outcome:Outcome
    let observations:Int, expected:Int, spectralBands:Int, exitStatus:Int32, message:String
    var rawFile:UUID?, transcript:UUID?, receipt:UUID?,name:String?
    var sessionID:UUID?,parentAttemptID:UUID?,priorFileID:UUID?
    var simulated:Bool?
    var usable:Bool {outcome == .complete || outcome == .partial}
    static func unfinishedHashes(_ attempts:[Self])->Set<String> {
        let unfinished=Set(attempts.filter{$0.outcome == .partial}.compactMap(\.rawSHA256))
        return unfinished.subtracting(attempts.filter{$0.outcome == .complete}.compactMap(\.rawSHA256))
    }
}

struct ChartAcquisition {
    static let native="Instrument default"
    static let modes=[("M0","-Fn"),("M1","-F5"),("M2","-Fu"),("M3","-Fp")]
    let id=UUID(), started=Date(), target:WorkTable, mode:String, folder:URL, job:PrintJobSnapshot?
    var name:String?
    let previousSHA:String?, arguments:[String]
    let sessionID:UUID,parentAttemptID:UUID?
    let simulating:SimulatedInstrument?
    var raw:URL{folder.appendingPathComponent("session.ti3")}
    var log:URL{folder.appendingPathComponent("chartread.log")}
    var receipt:URL{folder.appendingPathComponent("acquisition.json")}
    fileprivate static func filterMatches(_ table:WorkTable,_ mode:String)->Bool {
        guard let filter=table.metadata["INSTRUMENT_FILTER"]?.uppercased() else{return true}
        let known=["UVCUT":"M2","POLARIZED":"M3","NONE":"M0","D50":"M1"]
        return (known[filter] ?? filter)==mode
    }
    static func declaredMode(_ table:WorkTable)->String? {
        let found=declaredModes(table)
        guard found.count==1,let mode=found.first,filterMatches(table,mode) else{return nil}
        return mode
    }
    fileprivate static func declaredModes(_ table:WorkTable)->Set<String> {
        var found=Set<String>()
        for key in ["MEASUREMENT_CONDITION","INSTRUMENT_FILTER","MEASUREMENT_SOURCE"] {
            guard let value=table.metadata[key] else{continue}
            let words=value.uppercased().split{!$0.isLetter && !$0.isNumber}
            for (mode,_) in modes where words.contains(Substring(mode)) {found.insert(mode)}
            // chartread 3.5.0 records UVCUT and POLARIZED as INSTRUMENT_FILTER but omits M0 and M1 labels
            if words.contains("UVCUT"){found.insert("M2")}
            if words.contains("POLARIZED"){found.insert("M3")}
            if key=="INSTRUMENT_FILTER",words.contains("D50"){found.insert("M1")}
            if key=="INSTRUMENT_FILTER",words.contains("NONE"){found.insert("M0")}
        }
        return found
    }
    private static func checkedBands(_ table:WorkTable)throws->Int {
        let spectral=table.fields.indices.filter{table.fields[$0].hasPrefix("SPEC_")}
        guard table.metadata["SPECTRAL_BANDS"] != nil || !spectral.isEmpty else{return 0}
        // chartread -r uses xspect’s 601 slots and names bands by the nearest whole wavelength
        guard let count=table.metadata["SPECTRAL_BANDS"].flatMap(Int.init),(2...601).contains(count),count==spectral.count,
              let first=table.metadata["SPECTRAL_START_NM"].flatMap(Double.init),
              let last=table.metadata["SPECTRAL_END_NM"].flatMap(Double.init),first>0,first<last,last<Double(Int32.max) else{
            throw WorkError("The TI3’s spectral range or band count is missing or invalid. Restore the original spectral data.")
        }
        let expected=Set((0..<count).map{band -> String in
            let nm=Int(first+Double(band)/Double(count-1)*(last-first)+0.5)
            return String(format:"SPEC_%03d",nm)
        })
        guard expected.count==count,expected==Set(spectral.map{table.fields[$0]}),table.rows.allSatisfy({table.values($0,spectral) != nil}) else{
            throw WorkError("The TI3’s spectral columns or values do not match its wavelength range.")
        }
        return count
    }
    private struct ScanConditions {
        let model:String?,standard:String?,bands:Int,first:Double,last:Double
        static func reader(_ text:String)->String? {
            guard let family=InstrumentDriver.family(text) else{return nil}
            let name=text.lowercased().filter{$0.isLetter || $0.isNumber}
            if family=="i1pro",name.contains("i1pro2") || name.contains("es2000") {return "i1pro2"}
            if family=="ss",name.contains("spectroscan") {return name.contains("spectroscant") ? "spectroscant":"spectroscan"}
            return family
        }
        init(_ table:WorkTable)throws {
            guard table.kind=="CTI3",table.comparisonBasis=="D50 / 1931_2" else{
                throw WorkError("chartread requires reflective D50 readings with a 2° observer. Check the measurement file and its white point.")
            }
            try table.require(.standard)
            model=table.metadata["TARGET_INSTRUMENT"].flatMap(Self.reader)
            standard=table.metadata["DEVCALSTD"]?.uppercased()
            bands=try ChartAcquisition.checkedBands(table)
            first=table.metadata["SPECTRAL_START_NM"].flatMap(Double.init) ?? 0
            last=table.metadata["SPECTRAL_END_NM"].flatMap(Double.init) ?? 0
        }
        func checkReader(_ current:String?)throws {
            if let model,let current,model != current {
                throw WorkError("The reader differs from the instrument recorded in the earlier TI3. Reconnect the original reader or start a new chart reading.")
            }
        }
        func checkContinuation(_ current:Self)throws->String {
            // chartread -r keeps earlier rows under one new instrument and calibration header
            try checkReader(current.model)
            if let standard,let next=current.standard,standard != next {
                throw WorkError("The calibration standard changed from \(standard) to \(next). Start a new chart reading or restore the original calibration standard.")
            }
            // chartread 3.5.0 allows wavelength endpoints to differ by at most 0.01 nm
            guard bands==current.bands,bands==0 || (abs(first-current.first)<=0.01 && abs(last-current.last)<=0.01) else{
                throw WorkError("The spectral bands changed. Restore the original instrument and resolution or start a new chart reading.")
            }
            if model==nil || current.model==nil || (standard==nil) != (current.standard==nil) {
                return " The reader or calibration standard is unverified across this scan."
            }
            return ""
        }
    }
    private let priorConditions:ScanConditions?
    private let builtInFilter:Bool
    let supportsReverse:Bool
    init(target targetURL:URL,readings:URL?,mode:String,job:PrintJobSnapshot?,previous:AcquisitionAttempt?,folder:URL,port:Int?=nil,simulating:SimulatedInstrument?=nil,device:String?=nil,priorMode:String?=nil)throws {
        guard let choice=([(Self.native,"")]+Self.modes).first(where:{$0.0==mode || (!$0.1.isEmpty && $0.1==mode)}) else{throw WorkError("Select a supported reflective measurement condition.")}
        guard let chart=try WorkTable.read(targetURL,indexOnly:simulating==nil).first,chart.fields.contains("SAMPLE_LOC") else{throw WorkError("Choose a TI2 chart file with strip locations.")}
        _=try ProjectChart(file:WorkFile(id:UUID(),path:targetURL.lastPathComponent,digest:chart.sourceDigest),chart:chart)
        try PrintedPatchLayout.requireReadableLabels(chart)
        guard job.map({$0.targetSHA256==chart.sourceDigest}) ?? true else{throw WorkError("This print job belongs to another chart.")}
        if let previous {
            guard previous.usable,previous.targetSHA256==chart.sourceDigest,(previous.mode==choice.0 || previous.mode==Self.native && priorMode==choice.0),
                  previous.printJobID==job?.id else{throw WorkError("To resume, select the same chart, print job, and measurement condition.")}
        }
        let fm=FileManager.default
        var priorSHA:String?,prior:WorkTable?
        if let readings {
            guard let table=try WorkTable.read(readings).first else{throw WorkError("The previous TI3 file contains no readings.")}
            try ProjectChart.check(table,against:chart)
            guard ChartMatch.assess(table,chart).comparedLocations else{throw WorkError("The previous reading’s strip locations must match this chart.")}
            // A mixed resume would lose row provenance when chartread -r replaces ORIGINATOR
            guard table.simulated==(simulating != nil) else{throw WorkError(SimulatedInstrument.mismatch(table.simulated))}
            let conditions=try ScanConditions(table)
            try conditions.checkReader((simulating?.name ?? device).flatMap(ScanConditions.reader))
            priorConditions=conditions
            if !Self.filterMatches(table,choice.0),let filter=table.metadata["INSTRUMENT_FILTER"] {
                throw WorkError("The earlier instrument filter was \(filter). Resume with the same filter or start a new chart reading.")
            }
            let resolvingDefault=previous?.mode==Self.native && choice.0 != Self.native
            guard !resolvingDefault || Self.declaredMode(table)==choice.0,
                  Self.declaredModes(table).allSatisfy({$0==choice.0}),priorMode.map({$0==choice.0}) ?? true,
                  previous.map({$0.rawSHA256==table.sourceDigest}) ?? true else{throw WorkError("The readings or measurement condition changed. Select the original reading and condition.")}
            priorSHA=table.sourceDigest;prior=table
        }else{
            if previous != nil {throw WorkError("To resume, select the original TI3 file from the previous reading.")}
            priorConditions=nil
        }
        let capability=InstrumentCapabilities(device:device,simulation:simulating,chart:chart,prior:prior)
        builtInFilter=capability.hasBuiltInFilter(for:choice.0,continuing:prior)
        if (device != nil || simulating != nil),!capability.conditions.contains(choice.0),!builtInFilter {
            if choice.0=="M3" {throw WorkError(InstrumentCapabilities.m3Unavailable)}
            throw WorkError("This reader cannot select \(choice.0). Use its default for a new chart reading, or reconnect the original reader.")
        }
        if simulating != nil {
            guard let xyz=chart.indices(xyzFields),chart.rows.allSatisfy({chart.values($0,xyz) != nil}) else{
                throw WorkError("The simulated reader uses the chart’s expected XYZ values. Choose a TI2 with XYZ values for every patch, or turn off simulation to measure this chart.")
            }
        }
        supportsReverse=capability.supportsReverse && chart.metadata["RANDOM_START"] != nil
        self.mode=choice.0;self.job=job;self.folder=folder;target=chart;previousSHA=priorSHA;self.simulating=simulating
        sessionID=previous?.sessionID ?? previous?.id ?? id;parentAttemptID=previous?.id
        let filter=choice.1.isEmpty || builtInFilter ? []:[choice.1]
        arguments=["-v"]+(port.map{["-c",String($0)]} ?? [])+(readings==nil ? []:["-r"])+filter+["session"]
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        let input=folder.appendingPathComponent("session.ti2");try fm.copyItem(at:targetURL,to:input)
        // A copy keeps the Finder lock, which would block chartread and removal of this folder
        try fm.setAttributes([.immutable:false],ofItemAtPath:input.path)
        guard try OpenWork.stream(input).digest==chart.sourceDigest else{throw WorkError("The chart changed as the scan started. Check the file and try again.")}
        if let readings {
            // A symlink here would let chartread overwrite the original session.ti3
            try fm.copyItem(at:readings.resolvingSymlinksInPath(),to:raw)
            try fm.setAttributes([.immutable:false],ofItemAtPath:raw.path)
            guard ProjectFolderExport.regularMember(raw,in:folder),try OpenWork.stream(raw).digest==priorSHA else{throw WorkError("The saved readings changed as the scan resumed. Check the file and try again.")}
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:raw.path)
        }
        try Data(("chartread "+arguments.joined(separator:" ")+"\n").utf8).write(to:log,options:.withoutOverwriting)
    }
    func finish(status:Int32,cancelled:Bool=false,signal:Bool=false)throws->AcquisitionAttempt {
        var outcome=AcquisitionAttempt.Outcome.interrupted,rows=0,bands=0,digest:String?,simulated:Bool?
        var explanation="The instrument saved no readings. Check its connection and start a new chart reading."
        if FileManager.default.fileExists(atPath:raw.path){
            digest=try OpenWork.stream(raw).digest
            if digest==previousSHA {rows=try WorkTable.read(raw).first?.rows.count ?? 0;outcome = .unchanged;explanation="The previous reading is unchanged."}
            else {
                do {
                    guard let table=try WorkTable.read(raw).first else{throw WorkError("The TI3 file contains no readings.")}
                    try ProjectChart.check(table,against:target)
                    simulated=table.simulated || simulating != nil
                    guard ChartMatch.assess(table,target).comparedLocations else{throw WorkError("The strip locations in the reading don’t match the chart.")}
                    let reported=Self.declaredModes(table)
                    guard reported.count<=1 else{throw WorkError("The instrument reported conflicting measurement conditions. Check its filter and repeat the scan.")}
                    if let requested=mode==Self.native ? reported.first:mode,!Self.filterMatches(table,requested),let filter=table.metadata["INSTRUMENT_FILTER"] {
                        throw WorkError("The reported instrument filter \(filter) conflicts with \(requested). Check the filter and repeat the scan.")
                    }
                    if let measured=reported.first,measured != mode,mode != Self.native{throw WorkError("The instrument reported "+measured+", but the scan was set to "+mode+".")}
                    if builtInFilter,!InstrumentCapabilities.reportsUVCut(table) {
                        throw WorkError("The earlier rows were read through a built-in UV-cut filter, but this reader did not report one. Reconnect the original reader or start a new chart reading.")
                    }
                    let conditions=try ScanConditions(table)
                    let note=try priorConditions?.checkContinuation(conditions) ?? ""
                    rows=table.rows.count;bands=conditions.bands
                    outcome=rows==target.rows.count && status==0 ? .complete:.partial
                    explanation="\(rows) of \(target.rows.count) "+(target.rows.count==1 ? "patch":"patches")+" · \(bands) "+(bands==1 ? "spectral band.":"spectral bands.")
                    explanation+=note
                }catch{outcome = .invalid;rows=0;bands=0;explanation="Couldn’t use the chartread measurements. "+failureDetail(error)+" Review the scan log before rescanning."}
            }
        }
        if !cancelled,outcome == .unchanged || outcome == .interrupted || (outcome == .partial && status != 0) {
            let tail=(try? Data(contentsOf:log,options:.mappedIfSafe).suffix(4096)) ?? Data()
            let output=String(decoding:tail,as:UTF8.self)
            let lines=output.split(whereSeparator:\.isNewline).filter{!$0.hasPrefix("chartread -v") && !$0.hasPrefix("chartread exit status")}
            let reason=lines.suffix(4).last{line in
                // A successful pause can leave “<esc> to abort” in the last patch prompt
                let message=line.lowercased().replacingOccurrences(of:"<esc> to abort,",with:"")
                    .replacingOccurrences(of:"or hit esc or q to abort:",with:"")
                return ["unable","error","failed","not supported","abort","stopped"].contains{message.contains($0)}
            }
            // chartread 3.5.0 can exit successfully after refusing the requested filter.
            if outcome != .partial,InstrumentCapabilities.rejectedM3(mode,output:output) {
                outcome = .interrupted
                explanation=InstrumentCapabilities.m3Unavailable+(previousSHA != nil ? " The previous reading is unchanged. Resume it only with M3.":" For an unpolarized scan, remove the polarizer and choose the matching condition.")
            }else if status != 0 || reason != nil {
                let stopped=signal ? "stopped by signal":"exited with status"
                let note=status<0 ? lines.joined(separator:" "):"chartread \(stopped) \(status)."+(reason.map{" "+String($0.prefix(500))} ?? "")
                if outcome == .partial {
                    explanation+=" "+note+" Check the saved patches. To resume, choose “Continue Reading” in Measure & review."
                }else{
                    outcome = .interrupted
                    explanation=note+(previousSHA != nil ? " The previous reading is unchanged.":"")+" Check the instrument console and retry."
                }
            }
        }
        var attempt=AcquisitionAttempt(id:id,date:started,targetSHA256:target.sourceDigest!,printJobID:job?.id,mode:mode,
            priorReadingsSHA256:previousSHA,rawSHA256:digest,outcome:outcome,observations:rows,expected:target.rows.count,
            spectralBands:bands,exitStatus:status,message:explanation)
        attempt.name=name;attempt.simulated=simulated
        attempt.sessionID=sessionID;attempt.parentAttemptID=parentAttemptID
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.prettyPrinted]
        try encoder.encode(attempt).write(to:receipt,options:.withoutOverwriting)
        return attempt
    }
}

extension WorkRecord {
    func requireCompletedScan(_ file:WorkFile,sha256:String?)throws {
        let partial:Bool
        if let linked=try Self.checkedAcquisition(for:file,among:[self],sha256:sha256){partial=linked.outcome == .partial}
        else {partial=sha256.map{AcquisitionAttempt.unfinishedHashes(acquisitionAttempts ?? []).contains($0)} ?? false}
        if partial{throw WorkError("The chart reading is incomplete. In Measure & review, choose “Continue Reading”. To leave a damaged row out, choose the matching patch reference in Build profile and click “Finish Measuring”.")}
    }
    func acquisition(for file:WorkFile)->AcquisitionAttempt? {
        acquisition(for:file,sha256:file.digest)
    }
    static func readingsTitle(_ file:WorkFile,among records:[WorkRecord])->String {
        if let copied=records.lazy.compactMap({$0.fileSources?[file.id.uuidString]?.path.last?.name}).first {return copied}
        guard let attempt=acquisition(for:file,among:records) else{return file.path}
        if let name=attempt.name {return name}
        let job=attempt.printJobID.flatMap{id in records.lazy.compactMap{$0.printJobs?.first{$0.id==id}}.first}
        return "Reading from "+attempt.date.formatted(date:.abbreviated,time:.shortened)+" · "
            + (job.map{$0.name+", printed "+$0.printed.formatted(date:.abbreviated,time:.shortened)} ?? "print job unknown")
    }
    func acquisition(for file:WorkFile,sha256:String?)->AcquisitionAttempt? {
        Self.acquisition(for:file,among:[self],sha256:sha256)
    }
    static func acquisition(for file:WorkFile,among records:[WorkRecord],sha256:String?=nil)->AcquisitionAttempt? {
        try? checkedAcquisition(for:file,among:records,sha256:sha256)
    }
    static func checkedAcquisition(for file:WorkFile,among records:[WorkRecord],sha256:String?=nil)throws->AcquisitionAttempt? {
        let hash=sha256 ?? file.digest
        let attempts=records.flatMap{$0.acquisitionAttempts ?? []}.filter(\.usable)
        var matches=attempts.filter{$0.rawFile==file.id}
        if matches.isEmpty {
            // Equal TI3 bytes can come from different prints, so a legacy receipt without a file ID needs a unique match
            guard let hash,!records.contains(where:{$0.fileSources?[file.id.uuidString]?.path.isEmpty==false}) else{return nil}
            matches=attempts.filter{$0.rawSHA256==hash}
            guard !matches.isEmpty,matches.allSatisfy({$0.rawFile==nil}),
                  Set(records.flatMap{$0.files}.filter{$0.digest==hash}.map(\.id))==[file.id] else{return nil}
        }
        guard let hit=matches.first else{return nil}
        let copies=attempts.filter{$0.rawFile==nil && $0.id==hit.id}
        guard hash==nil || hit.rawSHA256==hash,(matches+copies).allSatisfy({
            $0.id==hit.id && $0.rawSHA256==hit.rawSHA256 && $0.mode==hit.mode && $0.printJobID==hit.printJobID
            && $0.simulated==hit.simulated && $0.targetSHA256==hit.targetSHA256 && $0.outcome==hit.outcome
        }) else {
            throw WorkError("The saved reading records disagree. Check the original TI3 and its print history before using these readings.")
        }
        return hit
    }
    func measurementMode(of f:WorkFile?,table:WorkTable?)->String? {
        Self.measurementMode(of:f,table:table,among:[self])
    }
    static func measurementMode(of file:WorkFile?,table:WorkTable?,among records:[WorkRecord])->String? {
        try? checkedMode(of:file,table:table,among:records)
    }
    static func checkedMode(of file:WorkFile?,table:WorkTable?,among records:[WorkRecord],recorded:String?=nil)throws->String? {
        var modes=table.map(ChartAcquisition.declaredModes) ?? []
        if let recorded {modes.insert(recorded)}
        if let file {
            let key=file.id.uuidString
            for record in records {
                if let mode=record.fileSources?[key]?.mode {modes.insert(mode)}
                if let mode=record.joinedCuts?[key]?.mode {modes.insert(mode)}
                if let mode=record.roundMerges?[key]?.mode {modes.insert(mode)}
            }
            if let attempt=try checkedAcquisition(for:file,among:records) {modes.insert(attempt.mode)}
            if let known=file.readingInfo?.mode {modes.insert(known)}
        }
        // A native filter request alone cannot resolve conflicting evidence about the actual mode
        modes.remove(ChartAcquisition.native)
        guard modes.count<=1 else{throw WorkError("The saved measurement condition conflicts with the readings. Check the TI3 or start a new chart reading.")}
        guard let mode=modes.first,ChartAcquisition.modes.contains(where:{$0.0==mode}) else{return nil}
        if let table,!ChartAcquisition.filterMatches(table,mode) {
            throw WorkError("The TI3’s instrument filter conflicts with \(mode). Check the original measurements.")
        }
        return mode
    }
    func requireResumable(_ file:WorkFile)throws {
        var pending=[file.id],checked=Set<UUID>()
        while let id=pending.popLast() {
            guard checked.insert(id).inserted else{continue}
            if let input=id==file.id ? file:files.first(where:{$0.id==id}) {
                if isComparisonEvidence(input) {
                    throw WorkError("This file records a drift comparison. Start a new chart reading or select the original readings.")
                }
                if let prior=try Self.checkedAcquisition(for:input,among:[self])?.priorFileID {pending.append(prior)}
            } else {
                for attempt in acquisitionAttempts ?? [] where attempt.usable && attempt.rawFile==id {
                    if let prior=attempt.priorFileID {pending.append(prior)}
                }
            }
            if fileSources?[id.uuidString]?.comparisonOnly==true {
                throw WorkError("These readings include another print setup. Use them for comparison only or start a new chart reading.")
            }
        }
    }
    func resumeMode(for file:WorkFile,table:WorkTable)throws->String {
        try requireResumable(file)
        return try Self.checkedMode(of:file,table:table,among:[self]) ?? ChartAcquisition.native
    }
}

extension OpenWork {
    mutating func retain(_ attempt:AcquisitionAttempt,acquisition:ChartAcquisition,target:WorkFile,prior:WorkFile?)throws->WorkFile {
        if let prior {try record.requireResumable(prior)}
        let prefix="Acquisitions/"+attempt.id.uuidString+"/"
        var saved=attempt
        saved.priorFileID=prior?.id
        let transcript=add(acquisition.log,path:prefix+"chartread.log"),receipt=add(acquisition.receipt,path:prefix+"acquisition.json")
        saved.transcript=transcript.id;saved.receipt=receipt.id
        let dependencies=[target,prior,transcript,receipt].compactMap{$0}
        var selected=receipt
        if attempt.outcome == .unchanged || (attempt.outcome == .interrupted && attempt.rawSHA256==attempt.priorReadingsSHA256) {saved.rawFile=prior?.id}
        else if let hash=attempt.rawSHA256 {
            let path=prefix+(attempt.usable ? (attempt.name ?? "raw")+".ti3":"unaccepted-raw.bin")
            var raw=add(acquisition.raw,path:path);raw.digest=hash
            raw.verificationOnly=prior?.verificationOnly
            raw.requiredPatchRoles=prior?.requiredPatchRoles
            if let index=record.files.firstIndex(where:{$0.id==raw.id}){record.files[index]=raw}
            saved.rawFile=raw.id;depend(raw,on:dependencies);selected=raw
            if attempt.usable {
                record.targets[raw.id.uuidString]=target.id.uuidString
                preservePatchRoles(for:raw)
                selected=record.files.first{$0.id==raw.id} ?? raw
            }
        }
        depend(receipt,on:[target,prior,transcript].compactMap{$0})
        record.acquisitionAttempts=(record.acquisitionAttempts ?? [])+[saved]
        if let job=acquisition.job,record.printJobs?.contains(where:{$0.id==job.id}) != true {record.printJobs=(record.printJobs ?? [])+[job]}
        struct Receipt:Codable {let attempt:AcquisitionAttempt,printedJob:PrintJobSnapshot?}
        let enc=JSONEncoder();enc.outputFormatting=[.sortedKeys,.prettyPrinted]
        try enc.encode(Receipt(attempt:saved,printedJob:acquisition.job)).write(to:acquisition.receipt,options:.atomic)
        return selected
    }
}
