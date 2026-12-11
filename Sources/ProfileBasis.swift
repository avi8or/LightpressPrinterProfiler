import Foundation
import CryptoKit
import simd

/// The light and observer colprof computed a profile's CIE values under from spectral readings. A revision built
/// before this was recorded, or from readings without spectra, is D50 · 2°, the ICC standard.
struct ProfileBasis:Codable,Equatable {
    /// One of `lights`, or the measured light's file name when `light` holds its spectrum.
    var illuminant:String
    var observer:String
    var light:Data?
    var observerFile:Data?
    var fwa:String?,fwaFile:Data?
    static let standard=ProfileBasis(illuminant:"D50",observer:"1931_2")
    /// Named exactly as colprof 3.5.0's usage lists them for -i and -o.
    static let lights=["D50","D65","A","F5","F8","F10"]
    static let observers=["1931_2","1964_10","2015_2","2015_10"]
    var label:String {illuminant+" · "+(["1931_2":"2°","1964_10":"10°","2015_2":"2015 2°","2015_10":"2015 10°"][observer] ?? observer)+(fwa.map{" · FWA "+$0} ?? "")}
}

extension WorkRecord {
    func recordedBasis(of profile:WorkFile)->ProfileBasis? {
        candidateFits?[profile.id.uuidString]?.basis ?? profileBases?[profile.id.uuidString]
    }
}

extension OpenWork {
    func basis(of profile:WorkFile)->ProfileBasis {record.recordedBasis(of:profile) ?? .standard}
    /// The readings as `profile` predicts them, under the light and observer it was built for, with the columns to read.
    /// A mapping the user set applies only to the readings as recorded; computed readings are read by their standard columns.
    func measured(_ evidence:WorkFile,table:WorkTable,index:Int,mapping:ColumnMap,for profile:WorkFile)throws->(table:WorkTable,mapping:ColumnMap,basis:ProfileBasis) {
        let wanted=basis(of:profile)
        if (try? table.require(wanted)) != nil {return (table,mapping,wanted)}
        guard index==0 || !CandidateBuild.spectral(table) else{
            throw WorkError("These readings are table \(index+1) of their file, and spec2cie computes only a file’s first table, so they cannot be computed under \(wanted.label), the light and observer this profile was built for. No ΔE00 is shown.")
        }
        let computed=try table.under(wanted,bytes:Data(contentsOf:url(evidence)))
        guard let map=ColumnMap.standard(computed) else{throw WorkError("spec2cie’s output holds no Lab or XYZ columns.")}
        return (computed,map,wanted)
    }
}

