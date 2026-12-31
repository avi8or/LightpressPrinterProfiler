import AppKit
import Foundation
import CoreGraphics

func verifySupplementalTargets(in folder:URL)throws {
    let fm=FileManager.default
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let flags=["-i3p","-T45","-M6"],encoding=TargetEncoding(flags:flags),eight=TargetEncoding(flags:["-t45"])
    let step=1.0/65535.0,r=[32768*step,0.2,0.1],near=[32769*step,0.2,0.1]
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Supplemental chart verification: "+detail)}}
    try check(encoding.key(r) != encoding.key(near) && eight.key(r)==eight.key(near),"TIFF output precision")
    try check(encoding.key([0.5,0.2,0.1])==encoding.key(r),"16-bit midpoint tie rounds to even")
    let fit=[[0.0,0,0],[1.0,1,1],[0.6,0.6,0.6]],profileHash=String(repeating:"b",count:64)
    let separate=try SupplementalTarget.verification(newCount:12,controls:3,fit:fit,avoiding:[r,near],encoding:encoding,seed:799,profileSHA256:profileHash,fitSHA256:nil)
    let selected=[r,near].map(encoding.delivered),neighbors=ProofNeighborhood.neighbors(of:selected)
    let diagnostic=try SupplementalTarget.local(selected:selected,neighbors:neighbors,training:false,fitControls:fit,encoding:encoding,profileSHA256:profileHash,fitSHA256:nil)
    let diagnostic8=try SupplementalTarget.local(selected:selected,neighbors:neighbors,training:false,fitControls:fit,encoding:eight,profileSHA256:profileHash,fitSHA256:nil)
    let local=try SupplementalTarget.local(selected:selected,neighbors:neighbors,training:true,fitControls:fit,encoding:encoding,profileSHA256:profileHash,fitSHA256:nil)
    let preset=TargetPreset(fields:["dpi":"45"],menus:["instrument":0,"format":0],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:48,validation:0,repeats:0,boundary:12)
    func render(_ plan:SupplementalTarget,bits:Int=16)throws->(WorkTable,PatchPlan,URL) {
        let kind=plan.description+(bits==8 ? " (8-bit)":"")
        let n=plan.patches.count,dir=ChartAssets.exportFolder(in:folder,project:"Studio / Matte",kind:kind)
        let rasterFlags=(bits==8 ? ["-i3p","-t45","-M6"]:flags)+["-S"],rasterEncoding=TargetEncoding(flags:rasterFlags)
        var rasterPreset=preset;rasterPreset.menus["format"]=bits==8 ? 1:0
        let job=TargetExport(printCondition:["printerModel":"Test printer"],preset:rasterPreset,total:n,capacity:n,pages:1,width:210,fullLength:297,finalLength:297,scanSpan:297,across:false,argyll:false,flags:rasterFlags,supplemental:plan)
        try job.write(to:dir,chartName:dir.lastPathComponent)
        try check(dir.lastPathComponent=="Studio Matte - "+kind &&
                  ChartAssets.exportFolder(in:folder,project:"Studio / Matte",kind:kind).lastPathComponent==dir.lastPathComponent+" 2","project name and distinct repeat export")
        let design=try ChartAssets.designs(in:dir,project:UUID(),index:0)[0]
        let saved=try SavedChartRecipes(design)
        try check(!saved.canExtend && (try? PatchSource.extending(saved,from:[design]))==nil,
                  plan.description+" offered an extension that would lose its purpose")
        guard let mapped=saved.purpose,mapped.purpose==plan.purpose,mapped.profileSHA256==plan.profileSHA256,mapped.fitSHA256==plan.fitSHA256,
              zip(saved.rows,mapped.patches).allSatisfy({row,patch in Int(row.id).map{plan.patches[$0-1]==patch} ?? false}) else{
            throw WorkError("New Layout lost the intent or profile of a supplemental chart.")
        }
        var odd=preset;odd.fields["bits"]="8"
        for key in ["order","marginMode","compression","dither"] {odd.menus[key]=1}
        let again=try StoredTargetLayout(design).draft(over:odd,revising:false)
        try check(again.fields["bits"]=="" && ["order","marginMode","compression","dither"].allSatisfy{again.menus[$0]==0},plan.description+" took output settings from the open draft")
        if plan.purpose == .characterization {
            var mix=PatchRecipes(colors:saved.rows.map(\.preview));mix.savedChart=saved
            do {
                _=try PatchBudget(total:n+1,validation:0,repeats:0,recipes:mix)
                throw WorkError("Resized a refinement chart.")
            }catch let error as WorkError {
                try check(error.message==saved.extensionHelp && error.message.contains("Refine"),"a locked refinement chart offered Extend")
            }
            let kept=TargetPreset(fields:["total":String(n)],menus:["source":1],rulerSpan:300,manualSpan:300,
                                  plannerTotal:n,validation:0,repeats:0,boundary:0,gray:0,recipes:mix)
            let export=TargetExport(printCondition:[:],preset:kept,total:n,capacity:n,pages:1,width:240,fullLength:300,
                                    finalLength:300,scanSpan:300,across:false,argyll:false,flags:rasterFlags)
            let next=folder.appendingPathComponent("Relayout")
            try export.write(to:next,chartName:"Relayout")
            let reused=try ChartAssets.designs(in:next,project:UUID(),index:1)[0]
            try check(try reused.fittingPurpose() == .characterization,"refinement purpose did not survive a geometric relayout")
            let down=try PatchOutput(generated:[],sources:[try PatchSource.frozen(saved)],validation:0,repeats:0,encoding:eight)
            try check((try? saved.requireSamePurpose(down))==nil,"a relayout changed an accepted refinement recipe")
        }
        guard let chart=try WorkTable.read(design.url,indexOnly:true).first,let rgb=chart.indices(rgbFields),
              let id=chart.fields.firstIndex(of:"SAMPLE_ID"),let location=chart.fields.firstIndex(of:"SAMPLE_LOC") else{throw WorkError("Missing printed chart data.")}
        try check(design.pages.count==1 && chart.rows.count==n,"generated TIFF and TI2")
        try verifyPrintedCenters(design.pages[0],dpi:45,bits:bits,chart:chart,expected:plan.patches.map(\.rgb))
        if plan.purpose == .verification {try check(chart.paddingCount>0,"padding is retained in the original TI2 and excluded from measurement counts")}
        let rows=try chart.rows.map{row->String in
            let index=Int(row[id])!-1,values=chart.values(row,rgb)!.map{$0/100}
            try check(rasterEncoding.reproducible(values)==plan.patches[index].rgb,"the delivered TI2 recipe differs from the planned device value")
            return ([row[id],row[location]]+rgb.map{row[$0]}+["50","1","2"]).joined(separator:" ")
        }
        let raw=dir.appendingPathComponent("test.ti3")
        try Data(("CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP RGB_LAB\nMEASUREMENT_CONDITION M1\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS \(n)\nBEGIN_DATA\n"+rows.joined(separator:"\n")+"\nEND_DATA\n").utf8).write(to:raw)
        let data=try WorkTable.read(raw)[0]
        let roles=try PatchPlan.resolve(readings:data,target:chart,chartName:dir.lastPathComponent,manifest:dir.appendingPathComponent("patch-roles.csv"))
        return (data,roles,raw)
    }
    var refusal=""
    do {try TargetExport(printCondition:["printerModel":"Test printer"],preset:preset,total:separate.patches.count,capacity:separate.patches.count,pages:1,width:210,fullLength:297,finalLength:297,scanSpan:297,across:false,argyll:false,flags:["-i3p","-T45","-M51"],supplemental:separate).write(to:folder.appendingPathComponent("refused-margin"))}
    catch {refusal=error.localizedDescription}
    try check(refusal.contains("Border margin 51"),"a 51 mm margin, expected printtarg's refusal “Border margin 51…”, got “\(refusal)”")
    let (v,vr,_)=try render(separate)
    try check(v.rows.count==15 && vr.holdoutCount==12 && vr.controlCount==3 && vr.fitCount==0,"separate fit and verification roles")
    let (_,dr,_)=try render(diagnostic)
    try check(dr.fitCount==0 && dr.controlCount==2,"diagnostic strip roles")
    let (_,dr8,_)=try render(diagnostic8,bits:8)
    try check(dr8.fitCount==0 && dr8.controlCount==1 && dr8.roles.count<dr.roles.count,"8-bit diagnostic strip roles and coincident recipes")
    let (round,rp,raw)=try render(local)
    let baseURL=folder.appendingPathComponent("prior-fit.ti3")
    let head="CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP RGB_LAB\nMEASUREMENT_CONDITION M1\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\n"
    try Data((head+"NUMBER_OF_SETS 3\nBEGIN_DATA\n1 A1 0 0 0 10 1 2\n2 A2 100 100 100 91 1 2\n3 A3 60 60 60 51 1 2\nEND_DATA\n").utf8).write(to:baseURL)
    let base=try WorkTable.read(baseURL)[0],merge=try CompatibleRound(base:base,round:round,plan:rp,baselinePrecision:PatchPrecision())
    var differentWhite=round
    differentWhite.metadata["ILLUMINANT_WHITE_POINT_XYZ"]="0.95047 1 1.08883"
    do {
        _=try CompatibleRound(base:base,round:differentWhite,plan:rp,baselinePrecision:PatchPrecision())
        throw WorkError("Refinement merged measurements with different reference whites.")
    }catch let error as WorkError where error.message.contains("need the same illuminant, observer and reference white"){}
    for side in ["baseline","round"] {
        var a=base,b=round,message="merged"
        if side=="baseline"{a.metadata["ORIGINATOR"]=SimulatedInstrument.originator}else{b.metadata["ORIGINATOR"]=SimulatedInstrument.originator}
        do{_=try CompatibleRound(base:a,round:b,plan:rp,baselinePrecision:PatchPrecision())}catch{message=(error as? WorkError)?.message ?? "\(error)"}
        try check(message==SimulatedInstrument.refusal,"a \(side) read by a stand-in is refused with \"\(SimulatedInstrument.refusal)\", got \"\(message)\"")
    }
    var calibrated=rp;calibrated.precision.printCalibration = .printer(sha256:profileHash)
    var used=base
    used.rows += rp.roles.indices.filter{rp.roles[$0] == .fit}.map{round.rows[$0]}
    for (baseline,plan,reason) in [(base,calibrated,"different calibration curves or application stages"),(used,rp,"already uses all these readings")] {
        var message="merged"
        do{_=try CompatibleRound(base:baseline,round:round,plan:plan,baselinePrecision:PatchPrecision())}catch{message=failureDetail(error)}
        try check(message.contains(reason),"a refinement expected “\(reason)”, got “\(message)”")
    }
    let reading=WorkFile(id:UUID(),path:"Reading.ti3")
    func mode(_ first:String?,_ second:String?,stated:String?)->String? {
        RoundReview(round:merge,fit:reading,raw:reading,plan:rp,baselineSHA256:profileHash,baselineMode:first,roundMode:second,jobs:[],conditionHashes:[],newError:0).mode(stated:stated)
    }
    try check(mode("M1","M2",stated:"M1")==nil && mode("M1","M2",stated:"M2")==nil && mode("M1","M1",stated:nil)=="M1" && mode("M1",nil,stated:"M2")==nil && mode(nil,"M2",stated:"M2")=="M2",
              "conflicting measurement conditions were accepted")
    // Shared controls read L* 50 against baseline values 10, 91 and 51
    try check(abs(merge.shift[0]+2.0/3)<1e-9 && merge.shift[1]==0 && merge.shift[2]==0,"mean shift of the shared controls")
    try CompatibleRound.checkConditions([["paperName":"Matte","notes":"first"],["paperName":"Matte","notes":"second"]])
    do{try CompatibleRound.checkConditions([["paperName":"Matte"],["paperName":"Gloss"]]);throw WorkError("Contradictory partial print tickets were accepted.")}
    catch let e as WorkError where e.message.contains("differs"){}
    let (derived,_,receipt)=try merge.write(baseURL:baseURL,roundURL:raw,directory:folder.appendingPathComponent("derived"),profileSHA:profileHash,condition:"Fixture print jobs A and B",mode:"M1",decision:"Fixture control spread inspected")
    let derivedTable=try WorkTable.read(derived)[0]
    try check(receipt.controlErrors.count==3 && derivedTable.rows.count==base.rows.count+rp.fitCount && receipt.rowSources.count==derivedTable.rows.count,"traceable merge with controls excluded")
    try check(try OpenWork.stream(raw).digest==round.sourceDigest && OpenWork.stream(baseURL).digest==base.sourceDigest,"original TI3 preservation")
    let wrongMode=folder.appendingPathComponent("wrong-mode")
    do {
        _=try merge.write(baseURL:baseURL,roundURL:raw,directory:wrongMode,profileSHA:profileHash,condition:"A",mode:"M2",decision:"wrong mode")
        throw WorkError("Wrong mode accepted.")
    }catch let error as WorkError where error.message.contains("measurement condition conflicts"){}
    try check(!FileManager.default.fileExists(atPath:wrongMode.path),"a conflicting measurement mode wrote a partial merge")
    try verifySupplementalEncoding(in:folder)
    try verifyRefinementChart()
    try verifyRoundPrecision(in:folder)
    print("Verified a printed-file layout with 12 separate verification recipes and three shared controls, 8- and 16-bit diagnostic strips, and a traceable merge of \(rp.fitCount) local fit rows. Raw files were preserved and a mismatched mode was rejected.")
}


