import Foundation

func verifyForwardAgreement(readings:URL,profile:URL,in root:URL)throws {
    func run(_ tool:String,_ args:[String])throws->String {
        let p=Process(),pipe=Pipe()
        p.executableURL=try argyllTool(tool);p.arguments=args;p.standardOutput=pipe;p.standardError=pipe
        try p.run();let data=pipe.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
        let output=String(decoding:data,as:UTF8.self)
        guard p.terminationStatus==0 else{throw WorkError(tool+" failed: "+output)}
        return output
    }
    let d50=root.appendingPathComponent("D50-1931-2-check.ti3")
    _=try run("spec2cie",["-n","-i","D50","-o","1931_2",readings.path,d50.path])
    let reference=try run("profcheck",["-v2","-Ia","-k",d50.path,profile.path])
    guard let table=try WorkTable.read(d50).first,let map=ColumnMap.standard(table),let id=table.fields.firstIndex(of:"SAMPLE_ID") else{throw WorkError("Missing matched D50 verification data.")}
    let check=try ProfileCheck(WorkICC(profile),table:table,mapping:map)
    var reported=[String:(delta:Double,measured:Lab,predicted:Lab)]()
    for line in reference.split(whereSeparator:\.isNewline) where line.hasPrefix("[") {
        let words=line.split(whereSeparator:\.isWhitespace)
        guard words.count>6,let first=words.first,let value=Double(first.dropFirst().dropLast()),
              let arrow=words.firstIndex(of:"->"),words.count>arrow+3 else{continue}
        let a=words[(arrow+1)...(arrow+3)].compactMap{Double($0)},b=words.suffix(3).compactMap{Double($0)}
        if a.count==3,b.count==3 {reported[String(words[1])]=(value,Lab(l:b[0],a:b[1],b:b[2]),Lab(l:a[0],a:a[1],b:a[2]))}
    }
    var measuredDifference=0.0,predictedDifference=0.0
    let gaps=try check.rows.map{row->Double in
        guard let result=reported[table.rows[row.index][id]],result.delta.isFinite,row.error.isFinite else{throw WorkError("An Argyll or ColorSync comparison row is missing.")}
        // Argyll prints Lab coordinates to six decimals. Recompute its error on those same coordinates.
        guard abs(workDE00(result.measured,result.predicted)-result.delta)<0.00001 else{throw WorkError("The CIEDE2000 calculation disagrees on the reference coordinates.")}
        measuredDifference=max(measuredDifference,workDE00(result.measured,row.measured))
        predictedDifference=max(predictedDifference,workDE00(result.predicted,row.predicted))
        return abs(row.error-result.delta)
    }.sorted()
    guard gaps.count==table.rows.count,!gaps.isEmpty else{throw WorkError("The CMM comparison did not cover the measured strip.")}
    // Regression bound for the PuraSmooth partial-session fixture, not an accuracy tolerance: observed 0.00002 on 2026-12-02,
    // ArgyllCMS 3.5.0, macOS 27.2.1. Both sides hold the same measured data, so only rounding separates them.
    let measuredBound=0.00003
    // Regression bound for the PuraSmooth partial-session fixture and ICC, not an accuracy tolerance: twice the 0.25925
    // observed on 2026-12-02, ArgyllCMS 3.5.0, macOS 27.2.1. Two CMMs predict here, so a ColorSync update can move it.
    let predictedBound=0.5185
    guard measuredDifference<=measuredBound else{throw WorkError(String(format:"The maximum measured-coordinate difference between ColorSync and Argyll is %.5f ΔE00, past its %.5f regression bound.",measuredDifference,measuredBound))}
    guard predictedDifference<=predictedBound else{throw WorkError(String(format:"The maximum difference between CMM forward predictions is %.5f ΔE00, past its %.5f regression bound.",predictedDifference,predictedBound))}
    let median = (gaps[(gaps.count - 1) / 2] + gaps[gaps.count / 2]) / 2
    print(String(format:"Compared %d matched D50/1931 2° absolute forward predictions: median |ΔE00(ColorSync) − ΔE00(Argyll)| %.5f, maximum %.5f.",gaps.count,median,gaps.last!))
    print(String(format:"Maximum measured-coordinate difference %.5f ΔE00; maximum difference between CMM forward predictions %.5f ΔE00.",measuredDifference,predictedDifference))
}
