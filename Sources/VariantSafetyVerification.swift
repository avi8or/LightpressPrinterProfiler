import AppKit
import ColorSync

private func requireVariant(_ ok:@autoclosure ()throws->Bool,_ reason:String)throws {
    if try !ok(){throw WorkError("Profile revisions · "+reason)}
}

func verifyVariantSafety(in folder:URL)throws {
    let root=folder.appendingPathComponent("Variant checks")
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    try verifyBuildPatchDifferences(in:root)
    try verifyIntentComparison(in:root)
    try verifyVariantSources(in:root)
    try verifyRegionalErrors(in:root)
}

private func verifyBuildPatchDifferences(in folder:URL)throws {
    func input(_ name:String,_ header:String,_ rows:[String])throws->ProjectMeasurements.Input {
        let url=folder.appendingPathComponent(name)
        let lines=[header,"STEPS_IN_PASS 3","NUMBER_OF_FIELDS 8","BEGIN_DATA_FORMAT",
            "SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B","END_DATA_FORMAT",
            "NUMBER_OF_SETS \(rows.count)","BEGIN_DATA"]+rows+["END_DATA",""]
        try Data(lines.joined(separator:"\n").utf8).write(to:url)
        return try .init(WorkFile(id:UUID(),path:name,digest:try OpenWork.stream(url).digest),url)
    }
    // The first Sharma pair is at A2. A1 is identical, A3 unread and B1 has no usable estimate.
    let target=try input("Expected.ti2","CTI2",["3 A3 0 0 0 25 0 0","4 B1 0 100 0 — 0 0",
        "1 A1 100 100 100 95 0 0","2 A2 0 0 100 50 2.6772 -79.7751","5 B2 100 0 0 50 0 0","6 B3 80 80 80 80 0 0"])
    let scan=try input("Reordered.ti3","CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP RGB_LAB",
        ["4 B1 0 100 0 60 -10 20","2 A2 0 0 100 50 0 -82.7485","1 A1 100 100 100 95 0 0"])
    var data=ProjectMeasurements(target:target)
    data.selection=scan;data.sets=[scan]
    let project=ProfileProject(id:UUID())
    var review=try ProfilePatchReview(data,project:project)
    guard review.rows.count==2,let maximum=review.rows[0].maximum,let mean=review.rows[0].mean,
          review.patches[maximum.index].location=="A2",review.patches[maximum.index].source==1,
          abs(maximum.delta-2.0425)<0.0001,abs(mean-maximum.delta/2)<0.000001,
          review.patches[0].delta==0,review.patches[2].delta==nil,review.patches[3].delta==nil,
          review.rows[1].mean==nil,review.rows[1].maximum==nil
    else{throw WorkError("Build must match chart estimates by printed position and average only valid comparisons.")}
    try review.change({$0.omitted.insert(1)}){_ in}
    try requireVariant(review.rows[0].mean==mean && review.patches[maximum.index].delta==maximum.delta,
                       "omitting a reading hid its original comparison")
    var standalone=ProjectMeasurements(target:nil)
    standalone.selection=scan;standalone.sets=[scan]
    let unpaired=try ProfilePatchReview(standalone,project:project)
    try requireVariant(unpaired.patches.allSatisfy{$0.estimate==nil && $0.delta==nil},"unpaired readings were compared with themselves")
    print("Verified Build chart differences, physical order, omissions, unread patches and missing estimates.")
}

func verifyVariantTables(_ baseline:URL,_ variant:URL)throws {
    let original=try WorkICC(baseline),changed=try WorkICC(variant)
    for tag in ["A2B0","A2B1","A2B2","B2A0","B2A1","B2A2"] {
        guard let before=ColorSyncProfileCopyTag(original.profile,tag as CFString)?.takeRetainedValue() as Data?,
              let after=ColorSyncProfileCopyTag(changed.profile,tag as CFString)?.takeRetainedValue() as Data? else{
            throw WorkError("Missing intent table "+tag)
        }
        let mapped=tag=="B2A0" || tag=="B2A2"
        try requireVariant((before != after)==mapped,tag+" did not match the expected source-gamut change")
    }
}

