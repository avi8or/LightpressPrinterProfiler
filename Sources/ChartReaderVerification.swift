import Foundation

func verifyChartReaders(in root:URL)throws {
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
