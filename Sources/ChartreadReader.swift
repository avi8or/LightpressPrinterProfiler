import Foundation

enum ScanProblem:Equatable {
    case misread(reason:String)
    case wrongStrip(read:String,wanted:String)
    case unexpected(deltaE:Double?)
    case needsCalibration
    case communication
    case other(String)
}

enum ScanEvent:Equatable {
    case calibrate(whiteReference:Bool,instruction:String?=nil,instrumentButton:Bool=false)
    case calibrated
    case ready(strip:String,allRead:Bool,again:Bool=false)
    case patch(location:String,allRead:Bool,again:Bool)
    case patchRead
    /// Menu keys sent after ready but before awaiting can be discarded
    case awaiting
    case read(reversed:Bool)
    case problem(ScanProblem,useAnyway:Bool)
    /// Location reported by chartread when confirming an incomplete scan
    case confirmUnread(location:String)
    case unknownPrompt(String)
}

struct ChartreadReader {
    private var pending="",problem:ScanProblem?,last=""

    /// Prompts can end without a newline and span multiple calls
    mutating func feed(_ text:String)->[ScanEvent] {
        var events=[ScanEvent]()
        pending += text
        var lines=pending.components(separatedBy:CharacterSet(charactersIn:"\r\n"))
        pending=lines.removeLast()
        for line in lines {events += read(line,complete:true)}
        let prompt=read(pending,complete:false)
        if !prompt.isEmpty {pending="";events += prompt}
        return events
    }

    private mutating func read(_ raw:String,complete:Bool)->[ScanEvent] {
        let line=raw.trimmingCharacters(in:.whitespaces)
        guard !line.isEmpty else{return []}
        func between(_ open:String,_ close:String)->String? {
            guard let start=line.range(of:open),let end=line.range(of:close,range:start.upperBound..<line.endIndex) else{return nil}
            return String(line[start.upperBound..<end.lowerBound])
        }
        defer{if complete {last=ArgyllCalibrationPrompt.join(last,line)}}
        if line.contains("to retry") {
            let found=problem ?? .other(last);problem=nil
            return [.problem(found,useAnyway:line.contains("use it anyway"))]
        }
        // Wait for the final [y/n] because the patch location arrives earlier
        if line.hasPrefix("Done ?"),line.contains("unread patch"),line.contains("[y/n]") {
            return [.confirmUnread(location:between(", ",")") ?? "")]
        }
        // The terminal can echo a key on the prompt line
        if line.contains("any other key to start:") || line.contains("Trigger instrument switch to start reading.") || line.contains("<return> or <space> to read:") {return [.awaiting]}
        if line.hasPrefix("Enter patch to go to:"){return [.unknownPrompt("Enter patch to go to:")]}
        let standing=["Trigger instrument switch","or hit Esc or Q to abort","and then hit any key"],asks=["hit ","press ","key","[y/n]","<return>"]
        let asking=line.hasSuffix(":") || line.hasSuffix("return to continue, Esc or 'q' to give up")
        let question=asking && asks.contains(where:line.lowercased().contains) && !standing.contains(where:line.contains) && !line.hasPrefix("Done ?")
        if question{return [.unknownPrompt(line)]}
        guard complete else{return []}
        if line.hasPrefix("Click the instrument on its reflective white reference") {
            problem=nil
            return [.calibrate(whiteReference:true,instruction:line.trimmingCharacters(in:CharacterSet(charactersIn:", ")),instrumentButton:true)]
        }
        if line.hasPrefix("and then hit any key to continue") || line.hasPrefix("Hit any key to continue") {
            problem=nil
            let detail=last.trimmingCharacters(in:CharacterSet(charactersIn:", "))
            return [.calibrate(whiteReference:last.contains("white reference"),instruction:detail.isEmpty ? nil:detail)]
        }
        if line.hasPrefix("Calibration complete") {return [.calibrated]}
        if line.hasPrefix("Ready to read strip pass ") {
            let name=line.dropFirst("Ready to read strip pass ".count).prefix{!$0.isWhitespace}
            return [.ready(strip:String(name),allRead:line.contains("ALL ROWS READ"),again:line.contains("This row has been read"))]
        }
        if line.hasPrefix("Ready to read patch '"),let place=between(" at '","'"),!place.isEmpty {
            return [.patch(location:place,allRead:line.contains("All patches read!"),again:line.contains("Already read"))]
        }
        if line.hasPrefix("Patch read OK") {return [.patchRead]}
        if line.hasPrefix("Strip read OK") {return [.read(reversed:line.contains("reverse direction"))]}
        if line.contains("failed due to misread") {problem = .misread(reason:between("(",")") ?? "")}
        else if line.contains("Seem to have read strip pass"),let read=between("strip pass "," rather"),let wanted=between("rather than ","!") {problem = .wrongStrip(read:read,wanted:wanted)}
        else if line.contains("unexpected response") {
            let delta=between("(DeltaE ",")").flatMap{Double($0.trimmingCharacters(in:.whitespaces))}
            problem = .unexpected(deltaE:delta.flatMap{$0.isFinite && $0>=0 ? $0:nil})
        }
        else if line.contains("needs calibration") {problem = .needsCalibration}
        else if line.contains("communication problem") {problem = .communication}
        else if line.contains("read failed due unexpected error") {problem = .other(between(":'","'") ?? line)}
        return []
    }
}