private func verifyVariantSources(in root:URL)throws {
    func path(_ name:String)->URL {root.appendingPathComponent(name)}
    func file(_ url:URL)throws->WorkFile {
        WorkFile(id:UUID(),path:url.lastPathComponent,digest:try OpenWork.stream(url).digest)
    }
    var rows=[String]()
    let levels=[0.0,0.25,0.5,0.75,1]
    for r in levels {for g in levels {for b in levels {
        let x=pow(r,1.9),y=pow(g,1.9),z=pow(b,1.9)
        let xyz=[0.026+0.402*x+0.355*y+0.131*z,0.028+0.210*x+0.664*y+0.055*z,0.021+0.011*x+0.089*y+0.623*z]
        rows.append(String(rows.count+1)+" "+([r,g,b]+xyz).map{String(format:"%.7f",$0*100)}.joined(separator:" "))
    }}}
    let lines=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP RGB_XYZ","NUMBER_OF_FIELDS 7","BEGIN_DATA_FORMAT","SAMPLE_ID RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z","END_DATA_FORMAT","NUMBER_OF_SETS \(rows.count)","BEGIN_DATA"]+rows+["END_DATA",""]
    let input=path("Paper.ti3")
    try Data(lines.joined(separator:"\n").utf8).write(to:input)
    let reference=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/AdobeRGB1998.icc")
    var recipe=PrinterBuildRecipe();recipe.quality="l";recipe.values["nc"]="on"
    do {
        let target=path("Strips.ti2"),raw=path("Skipped F.ti3")
        let located=rows.enumerated().map{i,row in
            let label=String(UnicodeScalar(65+i/5)!)+String(1+i%5)
            return "\(i+1) "+label+" "+row.drop(while:{$0 != " "}).dropFirst()
        }
        func stripTable(_ header:String,_ values:[String])->Data {
            let fields="SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B XYZ_X XYZ_Y XYZ_Z"
            let lines=[header,"STEPS_IN_PASS 5","NUMBER_OF_FIELDS 8","BEGIN_DATA_FORMAT",fields,"END_DATA_FORMAT","NUMBER_OF_SETS \(values.count)","BEGIN_DATA"]+values+["END_DATA",""]
            return Data(lines.joined(separator:"\n").utf8)
        }
        try stripTable("CTI2",located).write(to:target)
        try stripTable("CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP RGB_XYZ",located.filter{!$0.contains(" F")}).write(to:raw)
        let chart=try file(target),scan=try file(raw)
        var work=OpenWork(record:WorkRecord(name:"Skipped row",files:[chart,scan]),urls:[chart.id:target,scan.id:raw])
        work.record.targets[scan.id.uuidString]=chart.id.uuidString
        let attempt=AcquisitionAttempt(id:UUID(),date:Date(),targetSHA256:chart.digest!,printJobID:nil,mode:"M1",priorReadingsSHA256:nil,
            rawSHA256:scan.digest,outcome:.partial,observations:120,expected:125,spectralBands:0,exitStatus:0,message:"",rawFile:scan.id)
        work.record.acquisitionAttempts=[attempt]
        let table=try WorkTable.read(raw)[0],original=try Data(contentsOf:raw)
        guard let subset=try MeasuredSubset(reading:scan,table:table,target:chart,chart:WorkTable.read(target)[0]) else{
            throw WorkError("Skipped row F did not match its chart.")
        }
        try requireVariant(subset.rows==["F"] && subset.missing==["F1","F2","F3","F4","F5"],"wrong unread row")
        let run=CandidateBuildRun()
        try requireVariant((try? run.prepareMeasurements(in:work,file:scan,cached:nil,mapping:nil,refitAll:false))==nil,"partial scan built without confirmation")
        let prepared=try run.prepareMeasurements(in:work,file:scan,cached:nil,mapping:nil,refitAll:false,subset:subset)
        let built=try CandidateBuild(prepared.url,reference:reference,matte:true,name:"Skipped F",folder:path("Measured patches"),patches:prepared.plan,recipe:recipe)
        let settings=try JSONSerialization.jsonObject(with:Data(contentsOf:built.settings)) as? [String:Any]
        let omissions=settings?["measuredSubsets"] as? [[String:Any]]
        try requireVariant(built.plan.fitCount==120 && (omissions?.first?["missing"] as? [String])==subset.missing &&
            (try Data(contentsOf:raw))==original && work.record.acquisition(for:scan)?.outcome == .partial,"the build lost the omissions or changed the partial scan")
        var data=ProjectMeasurements(target:try ProjectMeasurements.Input(chart,target))
        let reading=try ProjectMeasurements.Input(scan,raw)
        data.selection=reading;data.sets=[reading]
        var project=ProfileProject(id:UUID()),review=try ProfilePatchReview(data,project:project)
        guard let row=review.rows.first(where:{$0.label=="D"}),let patch=review.patches.first(where:{$0.location=="B2"})?.source else{
            throw WorkError("Missing printed row D or patch B2.")
        }
        let indices=Set(row.patches.compactMap{review.patches[$0].source}+[patch])
        try review.change({$0.finished=true;$0.omitted=indices}){project.profileSelections=[scan.id.uuidString:$0]}
        let reopened=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(project))
        let selected=try ProfilePatchReview(data,project:reopened)
        try requireVariant(!reopened.completed && selected.selection.finished && selected.selection.omitted==indices &&
            selected.current.targetCount==125 && selected.current.fitCount==114,"accepting the reading finished the project or lost the selected patches")
        let accepted=try run.prepareMeasurements(in:work,file:scan,cached:nil,mapping:nil,refitAll:false,subset:subset,selection:selected.selection)
        let chosen=try CandidateBuild(accepted.url,reference:reference,matte:true,name:"Selected patches",folder:path("Selected patches"),patches:accepted.plan,recipe:recipe)
        let saved=try JSONSerialization.jsonObject(with:Data(contentsOf:chosen.settings)) as? [String:Any]
        let dropped=saved?["omittedPatches"] as? [[String:Any]]
        let inputRows=try WorkTable.read(chosen.fittedReadings)[0].rows
        try requireVariant(inputRows==table.rows.indices.filter{!indices.contains($0)}.map{table.rows[$0]} &&
            saved?["fitCount"] as? Int==114 && saved?["targetCount"] as? Int==125 &&
            dropped?.compactMap{$0["location"] as? String}==["B2","D1","D2","D3","D4","D5"] &&
            (try Data(contentsOf:raw))==original,"colprof input, selected patches or source preservation differed from the review")
        var savedWork=work
        let receipt=try file(chosen.settings),ref=try file(reference),fit=try file(chosen.fittedReadings)
        var icc=try file(chosen.profile)
        icc.dependencies=[scan.id,chart.id,fit.id,receipt.id,ref.id]
        for (entry,url) in [(icc,chosen.profile),(receipt,chosen.settings),(ref,reference),(fit,chosen.fittedReadings)] {
            savedWork.record.files.append(entry)
            savedWork.urls[entry.id]=url
        }
        let restored=try SavedProfileBuild(icc,in:savedWork)
        try review.change({$0.omitted.removeAll()}){project.profileSelections=[scan.id.uuidString:$0]}
        try requireVariant(review.current.fitCount==120 && restored.selection==selected.selection &&
            (try review.plan.applying(restored.selection)).fitCount==114,"new edits changed the saved revision’s original selection")
        print("Verified an ICC from 114 of 125 patches, with 5 unread and 6 deliberately omitted, including reuse after Restore All.")
        let resumed=try ChartAcquisition(target:target,readings:raw,mode:"M1",job:nil,previous:attempt,folder:path("Resume skipped"))
        try requireVariant(resumed.arguments.contains("-r") && (try Data(contentsOf:resumed.raw))==original,"the partial scan could not resume after building")
        try verifySkippedRowReuse(built,work:work,scan:scan,chart:chart,reference:reference,in:path("Reuse"),table:stripTable)
        print("Verified colprof built from 120 of 125 patches, recorded skipped row F and preserved the original scan for resume.")
    }
    let fm=FileManager.default,linkedInput=path("Linked.ti3"),linkedReference=path("Linked.icc")
    try fm.copyItem(at:reference,to:path("Local.icc"))
    try fm.createSymbolicLink(at:linkedInput,withDestinationURL:input)
    try fm.createSymbolicLink(at:linkedReference,withDestinationURL:path("Local.icc"))
    let base=try CandidateBuild(linkedInput,reference:linkedReference,matte:true,name:"Paper",folder:path("Base"),recipe:recipe)
    try fm.removeItem(at:linkedInput);try fm.removeItem(at:linkedReference)
    let fit=try file(input),ref=try file(reference),receipt=try file(base.settings)
    let source=base.folder.appendingPathComponent("AdobeRGB1998.icc")
    try requireVariant(try ProjectFolderExport.regularMember(source,in:base.folder) && OpenWork.stream(source).digest==ref.digest,"the mapping source remained a link")
    try requireVariant(try ProjectFolderExport.regularMember(base.fittedReadings,in:base.folder) && OpenWork.stream(base.fittedReadings).digest==fit.digest,"the fitted TI3 remained a link")
    var profile=try file(base.profile);profile.dependencies=[fit.id,ref.id,receipt.id]
    var record=WorkRecord(name:"Baseline",files:[profile,fit,ref,receipt])
    record.buildInputs[profile.id.uuidString]=fit.id
    let baseline=try MappingBaseline(profile,in:record,locate:{_ in base.settings})
    try requireVariant(baseline.imageRestriction==nil && baseline.matte && baseline.fitted==fit,"Adobe RGB baseline not recovered")
    let other=MappingExperiment(name:"Alternative",baseline:profile,expectedFitDigest:baseline.fitDigest,workingSpace:.sRGB)
    var second=baseline.recipe;second.source="Custom ICC"
    let variant=try CandidateBuild(input,reference:nil,matte:baseline.matte,name:other.name,folder:path("Variant"),mapping:other,recipe:second)
    try verifyVariantTables(base.profile,variant.profile)
    try requireVariant(try OpenWork.stream(variant.fittedReadings).digest==fit.digest,"variant changed the baseline fitting table")
    guard let settings=try JSONSerialization.jsonObject(with:Data(contentsOf:base.settings)) as? [String:Any] else{throw WorkError("Missing baseline receipt")}
    guard let urlICC=variant.mappingFiles.first(where:{$0.pathExtension=="icc"}) else{throw WorkError("Variant lost the new mapping reference")}
    let srgb=try file(urlICC),nextReceipt=try file(variant.settings)
    var next=try file(variant.profile);next.dependencies=[fit.id,srgb.id,nextReceipt.id]
    var reused=WorkRecord(name:"Variant",files:[next,fit,srgb,nextReceipt]);reused.buildInputs[next.id.uuidString]=fit.id
    let eligible=try MappingBaseline(next,in:reused,locate:{_ in variant.settings})
    try requireVariant(eligible.imageRestriction==nil && eligible.reference.digest != ref.digest,"an ICC-based variant could not be reused")
    do {
        // colprof creates its output before it opens the mapping source
        let folder=path("Same name")
        var refusal=""
        do{_=try CandidateBuild(input,reference:reference,matte:true,name:"adobergb1998",folder:folder,recipe:recipe)}catch{refusal=error.localizedDescription}
        try requireVariant(refusal.contains("Choose another profile name") && (try OpenWork.stream(folder.appendingPathComponent("AdobeRGB1998.icc")).digest)==ref.digest,"a profile replaced the mapping source it was built from · "+refusal)
    }
    try verifyVariantRebuild(input:input,reference:reference,recipe:recipe,in:root)
    try requireVariant((try? MappingBaseline.savedRecipe(["recipeVersion":1,"recipe":"malformed"]))==nil,"a malformed recipe replaced the baseline")
    try requireVariant((try? MappingBaseline.savedRecipe(["recipeVersion":1]))==nil,"a missing recipe became a standard build")
    try requireVariant((try? MappingBaseline(profile,in:record,locate:{_ in variant.settings}))==nil,"a replaced build receipt changed source eligibility")
    let url=path("build.json")
    func check(_ recipe:PrinterBuildRecipe,extra:[String]=[],legacy:Bool=false)throws->MappingBaseline? {
        var draft=settings
        draft["recipe"]=legacy ? nil:try JSONSerialization.jsonObject(with:JSONEncoder().encode(recipe))
        if legacy {draft["recipeVersion"]=nil}
        record.files[2]=recipe.source=="Adobe RGB (1998)" ? ref:WorkFile(id:ref.id,path:srgb.name,digest:srgb.digest)
        draft["referenceSHA256"]=record.files[2].digest
        draft["arguments"]=try recipe.options(matte:true,name:"Paper",reference:"source.icc",imageFlags:extra,basis:.standard,spectral:false,channels:.rgb)
        try JSONSerialization.data(withJSONObject:draft).write(to:url)
        record.files[3].digest=try OpenWork.stream(url).digest
        return try? MappingBaseline(profile,in:record,locate:{_ in url})
    }
    for source in ["Adobe RGB (1998)","sRGB","Custom ICC"] {
        var draft=recipe;draft.source=source
        try requireVariant(try check(draft).map{$0.imageRestriction==nil}==true,source+" hid a compatible image")
        try requireVariant(try check(draft,extra:["-g","source.gam"])==nil,source+" accepted a second image gamut")
        draft.mapping="-S"
        try requireVariant(try check(draft)?.imageRestriction != nil,"unmatched saturation lookup admitted artwork")
        draft.values["nP"]="on";draft.values["nS"]="on"
        try requireVariant(try check(draft).map{$0.imageRestriction==nil}==true,"matched source lookups hid artwork")
        draft.values["sourceCompression"]="20"
        try requireVariant(try check(draft)?.imageRestriction?.contains("compression")==true,"ICC compression admitted artwork")
        draft.values["sourceCompression"]=nil;draft.values["t"]="a";draft.values["T"]="a"
        try requireVariant(try check(draft)?.imageRestriction != nil,"absolute appearance mapping admitted artwork")
    }
    var draft=recipe;draft.source="Percentage";draft.percent="20"
    try requireVariant(try check(draft)==nil,"percentage accepted as ICC mapping")
    draft.mapping=""
    try requireVariant(try check(draft)==nil,"unmapped profile accepted as ICC mapping")
    var legacy=PrinterBuildRecipe()
    try requireVariant(try check(legacy,legacy:true) != nil,"legacy Lightpress ICC build lost its baseline")
    legacy.assets["g"]=path("manual.gam")
    try requireVariant(try check(legacy)==nil,"existing -g receipt admitted another image")
    record.files[1].digest="wrong"
    try requireVariant(try check(recipe)==nil,"unrelated fitting bytes admitted")
    record.files[1]=fit;record.files.remove(at:2)
    record.files[2]=receipt
    try requireVariant((try? MappingBaseline(profile,in:record,locate:{_ in base.settings}))==nil,"missing ICC reference admitted")
    print("Verified ICC baseline eligibility, source compression, image restrictions and six ArgyllCMS intent tables.")
    try verifyOriginalReadings(profile:base.profile,input:input,in:root)
}

