import Foundation
import CryptoKit
import simd

struct ProfileBasis:Codable,Hashable {
    /// Argyll illuminant code or the display filename of the spectrum stored in `light`
    var illuminant:String
    var observer:String
    var light:Data?
    var observerFile:Data?
    var fwa:String?,fwaFile:Data?
    static let standard=ProfileBasis(illuminant:"D50",observer:"1931_2")
    var observerLabel:String {["1931_2":"2°","1964_10":"10°","2015_2":"2015 2°","2015_10":"2015 10°"][observer] ?? observer}
    var label:String {illuminant+" · "+observerLabel+(fwa.map{" · FWA "+$0} ?? "")}
}

struct ProjectBasisPreference {
    let load:()throws->ProfileProject?
    let write:(ProfileProject)throws->Void
    let saved:(ProfileProject)->Void

    func update(_ basis:ProfileBasis,for owner:UUID)throws {
        guard var project=try load(),project.id==owner else{throw WorkError("The original project is no longer open.")}
        guard project.buildBasis != basis else{return}
        project.buildBasis=basis
        try write(project)
        saved(project)
    }
}

extension WorkRecord {
    func recordedBasis(of profile:WorkFile)->ProfileBasis? {
        candidateFits?[profile.id.uuidString]?.basis ?? profileBases?[profile.id.uuidString]
    }
}

extension OpenWork {
    func basis(of profile:WorkFile)->ProfileBasis {record.recordedBasis(of:profile) ?? .standard}
    /// User mappings apply to the original table. Converted tables use spec2cie’s standard columns.
    func measured(_ evidence:WorkFile,table:WorkTable,index:Int,mapping:ColumnMap,for profile:WorkFile,job:TaskJournal?=nil,progress:Progress?=nil)throws->(table:WorkTable,mapping:ColumnMap,basis:ProfileBasis) {
        if (progress ?? job?.cancellation)?.isCancelled==true {throw CancellationError()}
        try requireJoinedSources(evidence,measured:mapping.measured)
        let wanted=basis(of:profile)
        let fit=record.candidateFits?[profile.id.uuidString]
        let recalculate=fit?.usedSpectra==true && CandidateBuild.spectral(table)
        if !recalculate,(try? table.require(wanted)) != nil {
            job?.phase("Using recorded color measurements · "+wanted.label)
            return (table,mapping,wanted)
        }
        guard index==0 || !CandidateBuild.spectral(table) else{
            throw WorkError("No ΔE00 is available for table \(index+1). To recalculate its readings for \(wanted.label), save a copy with that table first. ArgyllCMS reads only the first table for this conversion.")
        }
        var paper:WorkTable?
        var mode=record.measurementMode(of:evidence,table:table)
        if wanted.fwa != nil,let fit {
            let dependencies=record.files.first{$0.id==evidence.id}?.dependencies ?? evidence.dependencies ?? []
            if [fit.source,fit.actual,fit.unaveraged].contains(evidence.id) || dependencies.contains(fit.source) {
                mode=mode ?? fit.measurementMode
                if evidence.id != fit.actual {
                    guard let file=record.files.first(where:{$0.id==fit.actual}),let fitting=try WorkTable.read(url(file)).first,
                          file.digest.map({$0==fitting.sourceDigest}) ?? true else{
                        throw WorkError("Restore the readings used to compute this profile’s paper white.")
                    }
                    paper=fitting
                }
            }
        }
        let computed=try table.under(wanted,bytes:Data(contentsOf:url(evidence)),recalculate:recalculate,paper:paper,mode:mode,job:job,progress:progress)
        guard let map=ColumnMap.standard(computed) else{throw WorkError("ArgyllCMS returned no Lab or XYZ columns.")}
        return (computed,map,wanted)
    }
}

