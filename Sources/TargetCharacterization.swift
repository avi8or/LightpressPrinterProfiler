import Foundation

extension TargetExport {
    func handoff(_ summary:TargetCharacterization,chartName:String)->String {
        let saved=preset.recipes?.savedChart
        let title=supplemental?.description ?? saved.map{"New layout from "+$0.name} ?? "RGB printer target"
        let calibration:String
        if flags.contains("-K") {
            calibration="ArgyllCMS already applied calibration.cal to the print data (-K). Disable this curve in the driver and RIP to avoid applying it twice."
        }else if flags.contains("-I") {
            calibration="ArgyllCMS recorded calibration.cal in the reference only (-I). Apply that curve once externally in the calibrated printer or RIP when printing."
        }else{calibration="No calibration curve was applied by Lightpress. Keep the original printer calibration state."}
        let references=pages>1 && finalLength<fullLength ?
            "Measure the full cuts with \(chartName)-full.ti2 and the last cut with \(chartName)-final.ti2. Keep both sets of readings." :
            "Measure these pages with \(chartName).ti2."
        var lines=[
            title,
            "\(total) \(patchLabel(total)) including \(summary.fit) build, \(summary.holdout) held out for validation, \(summary.controls) repeat controls and \(summary.diagnostic) diagnostic.",
            "Print at actual size with the same paper, ink and driver settings. Turn off profile conversion and automatic color correction in the printing app and printer driver.",
            calibration,
            "Paper width \(width) mm, full length \(fullLength) mm, last length \(finalLength) mm.",
            across ? "Scan across the feed direction. Rotate the chart a quarter turn for placement.":"Scan along the feed direction.",
            references,
            "Match readings to patch-roles.csv by chart and sample_id. Keep the print record, references and original TI3 files together.",
            summary.fit==0 ? "This chart has no profile-building patches. Use it for checks only." :
                "Fit only build or characterization patches. Exclude validation, diagnostics and repeat controls. If you average linked build repeats, keep one result per parent."
        ]
        if summary.fit>0 {lines.append("\(summary.distinctFit) distinct printed build colors.")}
        lines += [summary.samplingAdvice,summary.validationSummary].compactMap{$0}
        lines.append("When sharing the folder, review preset.json, commands.json and generation.log for local file paths.")
        return lines.joined(separator:"\n")+"\n"
    }
}

/// Calibration can change the printed codes without changing the device coordinates colprof fits across the cuts
struct TargetCharacterization {
    private(set) var fit=0,holdout=0,controls=0,diagnostic=0
    private(set) var hasWhite=false
    private var chromatic=false
    private var corners=Set<Int>()
    private(set) var faces=0,edges=0,axis=0
    private var colors=Set<Int>()
    var distinctFit:Int {colors.count}

    mutating func add(_ reference:WorkTable,output:PatchOutput,range:Range<Int>,verifyValues:Bool=false)throws {
        guard let id=reference.fields.firstIndex(of:"SAMPLE_ID"),let rgb=reference.indices(rgbFields) else{
            throw WorkError("The chart is missing device coordinates or sample IDs.")
        }
        var seen=Set<Int>()
        for row in reference.rows where row[id] != "0" {
            guard let number=Int(row[id]),number>0,range.contains(number-1),seen.insert(number).inserted,
                  let values=reference.values(row,rgb),values.allSatisfy({(0...100).contains($0)}),
                  let role=output.rows[number-1].purpose else{
                throw WorkError("The printed chart has a missing, invalid or repeated sample.")
            }
            let device=values.map{$0/100}
            let emitted=output.rows[number-1].emittedRGB
            if verifyValues,!zip(device,emitted).allSatisfy({abs($0-output.encoding.reference($1))<=0.0000051}) {
                throw WorkError("A printed RGB value differs from the reviewed patch. Refresh the layout before generating.")
            }
            let ends=device.filter{$0==0 || $0==1}.count
            let equal=device[0]==device[1] && device[1]==device[2]
            switch role {
            case .fit:
                fit+=1
                colors.insert(output.encoding.key(emitted))
                hasWhite=hasWhite || PrinterChannels.rgb.isDeviceWhite(device)
                if !equal {
                    chromatic=true
                    if ends==3 {corners.insert(device.reduce(0){$0*2+Int($1)})}
                }
            case .holdout:
                holdout+=1
                if ends==1 {faces+=1}
                if ends>=2 {edges+=1}
                if equal {axis+=1}
            case .control:controls+=1
            case .diagnostic:diagnostic+=1
            case .omitted:throw WorkError("A reading omission cannot be a target patch role.")
            }
        }
        guard seen.count==range.count else{throw WorkError("The printed reference is missing one or more planned samples.")}
    }

    var missingWhite:String? {
        guard fit>0,!hasWhite else{return nil}
        return "The build needs a paper-white patch at 100% on all RGB channels. Check the ink limit or add a white build patch. Validation and repeat patches cannot supply it."
    }
    var samplingAdvice:String? {
        guard fit>0 else{return nil}
        if !chromatic {return "All build patches lie on the equal-RGB axis. Use this as a strip test. Add colors before characterizing a printer."}
        guard corners.count<6 else{return nil}
        return "Build patches include \(corners.count) of 6 saturated RGB corners. Check coverage before using this set alone to characterize a printer."
    }
    var validationSummary:String? {
        guard holdout>0 else{return nil}
        var text="Validation · \(faces) on RGB faces, \(edges) on edges or corners, \(axis) with equal RGB."
        if faces+edges==0 {text+=" No boundary checks."}
        if axis==0 {text+=" No equal-channel checks."}
        return text
    }
}