extension ScanProblem {
    /// Patch number from a misread message, interpreted as a one-based strip position
    var patch:Int? {
        guard case .misread(let reason)=self,let named=reason.range(of:#"patch \d+"#,options:[.regularExpression,.caseInsensitive]) else{return nil}
        return Int(reason[named].filter(\.isNumber))
    }
    var kind:Int {
        switch self {
        case .misread:return 0
        case .wrongStrip:return 1
        case .unexpected:return 2
        case .needsCalibration:return 3
        case .communication:return 4
        case .other:return 5
        }
    }
}

struct ScanGuidance:Equatable {
    let title:String,advice:String

    init(_ problem:ScanProblem,strip:String,canKeep:Bool=false) {
        let assignment=canKeep && !strip.isEmpty ? " These values will be assigned to row \(strip).":""
        switch problem {
        case .misread(let reason):
            let said=reason.lowercased()
            let (cause,advice):(String,String)
            if said.contains("too short") {(cause,advice)=("the scan ended early","Start on the paper before the first patch and keep moving until you are past the last one.")}
            else if said.contains("slow down") || said.contains("not enough samples") {(cause,advice)=("scanned too fast","Drag more slowly and at an even speed across the whole row.")}
            else if said.contains("not enough patches") {(cause,advice)=("the instrument detected too few patches","Scan the whole row at a steady speed, with the instrument flat on the ruler.")}
            else if said.contains("too many") {(cause,advice)=("the instrument detected extra patches","Check the ruler is on row \(strip) and keep the instrument straight along it.")}
            else if said.contains("inconsistent") {
                let named=problem.patch.map{"patch \($0)"}
                (cause,advice)=((named ?? "a patch")+" read unevenly","Keep the instrument flat and straight, and check "+(named ?? "the row")+" for a crease or a mark.")
            }
            else if said.contains("saturated") {(cause,advice)=("too much light reached the sensor","Check the measurement condition and hold the instrument flat on the paper.")}
            else if said.contains("position") {(cause,advice)=("the instrument’s head is in the wrong position","Turn the head to its measuring position.")}
            else {(cause,advice)=("the instrument couldn’t identify the patches","Scan again at a steady speed. Check the console for details.")}
            title="Row \(strip) wasn’t read: "+cause;self.advice=advice
        case .wrongStrip(let read,let wanted):
            title="That looked like row \(read), not row \(wanted)"
            advice="Align the ruler with row \(wanted) and scan again."+assignment
        case .unexpected(let deltaE):
            if let deltaE,deltaE.isFinite,deltaE>=0 {
                title=String(format:"Row %@ has a patch far from its expected color (ΔE %.0f)",strip,deltaE)
            }else{title="The reader flagged an unexpected color. ΔE unavailable."}
            advice="Check the paper and row, then scan again."+assignment
        case .needsCalibration:
            title="Calibration required";advice="Place it on its white reference, then continue."
        case .communication:
            title="Lost contact with the instrument";advice="Check its cable, then try again."
        case .other(let detail):
            if let adapter=ArgyllCalibrationPrompt.adapter(detail) {
                title=adapter.title;advice=adapter.advice
            }else{
                title="The instrument reported a problem";advice="Check the console for details. Try again or stop the scan."
            }
        }
    }
}

struct ScanRetryPolicy:Equatable {
    var misread=0,wrongStrip=0,unexpected=0
    func attempts(for problem:ScanProblem)->Int {
        switch problem {
        case .misread:return min(3,max(0,misread))
        case .wrongStrip:return min(3,max(0,wrongStrip))
        case .unexpected:return min(3,max(0,unexpected))
        case .communication:return 1
        case .needsCalibration,.other:return 0
        }
    }
}

struct ScanRetries {
    private var strip="",used:[Int:Int]=[:]
    mutating func automatic(_ problem:ScanProblem,strip current:String,policy:ScanRetryPolicy)->(attempt:Int,of:Int)? {
        if current != strip {strip=current;used=[:]}
        let allowed=policy.attempts(for:problem),spent=used[problem.kind] ?? 0
        guard spent<allowed else{return nil}
        used[problem.kind]=spent+1;return (spent+1,allowed)
    }
    mutating func stripRead(){used=[:];strip=""}
}
