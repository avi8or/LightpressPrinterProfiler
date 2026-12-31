import Foundation
import simd

struct FitAverage {
    let contributors:URL,log:URL,receipt:URL,deviceInput:URL
    let count:Int
    static func grouping(_ samples:[(rgb:[Double],lab:Lab)],precision:PatchPrecision)->(groups:[[Double]:[Int]],issue:String?) {
        let groups=Dictionary(grouping:samples.indices){samples[$0].rgb.map(precision.delivered)}
        guard groups.count<samples.count,groups.keys.first?.count==3 else{return (groups,nil)}
        // ArgyllCMS average.c treats device values up to 0.001 percentage point apart as equal, even across adjacent bins
        let tolerance=0.001+2*Double(100).ulp
        let bits=[precision.requestedBits,precision.dithered==true ? 16:precision.rasterBits].compactMap{$0}
        if bits.contains(where:{(1...16).contains($0)}) {return (groups,nil)}
        var bins=[SIMD3<Int>:[SIMD3<Double>]]()
        for code in groups.keys {
            let value=SIMD3<Double>(code)*100
            let bin=SIMD3<Int>(value/(2*tolerance))
            for r in -1...1 {for g in -1...1 {for b in -1...1 {
                guard let nearby=bins[bin &+ SIMD3(r,g,b)] else{continue}
                if nearby.contains(where:{simd_reduce_max(abs(value-$0))<=tolerance}) {
                    return (groups,"Averaging is unavailable. ArgyllCMS can combine different printer values within 0.001 percentage point. Keep each observation to preserve the original readings.")
                }
            }}}
            bins[bin,default:[]].append(value)
        }
        return (groups,nil)
    }

    // ArgyllCMS average.c writes the headers of later tables without their rows, and colprof refuses an empty CAL table
    private static func restoreLaterTables(of input:URL,in output:URL)throws {
        func split(_ file:URL)throws->(first:Substring,rest:Substring) {
            // Latin-1 maps every byte to one character, so both files keep their original encoding
            let text=String(data:try Data(contentsOf:file),encoding:.isoLatin1)!
            guard let end=text.split(whereSeparator:\.endsRow).first(where:{$0.split(whereSeparator:\.isWhitespace).first=="END_DATA"})?.endIndex else{
                throw WorkError("“\(file.lastPathComponent)” has an incomplete data section. Restore the original measurements.")
            }
            return (text[..<end],text[end...])
        }
        try Data((split(output).first+split(input).rest).unicodeScalars.map{UInt8($0.value)}).write(to:output,options:.atomic)
    }

    init(contributors:URL,precision:PatchPrecision,output:URL,run:CandidateBuildRun=CandidateBuildRun())throws {
        self.contributors=contributors
        let folder=output.deletingLastPathComponent()
        let tables=try WorkTable.read(contributors)
        guard let table=tables.first,let map=ColumnMap.standard(table),map.printerSpace(in:table)=="RGB" else{throw WorkError("Averaging requires an RGB printer TI3.")}
        let samples=try map.samples(table)
        let (groups,issue)=Self.grouping(samples,precision:precision)
        if let issue {throw WorkError(issue)}
        guard groups.count<samples.count else{throw WorkError("No patches share the same printer RGB values. There’s nothing to average.")}
        let input:URL
        if precision != PatchPrecision(){
            input=folder.appendingPathComponent("average-device-input.ti3")
            try PatchPlan.writeSubset(contributors,rows:Set(samples.indices),to:input,devicePrecision:precision)
        }else{input=contributors}
        deviceInput=input
        log=folder.appendingPathComponent("average.log");receipt=folder.appendingPathComponent("average.json")
        let tool=try argyllTool("average"),task=Process(),args=["-v",input.lastPathComponent,output.lastPathComponent]
        try Data((tool.path+" "+args.joined(separator:" ")+"\n").utf8).write(to:log,options:.withoutOverwriting)
        let handle=try FileHandle(forWritingTo:log);defer{try? handle.close()};try handle.seekToEnd()
        task.executableURL=tool;task.arguments=args;task.currentDirectoryURL=folder
        run.report("Averaging repeated patches")
        try run.capture(task,to:handle)
        guard task.terminationStatus==0 else{throw WorkError(ArgyllFailure.message(task,output:run.progress.output)+"\nAveraging log\n"+log.path)}
        if tables.count>1 {try Self.restoreLaterTables(of:input,in:output)}
        guard let averaged=try WorkTable.read(output).first,averaged.rows.count==groups.count,
              averaged.fields.filter({$0.hasPrefix("SPEC_")})==table.fields.filter({$0.hasPrefix("SPEC_")}) else{throw WorkError("Expected \(groups.count) averaged patches with the original spectral columns. Check the measurements or build without averaging.\nAveraging log\n"+log.path)}
        count=averaged.rows.count
        let ids=table.fields.firstIndex(of:"SAMPLE_ID")
        let repeats=groups.values.filter{$0.count>1}.sorted{$0[0]<$1[0]}.map{ indices->[String:Any] in
            ["deviceRGB":samples[indices[0]].rgb.map(precision.delivered),"inputRows":indices.map{$0+1},"sampleIDs":indices.map{i in ids.map{table.rows[i][$0]} ?? String(i+1)}]
        }
        let info:[String:Any]=["inputSHA256":try OpenWork.stream(input).digest,"contributorsSHA256":try OpenWork.stream(contributors).digest,"averagedSHA256":try OpenWork.stream(output).digest,"observations":samples.count,"recipes":count,"repeatedRecipes":repeats,"executable":tool.path,"arguments":args]
        try JSONSerialization.data(withJSONObject:info,options:[.prettyPrinted,.sortedKeys]).write(to:receipt,options:.atomic)
    }
}
