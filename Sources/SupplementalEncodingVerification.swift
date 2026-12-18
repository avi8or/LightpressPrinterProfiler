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

func verifySupplementalEncoding(in folder:URL)throws {
    try verifyEarlierCheckColors(in:folder.appendingPathComponent("Saved checks"))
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
        }catch let e as WorkError where e.message.contains("externally") || e.message.contains("external channel calibration"){}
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
        try check(history.occupied.contains(bits==8 ? actual:high),"TI2 nominal midpoint interpreted with its own \(bits)-bit TIFF and preset")
    }
    print("Verified exact cross-depth shared controls, decimal TI2 tolerance, 8-bit diagnostic quantization, both calibrated-path flags and real 8/16-bit target rasters.")
}
