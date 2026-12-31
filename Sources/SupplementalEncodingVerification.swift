import Foundation

private func verifyEarlierCheckColors(in folder:URL)throws {
    let fm=FileManager.default
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let (url,_)=try warmPaperICC(folder)
    var work=OpenWork(record:WorkRecord(name:"Regional check",project:UUID()))
    let profile=work.add(url)
    work.record.a=profile.id
    let codes=validationCandidate(799),prior=codes.map{Double($0)/255}
    let decoy=validationCandidate(800).map{Double($0)/255}
    let readings=folder.appendingPathComponent("Earlier.ti3")
    func table(_ color:[Int])->String {
        "CTI3\nDEVICE_CLASS OUTPUT\nBEGIN_DATA_FORMAT\nSAMPLE_ID B G R LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nBEGIN_DATA\n1 \(color[2]) \(color[1]) \(color[0]) 50 0 0\nEND_DATA\n"
    }
    try Data((table(validationCandidate(800))+table(codes)).utf8).write(to:readings)
    let file=work.add(readings)
    work.record.evidence=file.id;work.record.evidenceTable=1;work.record.checked=Date()
    let key=file.id.uuidString+"/1"
    work.record.mappings[key]=ColumnMap(device:[3,2,1],measured:[4,5,6],xyz:false,maximum:255)
    work.record.evidenceOrigins=[profile.id.uuidString+"/"+key:PatchOrigin(kind:.separate,reference:"Earlier check print")]
    let folderURL=folder.appendingPathComponent("Saved.lightpresswork")
    try work.keep(to:folderURL,staging:folder.appendingPathComponent("Holding"),progress:Progress())
    let saved=try OpenWork.package(folderURL),checks=[(folderURL,saved.record)]
    var reopened=OpenWork(record:WorkRecord(name:"Next round",files:[profile],project:work.record.project))
    reopened.urls[profile.id]=url
    func prepare()throws->SupplementalChartDialog.Inputs {
        try SupplementalChartDialog.inputs(reopened,profile:profile,checks:checks)
    }
    let inputs=try prepare()
    for flag in ["-t45","-T45"] {
        let encoding=TargetEncoding(flags:[flag])
        let target=try SupplementalTarget.verification(newCount:1,controls:0,fit:inputs.fit.occupied,avoiding:inputs.printed,
                                                       encoding:encoding,seed:799,profileSHA256:nil,fitSHA256:nil)
        guard target.patches.first?.rgb==decoy,inputs.printed.contains(prior),!inputs.printed.contains(decoy) else{
            throw WorkError("A previously reviewed color counted as new or the wrong TI3 table was reserved at "+flag)
        }
        let region=try SupplementalTarget.regional(counts:[.neutrals:1],controls:1,checks:1,fit:[[1,1,1]],avoiding:inputs.printed,fitControls:[[1,1,1]],
                                                    encoding:encoding,seed:799,profileSHA256:nil,fitSHA256:nil){$0.map{Lab(l:$0==[0,0,0] ? 0:50,a:0,b:0)}}
        guard region.patches.count==3,!region.patches.contains(where:{$0.rgb==prior}) else{
            throw WorkError("Refine offered a reviewed measurement for a new patch at "+flag)
        }
    }
    let manifest=folderURL.appendingPathComponent("work.json"),original=try Data(contentsOf:manifest)
    var changed=saved.record
    changed.checks=nil
    try JSONEncoder().encode(changed).write(to:manifest,options:.atomic)
    guard (try? inputs.requireCurrent(nil))==nil,(try? prepare())==nil else{throw WorkError("A changed saved check reached a later round.")}
    try original.write(to:manifest,options:.atomic)
    let restored=try prepare()
    let copy=try saved.url(file)
    try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:copy.path)
    try Data(table(codes).utf8).write(to:copy,options:.atomic)
    guard (try? restored.requireCurrent(nil))==nil,(try? prepare())==nil else{throw WorkError("A changed review table reached a later round.")}
    print("Excluded a retained check without a TI2 from both depths, honored table 2 and its channel mapping, rejected changed inputs.")
}

