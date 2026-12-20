import Foundation

func profcheckRows(_ report:String,matching table:WorkTable,channels:Int)throws->[(delta:Double,measured:Lab,predicted:Lab)] {
    guard channels>0,let id=table.fields.firstIndex(of:"SAMPLE_ID") else{throw WorkError("Missing device channels or sample IDs for profcheck.")}
    let location=table.fields.firstIndex(of:"SAMPLE_LOC")
    var reported=[String:(delta:Double,measured:Lab,predicted:Lab)]()
    for line in report.split(whereSeparator:\.isNewline) where line.hasPrefix("[") {
        let words=line.split(whereSeparator:\.isWhitespace)
        guard words.count>6,let first=words.first,let value=Double(first.dropFirst().dropLast()),
              let arrow=words.lastIndex(of:"->"),arrow>channels+1,words.count>arrow+3 else{continue}
        // profcheck prefixes coordinates with “ID:” or “ID @ location:”
        let label=words[1..<(arrow-channels)].joined(separator:" ")
        let a=words[(arrow+1)...(arrow+3)].compactMap{Double($0)},b=words.suffix(3).compactMap{Double($0)}
        guard reported[label]==nil else{throw WorkError("Ambiguous profcheck label “\(label)”.")}
        if a.count==3,b.count==3,a.allSatisfy(\.isFinite),b.allSatisfy(\.isFinite),value.isFinite {reported[label]=(value,Lab(l:b[0],a:b[1],b:b[2]),Lab(l:a[0],a:a[1],b:a[2]))}
    }
    let rows=try table.rows.indices.map{index in
        let values=table.rows[index]
        let at=location.map{values[$0]} ?? ""
        let label=values[id]+(at.isEmpty ? "":" @ "+at)+":"
        let key=label.split(whereSeparator:\.isWhitespace).joined(separator:" ")
        guard let result=reported.removeValue(forKey:key) else{throw WorkError("An Argyll or ColorSync comparison row is missing for “\(label)”.")}
        // profcheck rounds Lab to six decimals before this comparison
        guard abs(workDE00(result.measured,result.predicted)-result.delta)<0.00001 else{throw WorkError("The CIEDE2000 calculation disagrees on the reference coordinates.")}
        return result
    }
    guard reported.isEmpty,rows.count==table.rows.count,!rows.isEmpty else{throw WorkError("The CMM comparison did not cover the measured strip.")}
    return rows
}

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
    guard let table=try WorkTable.read(d50).first,let map=ColumnMap.standard(table) else{throw WorkError("Missing matched D50 verification data.")}
    let check=try ProfileCheck(WorkICC(profile),table:table,mapping:map)
    let rows=try profcheckRows(reference,matching:table,channels:map.device.count)
    var measuredDifference=0.0,predictedDifference=0.0
    let gaps=try check.rows.map{row->Double in
        let result=rows[row.index]
        guard row.error.isFinite else{throw WorkError("The ColorSync check contains an invalid difference.")}
        measuredDifference=max(measuredDifference,workDE00(result.measured,row.measured))
        predictedDifference=max(predictedDifference,workDE00(result.predicted,row.predicted))
        return abs(row.error-result.delta)
    }.sorted()
    guard gaps.count==table.rows.count else{throw WorkError("The CMM comparison did not cover the measured strip.")}
    // Measured Lab differed by up to 0.00002 ΔE00 on the PuraSmooth partial scan with ArgyllCMS 3.5.0 on macOS 27.2.1
    let measuredBound=0.00003
    // Allow twice the 0.25925 ΔE00 prediction gap on that scan because ColorSync updates can shift predictions
    let predictedBound=0.5185
    guard measuredDifference<=measuredBound else{throw WorkError(String(format:"The maximum measured-coordinate difference between ColorSync and Argyll is %.5f ΔE00, past its %.5f regression bound.",measuredDifference,measuredBound))}
    guard predictedDifference<=predictedBound else{throw WorkError(String(format:"The maximum difference between CMM forward predictions is %.5f ΔE00, past its %.5f regression bound.",predictedDifference,predictedBound))}
    let median = (gaps[(gaps.count - 1) / 2] + gaps[gaps.count / 2]) / 2
    print(String(format:"Compared %d matched D50/1931 2° absolute forward predictions: median |ΔE00(ColorSync) − ΔE00(Argyll)| %.5f, maximum %.5f.",gaps.count,median,gaps.last!))
    print(String(format:"Maximum measured-coordinate difference %.5f ΔE00; maximum difference between CMM forward predictions %.5f ΔE00.",measuredDifference,predictedDifference))
}
