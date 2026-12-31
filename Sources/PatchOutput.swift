import Foundation

struct PatchInkLimit {
    let percent:Double
    private let calibration:RGBPrintCalibration?

    init?(_ recipes:PatchRecipes?,generatedLimit:String?=nil)throws {
        guard let recipes,let text=generatedLimit ?? recipes.sources?.generatedMetadata?["TOTAL_INK_LIMIT"] ?? recipes.values["l"],!text.isEmpty else{return nil}
        // targen pads the quoted limit to five characters even below 100%
        guard let limit=Double(text.trimmingCharacters(in:.whitespaces)),PatchRecipes.inkLimits.contains(limit) else{throw WorkError("Choose an RGB ink limit of 0.05–300%.")}
        let requested=recipes.values["l"].flatMap(Double.init) ?? limit
        guard PatchRecipes.inkLimits.contains(requested) else{throw WorkError("Choose an RGB ink limit of 0.05–300%.")}
        // targen records its limit to 0.1%, so a value it rounded down is still the requested one
        percent=abs(limit-requested)<0.0501 ? requested:min(limit,requested)
        if let path=recipes.values["C"],!path.isEmpty,path != "none" {
            let url=URL(fileURLWithPath:path)
            let table=try WorkTable.read(url).first
            guard recipes.values["c"] != "none",let table,table.metadata["COLOR_REP"]=="iRGB",
                  recipes.fileIdentities?["C"].map({$0.sha256==table.sourceDigest}) ?? true else{
                throw WorkError("Restore the ink limit calibration and select a device model before generating this target.")
            }
            calibration=try RGBPrintCalibration(table:table)
        }else if recipes.values["C"] != "none",let path=recipes.values["c"],!path.isEmpty,path != "none",
                  URL(fileURLWithPath:path).pathExtension.lowercased() != "mpp" {
            // Without -C, targen takes the calibration from the printer ICC
            let icc=try WorkICC(URL(fileURLWithPath:path))
            guard recipes.fileIdentities?["c"].map({$0.sha256==icc.digest}) ?? true else{
                throw WorkError("The printer model used to calculate ink coverage changed. Restore the original profile.")
            }
            if let data=icc.training,data.range(of:Data("\nCAL".utf8)) != nil,
               let table=try WorkTable.read(data).first(where:{$0.kind=="CAL"}) {
                calibration=try RGBPrintCalibration(table:table)
            }else{calibration=nil}
        }else{calibration=nil}
    }
    func coverage(_ rgb:[Double])->Double {
        // For iRGB, targen applies -C to inverted coverages before testing the limit
        let inverted=rgb.map{1-$0}
        return (calibration?.apply(inverted) ?? inverted).reduce(0,+)*100
    }
    func accepts(_ rgb:[Double])->Bool {
        // targen’s percentage tokens can round points on the limit
        coverage(rgb)<=percent+0.0001
    }
}

/// Generated charts number real patches across all cuts from one. SAMPLE_ID zero denotes padding.
struct PatchOutput {
    let encoding:TargetEncoding
    let rows:[PatchSourceRow]
    let duplicateCount:Int
    let usesFallbackEstimates:Bool
    func cgatsValues(at index:Int)->String {
        var row=rows[index]
        if usesFallbackEstimates {row.xyz=nil}
        return row.cgatsValues
    }
    var rgb:[[Double]] {rows.map(\.rgb)}
    var roles:[String] {rows.map(\.role)}

    // Reserve identities must survive skipped candidates and reordered build rows
    static func validationID(_ candidate:Int)->String {"validation-\(candidate)"}
    static func repeatID(_ original:String,occurrences:inout [String:Int])->String {
        let occurrence=occurrences[original,default:0]
        occurrences[original]=occurrence+1
        return "repeat-\(occurrence)-\(original)"
    }

    init(supplemental:SupplementalTarget,encoding:TargetEncoding=TargetEncoding(flags:["-T"])) {
        self.encoding=encoding
        usesFallbackEstimates=true
        rows=supplemental.patches.map{PatchSourceRow(rgb:$0.rgb,role:$0.role)}
        duplicateCount=rows.count-Set(rows.map{encoding.key($0.rgb)}).count
    }

    static func repeatSlots(_ rgb:[[Double]],count:Int)->[Int] {
        guard count>0,!rgb.isEmpty else{return []}
        var slots=(0..<count).map{repeatOriginal($0,build:rgb.count,repeats:count)}
        let inked=rgb.indices.filter{!PrinterChannels.rgb.isDeviceWhite(rgb[$0])}
        let gray=inked.filter{rgb[$0][0]==rgb[$0][1] && rgb[$0][1]==rgb[$0][2]}
        if let middle=gray.min(by:{abs(rgb[$0][0]-0.5)<abs(rgb[$1][0]-0.5)}) {
            if !slots.contains(middle) {slots[count/2]=middle}
        }else if let first=inked.first,slots.allSatisfy({PrinterChannels.rgb.isDeviceWhite(rgb[$0])}) {
            slots[count/2]=first
        }
        return slots
    }

