import Foundation

struct DraftPatchValues {
    let rows:[PatchSourceRow]
    let encoding:TargetEncoding
    let version:String

    func patch(at slot:Int)->DraftPatch? {
        guard rows.indices.contains(slot),!version.isEmpty else{return nil}
        let row=rows[slot]
        let rgb=row.emittedRGB
        return DraftPatch(nominal:row.rgb,reference:rgb.map(encoding.reference),delivered:encoding.delivered(rgb),
            outputLevels:encoding.outputLevels,dithered:encoding.dithered,transformed:encoding.curve != nil,version:version)
    }
}

struct DraftPatch {
    let nominal,reference,delivered:[Double]
    let outputLevels:Int
    let dithered,transformed:Bool
    let version:String

    // A -K profile expects pre-curve inputs even when several reach the same printed code
    var prediction:[Double] {transformed ? reference:delivered}
    private var label:String {
        if dithered {return "Dither aim"}
        if outputLevels==255 {return "8-bit"}
        if outputLevels==65535 {return "16-bit"}
        return "PS"
    }
    var codes:String {
        if outputLevels==1_000_000 || dithered {return percentages(delivered)}
        return delivered.map{String(Int(($0*Double(outputLevels)).rounded()))}.joined(separator:"  ")
    }
    var summary:String {label+" · "+codes}
    var detail:String {
        "Nominal RGB "+percentages(nominal)+"\nReference RGB "+percentages(reference)+"\n"+summary +
            (dithered ? " · Local pixels vary":(transformed ? " · After calibration":""))
    }
    private func percentages(_ rgb:[Double])->String {
        rgb.map{String(format:"%.7g",$0*100)+"%"}.joined(separator:"  ")
    }
    func key(project:UUID?,id:String)->String {
        let values=(reference+delivered).map{String($0.bitPattern,radix:16)}.joined(separator:"-")
        return ["draft",project?.uuidString ?? "workspace",id,version,label,values].joined(separator:"/")
    }
}

extension PhysicalPatchMap {
    func resolvedPatch(_ slot:Int)->DraftPatch? {
        guard locations[slot] != nil,colors[slot] != nil else{return nil}
        return draftValues?.patch(at:slot)
    }
}