private func verifyVariantRebuild(input:URL,reference:URL,recipe:PrinterBuildRecipe,in root:URL)throws {
    let folder=root.appendingPathComponent("Rebuild variant")
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let scan=folder.appendingPathComponent("Scan.ti3")
    // Two extra readings of one recipe let the average fit differ from the original scan
    let text=try String(contentsOf:input,encoding:.utf8).replacingOccurrences(of:"NUMBER_OF_SETS 125",with:"NUMBER_OF_SETS 127")
        .replacingOccurrences(of:"\nEND_DATA\n",with:"\n126 50 50 50 26 27 22\n127 50 50 50 28 29 24\nEND_DATA\n")
    try Data(text.utf8).write(to:scan)
    var plan=PatchPlan(roles:Array(repeating:.fit,count:127));plan.roles[40] = .holdout
    let base=try CandidateBuild(scan,reference:reference,matte:true,name:"Averaged",folder:folder.appendingPathComponent("Base"),patches:plan,averageRepeats:true,recipe:recipe,measurementMode:"M1")
    var work=OpenWork(record:WorkRecord(name:"Rebuild"))
    func add(_ url:URL)throws->WorkFile {
        let file=work.add(url),i=work.record.files.firstIndex{$0.id==file.id}!
        work.record.files[i].digest=try OpenWork.stream(url).digest
        return work.record.files[i]
    }
    let raw=try add(scan),fitted=try add(base.fittedReadings),held=try add(base.heldOut!),adobe=try add(reference)
    func install(_ build:CandidateBuild,on files:[WorkFile])throws->WorkFile {
        let profile=try add(build.profile)
        work.depend(profile,on:files+[try add(build.settings)]+(try build.mappingFiles.map(add)))
        work.record.buildInputs[profile.id.uuidString]=fitted.id
        return work.record.files.first{$0.id==profile.id}!
    }
    let baseline=try install(base,on:[raw,fitted,held,adobe])
    var chain=[baseline]
    for (i,space) in [MappingExperiment.WorkingSpace.sRGB,.sRGB].enumerated() {
        let saved=try MappingBaseline(chain[i],in:work.record,locate:work.url)
        var custom=saved.recipe;custom.source="Custom ICC"
        let experiment=MappingExperiment(name:"Variant \(i+1)",baseline:chain[i],expectedFitDigest:saved.fitDigest,workingSpace:space)
        let built=try CandidateBuild(work.url(saved.fitted),reference:nil,matte:true,name:experiment.name,folder:folder.appendingPathComponent(experiment.name),mapping:experiment,recipe:custom)
        chain.append(try install(built,on:[saved.fitted,chain[i]]))
    }
    for profile in chain {
        let setup=try SavedProfileBuild(profile,in:work)
        try requireVariant(setup.source.id==raw.id && setup.tables[0].rows.count==127 && setup.draft.handling=="average" && setup.draft.name==(profile.name as NSString).deletingPathExtension+" copy",
                           "rebuilding \(profile.name) used \(setup.source.name) with \(setup.tables[0].rows.count) patches and “\(setup.draft.handling)”")
        let mapped=try setup.draft.reference.map{try OpenWork.stream($0).digest}
        try requireVariant((mapped==adobe.digest)==(profile.id==baseline.id) && mapped != nil,"rebuilding \(profile.name) lost its own mapping source")
    }
    // Reusing files in another project renames them, while build.json still names the original baseline
    let ids=Dictionary(uniqueKeysWithValues:work.record.files.map{($0.id,UUID())})
    var moved=OpenWork(record:WorkRecord(name:"Reused"))
    moved.record.files=work.record.files.map{WorkFile(id:ids[$0.id]!,path:$0.path,digest:$0.digest,dependencies:$0.dependencies?.map{ids[$0]!})}
    moved.urls=Dictionary(uniqueKeysWithValues:work.urls.map{(ids[$0.key]!,$0.value)})
    let reused=try SavedProfileBuild(moved.record.files.first{$0.id==ids[chain[2].id]!}!,in:moved)
    try requireVariant(reused.source.id==ids[raw.id] && reused.draft.handling=="average","a variant reused in another project lost its original scan")
    var missing=work
    let i=missing.record.files.firstIndex{$0.id==chain[1].id}!
    missing.record.files[i].dependencies?.removeAll{$0==baseline.id}
    var refusal=""
    do{_=try SavedProfileBuild(missing.record.files[i],in:missing)}catch{refusal=error.localizedDescription}
    try requireVariant(refusal.contains("missing the baseline"),"a variant without its baseline was rebuilt from the prepared fit · "+refusal)
}

