import Foundation

enum SpotProblem:Equatable {
    case misread(reason:String)
    case position(String)
    case needsCalibration
    case communication
    case other(String)
}

enum SpotEvent:Equatable {
    case instrument(key:String,value:String)
    case calibrate(instruction:String)
    case calibrationComplete
    case instrumentCalibration(instruction:String)
    case whitePrompt,whiteReference(xyz:[Double])
    case warning(SpotProblem),confirmAbort,emissionFilterFailure
    case ready
    /// XYZ units and the Lab reference white depend on the active spotread options
    case reading(xyz:[Double],lab:Lab)
    case coordinates(xyz:[Double],space:String,values:[Double])
    case luminance(y:Double,lightness:Double)
    /// The next reading’s spectrum has evenly spaced wavelengths from `start` to `end` in nanometres
    case spectrum(start:Double,end:Double,values:[Double])
    case problem(SpotProblem)
    case feedback(String)
    case stopped
    case unknownPrompt(String)
}

struct SpotreadReader {
    private var pending="",problem:SpotProblem?,last="",spectrum:(start:Double,end:Double,count:Int?)?,asked=false
    private var wantsWhite=false,aborting=false

    /// Prompts can end without a newline and span multiple calls
    mutating func feed(_ text:String)->[SpotEvent] {
        var events=[SpotEvent]()
        pending += text
        var lines=pending.components(separatedBy:CharacterSet(charactersIn:"\r\n"))
        pending=lines.removeLast()
        for line in lines {events += read(line,complete:true)}
        let prompt=read(pending,complete:false)
        if !prompt.isEmpty {pending="";events += prompt}
        return events
    }

    private static func numbers(_ text:Substring,count:Int)->[Double]? {
        let tokens=text.split(whereSeparator:\.isWhitespace)
        guard tokens.count==count else{return nil}
        let values=tokens.compactMap{Double($0)}
        return values.count==count && values.allSatisfy(\.isFinite) ? values:nil
    }
    private static func result(_ line:String)->SpotEvent? {
        let reference=line.hasPrefix("Making result XYZ:")
        let prefix=reference ? "Making result XYZ:":line.hasPrefix("Result is Y:") ? "Result is Y:":"Result is XYZ:"
        guard line.hasPrefix(prefix),let comma=line.firstIndex(of:","),
              let xyz=numbers(line[line.index(line.startIndex,offsetBy:prefix.count)..<comma],count:prefix=="Result is Y:" ? 1:3) else{return nil}
        let suffix=line[line.index(after:comma)...]
        guard let colon=suffix.firstIndex(of:":"),let space=suffix[..<colon].split(whereSeparator:\.isWhitespace).last else{return nil}
        let coordinates=suffix[suffix.index(after:colon)...]
        if xyz.count==1 {
            guard space=="L*",let light=numbers(coordinates,count:1)?.first else{return nil}
            return .luminance(y:xyz[0],lightness:light)
        }
        if reference {
            let end="white reference."
            guard space=="Lab",coordinates.hasSuffix(end),numbers(coordinates.dropLast(end.count),count:3) != nil else{return nil}
            return .whiteReference(xyz:xyz)
        }
        guard let values=numbers(coordinates,count:3) else{return nil}
        switch space {
        case "Lab":return .reading(xyz:xyz,lab:Lab(l:values[0],a:values[1],b:values[2]))
        case "LCh","Yxy","Yuv":return .coordinates(xyz:xyz,space:String(space),values:values)
        default:return nil
        }
    }