    init(generated:[PatchSourceRow],sources:[PatchSource],validation:Int,repeats:Int,encoding:TargetEncoding,recipes:PatchRecipes?=nil,targeted:Bool=false,generatedLimit:String?=nil)throws {
        self.encoding=encoding
        let oneSaved=generated.isEmpty && sources.count==1 && sources.first?.kind == .frozen && sources.first?.saved?.whitePoint != nil
        usesFallbackEstimates=validation>0 || !sources.isEmpty && !oneSaved ||
            generated.contains{$0.xyz==nil} || sources.contains{$0.rows.contains{$0.xyz==nil}}
        let diagnostic=recipes?.diagnosticsOnly(generated:generated.count,validation:validation,repeats:repeats)==true
        var result=generated
        for source in sources {
            let start=result.count
            var originals=[String:Int]()
            for (index,row) in source.rows.enumerated() {
                if let id=row.originalID,originals.updateValue(index,forKey:id) != nil {
                    throw WorkError("“\(source.name)” has duplicate patch IDs. Select the original target again.")
                }
            }
            for var row in source.rows {
                if row.role.lowercased().hasPrefix("repeat of ") {
                    let name=String(row.role.dropFirst(10))
                    guard let index=originals[name],source.rows[index].purpose == .fit,
                          encoding.key(row.emittedRGB)==encoding.key(source.rows[index].emittedRGB) else{
                        throw WorkError("“\(source.name)” has a repeat without a matching build patch \(name). Restore the original target and its patch roles.")
                    }
                    row.role="repeat of "+String(start+index+1)
                }
                if diagnostic {row.role="diagnostic"}
                result.append(row)
            }
        }

        let limit=try PatchInkLimit(recipes,generatedLimit:generatedLimit)
        var fit=[Int](),fitting=Set<Int>(),holdouts=Set<Int>(),occupied=Set<Int>()
        for (i,row) in result.enumerated() {
            let rgb=row.emittedRGB
            if let limit,!limit.accepts(rgb) {
                let detail=String(format:"Patch %d uses %.3f%% iRGB coverage, above the %.3f%% limit.",i+1,limit.coverage(rgb),limit.percent)
                throw WorkError(detail+" Revise the source or the ink limit. Fixed values cannot be clipped.")
            }
            let key=encoding.key(rgb)
            occupied.insert(key)
            switch try ChartPatchRole(manifestValue:row.role) {
            case .fit:fit.append(i);fitting.insert(key)
            case .holdout:holdouts.insert(key)
            case .control,.diagnostic,.omitted:continue
            }
        }
        guard fitting.isDisjoint(with:holdouts) else{
            throw WorkError("A saved validation patch matches a build color at this output precision. Increase the bit depth or remove the conflicting source.")
        }
        duplicateCount=fit.count-fitting.count
        if let reserves=recipes?.sources?.heldReserves {
            guard reserves.count==validation+repeats,Set(result.map(\.id)).count==result.count else{
                throw WorkError("Restore the reviewed checks and repeats before preparing this chart.")
            }
            let indices=Dictionary(uniqueKeysWithValues:fit.map{(result[$0].id,$0)})
            for (i,held) in reserves.enumerated() {
                var row=held
                let rgb=held.emittedRGB
                guard limit?.accepts(rgb) != false else{throw WorkError("A reviewed check exceeds the ink limit. Review the reserve and ink settings.")}
                if i<validation {
                    guard row.purpose == .holdout,occupied.insert(encoding.key(rgb)).inserted else{
                        throw WorkError("A reviewed check now matches another patch. Restore the reviewed precision or recalculate the reserve.")
                    }
                }else{
                    guard row.purpose == .control,let id=row.originalID,let index=indices[id],result[index].rgb==row.rgb else{
                        throw WorkError("A repeat no longer has its original build patch. Restore that patch or recalculate the reserve.")
                    }
                    row.role="repeat of "+String(index+1)
                }
                result.append(row)
            }
            rows=result
            return
        }
        let levels=encoding.distinctLevels
        guard occupied.count+validation<=levels*levels*levels else{
            throw WorkError("Increase patch precision or request fewer distinct validation colors.")
        }
        let validationEnd=result.count+validation
        var candidate=0
        while result.count<validationEnd {
            defer{candidate+=1}
            guard candidate<min(1<<24,max(100_000,validation*100)) else{throw WorkError("Found \(result.count-validationEnd+validation) of \(validation) distinct validation colors in the search. Check the ink limit and output precision or request fewer checks.")}
            let v=validationCandidate(candidate,targeted:targeted).map{Double($0)/255}
            guard limit?.accepts(v) != false,occupied.insert(encoding.key(v)).inserted else{continue}
            result.append(PatchSourceRow(id:Self.validationID(candidate),rgb:v,role:"validation"))
        }
        guard repeats==0 || !fit.isEmpty else{throw WorkError("Add a build patch or set Repeats to zero.")}
        var occurrences=[String:Int]()
        for index in Self.repeatSlots(repeats>0 ? fit.map{result[$0].rgb}:[],count:repeats) {
            let slot=fit[index]
            var copy=result[slot]
            copy.originalID=copy.id
            copy.id=Self.repeatID(copy.id,occurrences:&occurrences);copy.role="repeat of "+String(slot+1)
            result.append(copy)
        }
        rows=result
    }
}

extension PatchSourceRow {
    var emittedRGB:[Double] {
        tokens != nil ? rgb:rgb.map{value in
            let level=value*100
            return (Double(String(format:"%.7f",level)) ?? level)/100
        }
    }
    var cgatsValues:String {
        if let tokens,let xyz {return (tokens+xyz).joined(separator:" ")}
        // Fallback XYZ estimates assume sRGB under D65 and serve as scanning aids
        let lin=rgb.map{$0<=0.04045 ? $0/12.92:pow(($0+0.055)/1.055,2.4)}
        let r=lin[0],g=lin[1],b=lin[2]
        let estimated=[41.24*r+35.76*g+18.05*b,21.26*r+71.52*g+7.22*b,1.93*r+11.92*g+95.05*b]
        let device=tokens ?? rgb.map{String(format:"%.7f",$0*100)}
        return (device+(xyz ?? estimated.map{String(format:"%.7f",$0)})).joined(separator:" ")
    }
}