extension WorkTable {
    /// The recorded color basis, independent of the instrument's M filter. Relative XYZ whites may use Y=1 or Y=100.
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
        let observer=metadata["OBSERVER"] ?? metadata["OBSERVER_NAME"] ?? "1931_2"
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
        ["DISPLAY","EMISSIVE"].contains(metadata["DEVICE_CLASS"]?.uppercased() ?? "") || metadata["LUMINANCE_XYZ_CDM2"] != nil || metadata["MEASUREMENT_TYPE"]?.uppercased().contains("EMISS") == true
    }
    /// Readings as recorded (`basis` nil) are D50 · 2° unless their header declares another white: a file without the
    /// key is D50 (ti3_format.html). spec2cie -o alone writes no header, so an observer changed outside the app is not seen.
    func require(_ basis:ProfileBasis)throws {
        if self.basis==basis {return}
        let declared=simd_reduce_max(abs(SwatchWhite.reference(for:self).xyz-SwatchWhite.d50.xyz))>0.001
        if basis == .standard && !declared && comparisonBasis=="D50 / 1931_2" {return}
        if declared {
            let white=metadata["ILLUMINANT_WHITE_POINT_XYZ"] ?? metadata["APPROX_WHITE_POINT"] ?? ""
            throw WorkError("These readings declare a white point of \(white), not D50. The profile’s predictions are \(basis.label), so no ΔE00 is shown.")
        }
        throw WorkError("These readings hold no spectra, so they cannot be computed under \(basis.label), the light and observer this profile was built for. No ΔE00 is shown.")
    }
    /// These readings under `basis`: themselves when they already are, else computed from their spectra by the
    /// installed spec2cie. `bytes` is the whole file this table is the first of, since spec2cie converts only that one.
    /// The result is cached by the file's digest, so a basis costs one launch per file.
    func under(_ basis:ProfileBasis,bytes:Data)throws->WorkTable {
        do{try require(basis);return self}catch{
            guard CandidateBuild.spectral(self) else{throw error}
        }
        func digest(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
        let source=digest(bytes)
        guard sourceDigest==nil || sourceDigest==source else{throw WorkError("The spectral readings changed since they were opened. Reopen the file before comparing it.")}
        let fm=FileManager.default,folder=fm.temporaryDirectory.appendingPathComponent("Lightpress Printer Profiler readings basis v2")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let light=basis.light.map{(data:$0,name:digest($0))}
        let observer=basis.observerFile.map{(data:$0,name:digest($0))}
        let fwa=basis.fwaFile.map{(data:$0,name:digest($0))}
        let condition=[light?.name ?? basis.illuminant,observer?.name ?? basis.observer,fwa?.name ?? basis.fwa ?? ""].joined(separator:"/")
        let cached=folder.appendingPathComponent(source+"-"+digest(Data(condition.utf8))+".ti3")
        if !fm.fileExists(atPath:cached.path) {
            let input=folder.appendingPathComponent(source+".ti3"),partial=folder.appendingPathComponent("partial-"+UUID().uuidString+".ti3")
            defer{try? fm.removeItem(at:partial)}
            try bytes.write(to:input,options:.atomic)
            if let light {try light.data.write(to:folder.appendingPathComponent(light.name+".sp"),options:.atomic)}
            if let observer {try observer.data.write(to:folder.appendingPathComponent(observer.name+".cmf"),options:.atomic)}
            if let fwa {try fwa.data.write(to:folder.appendingPathComponent(fwa.name+".sp"),options:.atomic)}
            let task=Process(),pipe=Pipe()
            task.executableURL=try argyllTool("spec2cie");task.currentDirectoryURL=folder
            let compensation=fwa.map{["-f"+$0.name+".sp"]} ?? basis.fwa.map{["-f"+($0=="Instrument" ? "":$0)]} ?? []
            task.arguments=compensation+["-i",light.map{$0.name+".sp"} ?? basis.illuminant,"-o",observer.map{$0.name+".cmf"} ?? basis.observer,input.lastPathComponent,partial.lastPathComponent]
            task.standardOutput=pipe;task.standardError=pipe
            try task.run();let output=pipe.fileHandleForReading.readDataToEndOfFile();task.waitUntilExit()
            guard task.terminationStatus==0 else{throw WorkError("spec2cie could not compute these readings under \(basis.label): "+String(decoding:output,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines))}
            try publishConversion(partial,to:cached)
        }
        var table=try convertedTable(cached)
        if simulated {table.metadata["ORIGINATOR"]=metadata["ORIGINATOR"]}
        table.basis=basis;table.sourceDigest=sourceDigest
        return table
    }
    private func convertedTable(_ file:URL)throws->WorkTable {
        guard let converted=try WorkTable.read(file).first,converted.rows.count==rows.count,ColumnMap.standard(converted) != nil else {
            throw WorkError("Incomplete converted readings in "+file.lastPathComponent+".")
        }
        return converted
    }
    func publishConversion(_ completed:URL,to cached:URL)throws {
        _=try convertedTable(completed)
        do {try FileManager.default.linkItem(at:completed,to:cached)}
        catch let error as NSError where error.domain==NSCocoaErrorDomain && error.code==NSFileWriteFileExistsError {
            _=try convertedTable(cached)
        }
    }
}
