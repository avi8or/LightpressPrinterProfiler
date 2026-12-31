import Foundation

enum ChartReaderSettings {
    static let instruments=[("3p","i1Pro 3 Plus"),("i1","i1Pro / i1Pro 2"),("CM","ColorMunki"),
                            ("SS","SpectroScan"),("20","DTP20"),("22","DTP22"),("41","DTP41"),("51","DTP51"),("i1","i1Pro 3"),("i1","Saved i1Pro layout")]
    // Several i1Pro models share the -ii1 chart geometry
    static let savedI1=9

    static func recoverReader(in preset:inout TargetPreset,commands:[[String]],chart:String) {
        guard !chart.isEmpty,preset.menus["instrument"]==nil else{return}
        let matches=commands.filter{$0.last==chart && ($0.first=="printtarg" || $0.first?.hasSuffix("/printtarg")==true)}
        guard matches.count==1 else{return}
        var words=matches[0].dropFirst().dropLast().makeIterator(),options=[String:String]()
        while let word=words.next() {
            let flag=String(word.prefix(2)),value=String(word.dropFirst(2))
            guard options[flag]==nil else{return}
            switch flag {
            case "-x","-y","-I","-K":
                guard value.isEmpty,let operand=words.next(),!operand.isEmpty,!operand.hasPrefix("-") else{return}
            case "-i":break
            case "-a","-A","-M","-m":
                guard LayoutNumber.canonical(value,locale:Locale(identifier:"en_US_POSIX"))==value else{return}
            case "-R","-t","-T","-Q":
                let allowed=flag=="-R" ? 0...Int(Int32.max):(flag=="-Q" ? 1...16:2...9600)
                guard let number=Int(value),allowed.contains(number) else{return}
            case "-p":
                let size=value.split(separator:"x",omittingEmptySubsequences:false)
                guard size.count==2,size.allSatisfy({Double($0).map{$0.isFinite && $0>0}==true}) else{return}
            case "-P","-h","-L","-n","-b","-c","-s","-S","-r","-v","-C","-D","-e","-U":
                guard value.isEmpty else{return}
            default:return
            }
            options[flag]=value
        }
        let flags=Set(options.keys)
        for group in [["-n","-b","-c"],["-s","-S"],["-I","-K"],["-M","-m"],["-t","-T","-e"]] {
            guard flags.intersection(group).count<=1 else{return}
        }
        func scale(_ key:String,_ flag:String,_ range:ClosedRange<Double>)->String? {
            let argument=options[flag] ?? "1",saved=preset.fields[key] ?? argument
            guard let a=Double(argument),range.contains(a),let b=Double(saved),range.contains(b) else{return nil}
            return saved
        }
        guard let code=options["-i"],let reader=code=="i1" ? savedI1:instruments.firstIndex(where:{$0.0==code}),
              let factor=scale("scale","-a",0.25...4),let gap=scale("gapScale","-A",0.1...8) else{return}
        let guide=preset.menus["guide"] ?? (flags.contains("-P") ? 1:2)
        preset.menus["instrument"]=reader
        preset.menus["guide"]=guide
        let choices=["packing":flags.contains("-h") ? 1:0,"clip":flags.contains("-L") ? 1:0,
                     "gap":flags.contains("-n") ? 3:flags.contains("-b") ? 2:flags.contains("-c") ? 1:0,
                     "recognition":flags.contains("-S") ? 2:flags.contains("-s") ? 1:0]
        for (key,value) in choices where preset.menus[key]==nil {preset.menus[key]=value}
        // Named exports pair -r with the prepared chart ID even for randomized plans
        if preset.menus["order"]==nil,flags.contains("-r"),!flags.contains("-R") {preset.menus["order"]=2}
        preset.fields["scale"]=factor
        preset.fields["gapScale"]=gap
        completePatchSize(in:&preset)
    }

    static func completePatchSize(in preset:inout TargetPreset) {
        guard let reader=preset.menus["instrument"],
              let geometry=I1ChartGeometry(instrument:reader,guide:preset.menus["guide"] ?? 2,polarized:preset.menus["condition"]==1),
              let factor=preset.fields["scale"].flatMap(Double.init),(0.25...4).contains(factor) else{return}
        if preset.fields["length"]==nil {preset.fields["length"]=String(format:"%.10g",geometry.along*factor)}
        if preset.fields["across"]==nil {preset.fields["across"]=String(format:"%.10g",geometry.across*factor)}
    }