private func verifySkippedRowReuse(_ built:CandidateBuild,work:OpenWork,scan:WorkFile,chart:WorkFile,reference:URL,in folder:URL,table:(String,[String])->Data)throws {
    let fm=FileManager.default,strip=folder.appendingPathComponent("Strip")
    try fm.createDirectory(at:strip,withIntermediateDirectories:true)
    let window=HeldSheetWindow(contentRect:NSRect(x:0,y:0,width:600,height:500),styleMask:[.titled],backing:.buffered,defer:true)
    window.isReleasedWhenClosed=false
    var work=work
    // Row 1 is a fresh color. Row 2 repeats the paper white of the original print.
    let rows=["1 A1 60 40 20 20 18 8","2 A2 100 100 100 91.4 95.7 74.4"]
    let target=strip.appendingPathComponent("Strip.ti2"),raw=strip.appendingPathComponent("Strip.ti3"),roles=strip.appendingPathComponent("patch-roles.csv")
    try table("CTI2",rows).write(to:target)
    try table("CTI3\nDEVICE_CLASS OUTPUT\nCOLOR_REP RGB_XYZ",rows).write(to:raw)
    try Data("sample_id,role,chart\n1,build,Strip\n2,control,Strip\n".utf8).write(to:roles)
    let files=try [target,raw,roles].map{url in
        let file=work.add(url,path:"Strip/"+url.lastPathComponent),i=work.record.files.firstIndex{$0.id==file.id}!
        work.record.files[i].digest=try OpenWork.stream(url).digest
        return work.record.files[i]
    }
    work.depend(files[0],on:[files[2]])
    let keeper=try WorkInspector(work:work,library:folder.appendingPathComponent("Library"),projects:{[]},didKeep:{_,_,_ in},window:window)
    keeper.kept=true
    keeper.installCandidate(built,from:scan,reference:keeper.include(reference))
    func baseline()throws->WorkFile {
        guard let id=keeper.work.record.b ?? keeper.work.record.a,let i=keeper.work.record.files.firstIndex(where:{$0.id==id}) else{throw WorkError("The build was not registered.")}
        for i in keeper.work.record.files.indices where keeper.work.record.files[i].digest==nil {
            keeper.work.record.files[i].digest=try OpenWork.stream(keeper.work.url(keeper.work.record.files[i])).digest
        }
        return keeper.work.record.files[i]
    }
    let first=try baseline()
    try requireVariant(keeper.work.record.acquisition(for:scan)?.outcome == .partial && keeper.work.record.buildInputs[first.id.uuidString]==scan.id,"the fixture no longer fits the partial scan itself")
    let review=try keeper.reviewRound(baseline:first,raw:files[1],target:files[0])
    try requireVariant(review.round.fitRows==[0] && review.round.controls.count==1,"a profile built from the measured patches could not be refined")
    var refreshes=0
    keeper.work.record.project=UUID();keeper.projectForBuild={refreshes+=1;return ProfileProject(id:$0)}
    _=try keeper.reviewRound(baseline:first,raw:files[1],target:files[0],job:TaskJournal("Background review"))
    try requireVariant(refreshes==0,"a background refinement check loaded the project itself")
    _=try keeper.reviewRound(baseline:first,raw:files[1],target:files[0])
    try requireVariant(refreshes==1,"a merge skipped the project’s current sources")
    keeper.work.record.project=nil;keeper.projectForBuild=nil
    func identify(_ scan:WorkFile,_ entry:String) {
        let print=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"",name:entry,condition:["paperName":"Cotton","printerCalibration":entry],pages:[],inspection:"")
        keeper.work.record.fileSources=(keeper.work.record.fileSources ?? [:]).merging([scan.id.uuidString:ProjectFileSource(print:print,mode:"M1")]){$1}
    }
    identify(scan,"Checked Dec 1");identify(files[1],"Checked Dec 20")
    var refusal=""
    do{_=try keeper.reviewRound(baseline:first,raw:files[1],target:files[0])}catch{refusal=error.localizedDescription}
    try requireVariant(refusal.contains("The recorded calibration differs") && refusal.contains("Checked Dec 20"),"a refinement mixed two printer calibrations. "+refusal)
    identify(files[1]," Checked Dec 1 ")
    try requireVariant(try keeper.reviewRound(baseline:first,raw:files[1],target:files[0]).jobs.count==2,"the same calibration entry was refused")
    keeper.buildMappingVariant(first,name:"Skipped F sRGB",source:1,groupID:nil)
    let deadline=Date().addingTimeInterval(60)
    while keeper.work.record.candidateFits?.count != 2 {
        guard Date()<deadline,!window.offers("OK") else{throw WorkError("Profile revisions · the mapping variant of a skipped-row build failed. "+window.text)}
        RunLoop.current.run(until:Date().addingTimeInterval(0.02))
    }
    let variant=try baseline()
    try requireVariant(variant.id != first.id,"the variant replaced its baseline")
    try requireVariant(keeper.work.record.profilePlacement?.fileID==variant.id && keeper.work.record.profilePlacement?.groupID==nil,"the variant inherited its baseline’s destination")
    _=try keeper.reviewRound(baseline:variant,raw:files[1],target:files[0])
    _=try MappingBaseline(variant,in:keeper.work.record,locate:keeper.work.url)
    try requireVariant((try? keeper.work.record.requireBuildInput(scan,table:keeper.tableList(scan)[0]))==nil,"refining a skipped-row build marked its scan complete")
    guard let receipt=keeper.work.record.files.first(where:{first.dependencies?.contains($0.id)==true && $0.name=="build.json"}) else{throw WorkError("Missing build receipt.")}
    let url=folder.appendingPathComponent("build.json")
    var settings=try JSONSerialization.jsonObject(with:Data(contentsOf:keeper.work.url(receipt))) as! [String:Any]
    settings["measuredSubsets"]=nil
    try JSONSerialization.data(withJSONObject:settings).write(to:url)
    keeper.work.urls[receipt.id]=url
    try requireVariant((try? keeper.reviewRound(baseline:first,raw:files[1],target:files[0]))==nil,"a changed build receipt approved a partial scan")
    let i=keeper.work.record.files.firstIndex{$0.id==receipt.id}!
    keeper.work.record.files[i].digest=try OpenWork.stream(url).digest
    try requireVariant((try? keeper.reviewRound(baseline:first,raw:files[1],target:files[0]))==nil &&
        (try? MappingBaseline(first,in:keeper.work.record,locate:keeper.work.url))==nil,"an incomplete scan passed without a recorded omission")
}

