import Foundation
import CryptoKit

struct PresetInputIssue:LocalizedError {
    let key:String,name:String
    let changed:Bool
    var errorDescription:String? {
        let reason=changed ? "has changed":"is missing"
        return "“\(name)” \(reason). Locate the original file to continue. Your current draft will stay unchanged until every file has been checked."
    }
}

extension ImportedTargetDesign {
    func recordedFile(_ name:String,located:[String:URL]=[:],required:Bool=false)throws->(URL,ExternalInputIdentity)? {
        let manifests=companions.filter{$0.0.name=="SHA256SUMS"}
        let members=companions.filter{$0.0.name==name}
        guard manifests.count<=1,members.count<=1 else{throw WorkError("The target has conflicting inventories or copies of “"+name+"”.")}
        var recorded:String?
        if let (sums,url)=manifests.first {
            if let digest=sums.digest {try ExternalInputIdentity(sha256:digest).verify(url)}
            let inventory=try ChartAssets.manifestHashes(url)
            guard inventory[file.name]==file.digest else{throw WorkError("The measurement reference does not match this target’s inventory.")}
            recorded=inventory[name]
            if recorded==nil && (!members.isEmpty || located[name] != nil) {throw WorkError("“"+name+"” is not part of this target’s inventory.")}
        }
        guard let url=located[name] ?? members.first?.1 else{
            if recorded != nil || required {throw PresetInputIssue(key:name,name:name,changed:false)}
            return nil
        }
        guard let actual=try? ExternalInputIdentity.capture(url),
              recorded.map({$0==actual.sha256}) ?? true,
              members.first?.0.digest.map({$0==actual.sha256}) ?? true else{
            throw PresetInputIssue(key:name,name:name,changed:FileManager.default.fileExists(atPath:url.path))
        }
        return (url,actual)
    }

    func recordedPreset(located:[String:URL]=[:])throws->TargetPreset? {
        guard let (url,identity)=try recordedFile("preset.json",located:located) else{return nil}
        let data=try Data(contentsOf:url)
        guard SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==identity.sha256 else{
            throw WorkError("The preset changed while reading this target. Try again.")
        }
        var preset=try readRecord(TargetPreset.self,at:url,from:data)
        if preset.menus["instrument"] != nil {
            ChartReaderSettings.completePatchSize(in:&preset)
            return preset
        }
        // Reader recovery requires one inventory covering the reference, preset and command
        if companions.contains(where:{$0.0.name=="SHA256SUMS"}),
           let (commands,hash)=try? recordedFile("commands.json",located:located),
           let bytes=try? Data(contentsOf:commands),SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==hash.sha256,
           let recorded=try? JSONDecoder().decode([[String]].self,from:bytes) {
            ChartReaderSettings.recoverReader(in:&preset,commands:recorded,chart:(file.name as NSString).deletingPathExtension)
        }
        return preset
    }
}

struct StoredTargetLayout {
    let preset:TargetPreset?
    let saved:SavedChartRecipes
    let embedded:Data?
    var needsCalibrationChoice:Bool {embedded != nil}