    static func supportsSpacers(_ instrument:Int)->Bool {![3,4,5].contains(instrument)}
    static func spacing(instrument:Int,gap:Int,scale:Double)->[String] {
        guard supportsSpacers(instrument) else{return []}
        if gap==3 {return ["-n"]}
        var options=["-A"+String(scale)]
        if gap==1 {options.append("-c")}
        if gap==2 {options.append("-b")}
        return options
    }
    static func canProbeBoxes(_ flags:[String])->Bool {
        !flags.contains("-i20") && !(flags.contains("-iSS") && flags.contains("-h"))
    }
    static func spacerAdvice(instrument:Int,gap:Int,total:Int,inputOrder:Bool)->String? {
        guard supportsSpacers(instrument),gap==3,(total>200 || inputOrder) else{return nil}
        return "Touching patches can make a strip hard to read. Keep spacers for input order or more than 200 patches."
    }
    static func requireCompatible(_ flags:[String])throws {
        guard flags.contains("-s") || flags.contains("-S") else{return}
        if flags.contains("-i20") {throw WorkError(PatchSheetCapacity.templateWarning)}
        if flags.contains("-iSS"),flags.contains("-h") {
            throw WorkError("SpectroScan templates use rectangular patches. Choose standard packing or set Scan template to None.")
        }
    }
}

struct SupplementalSheet:Equatable {
    let width:Double,length:Double,margin:Double
    let instrument:Int,sixteenBit:Bool
    let scale,span,gapScale:Double
    let roll,across,polarized:Bool
    let guide,packing,clip,gap,recognition:Int

    init(width:Double,length:Double,margin:Double,instrument:Int,sixteenBit:Bool,preset:TargetPreset?,feed:DraftPaper.Feed?=nil)throws {
        self.width=width;self.length=length;self.margin=margin
        self.instrument=instrument;self.sixteenBit=sixteenBit
        guard ChartReaderSettings.instruments.indices.contains(instrument) else{throw WorkError("Choose a reader in Target Layout.")}
        guard (0...50).contains(margin) else{throw WorkError("Margins are 0 to 50 mm.")}
        let minimumSide=2*margin+20
        if minimumSide>=30,min(width,length)<=minimumSide {
            throw WorkError("Each side must exceed \(dimensionValue(minimumSide)) mm with these margins.")
        }
        guard (30...2500).contains(width) else{throw WorkError("Paper width must be 30 to 2,500 mm.")}
        guard (30...3000).contains(length) else{throw WorkError("Paper length must be 30 to 3,000 mm.")}
        let same=preset?.menus["instrument"]==instrument
        let menus=same ? (preset?.menus ?? [:]):[:],fields=same ? (preset?.fields ?? [:]):[:]
        roll=(feed ?? preset.flatMap(DraftPaper.init)?.feed) == .roll
        across=preset?.menus["direction"]==1
        polarized=instrument==0 && menus["condition"]==1
        let savedGuide=menus["guide"] ?? 2
        guard (0...2).contains(savedGuide) else{throw WorkError("Supplemental charts need a verified pass length. Choose a standard guide in Target Layout.")}
        guide=savedGuide
        let geometry=I1ChartGeometry(instrument:instrument,guide:guide,polarized:polarized)
        let minimum=geometry?.minimumScale ?? 0.25
        let initial=instrument==0 ? 1.1:1
        scale=max(minimum,fields["scale"].flatMap(Double.init) ?? initial)
        let spacers=ChartReaderSettings.supportsSpacers(instrument)
        gap=spacers ? menus["gap"] ?? 0:0
        gapScale=spacers && gap != 3 ? fields["gapScale"].flatMap(Double.init) ?? 1:1
        clip=menus["clip"] ?? 0
        packing=[2,3].contains(instrument) ? menus["packing"] ?? 0:0
        recognition=menus["recognition"] ?? 0
        guard (0.25...4).contains(scale),(0.1...8).contains(gapScale),(0...3).contains(gap),(0...2).contains(recognition) else{
            throw WorkError("Check patch size, spacers and scan template in Target Layout.")
        }
        let full=across ? width:length
        if guide==2 {span=full}
        else{
            let limit=geometry?.maximumTravel ?? 3000
            let entered=fields["span"].flatMap(Double.init) ?? (guide==0 ? preset?.rulerSpan:preset?.manualSpan) ?? limit
            guard (30...limit).contains(entered) else{throw WorkError("Set the pass span between 30 and \(dimensionValue(limit)) mm in Target Layout.")}
            span=min(entered,full)
        }
        guard span>minimumSide else{throw WorkError("Pass span must exceed \(dimensionValue(minimumSide)) mm with these margins.")}
        try ChartReaderSettings.requireCompatible(flags(dpi:45))
    }

