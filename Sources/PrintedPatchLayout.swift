import Foundation

/// Positions are (pass, step) in TIFF orientation, increasing right and down respectively
struct PrintedPatchLayout {
    let locations:[String]
    private(set) var positions:[(Int,Int)?]
    private(set) var passLabels=[String](),stepLabels=[String](),pages=[Range<Int>]()
    private(set) var hasKnownPages=false
    private(set) var paperAspect:CGFloat?
    var ranks:[Int:Int] {
        guard !positions.isEmpty,positions.allSatisfy({$0 != nil}) else{return [:]}
        let ordered=positions.indices.sorted{positions[$0]! < positions[$1]!}
        return Dictionary(uniqueKeysWithValues:ordered.enumerated().map{($0.element,$0.offset)})
    }

    static func patternProblem(pass:String,step:String)->String? {
        guard let x=PrintIndex(pass,observed:[]),let y=PrintIndex(step,observed:[]),
              let row=x.labels(1)?.first,!row.isEmpty,let patch=y.labels(1)?.first,!patch.isEmpty else{
            return "Check the row and patch patterns. Each needs a nonempty first label and a range that fits in a 32-bit index."
        }
        guard y.suffixStart(Array((row+patch).utf8))==row.utf8.count else{
            return "chartread can’t separate the row and patch in \(row+patch). Choose A1, 1A or patterns with distinct suffixes."
        }
        return nil
    }

    static func requireReadableLabels(_ table:WorkTable,generated:Bool=false)throws {
        let randomized=table.metadata["RANDOM_START"] != nil
        guard randomized || generated else{return}
        let pass=table.metadata["STRIP_INDEX_PATTERN"] ?? "A-Z, A-Z"
        let step=table.metadata["PATCH_INDEX_PATTERN"] ?? "0-9,@-9,@-9;1-999"
        guard let x=PrintIndex(pass,observed:[]),let y=PrintIndex(step,observed:[]),
              let column=table.fields.firstIndex(of:"SAMPLE_LOC"),!table.rows.isEmpty else{
            throw WorkError("Missing or invalid chart positions. Make a new layout with lettered or numbered rows before printing or scanning.")
        }
        let patchFirst=table.metadata["INDEX_ORDER"]=="PATCH_THEN_STRIP"
        let left=patchFirst ? y:x,right=patchFirst ? x:y
        let steps=table.metadata["STEPS_IN_PASS"].flatMap(Int.init)
        var claimed=Set<Int>()
        for row in table.rows {
            let label=row.indices.contains(column) ? row[column]:""
            let bytes=Array(label.utf8),split=right.suffixStart(bytes)
            guard split>0,split<bytes.count,let a=left.index(bytes[..<split]),let b=right.index(bytes[split...]) else{
                throw WorkError("chartread can’t separate the row and patch at “\(label)”. Make a new layout with A1 or 1A labels before printing or scanning.")
            }
            let (strip,patch)=patchFirst ? (b,a):(a,b)
            // ArgyllCMS 3.5 target/alphix.c multiplies a signed int by the full patch index range
            guard strip<=(Int(Int32.max)-patch)/y.count else{
                throw WorkError("Position \(label) exceeds chartread’s index limit. Make a new layout with A1 or 1A labels before printing or scanning.")
            }
            guard patch<(steps ?? y.count),claimed.insert(strip*y.count+patch).inserted else{
                throw WorkError("Chart position \(label) is repeated or outside the pass. Check the row and patch patterns before printing or scanning.")
            }
        }
    }