func verifyRefinementChart()throws {
    func check(_ ok:Bool,_ detail:String)throws{if !ok{throw WorkError("Refinement chart verification: "+detail)}}
    let predict:([[Double]])->[Lab]={$0.map{v in Lab(l:8+92*(v[0]+v[1]+v[2])/3,a:90*(v[0]-v[1]),b:90*(v[1]-v[2]))}}
    let black=predict([[0,0,0]])[0].l
    func region(_ v:[Double])->RefineRegion {RefineRegion(lab:predict([v])[0],black:black)}
    let expected:[([Double],RefineRegion)]=[([0,0,0],.shadows),([0.3,0,0],.shadows),([1,1,1],.highlights),([0.5,0.5,0.5],.neutrals),([0.55,0.5,0.45],.nearNeutrals),
        ([1,0,0],.reds),([1,1,0],.yellows),([0,1,0],.greens),([0,1,1],.cyans),([0,0,1],.blues),([1,0,1],.magentas)]
    for (recipe,place) in expected {try check(region(recipe)==place,"\(recipe) is in \(region(recipe).rawValue), expected \(place.rawValue)")}

    let fitted=(0..<30).map{(RefineRegion.neutrals,Double($0)/10)}+[(RefineRegion.reds,9.0)]
    let own=RefineEvidence(fitted:fitted,unseen:[],repeats:[0.2,0.4])
    let neutrals=own.rows.first{$0.region == .neutrals}!,reds=own.rows.first{$0.region == .reds}!
    try check(!own.unseen && neutrals.fitted==30 && abs(neutrals.median!-1.45)<1e-9 && neutrals.p95==2.8 && reds.count==1 && reds.median==nil && abs(own.spread!-0.3)<1e-9,
              "fitted errors are a diagnostic, and figures from too few readings are hidden")
    let seen=RefineEvidence(fitted:fitted,unseen:(0..<6).map{_ in (RefineRegion.shadows,3.0)}+(0..<6).map{_ in (RefineRegion.blues,1.0)},repeats:[])
    try check(seen.unseen && seen.rows.first{$0.region == .neutrals}!.count==0 && seen.spread==nil && abs(seen.fitted-1.5)<1e-9,
              "unseen readings replace the fitted ones as the figures shown")
    try check(own.heldBack==0,"heldBack defaults to 0, got \(own.heldBack)")
    for (floor,figure,name) in [(RefineEvidence.medianFloor,\RefineEvidence.Row.median,"median"),(RefineEvidence.percentileFloor,\RefineEvidence.Row.p95,"95th percentile")] {
        let at=RefineEvidence(fitted:(0..<floor).map{(RefineRegion.greens,Double($0))},unseen:[],repeats:[]).rows.first{$0.region == .greens}!
        let below=RefineEvidence(fitted:(0..<floor-1).map{(RefineRegion.greens,Double($0))},unseen:[],repeats:[]).rows.first{$0.region == .greens}!
        try check(at[keyPath:figure] != nil,"a region with \(floor) readings, expected a \(name)")
        try check(below[keyPath:figure]==nil,"a region with \(floor-1) readings, expected no \(name)")
    }
    let dashes=descendants(RefineRegionGrid(own,adding:[:],controls:3,checks:0),NSTextField.self).filter{$0.stringValue=="–"}
    for text in ["Fewer than 5 readings","Fewer than 20 readings"] {
        let marked=dashes.filter{$0.toolTip==text && $0.accessibilityLabel()==text}.count
        try check(marked==9,"nine regions have too few readings, expected 9 dashes with the toolTip and label “\(text)”, got \(marked)")
    }
    try check(dashes.count==18,"expected 18 dashes in the table, got \(dashes.count)")
    for sample in [own,seen] {
        let empty=RefineRegionGrid(sample,adding:[:],controls:3,checks:7)
        let labels=descendants(empty,NSTextField.self).map(\.stringValue)
        let population=sample.unseen ? "Unseen":"Fitted"
        try check(labels.contains(where:{$0.contains(population+" readings · A dash") && $0.contains("median needs 5") && $0.contains("percentile needs 20")}) &&
                  labels.contains("10 patches") && labels.contains("0 new · 3 repeat · 7 held out") && !empty.canGenerate,"The refinement blocker replaced its count or sample thresholds.")
    }
    let grid=RefineRegionGrid(own,adding:[.shadows:40],controls:3,checks:0),window=NSWindow(contentRect:NSRect(x:0,y:0,width:600,height:500),styleMask:[.titled],backing:.buffered,defer:true)
    window.contentView!.addSubview(grid)
    func type(_ text:String,in count:CountField)throws->String {
        guard let field=descendants(count,LiveTextField.self).first,window.makeFirstResponder(field),let editor=field.currentEditor() as? NSTextView else{throw WorkError("A refinement count did not start editing.")}
        editor.selectAll(nil)
        if text.isEmpty {editor.deleteBackward(nil)}else{editor.insertText(text,replacementRange:editor.selectedRange())}
        return editor.string
    }
    let dark=grid.counts[.shadows]!
    for (count,text,value,shown) in [(dark,"",0,""),(dark,"500",500,"500"),(dark,"900",500,"500"),(dark,"12",12,"12"),(grid.controls,"",1,""),(grid.controls,"101",100,"100")] {
        let left=try type(text,in:count)
        try check(count.value==value && left==shown,"typing “\(text)” left “\(left)” with \(count.value) in effect, expected “\(shown)” and \(value)")
    }

    // Fifths and 255ths both fall on the 16-bit grid because 5 and 255 divide 65535
    let encoding=TargetEncoding(flags:["-T45"]),avoided=[1.0/255,2.0/255,3.0/255]
    let romm=try WorkICC(URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/ROMM RGB.icc"))
    let neutralPlan=try SupplementalTarget.regional(counts:[.neutrals:500],controls:1,checks:0,fit:[[0,0,0]],avoiding:[],fitControls:[[0,0,0]],
        encoding:TargetEncoding(flags:["-t45"]),seed:0,profileSHA256:nil,fitSHA256:nil){try romm.predict($0.flatMap{$0}.map(Float.init))}
    let additions=neutralPlan.patches.filter{$0.role=="build"}.map(\.rgb)
    let labs=try romm.predict(additions.flatMap{$0}.map(Float.init)),deviceBlack=try romm.predict([0,0,0])[0].l
    try check(Set(additions).count==500 && labs.allSatisfy{RefineRegion(lab:$0,black:deviceBlack) == .neutrals},"500 distinct ROMM neutrals")
    let fit=(0..<216).map{i in [i%6,(i/6)%6,i/36].map{Double($0)/5}}
    let counts:[RefineRegion:Int]=[.shadows:5,.neutrals:4,.blues:3]
    let plan=try SupplementalTarget.regional(counts:counts,controls:4,checks:2,fit:fit,avoiding:[avoided],fitControls:fit,encoding:encoding,seed:5,profileSHA256:nil,fitSHA256:nil,predict:predict)
    let new=plan.patches.filter{$0.role=="build"},controls=plan.patches.filter{$0.role=="control"}.map{encoding.key($0.rgb)}
    try check(plan.purpose == .characterization && Dictionary(grouping:new,by:{region($0.rgb)}).mapValues(\.count)==counts,"exact counts inside the regions asked for")
    let printed=Set((fit+[avoided]).map(encoding.key)),fresh=plan.patches.filter{$0.role != "control"}.map{encoding.key($0.rgb)}
    try check(Set(fresh).count==14 && printed.isDisjoint(with:fresh) && plan.patches.filter{$0.role=="validation"}.count==2,"new and fresh-check recipes are unprinted and distinct")
    try check(controls.count==4 && Set(controls).count==4 && [[1.0,1,1],[0.0,0,0],[0.4,0.4,0.4]].allSatisfy{controls.contains(encoding.key($0))},"shared controls repeat fitted recipes, with white, black and the nearest to mid-gray first")
    let shadows=new.filter{region($0.rgb) == .shadows}.map{predict([$0.rgb])[0]}
    let closest=shadows.indices.flatMap{i in shadows.indices.filter{$0>i}.map{shadows[i].distance(shadows[$0])}}.min() ?? 0
    try check(closest>3,"patches are spread through their region, closest pair \(closest)")
    do{_=try SupplementalTarget.regional(counts:[.highlights:1],controls:3,checks:0,fit:fit,avoiding:[],fitControls:fit,encoding:encoding,seed:5,profileSHA256:nil,fitSHA256:nil){
            $0.map{_ in Lab(l:0,a:0,b:0)}
        }
        throw WorkError("A transform that always returns black supplied a highlight.")
    }catch let e as WorkError where e.message.contains("search found 0") && e.message.contains("Highlights"){}
    do{_=try SupplementalTarget.regional(counts:counts,controls:0,checks:0,fit:fit,avoiding:[],fitControls:fit,encoding:encoding,seed:5,profileSHA256:nil,fitSHA256:nil,predict:predict)
        throw WorkError("A refinement chart was designed without a shared control.")
    }catch let e as WorkError where e.message.contains("repeat patches"){}
    print("Verified refinement regions, evidence that proposes patches only from unseen readings, and a chart of \(new.count) unprinted recipes spread through three regions with four shared controls.")
}

func verifyRoundPrecision(in output:URL)throws {
    let root=output.appendingPathComponent("Mixed precision "+UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    let columns=["SAMPLE_ID"]+rgbFields+labFields+["SPEC_410","SPEC_420"]
    func write(_ name:String,_ values:[[String]])throws->URL{
        let text=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP RGB_LAB","NUMBER_OF_FIELDS \(columns.count)","BEGIN_DATA_FORMAT",columns.joined(separator:" "),"END_DATA_FORMAT","NUMBER_OF_SETS \(values.count)","BEGIN_DATA"]+values.map{$0.joined(separator:" ")}+["END_DATA",""]
        let url=root.appendingPathComponent(name);try text.joined(separator:"\n").write(to:url,atomically:true,encoding:.utf8);return url
    }
    let a=["A1","50","0","0","40","12","4","0.0100","0.2000"],black=["A2","0","0","0","6","0","0","0.0040","0.0050"]
    let b=["B1","40.9","0","0","32","10","3","0.0090","0.1800"],control=["B2","50.1960784314","0","0","42","11","5","0.0180","0.2100"]
    var contributor=a;contributor[4]="39"
    let before=try write("old-fit.ti3",[a,black]),round=try write("new-round.ti3",[b,control]),unaveraged=try write("old-repeat.ti3",[contributor])
    let old=try WorkTable.read(before)[0],add=try WorkTable.read(round)[0],eight=PatchPrecision(rasterBits:8),sixteen=PatchPrecision(rasterBits:16)
    let plan=PatchPlan(roles:[.fit,.control],precision:sixteen),added=try CompatibleRound(base:old,round:add,plan:plan,baselinePrecision:eight)
    // Argyll writes 104/255 as 40.78431, while 102/255 is exactly 40
    let rounded=["A3","40.78431","0","0","30","10","3","0.0090","0.1700"],exact=["A4","40","0","0","29","10","3","0.0080","0.1600"]
    let drifted=["B3","40.7843137255","0","0","35","10","3","0.0120","0.1900"],steady=["B4"]+exact.dropFirst()
    let unlabeled=try WorkTable.read(write("old-depth.ti3",[rounded,exact]))[0],repeated=try WorkTable.read(write("round-depth.ti3",[b,drifted,steady]))[0]
    let compared=try CompatibleRound(base:unlabeled,round:repeated,plan:PatchPlan(roles:[.fit,.control,.control],precision:eight),baselinePrecision:PatchPrecision())
    guard compared.controls.count==2,compared.controls.max()!>3 else{
        throw WorkError("An original without a recorded bit depth compared \(compared.controls.count) of 2 repeat patches, with a largest drift of \(compared.controls.max() ?? 0).")
    }
    let icc=root.appendingPathComponent("test.icc")
    guard let data=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("Missing ICC test fixture.")}
    try (data as Data).write(to:icc)
    let digest=try OpenWork.stream(icc).digest
    func design(_ hash:String?,for profile:String)->SupplementalTarget {
        SupplementalTarget(purpose:.characterization,profileSHA256:profile,fitSHA256:hash,patches:[])
    }
    try added.requireParent(design(old.sourceDigest,for:digest),profile:digest)
    try added.requireParent(design(nil,for:digest),profile:digest)
    guard (try? added.requireParent(design(add.sourceDigest,for:digest),profile:digest))==nil,
          (try? added.requireParent(design(old.sourceDigest,for:"different"),profile:digest))==nil else{
        throw WorkError("The refinement accepted a different fit under the same ICC or another profile with the same readings.")
    }
    let (fitURL,receiptURL,receipt)=try added.write(baseURL:before,roundURL:round,directory:root.appendingPathComponent("Merged"),profileSHA:digest,condition:"Test jobs",mode:"M1",decision:"Matching test control")
    let final=try WorkTable.read(fitURL)[0],map=ColumnMap.standard(final)!,samples=try map.samples(final)
    guard abs(samples[0].rgb[0]-128.0/255)<1e-11,abs(samples[2].rgb[0]-sixteen.delivered(0.409))<1e-11,
          final.rows[0].suffix(2)==a.suffix(2),final.rows[2].suffix(2)==b.suffix(2),receipt.baselinePrecision==eight,receipt.addedPrecision==sixteen,receipt.roundRoles==[.fit,.control],
          (try OpenWork.stream(before).digest)==old.sourceDigest,(try OpenWork.stream(round).digest)==add.sourceDigest else{throw WorkError("Mixed-depth refinement changed a source or lost the physical RGB coordinates.")}
    var work=OpenWork(record:WorkRecord(name:"Mixed-depth refinement fixture"))
    let baseline=work.add(before),raw=work.add(round),repeats=work.add(unaveraged),prior=work.add(icc),refined=work.add(icc),fit=work.add(fitURL),log=work.add(receiptURL)
    work.record.roundMerges=[fit.id.uuidString:receipt]
    let paperJob=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"fixture-target",name:"Cotton rag",condition:["paperManufacturer":"Test maker"],pages:[],inspection:"")
    var previousRound=work
    previousRound.record.printJobs=[paperJob]
    previousRound.record.roundMerges?[fit.id.uuidString]?.printJobs=[paperJob.id,paperJob.id]
    guard previousRound.refinementPrintJobs(for:[(fit,nil)])==[paperJob] else{throw WorkError("Refining an earlier merge lost or duplicated its recorded paper stock.")}
    work.record.candidateFits=[
        prior.id.uuidString:CandidateFitRecord(source:repeats.id,actual:baseline.id,chartSHA256:nil,manifestSHA256:nil,conditionSHA256:nil,precision:eight,fitCount:2,holdoutCount:0,controlCount:0,chart:nil,manifest:nil,unaveraged:repeats.id),
        refined.id.uuidString:CandidateFitRecord(source:fit.id,actual:fit.id,chartSHA256:nil,manifestSHA256:nil,conditionSHA256:nil,precision:PatchPrecision(),fitCount:3,holdoutCount:0,controlCount:0,chart:nil,manifest:nil)]
    work.depend(fit,on:[baseline,raw,prior,log]);work.depend(prior,on:[baseline,repeats]);work.depend(refined,on:[fit])
    let package=root.appendingPathComponent("Test.lightpresswork")
    try work.selection([refined.id],includeComparison:false).keep(to:package,staging:root.appendingPathComponent(".stage"),progress:Progress())
    var restored=try OpenWork.package(package)
    var different=control;different[4]="44"
    let check=try write("new-labels.ti3",[a,b,control,contributor,different])
    let evidence=restored.add(check),table=try WorkTable.read(check)[0]
    let origin=PatchOrigin(kind:.separate,reference:"Fixture later job")
    restored.record.evidenceOrigins=[refined.id.uuidString+"/"+evidence.id.uuidString+"/0":origin]
    let classification=try restored.patchEvidence(profile:refined,icc:WorkICC(icc),evidence:evidence,table:table,index:0,mapping:map)
    guard classification.populations==[.fit,.fit,.control,.fit,.familiar],classification.independentControls.isEmpty else{
        throw WorkError("A restored refinement mislabeled an original fitting observation, averaged contributor, shared control or fresh familiar recipe: "+classification.populations.map(\.rawValue).joined(separator:", "))
    }
    // Only the merge receipt records M1 for this fixture
    let merged=restored.record.measurementMode(of:restored.record.files.first{$0.id==fit.id},table:nil)
    guard merged=="M1" else{throw WorkError("The restored refinement's mode, expected M1 from its merge record, got \(merged ?? "none").")}
    let other=root.appendingPathComponent("new-labels-M2.ti3")
    try (try String(contentsOf:check,encoding:.utf8)).replacingOccurrences(of:"COLOR_REP RGB_LAB\n",with:"COLOR_REP RGB_LAB\nMEASUREMENT_CONDITION M2\n").write(to:other,atomically:true,encoding:.utf8)
    let otherTable=try WorkTable.read(other)[0]
    guard ChartAcquisition.declaredMode(otherTable)=="M2" else{throw WorkError("The M2 copy of the check readings declares \(ChartAcquisition.declaredMode(otherTable) ?? "no mode"), expected M2.")}
    let otherFile=restored.add(other),m2=try restored.patchEvidence(profile:refined,icc:WorkICC(icc),evidence:otherFile,table:otherTable,index:0,mapping:map)
    guard m2.populations==Array(repeating:.mismatch,count:otherTable.rows.count) else{
        throw WorkError("Readings in M2 checked against a refinement merged in M1, expected every row \(PatchPopulation.mismatch.rawValue), got "+m2.populations.map(\.rawValue).joined(separator:", "))
    }
    let printer=try WorkICC(icc)
    var retained=origin;retained.verifiedAcquisition=true
    let legacy=try restored.patchEvidence(profile:refined,icc:printer,evidence:evidence,table:table,index:0,mapping:map,savedOrigin:retained)
    guard legacy.origin?.kind == .separate,legacy.origin?.verifiedAcquisition != true,
          legacy.measurementNotice?.contains("this check")==true,legacy.populations==classification.populations else{
        throw WorkError("An operator’s separate-print declaration was lost or substituted for an unknown measurement condition.")
    }
    var conflict=restored
    conflict.record.fileSources=[otherFile.id.uuidString:ProjectFileSource(mode:"M1")]
    let rejected=try conflict.patchEvidence(profile:refined,icc:printer,evidence:otherFile,table:otherTable,index:0,mapping:map,savedOrigin:retained)
    guard rejected.populations==m2.populations,rejected.origin?.kind == .mismatch,rejected.measurementNotice==nil,
          (try? WorkRecord.checkedMode(of:otherFile,table:otherTable,among:[conflict.record]))==nil else{
        throw WorkError("A conflicting M1 record hid the check’s M2 condition.")
    }
    conflict.record.candidateFits?[refined.id.uuidString]?.measurementMode="M2"
    for profiles in [[refined],[refined,prior]] {
        guard let result=try WorkInspector.readingsCheck(conflict,files:profiles,profiles:profiles.map{_ in printer},readings:(evidence,table,0),association:nil),
              let a=result.fields.firstIndex(of:"A · ΔE00"),result.rows.allSatisfy({$0[a]=="—"}) else{
            throw WorkError("Validation counted a conflicting fit and merge condition.")
        }
        if profiles.count==2 {
            guard let b=result.fields.firstIndex(of:"B · ΔE00"),result.rows.allSatisfy({Double($0[b]) != nil}),
                  result.lines.last?.contains(where:{$0.text.contains("Measurement condition unknown for the original readings")})==true else{
                throw WorkError("A conflicting condition on A obscured B’s results or filled in its missing condition.")
            }
        }
    }
    do {
        var selected=restored
        selected.record.a=refined.id;selected.record.evidence=evidence.id
        selected.record.roundMerges?[fit.id.uuidString]?.printJobs=[paperJob.id]
        selected.record.printJobs=[paperJob]
        let printed=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"another-target",name:"Gloss",
            condition:["paperManufacturer":"Another maker"],pages:[],inspection:"")
        let key=evidence.id.uuidString,originKey=refined.id.uuidString+"/"+key+"/0"
        selected.record.fileSources=[key:ProjectFileSource(print:printed,mode:"M1"),otherFile.id.uuidString:ProjectFileSource(mode:"M2")]
        let saved=root.appendingPathComponent("Check.lightpresswork")
        try selected.keep(to:saved,staging:root.appendingPathComponent("Save"),progress:Progress())
        let source=try OpenWork.package(saved)
        guard let snapshot=source.record.checks?.first,snapshot.origin?.kind == .mismatch,snapshot.count==0 else{
            throw WorkError("The check from another stock counted against the merged profile.")
        }
        var receiver=source.selection([refined.id],includeComparison:false)
        let adopted=try receiver.adoptCheck(snapshot,from:source,as:refined)
        guard adopted.id==evidence.id,receiver.record.printJobs==[paperJob],receiver.record.fileSources?[key]?.mode=="M1",
              receiver.record.fileSources?[key]?.print==printed,receiver.record.fileSources?[otherFile.id.uuidString]==nil,
              receiver.urls[otherFile.id]==nil else{throw WorkError("The saved check lost its print or imported unrelated readings.")}
        var changed=receiver
        changed.urls[adopted.id]=other
        guard (try? changed.adoptCheck(snapshot,from:source,as:refined))==nil else{throw WorkError("The same TI3 ID hid different readings.")}
        changed=receiver
        changed.record.evidenceOrigins?[originKey]=PatchOrigin(kind:.reread,reference:"Old print")
        guard (try? changed.adoptCheck(snapshot,from:source,as:refined))==nil else{throw WorkError("A saved check replaced an explicit conflicting source.")}
        receiver.record.fileSources?[key]?.print=paperJob
        guard (try? receiver.adoptCheck(snapshot,from:source,as:refined))==nil else{throw WorkError("A saved check replaced a different print job.")}
        let reread=try receiver.patchEvidence(profile:refined,icc:printer,evidence:adopted,table:table,index:0,mapping:map)
        receiver.record.fileSources?[raw.id.uuidString]=ProjectFileSource(print:paperJob,mode:"M1")
        let original=try receiver.patchEvidence(profile:refined,icc:printer,evidence:raw,table:add,index:0,mapping:map)
        guard reread.populations.last == .reread,original.populations==[.fit,.control],original.origin?.kind != .reread else{
            throw WorkError("A reread of a merged print was confused with its original fitting and control observations.")
        }
    }
    different[1]="50"
    var new=table;new.rows=[different]
    let precise=try PatchEvidence.classify(table:new,mapping:map,plan:PatchPlan(roles:[.holdout],precision:sixteen),fit:final,fitPlan:nil,raw:nil,rawPlan:nil,origin:origin,entireFit:false,roundInputs:restored.mergedFitInputs(fit))
    guard precise.populations==[.fresh] else{throw WorkError("A 16-bit mid-code was conflated with a previously printed 8-bit recipe.")}
    print("Verified mixed-depth refinement RGB, immutable spectra, restored pre-average contributors, reserved controls and 16-bit recipe novelty.")
}