extension WorkTable {
    /// Relative XYZ whites may use Y = 1 or 100. The acquisition filter is tracked separately.
    var comparisonBasis:String? {
        guard !explicitlyEmissive else{return nil}
        if let basis {
            let light=basis.light.map{SHA256.hash(data:$0).map{String(format:"%02x",$0)}.joined()} ?? basis.illuminant.uppercased()
            let observer=basis.observerFile.map{SHA256.hash(data:$0).map{String(format:"%02x",$0)}.joined()} ?? basis.observer
            let compensation=basis.fwaFile.map{SHA256.hash(data:$0).map{String(format:"%02x",$0)}.joined()} ?? basis.fwa
            return light+" / "+observer+(compensation.map{" / FWA "+$0} ?? "")
        }
        let declaredLight=(metadata["ILLUMINANT"] ?? metadata["ILLUMINANT_NAME"])?.uppercased()
        let light=declaredLight ?? "D50"
        let recorded=metadata["OBSERVER"] ?? metadata["OBSERVER_NAME"] ?? "1931_2"
        let observer:String
        switch recorded.uppercased().filter({$0.isLetter || $0.isNumber}) {
        case "2","2DEG","2DEGREE","2DEGREES","1931","CIE1931","19312","CIE19312":observer="1931_2"
        case "10","10DEG","10DEGREE","10DEGREES","1964","CIE1964","196410","CIE196410":observer="1964_10"
        default:observer=recorded
        }
        let name=light+" / "+observer
        guard let raw=metadata["ILLUMINANT_WHITE_POINT_XYZ"] else{return name}
        let fields=raw.split(whereSeparator:\.isWhitespace)
        let values=fields.compactMap{Double($0)}
        guard fields.count==3,values.count==3,values.allSatisfy({$0.isFinite && $0>0}) else{return nil}
        let x=values[0]/values[1],z=values[2]/values[1]
        guard x.isFinite,z.isFinite else{return nil}
        for (label,white) in [("D50",SwatchWhite.d50),("D65",SwatchWhite.d65)] {
            if abs(x-white.xyz.x)<=0.001 && abs(z-white.xyz.z)<=0.001 {
                if let declaredLight,["D50","D65"].contains(declaredLight),declaredLight != label{return nil}
                return (declaredLight ?? label)+" / "+observer
            }
        }
        return (declaredLight ?? "Recorded white")+" / "+observer+String(format:" / white %.5f 1 %.5f",x,z)
    }
    var explicitlyEmissive:Bool {
        ["DISPLAY","EMISSIVE","EMISINPUT","INPUT"].contains(metadata["DEVICE_CLASS"]?.uppercased() ?? "") || metadata["LUMINANCE_XYZ_CDM2"] != nil || metadata["MEASUREMENT_TYPE"]?.uppercased().contains("EMISS") == true
    }
    /// Unmarked readings default to D50 and 2° even when an external spec2cie observer override left no record
    func require(_ basis:ProfileBasis)throws {
        guard !explicitlyEmissive else{throw WorkError("Choose reflective printer measurements. Display, camera and scanner readings cannot check a printer profile.")}
        if self.basis==basis {return}
        let declared=simd_reduce_max(abs(SwatchWhite.reference(for:self).xyz-SwatchWhite.d50.xyz))>0.001
        if basis == .standard && !declared && comparisonBasis=="D50 / 1931_2" {return}
        if declared {
            let white=metadata["ILLUMINANT_WHITE_POINT_XYZ"] ?? metadata["APPROX_WHITE_POINT"] ?? ""
            throw WorkError("These readings specify a white point of \(white) instead of D50. The profile uses \(basis.label). The white points must match to show ΔE00.")
        }
        throw WorkError("To calculate ΔE00 for \(basis.label), choose readings with spectral data. These readings have none.")
    }
    func measurementSourceLabel(_ mapping:ColumnMap)->String {
        if basis != nil {
            let warning=recordedDisagreement.map{String(format:" · differs from recorded values by up to %.2f ΔE00",$0)} ?? ""
            return "Recalculated from spectra"+warning
        }
        return mapping.xyz ? "Recorded XYZ":"Recorded Lab"
    }
    private func whiteRows()throws->[[String]] {
        guard let channels=PrinterChannels(self),let map=ColumnMap.standard(self) else{throw WorkError("No printer device values for paper white.")}
        let white=rows.filter{row in values(row,map.device).map{channels.isDeviceWhite($0.map{$0/100})} ?? false}
        guard !white.isEmpty else{throw WorkError("Whitener compensation needs a measured paper white from this print. Include it with the readings.")}
        return white
    }
    // Without paper white, spec2cie substitutes the maximum of each band from the subset
    private func conversionInput(paper:WorkTable)throws->(data:Data,extra:Int) {
        guard let map=ColumnMap.standard(self),PrinterChannels(self)==PrinterChannels(paper),
              ["TARGET_INSTRUMENT","SPECTRAL_BANDS","SPECTRAL_START_NM","SPECTRAL_END_NM","SPECTRAL_NORM"].allSatisfy({metadata[$0]==paper.metadata[$0]}),
              let columns=paper.indices(fields) else{
            throw WorkError("The fitting and check spectra do not share the same instrument, sampling and fields.")
        }
        let whites=try paper.whiteRows()
        var lines=["CTI3"]
        for key in metadata.keys.sorted() where !["NUMBER_OF_FIELDS","NUMBER_OF_SETS"].contains(key) {
            lines.append(key+" "+Self.cgatsValue(metadata[key]!))
        }
        lines+=["NUMBER_OF_FIELDS \(fields.count)","BEGIN_DATA_FORMAT",fields.map{Self.cgatsValue($0)}.joined(separator:" "),"END_DATA_FORMAT","NUMBER_OF_SETS \(rows.count+whites.count)","BEGIN_DATA"]
        // Here device values only identify paper, so a neutral placeholder keeps check whites out of the fitting mean
        for var row in rows {
            for channel in map.device {row[channel]="50.0"}
            lines.append(cgatsRow(row))
        }
        for row in whites {lines.append(cgatsRow(columns.map{row[$0]}))}
        return (Data((lines+["END_DATA",""]).joined(separator:"\n").utf8),whites.count)
    }
    /// Supply the complete source file with this table first because spec2cie converts only the first table
    func under(_ basis:ProfileBasis,bytes:Data,recalculate:Bool=false,paper:WorkTable?=nil,mode:String?=nil,cacheFolder:URL?=nil,job:TaskJournal?=nil,progress:Progress?=nil)throws->WorkTable {
        let cancellation=progress ?? job?.cancellation
        if cancellation?.isCancelled==true {throw CancellationError()}
        guard !explicitlyEmissive else{throw WorkError("Choose reflective printer readings to calculate a printer check.")}
        do{try require(basis);if !recalculate || !CandidateBuild.spectral(self){return self}}catch{
            guard CandidateBuild.spectral(self) else{throw error}
        }
        func digest(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
        guard sourceDigest==nil || sourceDigest==digest(bytes) else{throw WorkError("The spectral readings changed since they were opened. Reopen the file before comparing it.")}
        var inputData=bytes,extra=0
        if basis.fwa != nil || basis.fwaFile != nil {
            if let reason=fwaRestriction(mode:mode){throw WorkError(reason)}
            if let paper {(inputData,extra)=try conversionInput(paper:paper)}
            else{_=try whiteRows()}
        }
        let source=digest(inputData)
        let fm=FileManager.default,folder=cacheFolder ??
            (verificationPreferences?.deletingLastPathComponent() ?? fm.temporaryDirectory).appendingPathComponent("Lightpress Printer Profiler readings basis v2")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let light=basis.light.map{(data:$0,name:digest($0))}
        let observer=basis.observerFile.map{(data:$0,name:digest($0))}
        let fwa=basis.fwaFile.map{(data:$0,name:digest($0))}
        let tool=(try? argyllTool("spec2cie"))?.resolvingSymlinksInPath()
        let built=(try? tool?.resourceValues(forKeys:[.contentModificationDateKey]))?.contentModificationDate
        let condition=[light?.name ?? basis.illuminant,observer?.name ?? basis.observer,fwa?.name ?? basis.fwa ?? "",
                       tool?.path ?? "",built.map{String($0.timeIntervalSinceReferenceDate)} ?? ""].joined(separator:"/")
        let cached=folder.appendingPathComponent(source+"-"+digest(Data(condition.utf8))+".ti3")
        if !fm.fileExists(atPath:cached.path) {
            let input=folder.appendingPathComponent(source+".ti3"),partial=folder.appendingPathComponent("partial-"+UUID().uuidString+".ti3")
            defer{try? fm.removeItem(at:partial)}
            try inputData.write(to:input,options:.atomic)
            if let light {try light.data.write(to:folder.appendingPathComponent(light.name+".sp"),options:.atomic)}
            if let observer {try observer.data.write(to:folder.appendingPathComponent(observer.name+".cmf"),options:.atomic)}
            if let fwa {try fwa.data.write(to:folder.appendingPathComponent(fwa.name+".sp"),options:.atomic)}
            job?.phase("Converting spectral readings · "+basis.label)
            let compensation=fwa.map{["-f"+$0.name+".sp"]} ?? basis.fwa.map{["-f"+($0=="Instrument" ? "":$0)]} ?? []
            let args=compensation+["-i",light.map{$0.name+".sp"} ?? basis.illuminant,"-o",observer.map{$0.name+".cmf"} ?? basis.observer,input.lastPathComponent,partial.lastPathComponent]
            do{_=try runLayoutTool(argyllTool("spec2cie"),in:folder,arguments:args,progress:cancellation,transcript:job?.append)}
            catch is CancellationError {throw CancellationError()}
            catch{throw WorkError("Couldn’t convert the spectral readings under \(basis.label). "+failureDetail(error))}
            try publishConversion(partial,to:cached,extra:extra)
        }else{job?.phase("Reusing spectral conversion · "+basis.label)}
        var table=try convertedTable(cached,extra:extra)
        table.rows.removeLast(extra)
        if let raw=ColumnMap.standard(self),let converted=ColumnMap.standard(table) {
            for i in rows.indices {
                for (a,b) in zip(raw.device,converted.device){table.rows[i][b]=rows[i][a]}
            }
            if (try? require(basis)) != nil {
                let stored=try raw.samples(self),computed=try converted.samples(table)
                if let maximum=zip(stored,computed).map({workDE00($0.lab,$1.lab)}).max(),maximum>=1 {
                    table.recordedDisagreement=maximum
                }
            }
        }
        if simulated {table.metadata["ORIGINATOR"]=metadata["ORIGINATOR"]}
        table.basis=basis;table.sourceDigest=sourceDigest
        return table
    }
    private func convertedTable(_ file:URL,extra:Int)throws->WorkTable {
        guard let converted=try WorkTable.read(file).first,converted.rows.count==rows.count+extra,ColumnMap.standard(converted) != nil else {
            throw WorkError("Incomplete converted readings in "+file.lastPathComponent+".")
        }
        return converted
    }
    func publishConversion(_ completed:URL,to cached:URL,extra:Int=0)throws {
        _=try convertedTable(completed,extra:extra)
        do {try FileManager.default.linkItem(at:completed,to:cached)}
        catch let error as NSError where error.domain==NSCocoaErrorDomain && error.code==NSFileWriteFileExistsError {
            _=try convertedTable(cached,extra:extra)
        }
    }
}