    init(_ table:WorkTable,pageCount:Int=0) {
        let column=table.fields.firstIndex(of:"SAMPLE_LOC")
        locations=column.map{i in table.rows.map{$0.indices.contains(i) ? $0[i]:""}} ?? []
        positions=Array(repeating:nil,count:locations.count)
        guard !locations.isEmpty else{return}
        let order=table.metadata["INDEX_ORDER"] ?? "STRIP_THEN_PATCH"
        guard order=="STRIP_THEN_PATCH" || order=="PATCH_THEN_STRIP" else{return}
        let patchFirst=order=="PATCH_THEN_STRIP"
        let needsHints=table.metadata["STRIP_INDEX_PATTERN"]==nil || table.metadata["PATCH_INDEX_PATTERN"]==nil
        let hints=needsHints ? locations.compactMap{value->(String,String)? in
            guard let initial=value.first else{return nil}
            let prefix=value.prefix(while:{$0.isASCII && $0.isNumber==initial.isNumber && ($0.isNumber || $0.isUppercase)})
            let suffix=value.dropFirst(prefix.count)
            guard !prefix.isEmpty,!suffix.isEmpty else{return nil}
            return patchFirst ? (String(suffix),String(prefix)):(String(prefix),String(suffix))
        }:[]
        guard let pass=PrintIndex(table.metadata["STRIP_INDEX_PATTERN"],observed:hints.map(\.0)),
              let step=PrintIndex(table.metadata["PATCH_INDEX_PATTERN"],observed:hints.map(\.1)) else{return}
        let unique=Dictionary(grouping:locations,by:{$0}).mapValues(\.count)
        let first=patchFirst ? step:pass,last=patchFirst ? pass:step
        var printedPass=[Int:String](),printedStep=[Int:String]()
        var mapped=positions
        var across=0,down=0
        for (row,location) in locations.enumerated() where unique[location]==1 {
            let bytes=Array(location.utf8)
            guard bytes.count>=2,bytes.count<=first.width+last.width else{continue}
            let strict=table.metadata["RANDOM_START"] != nil && !needsHints
            let start=strict ? last.suffixStart(bytes):max(1,bytes.count-last.width)
            let end=strict ? start:min(bytes.count-1,first.width)
            guard start>0,start<=end,end<bytes.count else{continue}
            var match:(x:Int,y:Int,split:Int)?
            for split in start...end {
                guard let a=first.index(bytes[..<split]),let b=last.index(bytes[split...]) else{continue}
                if match != nil {match=nil;break}
                match=patchFirst ? (b,a,split):(a,b,split)
            }
            guard let match else{continue}
            let leading=String(decoding:bytes[..<match.split],as:UTF8.self),trailing=String(decoding:bytes[match.split...],as:UTF8.self)
            let xName=patchFirst ? trailing:leading,yName=patchFirst ? leading:trailing
            guard (printedPass[match.x] ?? xName)==xName,(printedStep[match.y] ?? yName)==yName else{return}
            printedPass[match.x]=xName;printedStep[match.y]=yName
            mapped[row]=(match.x,match.y);across=max(across,match.x+1);down=max(down,match.y+1)
        }
        guard across>0,down>0 else{return}
        let limit=max(1_000_000,locations.count*8)
        let counts:[Int?]
        if let legacy=table.metadata["PASSES_IN_STRIPS"] {
            // PASSES_IN_STRIPS encodes each count as one base-62 character
            let alphabet=Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
            counts=legacy.utf8.map{alphabet.firstIndex(of:$0)}
        }else{
            counts=table.metadata["PASSES_IN_STRIPS2"]?.split(separator:",",omittingEmptySubsequences:false)
                .map{Int($0.trimmingCharacters(in:.whitespaces))} ?? []
        }
        var stripGroups=[Range<Int>](),end=0
        for count in counts {
            guard let n=count,n>0,n<=limit-end else{stripGroups=[];break}
            stripGroups.append(end..<end+n);end+=n
        }
        if let total=stripGroups.last?.upperBound {
            guard total>=across else{return}
            across=total
        }
        if let n=table.metadata["STEPS_IN_PASS"].flatMap(Int.init),n>0 {
            guard n>=down else{return}
            down=n
        }
        guard across<=limit/down,let x=pass.labels(across),let y=step.labels(down) else{return}
        let instrument=table.metadata["TARGET_INSTRUMENT"]?.uppercased() ?? ""
        // DTP41 and DTP51 can place multiple cut-apart strips on one TIFF
        let cutStrips=instrument.contains("DTP41") || instrument.contains("DTP51")
        hasKnownPages = !stripGroups.isEmpty && (!cutStrips || stripGroups.count==1 || stripGroups.count==pageCount)
        pages=hasKnownPages ? stripGroups:[0..<across]
        if hasKnownPages,let size=table.metadata["PAPER_SIZE"]?.split(separator:"x",omittingEmptySubsequences:false),size.count==2,
           let width=Double(size[0].trimmingCharacters(in:.whitespaces)),let height=Double(size[1].trimmingCharacters(in:.whitespaces)),
           width.isFinite,height.isFinite,width>0,height>0 {
            let ratio=width/height
            if ratio.isFinite,ratio>0 {paperAspect=CGFloat(ratio)}
        }
        positions=mapped;passLabels=x;stepLabels=y
        for (i,label) in printedPass {passLabels[i]=label}
        for (i,label) in printedStep {stepLabels[i]=label}
    }
}

