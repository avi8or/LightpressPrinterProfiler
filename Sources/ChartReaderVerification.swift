import Foundation

func verifyPaperAllowanceChoices()throws {
    typealias Choices=SupplementalChartDialog.PaperChoices
    let sheet=try PatchSheetCapacity(log:"Test patches per row = 10\npatches per page = 100\n")
    let reserved=PatchSheetCapacity(nominal:100,reserved:10)
    guard sheet.savingOnePage(from:100)==nil,
          reserved.savingOnePage(from:100)==90,
          reserved.allowance(sheets:2,rollMM:nil,length:304.8)==190,
          reserved.allowance(sheets:100000,rollMM:nil,length:304.8)==100_000,
          reserved.allowance(sheets:nil,rollMM:7*304.8,length:304.8)==690,
          reserved.allowance(sheets:nil,rollMM:1.5*304.8,length:304.8)==90,
          reserved.allowance(sheets:nil,rollMM:1.5*304.8,length:304.8,partial:{$0==152 ? 30:0})==120 else{
        throw WorkError("A paper allowance dropped a cut, added a partial cut or counted the identification row twice.")
    }
    let keep=Choices(sheet:reserved,count:85,range:4...10003,group:"patches",cutMM:nil,limit:190)
    guard keep.blocker==nil,keep.count==85,keep.smaller==nil,keep.larger==190 else{
        throw WorkError("The allowance changed a count that already fit.")
    }
    for length:Double? in [nil,304.8] {
        for total in [101,100+sheet.row] {
            let options=Choices(sheet:sheet,count:total,range:4...10003,group:"patches",cutMM:length,limit:100)
            guard options.blocker != nil,options.smaller==100,options.larger==nil,
                  options.use(total).contains(length==nil ? "2 sheets":"2 cuts"),
                  options.use(100).contains(length==nil ? "1 sheet":"1 cut") else{
                throw WorkError("A full or partial row hid the smaller layout.")
            }
            let reduced=try SupplementalTarget.verification(newCount:options.smaller!-3,controls:3,
                fit:[[0,0,0],[1,1,1],[1,0,0]],avoiding:[],encoding:TargetEncoding(flags:["-T"]),
                seed:5,profileSHA256:nil,fitSHA256:nil)
            guard reduced.patches.count==100,reduced.patches.filter({$0.role=="control"}).count==3 else{
                throw WorkError("Fitting a verification chart changed its repeat count.")
            }
        }
        let wanted=Choices(sheet:sheet,count:101,range:101...101,group:"wanted colors",cutMM:length,limit:100)
        guard wanted.smaller==nil,wanted.larger==nil,wanted.blocker?.contains("101 required wanted colors need 2")==true else{
            throw WorkError("A fixed wanted-color set could be reduced.")
        }
    }
    let deep=TargetEncoding(flags:["-T"]),shallow=TargetEncoding(flags:["-t"])
    let colors=[[0.0,0,0],[1.0,1,1],deep.delivered([0.5,0.25,0.25])]
    let limits=[deep,shallow].map{encoding in Set(colors.compactMap(encoding.reproducible).map(encoding.key)).count}
    let issue=SupplementalChartDialog.repeatIssue
    guard limits==[3,2],issue(3,limits,1)?.contains("16-bit")==true,issue(3,limits,0)==nil,
          issue(3,limits,1) != nil,issue(3,[2,2],1)?.contains("16-bit")==false else{
        throw WorkError("Changing TIFF depth failed to recheck refinement repeats.")
    }
    let refine=SupplementalChartDialog.Refinement(additions:[.shadows:60,.reds:40],repeats:3,checks:7)
    for n in [12,100,110,150,1010] {
        let adjusted=refine.distribution(n)
        guard refine.range.contains(n),adjusted.count==2,adjusted.values.allSatisfy({(1...500).contains($0)}),
              adjusted.values.reduce(0,+)==n-10 else{throw WorkError("Resizing dropped a region or displaced a fixed check.")}
    }
    let strip=try SupplementalTarget.local(selected:colors,neighbors:ProofNeighborhood.neighbors(of:colors),training:false,
        fitControls:[],encoding:deep,profileSHA256:nil,fitSHA256:nil)
    let short=try strip.localStrip(count:6,selected:colors,encoding:deep)
    guard short.patches.count==6,short.patches.filter({$0.role=="control"})==strip.patches.filter({$0.role=="control"}),
          short.patches.prefix(3).map(\.rgb)==colors,(try? strip.localStrip(count:5,selected:colors,encoding:deep))==nil else{
        throw WorkError("Shortening a local strip dropped a requested color or a control.")
    }
}