private func verifyAssociatedCharts(in folder:URL)throws {
    let fm=FileManager.default
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let (url,_)=try warmPaperICC(folder)
    let cal="CAL\nDEVICE_CLASS OUTPUT\nCOLOR_REP iRGB\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nRGB_I RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 3\nBEGIN_DATA\n0 0 0 0\n0.5 0.30 0.45 0.60\n1 1 1 1\nEND_DATA\n"
    func chart(_ name:String,limit:String?=nil,recipe:[String:String]?=nil,identities:[String:ExternalInputIdentity]?=nil,calibration flag:String?=nil,fields:String="RGB_R RGB_G RGB_B",values:String="50 50 50")throws->ImportedTargetDesign {
        let home=folder.appendingPathComponent(name)
        try fm.createDirectory(at:home,withIntermediateDirectories:true)
        let count=fields.split(separator:" ").count+1
        try Data("CTI2\nDEVICE_CLASS OUTPUT\n\(limit.map{"TOTAL_INK_LIMIT \"\($0)\"\n"} ?? "")NUMBER_OF_FIELDS \(count)\nBEGIN_DATA_FORMAT\nSAMPLE_ID \(fields)\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 \(values)\nEND_DATA\n".utf8).write(to:home.appendingPathComponent(name+".ti2"))
        try Data("sample_id,role,chart\n1,fit,\(name)\n".utf8).write(to:home.appendingPathComponent("patch-roles.csv"))
        if recipe != nil || flag != nil {
            var preset=TargetPreset(fields:[:],menus:["cal":flag==nil ? 0:flag=="-K" ? 1:2],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:1,validation:0,repeats:0,boundary:0)
            preset.recipes=recipe.map{PatchRecipes(values:$0)};preset.recipes?.fileIdentities=identities
            try JSONEncoder().encode(preset).write(to:home.appendingPathComponent("preset.json"))
        }
        if let flag {
            try JSONEncoder().encode([["printtarg",flag,"calibration.cal",name]]).write(to:home.appendingPathComponent("commands.json"))
            try Data(cal.utf8).write(to:home.appendingPathComponent("calibration.cal"))
        }
        return try ChartAssets.designs(in:home,project:UUID(),index:0)[0]
    }
    func inputs(_ design:ImportedTargetDesign?,preset:TargetPreset?=nil,earlier:[ImportedTargetDesign]=[],projects:[URL]=[])throws->SupplementalChartDialog.Inputs {
        var work=OpenWork(record:WorkRecord(name:"Limited",project:UUID()))
        let profile=work.add(url),reading=work.add(url.deletingPathExtension().appendingPathExtension("ti3"))
        work.record.a=profile.id;work.record.buildInputs[profile.id.uuidString]=reading.id
        if let design {work.record.targets[reading.id.uuidString]=work.add(design.url).id.uuidString}
        return try SupplementalChartDialog.inputs(work,profile:profile,preset:preset,earlier:earlier,projects:projects)
    }
    let deep=TargetEncoding(flags:["-T45"])
    func coverage(_ target:SupplementalTarget)->Double {target.patches.filter{$0.role != "control"}.map{$0.rgb.reduce(0){$0+(1-$1)*100}}.max() ?? 0}
    let refine:SupplementalChartDialog.Design={icc,fit,printed,encoding,accepts,hash,_ in
        try .regional(counts:[.reds:20,.blues:20,.neutrals:10],controls:1,checks:20,fit:fit.occupied,avoiding:printed,fitControls:fit.controls,encoding:encoding,
                      seed:5,profileSHA256:icc.digest,fitSHA256:hash,accepts:accepts){try icc.predict($0.flatMap{$0}.map(Float.init))}
    }
    for (name,design,limit) in try [("a preset",chart("Preset limit",recipe:["l":"200"]),200.0),("the TI2 alone",chart("Metadata limit",limit:"  200"),200),
                                    ("the tighter of two",chart("Both limits",limit:"200.0",recipe:["l":"240"]),200),("no limit",chart("No limit",limit:"300",recipe:["c":"/missing/Model.icc"]),300)] {
        let prepared=try inputs(design)
        for (kind,plan,count) in [("verification",SupplementalChartDialog.Plan.verification(400,0),400),("refinement",.refinement(refine),71)] {
            let target=try prepared.make(plan,encoding:deep),most=coverage(target)
            guard target.patches.count==count,limit<300 ? most>limit-40 && most<=limit+0.0001:most>200.0001 else{
                throw WorkError("A \(kind) chart for a profile limited by \(name) has \(target.patches.count) patches and reaches \(most)% ink, expected \(count) patches and \(limit)%.")
            }
        }
    }
    let curved=try chart("Curved limit",recipe:["l":"200","c":"","C":chart("Curve",calibration:"-I").url.deletingLastPathComponent().appendingPathComponent("calibration.cal").path])
    guard let bent=try inputs(curved).inkLimits.first,bent.accepts([0,0.5,0.5])==false,bent.accepts([0.5,0,0.5])==true else{throw WorkError("A supplemental chart measured ink coverage without the limit’s calibration.")}
    var problem=""
    do {_=try inputs(chart("Lost model",recipe:["l":"200","c":"/missing/Model.icc"]))}catch{problem=failureDetail(error)}
    guard problem.contains("The ink limit of “Lost model.ti2” can’t be applied to a new chart.") else{throw WorkError("A limit that needs a missing device model was skipped · "+problem)}
    // The recorded paths stop working on another Mac, but the project keeps verified copies
    let kept=folder.appendingPathComponent("Moved project"),copies=kept.appendingPathComponent("Referenced files")
    try fm.createDirectory(at:copies,withIntermediateDirectories:true)
    try fm.copyItem(at:url,to:copies.appendingPathComponent("Stored model.icc"))
    let model=try ExternalInputIdentity.capture(url),stale=["l":"200","c":"/missing/Model.icc"]
    let moved=try inputs(chart("Moved model",recipe:stale,identities:["c":model]),projects:[folder,kept]).inkLimits
    guard moved.map(\.percent)==[200] else{throw WorkError("A project’s stored device model wasn’t used for the ink limit · \(moved.map(\.percent))")}
    let curveCopy=copies.appendingPathComponent("Stored curve.cal")
    try Data(cal.utf8).write(to:curveCopy)
    let lost=ExternalInputIdentity(sha256:String(repeating:"0",count:64))
    let recurved=try inputs(chart("Moved curve",recipe:stale.merging(["C":"/missing/Curve.cal"]){$1},identities:["c":lost,"C":.capture(curveCopy)]),projects:[kept]).inkLimits
    guard recurved.map(\.percent)==[200],recurved[0].accepts([0,0.5,0.5])==false,recurved[0].accepts([0.5,0,0.5])==true else{throw WorkError("A project’s stored calibration wasn’t used for the ink limit.")}
    let pair=try [chart("Preset limit",recipe:["l":"200"]),chart("Metadata limit",limit:"140")]
    var readings=try WorkTable.read(url.deletingPathExtension().appendingPathExtension("ti3"))[0];readings.metadata["TOTAL_INK_LIMIT"]="180.0"
    guard try SupplementalChartDialog.inkLimits(associated:pair,fit:readings).map(\.percent)==[200,140],
          try SupplementalChartDialog.inkLimits(associated:[],fit:readings).map(\.percent)==[180] else{throw WorkError("Joined charts or readings without a chart lost an ink limit.")}

    let own=try chart("Own"),middle=[0.5,0.5,0.5]
    let curve=try chart("Applied",calibration:"-K"),external=try chart("External",calibration:"-I",values:"25 50 75")
    let cmyk=try chart("Press",fields:"CMYK_C CMYK_M CMYK_Y CMYK_K",values:"10 20 30 40")
    let printed=try inputs(own,earlier:[curve,external,cmyk]).printed
    func holds(_ rgb:[Double])->Bool {printed.contains{zip($0,rgb).allSatisfy{abs($0-$1)<0.000001}}}
    guard holds(middle),holds([0.3,0.45,0.6]),holds([0.25,0.5,0.75]) else{throw WorkError("Unrelated calibrated charts did not reserve the RGB values they printed.")}
    let alone=try inputs(nil,earlier:[curve]).printed
    guard !alone.contains(middle) else{throw WorkError("A calibrated chart reserved its values from before the curve.")}
    var draft=TargetPreset(fields:[:],menus:["cal":1],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:1,validation:0,repeats:0,boundary:0)
    _=try inputs(own,preset:draft)
    func refused(_ body:@autoclosure()throws->SupplementalChartDialog.Inputs)->Bool {
        do {_=try body();return false}catch{return failureDetail(error).contains("external channel calibration")}
    }
    guard refused(try inputs(nil,preset:draft)),refused(try inputs(curve)),refused(try inputs(external)) else{throw WorkError("A profile that needs a print calibration was offered an uncalibrated chart.")}
    draft.menus["cal"]=0;_=try inputs(nil,preset:draft)
    print("Kept verification and refinement patches inside the original chart’s ink limit and ignored the calibration and ink set of unrelated charts.")
}