private func verifyRegionalErrors(in root:URL)throws {
    let profile=root.appendingPathComponent("Regions.icc")
    guard let bytes=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("Missing ICC test fixture.")}
    try (bytes as Data).write(to:profile)
    let recipes=(0..<6).map{[1,Double($0)*0.02,0]}+(0..<6).map{Array(repeating:0.35+Double($0)*0.07,count:3)}
    let labs=try WorkICC(profile).predict(recipes.flatMap{$0}.map(Float.init))
    let rows=recipes.indices.map{i in "\(i+1) "+(recipes[i].map{$0*100}+[labs[i].l-(i<6 ? 0:20),labs[i].a,labs[i].b]).map{String(format:"%.6f",$0)}.joined(separator:" ")}
    let url=root.appendingPathComponent("Regions.ti3")
    try Data((["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP iRGB_LAB","NUMBER_OF_FIELDS 7","BEGIN_DATA_FORMAT","SAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B","END_DATA_FORMAT",
               "NUMBER_OF_SETS 12","BEGIN_DATA"]+rows+["END_DATA",""]).joined(separator:"\n").utf8).write(to:url)
    var work=OpenWork(record:WorkRecord(name:"Regions"))
    let icc=work.add(profile),fit=work.add(url);work.depend(icc,on:[fit]);work.record.buildInputs[icc.id.uuidString]=fit.id
    let evidence=try WorkInspector(work:work,library:root,projects:{[]},didKeep:{_,_,_ in},
                                   window:NSWindow(contentRect:.zero,styleMask:[],backing:.buffered,defer:true)).refineEvidence(icc)
    func row(_ region:RefineRegion)->RefineEvidence.Row {evidence.rows.first{$0.region==region}!}
    guard row(.reds).count==6,row(.neutrals).count==6,let reds=row(.reds).median,let neutrals=row(.neutrals).median,reds<5,neutrals>15 else{
        throw WorkError("Refine credited patch errors to the wrong color regions · "+evidence.rows.filter{$0.count>0}.map{"\($0.region.rawValue) \($0.count) \($0.median ?? -1)"}.joined(separator:", "))
    }
}

