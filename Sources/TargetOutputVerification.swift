import Foundation

func verifyTargetOutput(in root:URL)throws {
    func labels(_ pass:String,_ step:String,_ values:[String],reverse:Bool=false)->WorkTable {
        WorkTable(kind:"CTI2",metadata:["RANDOM_START":"17","STRIP_INDEX_PATTERN":pass,"PATCH_INDEX_PATTERN":step,
                                         "INDEX_ORDER":reverse ? "PATCH_THEN_STRIP":"STRIP_THEN_PATCH"],
                  fields:["SAMPLE_LOC"],rows:values.map{[$0]})
    }
    let x=ChartLabels.letters,y=ChartLabels.numbers
    let legacy=ChartLabels.rowNumbers
    try PrintedPatchLayout.requireReadableLabels(labels(x,legacy,["CAP1"]))
    for bad in [labels(x,legacy,["CAQ1"]),labels(x,legacy,["GCI1"]),labels(x,y,["A1","A01"]),
                labels("A-Z, 2-9;A-X,2A-9Z","A-Z, A-Z, A-Z",["CF"]),
                labels(x,legacy,["1CAQ"],reverse:true)] {
        guard (try? PrintedPatchLayout.requireReadableLabels(bad))==nil else{throw WorkError("An ambiguous or overflowing randomized label was accepted.")}
    }
    for good in [labels(x,y,["GCI1","CAQ1","CAP1"]),labels(legacy,ChartLabels.patchLetters,["5001A","2149A","2148A"]),
                 labels("A-K","L-Z, L-Z",["CQ","CO","BX"]),labels(x,y,["1GCI","1CAQ","1CAP"],reverse:true)] {
        try PrintedPatchLayout.requireReadableLabels(good)
        guard PrintedPatchLayout(good).ranks==[2:0,1:1,0:2] else{throw WorkError("Valid strip order changed.")}
    }
    guard ChartLabels.clash(rows:"A-K",columns:"L-Z, L-Z")==nil,
          ChartLabels.clash(rows:"A-Z, 2-9;A-X,2A-9Z",columns:"A-Z, A-Z, A-Z") != nil else{throw WorkError("Custom labels were classified incorrectly.")}

    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    for (limit,expected) in [(200,false),(250,false),(300,true)] {
        let recipe=PatchRecipes(values:["l":String(limit)])
        let preset=TargetPreset(fields:["total":"48"],menus:["source":0],rulerSpan:260,manualSpan:260,
                                plannerTotal:48,validation:0,repeats:0,boundary:0,gray:0,recipes:recipe)
        var job=TargetExport(printCondition:[:],preset:preset,total:48,capacity:80,pages:1,width:210,fullLength:297,
                             finalLength:297,scanSpan:297,across:false,argyll:true,flags:["-ii1","-T45","-M6","-R17"])
        let draft=try PreparedPatchLayout(job)
        job.preparedLayout=draft
        guard draft.characterization.hasWhite==expected else{throw WorkError("Unexpected printed white at ink limit \(limit).")}
        let dest=root.appendingPathComponent("Ink \(limit)")
        do {
            try job.write(to:dest)
            if !expected {throw WorkError("A profiling chart with no paper white was published.")}
        }catch let issue as WorkError where !expected && issue.message.contains("paper-white") {
            guard !fm.fileExists(atPath:dest.path) else{throw WorkError("The blocked chart remained in the output folder.")}
        }
    }
    let white=PatchSourceRow(rgb:[1,1,1],role:"validation")
    let output=try PatchOutput(generated:[PatchSourceRow(rgb:[0,1,0]),white],sources:[],validation:0,repeats:0,encoding:TargetEncoding(flags:["-T"]))
    var summary=TargetCharacterization()
    try summary.add(WorkTable(kind:"CTI2",fields:["SAMPLE_ID"]+rgbFields,rows:[["1","0","100","0"],["2","100","100","100"]]),output:output,range:0..<2)
    guard summary.missingWhite != nil else{throw WorkError("A holdout supplied fitting white.")}
    for index in [0,1,8] {
        for guide in [0,1,2] where index==0 || guide != 0 {
            for polarized in [false,true] where index==0 || !polarized {
                guard let geometry=I1ChartGeometry(instrument:index,guide:guide,polarized:polarized),
                      (try? geometry.requirePass(steps:1,scale:0.25,gapScale:1))==nil,
                      (try? geometry.requirePass(steps:100,scale:1.25,gapScale:1))==nil else{throw WorkError("Unsupported i1 layout admitted.")}
                let scale=geometry.minimumScale
                let limit=Int(geometry.maximumTravel)
                let tool=try argyllTool("printtarg")
                for across in [false,true] {
                    let width=across ? 515:914.4
                    let flags=[index==0 ? "-i3p":"-ii1","-a\(scale)","-A1.25","-M6","-v","-T45","-S","-p\(width)x\(limit)"]+(guide==2 ? []:["-P"])
                    let dir=root.appendingPathComponent(UUID().uuidString)
                    try fm.createDirectory(at:dir,withIntermediateDirectories:false)
                    try fm.copyItem(at:root.appendingPathComponent("Ink 300/target.ti1"),to:dir.appendingPathComponent("test.ti1"))
                    let sheet=try PatchSheetCapacity(log:runLayoutTool(tool,in:dir,arguments:flags+["test"]))
                    try geometry.requirePass(steps:sheet.row,scale:scale,gapScale:1.25)
                    let template=try String(contentsOf:dir.appendingPathComponent("test.cht"),encoding:.utf8)
                    var pass=[[Substring]]()
                    for line in template.split(separator:"\n") {
                        let cell=line.split(whereSeparator:\.isWhitespace)
                        if cell.count==11,cell[0]=="X",cell[1]==cell[2],pass.first==nil || cell[7]==pass[0][7] {pass.append(cell)}
                    }
                    let size=geometry.patchSize(scale:scale)
                    guard let box=pass.first,let width=Double(box[5]),let length=Double(box[6]),
                          abs(width-size.width)<0.01,abs(length-size.height)<0.01,
                          let top=pass.compactMap({Double($0[8])}).min(),let bottom=pass.compactMap({Double($0[8])}).max(),
                          bottom+length-top+2*geometry.runIn<=geometry.maximumTravel+0.01 else{throw WorkError("Scan template failed at \(index), guide \(guide), scale \(scale).")}
                }
            }
        }
    }
    print("Verified i1Pro 2, 3 and 3 Plus scan boxes in both directions, fitting white across ink limits, and excluded white.")
    for (i,settings) in [(50,["-t100"],"200"),(63,["-t100"],"200"),(50,["-T100"],"200"),
                         (50,["-t100","-Q6"],"200"),(50,["-t100"],"260"),(50,["-t100"],"")].enumerated() {
        let (count,format,ink)=settings
        let patterns=i==1 ? ChartLabels.numberedRows.patterns!:i==2 ? (row:"A-K",patch:"L-Z, L-Z"):ChartLabels.letteredRows.patterns!
        let options=["-ii1","-M6","-R17","-x",patterns.row,"-y",patterns.patch]+format
        let recipe=PatchRecipes(values:ink.isEmpty ? [:]:["T":ink])
        let preset=TargetPreset(fields:["total":String(count)],menus:["source":0],rulerSpan:260,manualSpan:260,
                               plannerTotal:count,validation:1,repeats:1,boundary:12,gray:4,recipes:recipe)
        var job=TargetExport(printCondition:[:],preset:preset,total:count,capacity:0,pages:1,width:210,fullLength:297,
                             finalLength:297,scanSpan:297,across:false,argyll:true,flags:options)
        let preview=try PreparedPatchLayout(job)
        job.preparedLayout=preview
        let name="Replay \(i)",folder=root.appendingPathComponent(name)
        try job.write(to:folder,chartName:name)
        let a=try WorkTable.read(preview.folder.appendingPathComponent("target.ti2"),keepingPadding:true)[0]
        let b=try WorkTable.read(folder.appendingPathComponent(name+".ti2"),keepingPadding:true)[0]
        guard let id=a.fields.firstIndex(of:"SAMPLE_ID"),let loc=a.fields.firstIndex(of:"SAMPLE_LOC"),
              a.rows.count==b.rows.count,a.rows.filter({$0[id] != "0"}).count==count,
              zip(a.rows,b.rows).allSatisfy({$0[id]==$1[id] && $0[loc]==$1[loc]}),
              count==63 || a.rows.contains(where:{$0[id]=="0"}) else{throw WorkError("Strip replay changed IDs or positions.")}
        if i==0 {
            guard let c=a.fields.firstIndex(of:"RGB_R"),let sample=a.rows.first(where:{$0[id] != "0"}) else{throw WorkError("No measured patch.")}
            let url=preview.folder.appendingPathComponent("target.ti2")
            let old=try String(contentsOf:url,encoding:.utf8)
            guard let position=old.range(of:"\""+sample[loc]+"\""),let value=old.range(of:sample[c],range:position.upperBound..<old.endIndex) else{throw WorkError("No measured patch data.")}
            let changed=old.replacingCharacters(in:value,with:sample[c]=="22" ? "77":"22")
            try changed.write(to:url,atomically:true,encoding:.utf8)
            let destination=root.appendingPathComponent("Tampered")
            guard (try? job.write(to:destination))==nil,!fm.fileExists(atPath:destination.path) else{throw WorkError("A substituted sample was accepted as padding.")}
        }
    }
    print("Verified chartread indexing and named printtarg output with full and padded rows, 8 and 16 bits, custom labels and explicit quantization.")
}