    var options:[String] {
        var args=[String]()
        if guide != 2 {args.append("-P")}
        if clip==1 {args.append("-L")}
        if packing==1 {args.append("-h")}
        args+=ChartReaderSettings.spacing(instrument:instrument,gap:gap,scale:gapScale)
        if recognition>0 {args.append(recognition==1 ? "-s":"-S")}
        return args
    }

    func flags(dpi:Int)->[String] {
        ["-i"+ChartReaderSettings.instruments[instrument].0,"-a"+String(scale),(sixteenBit ? "-T":"-t")+String(dpi),"-M"+String(margin)]+options
    }

    func capacity(journal:TaskJournal?=nil)throws->PatchSheetCapacity {
        try TargetExport.supplementalCapacity(width:across ? length:width,height:span,margin:margin,
            instrument:ChartReaderSettings.instruments[instrument].0,sixteenBit:sixteenBit,scale:scale,layoutOptions:options,journal:journal)
    }

    func settings(count:Int,dpi:Int,stock:Int)->TargetPreset {
        var settings=TargetPreset(fields:["width":String(width),"height":String(length),"dpi":String(dpi),"margin":String(margin),
            "scale":String(scale),"span":String(span),"gapScale":String(gapScale),"total":String(count)],
            menus:["instrument":instrument,"format":sixteenBit ? 0:1,"stock":stock,"condition":polarized ? 1:0,
                   "guide":guide,"packing":packing,"gap":gap,"clip":clip,"recognition":recognition,"direction":across ? 1:0,
                   "feed":roll ? 1:0,"cuts":1,"basis":0,"autoReserve":0,"cal":0],
            rulerSpan:guide==0 ? span:515,manualSpan:guide==1 ? span:260,calibration:nil,plannerTotal:count,validation:0,repeats:0,boundary:0)
        DraftPaper(settings)?.apply(to:&settings)
        return settings
    }
    func estimate(_ capacity:PatchSheetCapacity,count:Int?)->String {
        let unit=roll ? "cut":"sheet"
        let fit=capacity.reserved>0 ? "\(capacity.first.formatted()) first \(unit) · \(capacity.nominal.formatted()) thereafter":
            "\(capacity.first.formatted()) \(capacity.first==1 ? "patch":"patches") per \(unit)"
        guard let count else{return fit}
        let pages=capacity.pages(for:count)
        return fit+" · \(pages.formatted()) \(unit)\(pages==1 ? "":"s") needed"
    }
    func export(_ target:SupplementalTarget,dpi:Int,stock:Int,condition:[String:String],capacity:PatchSheetCapacity)->TargetExport {
        let n=target.patches.count
        let saved=settings(count:n,dpi:dpi,stock:stock)
        return TargetExport(printCondition:condition,preset:saved,total:n,capacity:capacity.nominal,pages:capacity.pages(for:n),
                            width:width,fullLength:length,finalLength:length,scanSpan:span,across:across,argyll:false,flags:flags(dpi:dpi),
                            supplemental:target,firstPageReserve:capacity.reserved)
    }

    var detail:String {
        var details=[roll ? "Equal roll cuts":"Sheets",across ? "Across feed":"Along feed"]
        if let geometry=I1ChartGeometry(instrument:instrument,guide:guide,polarized:polarized) {
            let patch=geometry.patchSize(scale:scale)
            details.append((polarized ? "M3 · ":"")+dimensionValue(patch.height)+" × "+dimensionValue(patch.width)+" mm patches")
            details.append(dimensionValue(guide==2 ? min(260,span):span)+" mm pass limit")
        }
        return details.joined(separator:" · ")
    }
}