/// Sheet numbers come from saved filenames because linked TIFFs can be renamed
struct PrintedChartPages {
    private var rasters=[Int:[URL]]()
    private(set) var count=0

    init(chartName:String,files:[(name:String,url:URL)]) {
        var numbers=Set<Int>()
        for file in files {
            let logical=URL(fileURLWithPath:file.name)
            guard let number=Self.number(of:logical,for:chartName),number>0 else{continue}
            numbers.insert(number)
            if ["tif","tiff"].contains(logical.pathExtension.lowercased()) {rasters[number,default:[]].append(file.url)}
        }
        // Gaps make sheet counts unreliable for cut-apart reader strips
        if numbers.min()==1,numbers.max()==numbers.count {count=numbers.count}
    }

    static func number(of page:URL,for chartName:String)->Int? {
        guard ["tif","tiff","ps","eps"].contains(page.pathExtension.lowercased()) else{return nil}
        let base=(chartName as NSString).deletingPathExtension,stem=page.deletingPathExtension().lastPathComponent
        if stem==base {return 1}
        guard stem.hasPrefix(base+"_") else{return nil}
        let suffix=stem.dropFirst(base.count+1)
        guard suffix.utf8.allSatisfy({(48...57).contains($0)}),let page=Int(suffix),page>0 else{return nil}
        return page
    }

    func images(for sheetCount:Int)->[URL?] {
        (0..<sheetCount).map{i in
            guard let candidates=rasters[i+1],candidates.count==1 else{return nil}
            return candidates[0]
        }
    }
}

/// Argyll lists the least significant character first. Ranges after the semicolon are inclusive.
private struct PrintIndex {
    private let digits:[[UInt8]],ranges:[ClosedRange<Int>]
    var width:Int {digits.count}
    var count:Int {ranges.reduce(0){$0+$1.count}}