func verifySupplementalEncoding(in folder:URL)throws {
    try verifyEarlierCheckColors(in:folder.appendingPathComponent("Saved checks"))
    try verifyAssociatedCharts(in:folder.appendingPathComponent("Associated charts"))
    func check(_ valid:Bool,_ name:String)throws{if !valid{throw WorkError("Supplemental encoding verification: "+name)}}
    let eight=TargetEncoding(flags:["-t"]),sixteen=TargetEncoding(flags:["-T"])
    let nominal=[0.5,0.5,0.5],actual=Array(repeating:128.0/255,count:3)
    let prior=PriorDeviceRecipes([nominal],precision:PatchPrecision(rasterBits:8))
    let verification=try SupplementalTarget.verification(newCount:1,controls:1,fit:prior.occupied,avoiding:[],fitControls:prior.controls,encoding:sixteen,seed:1,profileSHA256:nil,fitSHA256:nil)
    try check(verification.patches.last?.rgb==actual,"16-bit shared control reproduces the fitted 8-bit midpoint")
    let high=Array(repeating:32768.0/65535,count:3)
    try check(eight.reproducible(high)==nil && sixteen.reproducible(high)==high,"high-bit step must not silently round to 8 bits")
    let textRounded=Array(repeating:50.196/100,count:3)
    try check(eight.reproducible(textRounded)==actual,"Argyll's printed decimal representation")
    let ambiguous=PriorDeviceRecipes([nominal,[0,0,0]],precision:PatchPrecision())
    try check(ambiguous.controls==[[0,0,0]] && ambiguous.occupied.contains(actual),"unknown raster cannot label a nominal midpoint an exact control")
    let adjacent=[32769.0/65535,high[1],high[2]],neighbor=[129.0/255,actual[1],actual[2]]
    let diagnostic=try SupplementalTarget.local(selected:[high,adjacent],neighbors:[adjacent,neighbor],training:false,fitControls:[],encoding:eight,profileSHA256:nil,fitSHA256:nil)
    try check(diagnostic.patches.map(\.rgb)==[actual,neighbor,actual] && diagnostic.patches.map(\.role)==["diagnostic","diagnostic","control"],
              "8-bit diagnostics quantize and collapse recipes and repeats that print at the same value")
    do{_=try SupplementalTarget.local(selected:[high],neighbors:[],training:true,fitControls:[[0,0,0]],encoding:eight,profileSHA256:nil,fitSHA256:nil)
        throw WorkError("Rounded a selected proof pixel while designing a refinement chart.")
    }catch let e as WorkError where e.message.contains("16-bit TIFF"){}
    do{_=try SupplementalTarget.local(selected:[actual],neighbors:[],training:true,fitControls:[high],encoding:eight,profileSHA256:nil,fitSHA256:nil)
        throw WorkError("Rounded a repeat from the original chart while designing a refinement chart.")
    }catch let e as WorkError where e.message.contains("repeat patch from the original chart"){}
    do{_=try SupplementalTarget.verification(newCount:1,controls:1,fit:[high],avoiding:[],encoding:eight,seed:1,profileSHA256:nil,fitSHA256:nil)
        throw WorkError("Replaced original high-bit control with an 8-bit neighbor.")
    }catch let e as WorkError where e.message.contains("0 repeat patches from the original chart"){}
    let first=validationCandidate(799).map{Double($0)/255}
    let nearby=first.map{v in v==1 ? v-1/65535:v+1/65535}
    let allowed=try SupplementalTarget.verification(newCount:1,controls:0,fit:[],avoiding:[nearby],encoding:eight,seed:799,profileSHA256:nil,fitSHA256:nil)
    let excluded=try SupplementalTarget.verification(newCount:1,controls:0,fit:[],avoiding:[first],encoding:eight,seed:799,profileSHA256:nil,fitSHA256:nil)
    try check(allowed.patches[0].rgb==first && excluded.patches[0].rgb != first,"new-color exclusions use the previously delivered recipe")
    for flag in ["-K","-I"] {
        do{try SupplementalChartDialog.checkCalibration([],commands:[["/opt/homebrew/bin/printtarg",flag,"unchanged.cal","target"]],chartName:"target")
            throw WorkError("An externally calibrated chart reached ordinary generation.")
        }catch let e as WorkError where e.message.contains("external channel calibration"){}
    }
    do{try SupplementalChartDialog.checkCalibration([WorkTable(kind:"CTI3"),WorkTable(kind:"CAL")]);throw WorkError("Embedded calibration ignored.")}
    catch let e as WorkError where e.message.contains("external channel calibration"){}
    let job=SupplementalTarget(purpose:.characterization,profileSHA256:nil,fitSHA256:nil,patches:[nominal,[0,0,0],[1,1,1]].map{.init(rgb:$0,role:"build")})
    for bits in [8,16] {
        let preset=TargetPreset(fields:["bits":"16","dpi":"45"],menus:["instrument":0,"format":bits==8 ? 1:0],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:3,validation:0,repeats:0,boundary:0)
        let target=TargetExport(printCondition:[:],preset:preset,total:3,capacity:3,pages:1,width:210,fullLength:297,finalLength:297,scanSpan:297,
            across:false,argyll:false,flags:["-i3p",bits==8 ? "-t45":"-T45","-Q16","-M6"],supplemental:job)
        let destination=folder.appendingPathComponent("Earlier \(bits)-bit target")
        try target.write(to:destination)
        let design=try ChartAssets.designs(in:destination,project:UUID(),index:0)[0]
        let history=try SupplementalChartDialog.priorRecipes(design)
        try check(history.occupied.contains(bits==8 ? actual:high) && !history.occupied.contains(bits==8 ? high:actual),"TI2 nominal midpoint interpreted with its own \(bits)-bit TIFF and preset")
    }
    print("Verified exact cross-depth shared controls, decimal TI2 tolerance, 8-bit diagnostic quantization, both calibrated-path flags and real 8/16-bit target rasters.")
}