func verifyChartReaders(in root:URL)throws {
    try verifyPaperAllowanceChoices()
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    func check(_ condition:Bool,_ reason:String)throws {
        if !condition {throw WorkError("Print settings · "+reason)}
    }
    let reader=ChartReaderSettings.self
    let indexed=PatchSheetCapacity(nominal:570,reserved:30)
    for (count,pages,last) in [(540,1,540),(541,2,1),(570,2,30),(571,2,31),(729,2,189),(1110,2,570),(1111,3,1)] {
        try check(indexed.pages(for:count)==pages && indexed.patches(on:pages,total:count)==last,
                  "DTP20 page break for \(count) patches")
    }
    for (feed,unit) in [(DraftPaper.Feed.sheets,"sheet"),(.roll,"cut")] {
        let paper=try SupplementalSheet(width:210,length:297,margin:6,instrument:4,sixteenBit:false,preset:nil,feed:feed)
        let first=paper.estimate(indexed,count:nil)
        try check(first=="\(540.formatted()) first \(unit) · \(570.formatted()) thereafter" &&
                  paper.estimate(indexed,count:541)==first+" · \(2.formatted()) \(unit)s needed","DTP20 \(unit) estimate")
    }
    for index in 0..<reader.instruments.count {
        let spacers = ![3,4,5].contains(index)
        try check(reader.spacing(instrument:index,gap:1,scale:2)==(spacers ? ["-A2.0","-c"]:[]),"spacer color and scale")
        try check(reader.spacing(instrument:index,gap:3,scale:2)==(spacers ? ["-n"]:[]),"no spacer scale when patches touch")
        for (count,input) in [(200,false),(201,false),(12,true)] {
            try check((reader.spacerAdvice(instrument:index,gap:3,total:count,inputOrder:input) != nil)==(spacers && (input || count>200)),"strip guidance")
        }
    }
    for flag in ["-s","-S"] {
        for setup in [["-iSS","-h"],["-i20"]] {
            try check(!reader.canProbeBoxes(setup) && (try? reader.requireCompatible(setup+[flag]))==nil,"unsupported template")
        }
        try reader.requireCompatible(["-iCM","-h",flag])
        try reader.requireCompatible(["-iSS",flag])
    }
    let dtp=try [[],["-S"],["-s"]].map{layout in
        try TargetExport.supplementalCapacity(width:210,height:297,margin:6,instrument:"41",sixteenBit:true,layoutOptions:layout)
    }
    try check(dtp.map(\.first)==[375,375,350],"DTP41 template allowances \(dtp.map(\.first))")
    let hex=try TargetExport.supplementalCapacity(width:210,height:297,margin:6,instrument:"SS",sixteenBit:true,layoutOptions:["-h"])
    try check(hex.row==45 && hex.nominal==1170,"SpectroScan hex packing")
    let double=try TargetExport.supplementalCapacity(width:210,height:297,margin:6,instrument:"CM",sixteenBit:true,layoutOptions:["-h","-S"])
    try check(double.row>0,"ColorMunki double density")
    let input=TargetPreset(fields:["width":"914.4","height":"100","scale":"1","span":"150","gapScale":"1.1"],
        menus:["instrument":0,"guide":1,"condition":1,"recognition":2,"direction":1,"feed":1],
        rulerSpan:515,manualSpan:150,plannerTotal:12,validation:0,repeats:0,boundary:0)
    let sheet=try SupplementalSheet(width:914.4,length:100,margin:6,instrument:0,sixteenBit:true,preset:input)
    let flags=sheet.flags(dpi:60),capacity=try sheet.capacity()
    try check(sheet.roll && sheet.across && sheet.polarized && sheet.span==150 &&
              Set(["-a1.1","-P","-A1.1","-S"]).isSubset(of:Set(flags)),"lost polarized or pass settings")
    let encoding=TargetEncoding(flags:flags)
    let selected=(0..<capacity.first).map{encoding.delivered([Double($0)/Double(capacity.first),0.6,0.5])}
    let strip=try SupplementalTarget.local(selected:selected,neighbors:[],training:false,fitControls:[],encoding:encoding,profileSHA256:nil,fitSHA256:nil)
    let job=sheet.export(strip,dpi:60,stock:0,condition:[:],capacity:capacity)
    try check(job.pages==2 && sheet.estimate(capacity,count:job.total).contains("2 cuts needed"),"incorrect local strip length")
    let folder=root.appendingPathComponent("Short pass")
    try job.write(to:folder,chartName:"Short pass")
    let design=try ChartAssets.designs(in:folder,project:UUID(),index:0)[0]
    let saved=try design.verifiedPaper()
    try check(saved?.feed == .roll && Double(saved?.current.width ?? "")==914.4 && design.pages.count==job.pages,"incorrect saved roll")
    let chart=try WorkTable.read(design.url)[0]
    try check(chart.rows.count==job.total && Int(chart.metadata["STEPS_IN_PASS"] ?? "")==capacity.row,"lost strip patches")
    let templates=try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter{$0.pathExtension=="cht"}
    try check(templates.count==2,"expected two template files")
    for template in templates {
        let boxes=try String(contentsOf:template,encoding:.utf8).split(separator:"\n").map{$0.split(whereSeparator:\.isWhitespace)}
        let patches=boxes.filter{$0.count==11 && $0[0]=="X" && $0[1]==$0[2]}
        try check(!patches.isEmpty && patches.allSatisfy{Double($0[5])==17.6 && Double($0[6])==22},"M3 patch dimensions")
    }
    print("Verified templates, effective spacers, M3 patches, travel, and two equal cuts at 36 inches.")
}