private func verifyOriginalReadings(profile:URL,input:URL,in root:URL)throws {
    let fm=FileManager.default,folder=root.appendingPathComponent("Project")
    let icc=try WorkICC(profile),table=try WorkTable.read(input)[0]
    try requireVariant(icc.training==nil,"fixture unexpectedly contained a training table")
    let revision=try ProjectRevision.imported(Data(contentsOf:profile),name:profile.lastPathComponent)
    var p=ProfileProject(id:UUID());p.revisions=[revision]
    let member=WorkFile(id:revision.id,path:revision.name,digest:icc.digest)
    let fit=WorkFile(id:UUID(),path:input.lastPathComponent,digest:table.sourceDigest)
    var record=WorkRecord(name:"Prior check",files:[member,fit]);record.project=p.id
    let check=SavedCheck(profile:member.id,readings:fit.id,table:0,relationship:PatchPopulation.unknownFit.rawValue,
        mapping:ColumnMap.standard(table)!,count:table.rows.count,median:nil,percentile95:nil,worstRow:nil,maximum:nil,
        transform:"Fixture",origin:PatchOrigin(kind:.separate,reference:"Later print"))
    record.checks=[check]
    func review(_ storage:OriginalFitStorage,_ source:URL,_ selected:ProjectMeasurements?=nil)throws->OriginalFitReview {
        try OriginalFitReview(source,for:revision,profile:profile,in:p,storage:storage,data:selected,records:[record])
    }
    var data=ProjectMeasurements(target:nil);data.include(fit,input);data.selection=data.sets.first
    let copies=root.appendingPathComponent("Identified project")
    let savedPrint=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"chart",name:"Original",condition:["printerCalibration":"A"],pages:[],inspection:"")
    let laterPrint=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:"chart",name:"Another run",condition:["printerCalibration":"B"],pages:[],inspection:"")
    let otherID=UUID().uuidString
    p.printJobs=[laterPrint,savedPrint];p.confirmedPrints=[otherID:laterPrint.id,fit.id.uuidString:savedPrint.id]
    let assigned=try review(.project,input,data),linkedFit=try review(.session,input,data)
    let picked=try assigned.attach(in:copies,confirmed:true)
    guard let attached=picked.originalReadings,attached.id != fit.id else{throw WorkError("The original fit has no independent project copy.")}
    var savedProject=p
    try assigned.register(picked,in:&savedProject)
    let restoredPrint=try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(savedProject))
    try requireVariant(restoredPrint.confirmedPrints?[attached.id.uuidString]==savedPrint.id && restoredPrint.confirmedPrints?[otherID]==laterPrint.id,
                       "Use as Original lost the selected TI3’s print assignment")
    try requireVariant(try linkedFit.attach(in:copies,confirmed:true).originalReadings?.id==fit.id,"a session attachment lost its selected TI3 identity")
    var stale=p;stale.confirmedPrints?[fit.id.uuidString]=laterPrint.id
    try requireVariant((try? assigned.register(picked,in:&stale))==nil && stale.revisions==p.revisions,"a reassigned source committed its former print")
    stale=p;stale.printJobs?.removeLast()
    try requireVariant((try? assigned.register(picked,in:&stale))==nil,"a missing print was confirmed")
    assigned.discardCopy(picked,in:copies)
    p.printJobs=nil;p.confirmedPrints=nil
    record.fileSources=[fit.id.uuidString:ProjectFileSource(print:savedPrint,mode:"M1")]
    let identified=try review(.project,input,data),pinned=try identified.attach(in:copies,confirmed:true)
    var imported=p
    try identified.register(pinned,in:&imported)
    guard let retained=pinned.originalReadings else{throw WorkError("No identified fit was retained.")}
    var reopened=WorkRecord(name:"Refinement",files:[retained])
    reopened.refreshBuildSources(in:try JSONDecoder().decode(ProfileProject.self,from:JSONEncoder().encode(imported)))
    try requireVariant(reopened.fileSources?[retained.id.uuidString]?.print==savedPrint && retained.readingInfo?.mode=="M1",
                       "reopening lost the original print or measurement condition")
    identified.discardCopy(pinned,in:copies)
    record.fileSources=nil
    let owned=try review(.project,input,data),session=try review(.session,input)
    try requireVariant(owned.conflicts.count==1 && session.conflicts==owned.conflicts && owned.assertion.contains("conflict"),"conflicting saved check was not disclosed")
    for proposal in [owned,session] {
        try requireVariant((try? proposal.attach(in:folder,confirmed:false))==nil && !fm.fileExists(atPath:folder.path),"unconfirmed readings were attached")
    }
    let borrowed=try session.attach(in:folder,confirmed:true)
    try requireVariant(borrowed.originalConfirmation?.storage == .session,"session ownership was not recorded")
    try requireVariant(try borrowed.originalURL(in:folder,borrowed:input)==input && !fm.fileExists(atPath:folder.path),"borrowed TI3 became a project copy")
    let alias=root.appendingPathComponent("Original link.ti3"),other=root.appendingPathComponent("Other folder"),trial=root.appendingPathComponent("Try copy")
    try fm.createDirectory(at:other,withIntermediateDirectories:false);try fm.createDirectory(at:trial,withIntermediateDirectories:false)
    try fm.createSymbolicLink(at:alias,withDestinationURL:input)
    let linked=try review(.project,alias)
    let files=trial.appendingPathComponent("Files")
    try fm.createSymbolicLink(at:files,withDestinationURL:other)
    try requireVariant((try? linked.attach(in:trial,confirmed:true))==nil && (try fm.contentsOfDirectory(atPath:other.path)).isEmpty,"a linked Files directory received the original readings")
    try fm.removeItem(at:files)
    let snapshot=try linked.attach(in:trial,confirmed:true)
    try fm.removeItem(at:alias)
    guard let item=try snapshot.originalURL(in:trial,borrowed:nil),ProjectFolderExport.regularMember(item,in:trial) else{throw WorkError("A chosen TI3 link was not copied.")}
    let later=item.deletingLastPathComponent().appendingPathComponent("Later.txt")
    try Data("later".utf8).write(to:later)
    try Data("replacement".utf8).write(to:item,options:.atomic)
    linked.discardCopy(snapshot,in:trial)
    try requireVariant(try Data(contentsOf:item)==Data("replacement".utf8),"rollback removed a replacement file")
    try Data(contentsOf:input).write(to:item,options:.atomic)
    linked.discardCopy(snapshot,in:trial)
    try requireVariant(!fm.fileExists(atPath:item.path) && fm.fileExists(atPath:later.path),"rollback deleted another file or left a failed attachment")
    try fm.createSymbolicLink(at:item,withDestinationURL:input)
    try requireVariant((try? snapshot.originalURL(in:trial,borrowed:nil))==nil,"an external link replaced a retained project TI3")
    try fm.removeItem(at:item)
    guard let original=snapshot.originalReadings else{throw WorkError("Missing original TI3 receipt.")}
    try LinkedAsset.install(input,id:original.id,digest:original.digest,at:item)
    try requireVariant(try ProjectFolderExport.input(original,in:trial).isSameLocation(as:input),"an intact project link failed to resolve")
    try fm.createSymbolicLink(at:item,withDestinationURL:other.appendingPathComponent("Missing.ti3"))
    try requireVariant((try? ProjectFolderExport.input(original,in:trial))==nil,"a valid link marker concealed a dangling file symlink")
    p.revisions=[try owned.attach(in:folder,confirmed:true)]
    let saved=try JSONEncoder().encode(p),decoded=try JSONDecoder().decode(ProfileProject.self,from:saved)
    let restored=decoded.revisions[0]
    try requireVariant(restored.originalConfirmation?.conflicts==owned.conflicts && restored.originalConfirmation?.storage == .project,"confirmation lost on reopen")
    try restored.originalConfirmation?.verify(profile:icc.digest,readings:fit.digest)
    try requireVariant((try? restored.originalConfirmation?.verify(profile:"other",readings:fit.digest))==nil,"confirmation transferred to a different profile")
    let moved=root.appendingPathComponent("Moved.ti3")
    try fm.moveItem(at:input,to:moved)
    guard let copy=try restored.originalURL(in:folder,borrowed:nil),copy != moved,
          try OpenWork.stream(copy).digest==fit.digest else{throw WorkError("Project depended on the original file after reopen.")}
    let local=folder.appendingPathComponent("Revisions/"+restored.id.uuidString+"/"+restored.name)
    try ProjectFolderExport.copyTree(profile,to:local)
    let destination=ProfileProject(id:UUID()),inventory=ProjectRelationships(decoded,folder:folder,designs:[],packages:[],projects:[decoded,destination])
    let plan=try inventory.reuse("profile/"+restored.id.uuidString,in:destination)
    let batch=ProjectReuseBatch(destination:destination,plan:plan,ownership:.copy)
    let package=try batch.publish(in:root.appendingPathComponent("Copies"))[0]
    let savedFit=try OpenWork.package(package.url),reused=try batch.applying(to:destination)
    guard let added=reused.revisions.first,let id=added.occurrence,
          let selected=savedFit.record.buildInputs[id.uuidString],
          let readings=savedFit.record.files.first(where:{$0.id==selected}),
          added.originalConfirmation==restored.originalConfirmation else{throw WorkError("The reused revision lost its confirmed original fit.")}
    try added.originalConfirmation?.verify(profile:icc.digest,readings:OpenWork.stream(savedFit.url(readings)).digest)
    try requireVariant((try? borrowed.originalURL(in:folder,borrowed:input))==nil && (try? borrowed.originalURL(in:folder,borrowed:nil))==nil,"stale borrowed TI3 fell through to a project member")
    try requireVariant(try borrowed.originalURL(in:folder,borrowed:moved)==moved,"locating the same TI3 failed")
    record.files[1].verificationOnly=true
    try requireVariant((try? review(.session,moved))==nil,"verification-only TI3 was promoted through Choose Original")
    record.files[1].verificationOnly=nil;record.files[1].comparisonEvidence=true
    try requireVariant((try? review(.project,moved))==nil,"comparison-only TI3 was promoted through Choose Original")
    record.files[1].comparisonEvidence=nil
    let contradictory=WorkFile(id:UUID(),path:"Known fit.ti3",digest:"other")
    record.files.append(contradictory)
    let prior=CandidateFitRecord(source:contradictory.id,actual:contradictory.id,chartSHA256:nil,manifestSHA256:nil,conditionSHA256:nil,precision:.init(),fitCount:125,holdoutCount:0,controlCount:0,chart:nil,manifest:nil)
    record.candidateFits=[member.id.uuidString:prior]
    try requireVariant((try? review(.project,moved))==nil,"the exact revision’s build record was overridden")
    record.files[0]=WorkFile(id:UUID(),path:"Other revision.icc",digest:icc.digest)
    record.candidateFits=[record.files[0].id.uuidString:prior]
    try requireVariant(try review(.session,moved).conflicts.count==1,"a different occurrence of the same ICC silently determined the fitting data")
    record.candidateFits=nil
    let changed=try review(.project,moved)
    try requireVariant(changed.conflicts.isEmpty,"unrelated history blocked an original fit")
    try Data("changed".utf8).write(to:moved)
    let before=try fm.contentsOfDirectory(atPath:folder.appendingPathComponent("Files").path)
    try requireVariant((try? changed.attach(in:folder,confirmed:true))==nil,"TI3 was replaced after review")
    try requireVariant(try fm.contentsOfDirectory(atPath:folder.appendingPathComponent("Files").path)==before,"a failed attachment left a copy behind")
    print("Verified project and borrowed TI3 ownership, operator confirmation, conflicting evidence, file moves and rollback.")
}