    private mutating func read(_ raw:String,complete:Bool)->[SpotEvent] {
        let line=raw.trimmingCharacters(in:.whitespaces)
        guard !line.isEmpty else{return []}
        func between(_ open:String,_ close:String)->String? {
            guard let start=line.range(of:open),let end=line.range(of:close,options:.backwards,range:start.upperBound..<line.endIndex) else{return nil}
            return String(line[start.upperBound..<end.lowerBound])
        }
        defer{if complete {last=ArgyllCalibrationPrompt.join(last,line)}}
        if line.contains("to retry") {
            if aborting,line.hasPrefix("Hit Esc or Q to give up, any other key to retry") {aborting=false;return [.confirmAbort]}
            let found=problem ?? .other(last);problem=nil
            return [.problem(found)]
        }
        if line.contains("to take a reading:") {
            asked=true;aborting=false
            var events=[SpotEvent]()
            if let problem {events.append(.warning(problem));self.problem=nil}
            events.append(wantsWhite ? .whitePrompt:.ready)
            wantsWhite=false
            return events
        }
        if line.lowercased().hasPrefix("any other key to use reading:"){return [.unknownPrompt("Use saved readings from the instrument?")]}
        if line.hasPrefix("Enter filename"),line.hasSuffix(":"){return [.unknownPrompt(line)]}
        if complete,line.hasPrefix("Setting emission filter compensation failed") {return [.emissionFilterFailure]}
        if complete,["Reference is now XYZ","Instrument set to ","Refresh rate ","No refresh","Instrument isn't capable","'H' Command ignored","Writing file '","No filename","No previous ","Unable to apply FWA","FWA content ="].contains(where:line.hasPrefix) {
            return [.feedback(line)]
        }
        let standing=["or hit Esc or Q to abort","and then hit any key","Hit any key to continue","Enter filename"],asks=["hit ","press ","key","[y/n]"]
        let question=line.hasSuffix(":") && asks.contains(where:line.lowercased().contains) && !standing.contains(where:line.contains)
        if question{return [.unknownPrompt(line)]}
        guard complete else{return []}
        if line=="Calibration complete"{problem=nil;return [.calibrationComplete]}
        if line.hasPrefix("Place instrument on white reference spot"){wantsWhite=true;return []}
        if line.hasPrefix("Click the instrument on its reflective white reference") {
            problem=nil;asked=true
            return [.instrumentCalibration(instruction:line.trimmingCharacters(in:CharacterSet(charactersIn:", ")))]
        }
        if let range=spectrum {
            spectrum=nil
            let fields=line.split{$0.isWhitespace || $0==","}
            let values=fields.compactMap{Double($0)}
            if values.count>1,values.count==fields.count,range.count.map({$0==values.count}) ?? true,values.allSatisfy(\.isFinite) {
                return [.spectrum(start:range.start,end:range.end,values:values)]
            }
        }
        if line.hasPrefix("and then hit any key to continue") || line.hasPrefix("Hit any key to continue") {
            problem=nil;asked=true
            return [.calibrate(instruction:last.trimmingCharacters(in:CharacterSet(charactersIn:", ")))]
        }
        if line.hasPrefix("Result is ") || line.hasPrefix("Making result XYZ:") {
            return Self.result(line).map{[$0]} ?? []
        }
        if line.hasPrefix("Spectrum from "),let start=between("from "," to").flatMap(Double.init),let end=between("to "," nm").flatMap(Double.init),start.isFinite,end.isFinite,start<end {
            spectrum=(start,end,between(" in "," steps").flatMap(Int.init));return []
        }
        if line.hasPrefix("Spot read stopped") {aborting=true;return [.stopped]}
        if line.contains("failed due to misread") {problem = .misread(reason:between("(",")") ?? "")}
        else if line.contains("sensor being in the wrong position") {problem = .position("")}
        else if case .position("")=problem,line.hasPrefix("(") {problem=nil;return [.warning(.position(between("(",")") ?? ""))]}
        else if line.contains("needs calibration") {problem=nil;return [.warning(.needsCalibration)]}
        else if line.contains("communication problem") {problem = .communication}
        else if line.hasPrefix("Got fatal error") {problem = .other(between("'","'") ?? line)}
        // After the first prompt, colon-delimited output can be a result
        else if !asked,let colon=line.firstIndex(of:":"),line.first?.isUppercase==true,!line.hasPrefix("Warning") {
            let key=line[..<colon].trimmingCharacters(in:CharacterSet(charactersIn:" ?")),value=line[line.index(after:colon)...].trimmingCharacters(in:.whitespaces)
            if !key.isEmpty,!value.isEmpty,key.count<=32,!key.contains(",") {return [.instrument(key:key,value:value)]}
        }
        return []
    }
}

extension SpotProblem {
    var guidance:(title:String,advice:String) {
        switch self {
        case .misread(let reason):
            let said=reason.lowercased()
            if said.contains("saturated") {return ("Too much light reached the sensor","Check for stray light at the sensor, then try again.")}
            return ("Reading failed","Hold the instrument still and try again.")
        case .position(let wanted):
            if let adapter=ArgyllCalibrationPrompt.adapter(wanted){return adapter}
            return ("The instrument’s head is in the wrong position",wanted.isEmpty ? "Turn the head to its measuring position, then read again.":wanted+". Then read again.")
        case .needsCalibration:
            return ("Calibration required","Click “Continue” and follow the calibration instructions.")
        case .communication:
            return ("Instrument disconnected","Check the cable and try again.")
        case .other(let detail):
            if let adapter=ArgyllCalibrationPrompt.adapter(detail){return adapter}
            return ("The instrument reported a problem",detail.isEmpty ? "Choose “Retry” to measure again or “Disconnect” to end the session.":detail+" · Choose “Retry” to measure again or “Disconnect” to end the session.")
        }
    }
}