func verifyChartTickets(in root:URL)throws {
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let journal=TaskJournal("Checking paper capacity",cancellation:Progress(totalUnitCount:0))
    let capacity=try TargetExport.supplementalCapacity(width:80,height:150,margin:6,instrument:"i1",sixteenBit:true,journal:journal)
    guard try journal.savedText(in:root).contains("printtarg -v") else{throw WorkError("The capacity check omitted printtarg from its task log.")}
    journal.cancellation?.requestFileCancellation()
    do {
        _=try TargetExport.supplementalCapacity(width:80,height:150,margin:6,instrument:"i1",sixteenBit:true,journal:journal)
        throw WorkError("A canceled capacity check still ran.")
    }catch is CancellationError {}
    for n in [33,115] {
        let preset=TargetPreset(fields:["total":String(n)],menus:["source":1],rulerSpan:260,manualSpan:260,
            plannerTotal:n,validation:0,repeats:0,boundary:10,gray:4)
        let layout=["-ii1","-R17"]
        let pages=capacity.pages(for:n)
        let preview=TargetExport(printCondition:[:],preset:preset,total:n,capacity:capacity.nominal,pages:pages,
            width:80,fullLength:150,finalLength:150,scanSpan:150,across:false,argyll:false,
            flags:layout+["-M6","-T45"],encodingFlags:layout+["-m6"])
        let prepared=try PreparedPatchLayout(preview)
        for eps in [false,true] {
            for suppress in [false,true] {
                let stem="Job \(n) "+(eps ? "EPS":"PS")+(suppress ? " suppress":" include")
                let dir=root.appendingPathComponent(stem)
                var job=preview
                job.encodingFlags=nil;job.preparedLayout=prepared
                job.flags=layout+["-m6"]+(eps ? ["-e"]:[])+(suppress ? ["-U"]:[])
                try job.write(to:dir,chartName:stem)
                let files=try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil).filter{$0.pathExtension==(eps ? "eps":"ps")}
                let commands=try JSONDecoder().decode([[String]].self,from:Data(contentsOf:dir.appendingPathComponent("commands.json")))
                let log=try String(contentsOf:dir.appendingPathComponent("generation.log"),encoding:.utf8)
                guard files.count==(eps ? pages:1),commands.last?.contains("-U")==suppress,commands.last?.contains("-f")==false,
                      log.contains("Verified the CUPS ticket") else{throw WorkError("Incorrect vector export for "+stem)}
                for file in files {
                    let contents=try String(contentsOf:file,encoding:.utf8)
                    guard contents.contains(ChartPrintTicket.request) != suppress,contents.contains("setrgbcolor") else{throw WorkError("Incorrect ticket or RGB operator in "+file.lastPathComponent)}
                }
            }
        }
    }
    print("Verified RGB and CUPS tickets for one and three pages of named PostScript and EPS output.")
}