    init(_ source:ImportedTargetDesign,located:[String:URL]=[:],related:[ImportedTargetDesign]=[])throws {
        var p=try source.recordedPreset(located:located)
        let data=try Data(contentsOf:source.url)
        let tables=try WorkTable.read(data,extension:"ti2")
        saved=try SavedChartRecipes(source,reference:tables).joiningCuts(from:[source]+related)
        let curves=tables.filter{$0.kind=="CAL"}
        guard tables.first?.sourceDigest==source.file.digest,curves.count<=1 else{
            throw WorkError("The reference changed or contains more than one calibration. Choose the original chart.")
        }
        let mode=p?.menus["cal"] ?? 0
        guard (0...2).contains(mode) else{throw WorkError("The saved calibration mode is unknown. Restore the original preset.")}
        if mode != 0 {
            guard let (url,identity)=try source.recordedFile("calibration.cal",located:located,required:true),
                  p?.calibrationIdentity.map({$0==identity}) ?? true else{
                throw PresetInputIssue(key:"calibration.cal",name:"calibration.cal",changed:true)
            }
            let original=try WorkTable.read(url)
            guard original.count==1,original[0].sourceDigest==identity.sha256 else{throw WorkError("Choose a single original RGB printer calibration.")}
            let applied=try RGBPrintCalibration(table:original[0])
            if let recorded=curves.first {
                let check=try RGBPrintCalibration(table:recorded)
                // printtarg stores CAL values in the reference with six significant figures
                guard original[0].rows.count==recorded.rows.count,recorded.rows.indices.allSatisfy({i in
                    let level=Double(i)/Double(recorded.rows.count-1)
                    return (0..<3).allSatisfy{abs(applied.apply(level,channel:$0)-check.apply(level,channel:$0))<0.000001}
                }) else{throw WorkError("The saved curve and the calibration in the reference disagree. Locate the original target.")}
            }
            p?.calibration=url.path;p?.calibrationIdentity=identity
            embedded=nil
        }else if let curve=curves.first {
            let text=String(data:data,encoding:.utf8) ?? String(data:data,encoding:.isoLatin1) ?? ""
            let lines=text.split(omittingEmptySubsequences:false,whereSeparator:\.endsRow)
            guard let start=lines.firstIndex(where:{$0.trimmingCharacters(in:.whitespaces)=="CAL"}),
                  let end=lines[start...].firstIndex(where:{$0.trimmingCharacters(in:.whitespaces)=="END_DATA"}) else{
                throw WorkError("The reference contains an incomplete calibration. Restore the original chart.")
            }
            let cal=Data((lines[start...end].joined(separator:"\n")+"\n").utf8)
            let copy=try WorkTable.read(cal,extension:"cal")
            guard copy.count==1,try RGBPrintCalibration(table:copy[0])==RGBPrintCalibration(table:curve) else{
                throw WorkError("The extracted calibration differs from the curve in the measurement reference. Restore the original chart folder before reusing this layout.")
            }
            embedded=cal
        }else{embedded=nil}
        preset=p
    }

    func draft(over current:TargetPreset,revising:Bool,calibration:Int?=nil)throws->TargetPreset {
        var settings=preset ?? current
        var mode=preset?.menus["cal"] ?? 0
        if needsCalibrationChoice {
            guard let calibration,(0...2).contains(calibration) else{
                throw WorkError("Choose how this reference’s embedded calibration should be applied.")
            }
            mode=calibration
        }
        if mode==0 || needsCalibrationChoice {
            settings.calibration=nil;settings.calibrationIdentity=nil
        }
        settings.menus["cal"]=mode
        if revising,preset != nil,saved.purpose==nil {
            settings.restoreCountField()
            try settings.validatePlannerState()
            if settings.plannerTotal != saved.rows.count {
                throw WorkError("The saved plan and reference have different patch counts. Use New Layout from This Target to keep the printed patches.")
            }
            return settings
        }
        var recipes=PatchRecipes()
        recipes.savedChart=saved;recipes.colors=saved.rows.map(\.preview)
        let n=saved.rows.count
        var fields=settings.fields,menus=settings.menus
        // Supplemental charts don’t record settings they leave at the default, and the open draft would fill the gaps
        if preset != nil,saved.purpose != nil {
            fields["bits"]=fields["bits"] ?? ""
            for key in ["order","marginMode","compression","dither"] {menus[key]=menus[key] ?? 0}
        }
        fields["total"]=String(n);menus["basis"]=0;menus["source"]=1;menus["autoReserve"]=0
        menus["cuts"]=menus["cuts"]==1 ? 1:0
        return TargetPreset(fields:fields,menus:menus,rulerSpan:settings.rulerSpan,manualSpan:settings.manualSpan,
            calibration:settings.calibration,plannerTotal:n,validation:0,repeats:0,boundary:0,gray:0,
            recipes:recipes,calibrationIdentity:settings.calibrationIdentity)
    }
}

extension SavedChartRecipes {
    var canExtend:Bool {purpose==nil && (splitInventory != nil || rows.contains(where:\.isBuildPatch))}
    var extensionHelp:String {
        if purpose?.purpose == .characterization {
            return "This refinement chart belongs to an existing profile. Edit Target Layout to print it again or use Refine to choose new patches."
        }
        return "This set contains checks or diagnostic patches only. Edit Target Layout to print it again, or start a separate draft to add build patches."
    }
}