private func verifyIntentComparison(in root:URL)throws {
    let sides=["A","B"].enumerated().map{i,name in
        let profile=CatalogProfile(url:root.appendingPathComponent(name+".icc"),name:name,source:.project,origin:"Paper "+name,
            purpose:"Printer output",space:"RGB ",version:"2.4",digest:name,occurrence:UUID())
        return ProfileBrowser.ProofSide(profile:profile,perceptual:i==1,compensation:i==0,paper:i==1)
    }
    let framing=ProofFraming(linked:false,lastB:true,a:.init(zoom:1.5,centerX:0.25),b:.init(zoom:2,centerY:0.8))
    let a=ProofSide(file:UUID(),digest:"A",intent:.relative,printID:"A1")
    let b=ProofSide(file:UUID(),digest:"B",intent:.perceptual,printID:"B2")
    let printed=ProofPair(image:UUID(),imageDigest:"picture",sourceTag:"RGB",sourceProfileDigest:"source",
        crop:.init(x:0,y:0,width:200,height:100),a:a,b:b,compensation:true,simulatePaper:false,
        bOptions:.init(compensation:false,simulatePaper:true),observation:"Darker shadows on B")
    for side in [0,1] {
        let initial=ProofPresentation(layout:.overlay,selectedSide:side,swapped:true,framing:framing)
        let next=ProfileBrowser.intentComparison(sides,in:initial)
        let source=sides[side],other=next.sides[1-side]
        try requireVariant(next.sides[side]==source && other.profile==source.profile && other.perceptual != source.perceptual &&
            other.compensation==source.compensation && other.paper==source.paper,"intent comparison changed the wrong output")
        try requireVariant(next.view.layout == .pair && next.view.selectedSide==side && !next.view.swapped &&
            next.view.framing?.linked==false && next.view.framing?.a==framing.a && next.view.framing?.b==framing.b,"intent comparison moved the artwork")
        try requireVariant(initial.intentCommand.contains(side==0 ? "A’s":"B’s"),"intent command omitted the selected side")
        var pair=printed
        if side==0 {pair.b=a;pair.b.intent = .perceptual;pair.bOptions=pair.aOptions}
        else {pair.a=b;pair.a.intent = .relative;pair.aOptions=pair.options(forSide:1)}
        pair.restorePrints(from:printed)
        try requireVariant(pair.observation.isEmpty && pair.a.printID.isEmpty && pair.b.printID.isEmpty &&
            printed.observation=="Darker shadows on B","observations from replaced output leaked into intent comparison")
    }
}