    // chartread commits to the longest legal suffix even when a shorter split would work
    func suffixStart(_ label:[UInt8])->Int {
        var split=label.count
        for set in digits {
            guard split>0 else{break}
            let c=label[split-1]
            guard set.contains(c==48 && set.contains(64) ? 64:c),c != 64 else{break}
            split-=1
        }
        return split
    }
    init?(_ pattern:String?,observed:[String]) {
        let format:String
        if let pattern {format=pattern}
        else if let sample=observed.first(where:{!$0.isEmpty}) {
            if sample.utf8.allSatisfy({(65...90).contains($0)}) {
                format="A-Z, A-Z, A-Z, A-Z"
            }else if sample.utf8.allSatisfy({(48...57).contains($0)}) {
                let fixed=observed.first{$0.count>1 && $0.first=="0"}?.count
                guard (fixed ?? 1)<=9 else{return nil}
                let n=fixed ?? 9
                let groups=["0-9"]+Array(repeating:fixed==nil ? "@-9":"0-9",count:n-1)
                format=groups.joined(separator:",")+";"+String(repeating:"0",count:fixed.map{$0-1} ?? 0)+"1-"+String(repeating:"9",count:n)
            }else{return nil}
        }else{return nil}
        let parts=format.split(separator:";",omittingEmptySubsequences:false)
        guard (1...2).contains(parts.count) else{return nil}
        var alphabets=[[UInt8]](),capacity=1
        for field in parts[0].split(separator:",",omittingEmptySubsequences:false) {
            let bytes=Array(field.utf8)
            var set=[UInt8](),i=0
            while i<bytes.count {
                let start=bytes[i],low=start==64 ? 48:start
                let ranged=i+2<bytes.count && bytes[i+1]==45
                let high=ranged ? bytes[i+2]:low
                guard low>=32,high<127,low<=high else{return nil}
                set.append(start)
                if high>low{set.append(contentsOf:(low+1)...high)}
                i+=ranged ? 3:1
            }
            guard !set.isEmpty,Set(set.map{$0==64 ? 48:$0}).count==set.count,
                  alphabets.count<16,capacity<=Int(Int32.max)/set.count else{return nil}
            alphabets.append(set);capacity*=set.count
        }
        guard !alphabets.isEmpty else{return nil}
        digits=alphabets
        var allowed=[ClosedRange<Int>]()
        if parts.count==2 {
            for segment in parts[1].split(separator:",",omittingEmptySubsequences:false) {
                let ends=segment.split(separator:"-",omittingEmptySubsequences:false)
                guard ends.count==2,let low=Self.raw(Array(ends[0].utf8)[...],alphabets),
                      let high=Self.raw(Array(ends[ends.count-1].utf8)[...],alphabets),high>=low,
                      low>(allowed.last?.upperBound ?? -1) else{return nil}
                allowed.append(low...high)
            }
        }else{allowed=[0...capacity-1]}
        ranges=allowed
    }
    private static func raw(_ text:ArraySlice<UInt8>,_ digits:[[UInt8]])->Int? {
        guard !text.isEmpty,text.count<=digits.count else{return nil}
        var raw=0
        for i in digits.indices.reversed() {
            let set=digits[i],char=i<text.count ? text[text.endIndex-i-1]:32
            guard let n=set.firstIndex(of:char) ?? ((char==32 || char==48) ? set.firstIndex(of:64):nil) else{return nil}
            raw=raw*set.count+n
        }
        return raw
    }
    private func text(_ raw:Int)->[UInt8] {
        var value=raw,characters=[UInt8]()
        for set in digits{characters.append(set[value%set.count]);value/=set.count}
        return characters.reversed().drop(while:{$0==32 || $0==64}).map{$0==64 ? 48:$0}
    }
    func index(_ label:ArraySlice<UInt8>)->Int? {
        guard let raw=Self.raw(label,digits) else{return nil}
        let encoded=text(raw)
        // Accept zero-padded numeric labels even when the pattern emits unpadded numbers
        if !encoded.elementsEqual(label) {
            guard encoded.allSatisfy({(48...57).contains($0)}),label.allSatisfy({(48...57).contains($0)}),
                  encoded.drop(while:{$0==48}).elementsEqual(label.drop(while:{$0==48})) else{return nil}
        }
        var offset=0
        for range in ranges {
            if range.contains(raw){return offset+(raw-range.lowerBound)}
            offset+=range.count
        }
        return nil
    }
    func labels(_ count:Int)->[String]? {
        var result=[String]()
        for range in ranges {
            for raw in range.prefix(count-result.count){result.append(String(decoding:text(raw),as:UTF8.self))}
            if result.count==count{return result}
        }
        return nil
    }
}

enum ChartLabels:Int,CaseIterable {
    case letteredRows,numberedRows,custom
    static let letters="A-Z, A-Z, A-Z, A-Z",numbers="0-9,@-9,@-9;1-999"
    static let rowNumbers="0-9,@-9,@-9,@-9,@-9,@-9;1-999999",patchLetters="A-Z, A-Z"
    var title:String {
        switch self {
        case .letteredRows:return "Lettered rows (A1)"
        case .numberedRows:return "Numbered rows (1A)"
        case .custom:return "Custom patterns"
        }
    }
    var patterns:(row:String,patch:String)? {
        switch self {
        case .letteredRows:return (Self.letters,Self.numbers)
        case .numberedRows:return (Self.rowNumbers,Self.patchLetters)
        case .custom:return nil
        }
    }
    static func restored(fields:[String:String],choice:Int?)->(style:Self,row:String,patch:String) {
        let row=fields["x"] ?? "",patch=fields["y"] ?? ""
        if let choice,let style=Self(rawValue:choice) {
            let pair=style.patterns ?? (row,patch)
            return (style,pair.row,pair.patch)
        }
        guard fields["x"] != nil || fields["y"] != nil else{return (.letteredRows,letters,numbers)}
        // Legacy blank axes inherit numbered-row defaults, while absent axis keys select lettered rows
        let x=row.isEmpty ? rowNumbers:row,y=patch.isEmpty ? patchLetters:patch
        let priorLetters="A-Z, A-Z, A-Z"
        if x==rowNumbers && [patchLetters,priorLetters].contains(y) {return (.numberedRows,rowNumbers,patchLetters)}
        if [letters,priorLetters].contains(x) && [numbers,rowNumbers].contains(y) {return (.letteredRows,letters,numbers)}
        return (.custom,x,y)
    }
    // Randomized charts need labels that chartread can split back into strip and patch indices
    static func clash(rows:String,columns:String)->String? {
        PrintedPatchLayout.patternProblem(pass:rows,step:columns)
    }
}
