import AppKit

func verifyJoinedCuts(in root:URL,includingInspector:Bool=true)throws {
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    func path(_ name:String)->URL{root.appendingPathComponent(name)}
    func check(_ value:Bool,_ text:String)throws{if !value{throw WorkError("Joined-cut verification · "+text)}}
    func write(_ text:String,_ url:URL)throws{try Data(text.utf8).write(to:url,options:.withoutOverwriting)}
    let names=["target-full","target-final"],roles=path("patch-roles.csv"),inventory=path("SHA256SUMS")
    var manifest="sample_id,role,chart\n",tables=[URL](),raws=[URL]()
    for i in names.indices {
        let name=names[i],t=path(name+".ti2"),r=path(name+".ti3")
        var targets=[String](),observations=[String]()
        for j in 0..<24{
            let n=i*24+j
            let item=n==47 ? 0:n
            let rgb=[item%5*20,item/5%5*20,item/25*85].map(String.init).joined(separator:" ")
            let coordinates="\(j+1) A\(j+1) "+rgb
            let measured=n==47 ? "30 10 0 30 70":["\(30+n)","\(10+j)","\(j%7)","\(30+n)","\(70-j)"].joined(separator:" ")
            targets.append(coordinates);observations.append(coordinates+" "+measured)
            let role=n<42 ? "build":(n==47 ? "repeat of 1":"validation")
            manifest+="\(j+1),"+role+","+name+"\n"
        }
        func data(_ raw:Bool)->String {
            let fields="SAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B"+(raw ? " LAB_L LAB_A LAB_B SPEC_380 SPEC_390":"")
            let keys=raw ? ["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP iRGB_LAB","SPECTRAL_BANDS 2","DEVCALSTD XRGA","TARGET_INSTRUMENT Fixture","MEASUREMENT_CONDITION M1"]:["CTI2"]
            let header=["NUMBER_OF_FIELDS "+(raw ? "10":"5"),"BEGIN_DATA_FORMAT",fields,"END_DATA_FORMAT","NUMBER_OF_SETS 24","BEGIN_DATA"]
            let calibration=["CAL","DEVICE_CLASS OUTPUT","NUMBER_OF_FIELDS 1","BEGIN_DATA_FORMAT","RGB_I","END_DATA_FORMAT","NUMBER_OF_SETS 2","BEGIN_DATA","0","1","END_DATA"]
            return (keys+header+(raw ? observations:targets)+["END_DATA"]+(raw ? calibration:[])+[""]).joined(separator:"\n")
        }
        try write(data(false),t);try write(data(true),r);tables.append(t);raws.append(r)
    }
    try write(manifest,roles)
    let listed=try (tables+[roles]).map{(try OpenWork.stream($0).digest)+"  "+$0.lastPathComponent}.joined(separator:"\n")+"\n"
    try write(listed,inventory)
    let designs=try ChartAssets.designs(in:root,project:UUID(),index:0)
    let bundle=try JoinedCutBundle(designs[0])
    let twins=try ChartAssets.designs(in:root,project:UUID(),index:1)
    for name in names {
        let matches=try bundle.sources(for:name,in:twins+designs)
        let expected=designs.first{$0.file.name==name+".ti2"}
        try check(matches.count==1 && matches.first?.file.id==expected?.file.id,"the selected bundle lost a cut to a byte-identical sibling")
        var changed=twins.first{$0.file.name==name+".ti2"}!
        let index=changed.companions.firstIndex{$0.0.name=="SHA256SUMS"}!
        changed.companions[index].0.digest="altered"
        try check((try? bundle.sources(for:name,in:[changed]))==nil,"an unrelated cut passed by TI2 checksum alone")
    }
    var cuts=[JoinedCuts.Cut]()
    for i in names.indices{
        let design=designs.first{$0.file.name==tables[i].lastPathComponent}!
        var work=OpenWork(record:WorkRecord(name:names[i]))
        work.record.files.append(design.file);work.urls[design.file.id]=design.url
        for (f,url) in design.companions{work.record.files.append(f);work.urls[f.id]=url}
        work.depend(design.file,on:design.companions.map{$0.0})
        let raw=work.add(raws[i])
        work.record.targets[raw.id.uuidString]=design.file.id.uuidString;work.record.requiredRoleTargets=[design.file.id]
        cuts.append(.init(name:names[i],work:work,target:design.file,raw:raw))
    }
    var project=ProfileProject(id:UUID(),targets:[root],extraReadings:[],readingTargets:[:])
    let folder=path("Overview")
    for i in cuts.indices {
        var raw=cuts[i].raw
        raw.digest=try OpenWork.stream(raws[i]).digest
        let local=OpenWork.ownedMember(raw,folder)
        try fm.createDirectory(at:local.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.copyItem(at:raws[i],to:local)
        project.extraReadings?.append(raw)
        project.readingTargets?[raw.id.uuidString]=cuts[i].target.digest
        let progress=Explorer.chartProgress(project,folder:folder,designs:designs,packages:[],current:nil)
        if i==0 {
            try check(!progress.complete && progress.detail=="1 of 2 cut groups read","a single finished cut completed the entire roll")
        }else{
            try check(progress.complete && progress.detail==nil,"the complete roll still asked for another cut")
        }
    }
    var choices=try cuts.indices.map{i->ProjectMeasurements in
        var data=ProjectMeasurements(target:try .init(cuts[i].target,tables[i]))
        data.selection=try .init(project.extraReadings![i],raws[i])
        return data
    }
    try check(JoinedCuts.problem(choices,mode:nil,reference:"")?.contains("Cut 1")==true,"missing print evidence should identify the first cut")
    try check(JoinedCuts.problem(choices,mode:"M0",reference:"Job")?.contains("M1")==true,"a manual condition overrode a known condition")
    try check(JoinedCuts.problem(choices,mode:"M1",reference:"Job")==nil,"valid selections and evidence were rejected")
    let unmarked=path("unmarked.ti3")
    try write(try String(contentsOf:raws[1],encoding:.utf8).replacingOccurrences(of:"MEASUREMENT_CONDITION M1\n",with:""),unmarked)
    choices[1].selection=try .init(WorkFile(id:UUID(),path:unmarked.lastPathComponent,digest:try OpenWork.stream(unmarked).digest),unmarked)
    try check(JoinedCuts.problem(choices,mode:nil,reference:"Job")?.contains("Cut 2")==true && JoinedCuts.problem(choices,mode:"M1",reference:"Job")==nil,"the second cut didn’t request and accept a missing condition")
    try check((try? JoinedCuts.assemble(Array(cuts.dropLast()),bundle:bundle,mode:"M1",evidence:"Job",folder:path("missing")))==nil,"missing cut refused")
    try check((try? JoinedCuts.assemble(cuts,bundle:bundle,mode:"M0",evidence:"Job",folder:path("mismatch")))==nil,"conflicting mode refused")
    try check((try? JoinedCuts.assemble(cuts,bundle:bundle,mode:"M1",evidence:"",folder:path("unknown")))==nil,"unknown condition requires source")
    func calibrated(_ cut:JoinedCuts.Cut,_ value:String)->JoinedCuts.Cut {
        var work=cut.work
        let print=PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:cut.target.digest!,name:cut.name,condition:["printerCalibration":value],pages:[],inspection:"")
        work.record.fileSources=[cut.raw.id.uuidString:ProjectFileSource(print:print)]
        return .init(name:cut.name,work:work,target:cut.target,raw:cut.raw)
    }
    let before=calibrated(cuts[0],"Before head alignment")
    var conflict=""
    do{_=try JoinedCuts.assemble([before,calibrated(cuts[1],"After head alignment")],bundle:bundle,mode:"M1",evidence:"Job",folder:path("mixed calibration"))}
    catch{conflict=error.localizedDescription}
    try check((names+["Before head alignment","After head alignment"]).allSatisfy{conflict.contains($0)},"the calibration warning must name both cuts and their recorded values")
    _=try JoinedCuts.assemble([before,calibrated(cuts[1]," Before head alignment ")],bundle:bundle,mode:"M1",evidence:"Job",folder:path("same calibration"))
    let (assembled,joined)=try JoinedCuts.assemble(cuts,bundle:bundle,mode:"M1",evidence:"Printed condition ticket A",folder:path("assembly"))
    let combo=try WorkTable.read(assembled.url(joined)),plan=try assembled.patchPlan(joined,table:combo[0])
    try check(plan.readingsSHA256==combo[0].sourceDigest && plan.readingsSHA256 != nil,"joined readings must pin the reviewed byte sequence")
    do {
        // Another export can list the measured color before the device values
        let turned=path("Lab first.ti3"),old=try WorkTable.read(raws[1])[0],order=[0,1,5,6,7,2,3,4,8,9]
        var text=try String(contentsOf:raws[1],encoding:.utf8).replacingOccurrences(of:old.fields.joined(separator:" "),with:order.map{old.fields[$0]}.joined(separator:" "))
        for row in old.rows {text=text.replacingOccurrences(of:"\n"+row.joined(separator:" ")+"\n",with:"\n"+order.map{row[$0]}.joined(separator:" ")+"\n")}
        try write(text,turned)
        try check(try WorkTable.read(turned)[0].rows==old.rows.map{row in order.map{row[$0]}},"the reordered fixture lost a reading")
        var work=cuts[1].work
        let file=work.add(turned);work.record.targets[file.id.uuidString]=cuts[1].target.id.uuidString
        let (mixed,output)=try JoinedCuts.assemble([cuts[0],.init(name:names[1],work:work,target:cuts[1].target,raw:file)],bundle:bundle,mode:"M1",evidence:"Job",folder:path("reordered columns"))
        let table=try WorkTable.read(mixed.url(output))[0]
        try check(table.fields==combo[0].fields && table.rows==combo[0].rows,"a cut with its columns in another order put its readings under the wrong fields")
    }
    let altered=path("reordered.ti3")
    var lines=try String(contentsOf:assembled.url(joined),encoding:.utf8).components(separatedBy:"\n")
    guard let first=lines.firstIndex(of:"BEGIN_DATA") else{throw WorkError("No joined readings.")}
    try check(lines[first+1].hasPrefix("1 \"target-full-A1\" "),"the joined TI3 must preserve the quoted location type for profcheck")
    lines.swapAt(first+1,first+2)
    try write(lines.joined(separator:"\n"),altered)
    var changed=""
    do{_=try CandidateBuild(altered,reference:nil,matte:false,name:"Changed",folder:path("changed"),patches:plan)}catch{changed=error.localizedDescription}
    try check(changed.contains("file changed"),"reordered joined readings were not stopped at the digest check")
    try check(plan.fitCount==42 && plan.holdoutCount==5 && plan.controlCount==1 && plan.individualCutOf==1,"42 fit / 5 holdout / 1 cross-cut control")
    try check(combo.count==2 && combo[0].rows[0][1]=="target-full-A1" && combo[0].rows[24][1]=="target-final-A1" && combo[1].kind=="CAL","scoped original locations and retained calibration")
    let fit=path("fit.ti3"),hold=path("derived-holdouts.ti3")
    try PatchPlan.writeSubset(assembled.url(joined),rows:Set(plan.roles.indices.filter{plan.roles[$0] == .fit}),to:fit)
    try PatchPlan.writeSubset(assembled.url(joined),rows:Set(plan.roles.indices.filter{plan.roles[$0] == .holdout}),to:hold)
    let fitTable=try WorkTable.read(fit)[0],holdTable=try WorkTable.read(hold)[0]
    try check(fitTable.rows.count==42 && holdTable.rows.count==5 && fitTable.fields.contains("SPEC_390"),"exact fit bytes exclude controls and holdouts")
    var work=assembled
    let df=work.add(fit),dh=work.add(hold);work.depend(df,on:[joined]);work.depend(dh,on:[joined])
    let profile=path("Baseline.icc")
    guard let bytes=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("Missing ICC test fixture.")}
    try (bytes as Data).write(to:profile)
    let icc=work.add(profile);work.depend(icc,on:[df,dh,joined]);work.record.buildInputs[icc.id.uuidString]=df.id
    let entry=work.record.joinedCuts![joined.id.uuidString]!
    work.record.candidateFits=[icc.id.uuidString:CandidateFitRecord(source:joined.id,actual:df.id,chartSHA256:entry.inventorySHA256,
        manifestSHA256:entry.manifestSHA256,conditionSHA256:nil,precision:entry.precision,fitCount:42,holdoutCount:5,controlCount:1,chart:nil,manifest:entry.manifest)]
    let package=path("multi.lightpresswork");try work.keep(to:package,staging:path("temporary"),progress:Progress())
    let restored=try OpenWork.package(package)
    var reopened=OpenWork(record:WorkRecord(name:"Reopened"));reopened.record.files=[icc];reopened.urls[icc.id]=try restored.url(icc)
    try reopened.inheritFit(for:icc,from:restored)
    let linkedPackage=path("linked.lightpresswork")
    try work.keep(to:linkedPackage,staging:path("linked staging"),progress:Progress(),ownership:.link)
    let linkedBuild=try OpenWork.package(linkedPackage)
    var inherited=OpenWork(record:WorkRecord(name:"Inherited"));inherited.record.files=[icc];inherited.urls[icc.id]=try linkedBuild.url(icc)
    try inherited.inheritFit(for:icc,from:linkedBuild)
    let slots=linkedBuild.linkSlots.filter{$0.key != icc.id && inherited.urls[$0.key] != nil}
    try check(!slots.isEmpty && inherited.linkSlots==slots,"a file inherited from a saved build lost its link")
    let p=try reopened.patchPlan(dh,table:holdTable)
    try check(p.holdoutCount==5 && p.fitCount==0,"reopened derived holdouts keep their membership")
    let evidence=try reopened.patchEvidence(profile:icc,icc:WorkICC(profile),evidence:dh,table:holdTable,index:0,mapping:ColumnMap.standard(holdTable)!)
    try check(evidence.populations.allSatisfy{[PatchPopulation.holdout,.familiarHoldout].contains($0)},"a saved cut holdout cannot become external independent data")
    let cut=cuts[1].raw,part=try WorkTable.read(reopened.url(cut))[0]
    let controls=path("derived-controls.ti3")
    try PatchPlan.writeSubset(assembled.url(joined),rows:[47],to:controls)
    let observed=reopened.add(controls)
    reopened.depend(observed,on:[joined])
    for (file,values) in [(cut,part),(observed,try WorkTable.read(controls)[0])] {
        let result=try reopened.patchEvidence(profile:icc,icc:WorkICC(profile),evidence:file,table:values,index:0,mapping:ColumnMap.standard(values)!)
        try check(result.populations.last == .control && result.independentControls.isEmpty,"an equal cross-cut control in "+file.name+" was conflated with the fitted observation")
    }
    var refit=reopened
    refit.record.candidateFits?[icc.id.uuidString]=CandidateFitRecord(source:joined.id,actual:joined.id,chartSHA256:entry.inventorySHA256,
        manifestSHA256:entry.manifestSHA256,conditionSHA256:nil,precision:entry.precision,fitCount:48,holdoutCount:0,controlCount:0,chart:nil,manifest:entry.manifest)
    let all=try refit.patchEvidence(profile:icc,icc:WorkICC(profile),evidence:cut,table:part,index:0,mapping:ColumnMap.standard(part)!)
    try check(all.populations.allSatisfy{$0 == .fit},"a refit using every cut observation inherited old holdouts or controls")
    do {
        let next=path("Addition.ti3"),hash=try OpenWork.stream(profile).digest
        let text=try String(contentsOf:fit,encoding:.utf8).replacingOccurrences(of:"\"target-full-A2\" 20 0 0",with:"\"target-full-A2\" 17 0 0")
        try PatchPlan.writeSubset(Data(text.utf8),rows:[0,1],to:next)
        let addition=try WorkTable.read(next)[0],roles=PatchPlan(roles:[.control,.fit],precision:entry.precision)
        let round=try CompatibleRound(base:fitTable,round:addition,plan:roles,baselinePrecision:entry.precision)
        let (merged,_,receipt)=try round.write(baseURL:fit,roundURL:next,directory:path("Refined"),profileSHA:hash,
                                               condition:"Same setup",mode:"M1",decision:"Control checked")
        var child=reopened
        let combined=child.add(merged),newRows=child.add(next),refined=child.add(profile)
        child.depend(combined,on:[df,newRows,icc]);child.depend(refined,on:[combined])
        child.record.roundMerges=[combined.id.uuidString:receipt]
        child.record.candidateFits?[refined.id.uuidString]=CandidateFitRecord(source:combined.id,actual:combined.id,chartSHA256:nil,
            manifestSHA256:nil,conditionSHA256:nil,precision:PatchPrecision(),fitCount:43,holdoutCount:0,controlCount:0,chart:nil,manifest:nil)
        child.record.buildInputs[refined.id.uuidString]=combined.id
        let retained=path("Refined.lightpresswork")
        try child.selection([refined.id,observed.id],includeComparison:false).keep(to:retained,staging:path("Refining"),progress:Progress())
        child=try OpenWork.package(retained)
        let origin=PatchOrigin(kind:.separate,reference:"Mistakenly marked as another run")
        for (file,values) in [(joined,combo[0]),(cut,part),(dh,holdTable),(observed,try WorkTable.read(controls)[0])] {
            let result=try child.patchEvidence(profile:refined,icc:WorkICC(profile),evidence:file,table:values,index:0,
                                                mapping:ColumnMap.standard(values)!,savedOrigin:origin)
            try check(result.populations.filter{$0 == .holdout}.count==(file.id==observed.id ? 0:5) && !result.populations.contains(where:\.isFreshCheck) &&
                      (file.id==dh.id || result.populations.last == .control),"a refined profile lost the parent’s holdouts or control in "+file.name)
        }
        let folder=path("Earlier chart"),reference=folder.appendingPathComponent("Extra.ti2"),rolesURL=folder.appendingPathComponent("patch-roles.csv")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let fields=addition.fields.prefix(5).joined(separator:" "),rows=addition.rows.map{$0.prefix(5).joined(separator:" ")}
        try write((["CTI2","NUMBER_OF_FIELDS 5","BEGIN_DATA_FORMAT",fields,"END_DATA_FORMAT","NUMBER_OF_SETS 2","BEGIN_DATA"]+rows+["END_DATA",""]).joined(separator:"\n"),reference)
        try write("sample_id,role,chart\n1,repeat of 1,Extra\n2,build,Extra\n",rolesURL)
        let chart=child.add(reference),oldRoles=child.add(rolesURL)
        child.depend(chart,on:[oldRoles]);child.record.targets[newRows.id.uuidString]=chart.id.uuidString
        child.record.roundMerges?[combined.id.uuidString]?.roundRoles=nil
        child.record.roundMerges?[combined.id.uuidString]?.addedPrecision=nil
        let original=try child.patchEvidence(profile:refined,icc:WorkICC(profile),evidence:newRows,table:addition,index:0,mapping:ColumnMap.standard(addition)!)
        try check(original.populations==[.control,.fit],"a legacy receipt lost the original repeat control that matched a fitted reading")
    }
    let mixed=path("Holdout and new check.ti3")
    let rows=[holdTable.rows[0].joined(separator:" "),"1000 A1000 9 23 37 30 4 -9 55 66"]
    let text=(["CTI3","DEVICE_CLASS OUTPUT","MEASUREMENT_CONDITION M1","NUMBER_OF_FIELDS \(holdTable.fields.count)","BEGIN_DATA_FORMAT",
               holdTable.fields.joined(separator:" "),"END_DATA_FORMAT","NUMBER_OF_SETS 2","BEGIN_DATA"]+rows+["END_DATA",""]).joined(separator:"\n")
    try write(text,mixed)
    func retained(_ name:String,_ kind:PatchOrigin.Kind?)throws->OpenWork {
        var item=reopened
        let reading=item.add(mixed)
        item.record.a=icc.id;item.record.evidence=reading.id
        if let kind {item.record.evidenceOrigins=[icc.id.uuidString+"/"+reading.id.uuidString+"/0":PatchOrigin(kind:kind,reference:name)]}
        let package=path(name+".lightpresswork")
        try item.keep(to:package,staging:path(name+" partial"),progress:Progress())
        return try OpenWork.package(package)
    }
    let unknown=try retained("Unidentified",nil),fresh=try retained("Later run",.separate),duplicate=try retained("Copy of later run",.separate),wrong=try retained("Different condition",.mismatch)
    let sim=path("Simulated check.ti3")
    try write(text.replacingOccurrences(of:"DEVICE_CLASS OUTPUT",with:"DEVICE_CLASS OUTPUT\nORIGINATOR \"Argyll fakeread\""),sim)
    if includingInspector {
        let window=NSWindow(contentRect:.zero,styleMask:[],backing:.buffered,defer:true)
        for (checks,freshCount,conflict) in [([unknown],0,false),([unknown,fresh],1,false),([fresh,unknown],1,false),([fresh,duplicate],1,false),([wrong,fresh],0,true),([fresh,wrong],0,true)] {
            var inputs=reopened,retained=[(WorkFile,SavedCheck)]()
            let simulated=inputs.add(sim)
            inputs.record.evidenceOrigins=[icc.id.uuidString+"/"+simulated.id.uuidString+"/0":PatchOrigin(kind:.separate,reference:"Simulation control")]
            for package in checks {
                guard let check=package.record.checks?.first,let raw=package.record.files.first(where:{$0.id==check.readings}) else{throw WorkError("Could not reopen the refinement check fixture.")}
                inputs.record.files.append(raw);inputs.urls[raw.id]=try package.url(raw);retained.append((raw,check))
            }
            let inspector=try WorkInspector(work:inputs,library:root,projects:{[]},didKeep:{_,_,_ in},window:window)
            let result=try inspector.refineEvidence(icc,retained:retained)
            let total=result.rows.map(\.count).reduce(0,+)
            try check(result.unseen && result.heldBack==5 && total==5+freshCount,"duplicate saved checks should leave five original holdouts and \(freshCount) fresh, got \(result.heldBack) held back of \(total)")
            try check(inspector.work.problems.contains{$0.contains("Conflicting records")}==conflict,"a conflicting origin must be reported in either package order")
        }
    }
    try check(entry.members.map{$0.sampleIDs.first!}==["1","1"] && entry.members[1].roles.last == .control &&
              entry.members.map(\.rawSHA256)==(try raws.map{try OpenWork.stream($0).digest}),"source hashes and overlapping sample IDs retained")
    let settings=Dictionary(uniqueKeysWithValues:PrintJobSnapshot.compared.map{($0.0,"Fixture "+$0.1)})
    func job(_ name:String,_ chart:String)->PrintJobSnapshot{PrintJobSnapshot(id:UUID(),printed:Date(),targetSHA256:chart,name:name,condition:settings,pages:[],inspection:"")}
    func attempt(_ job:PrintJobSnapshot,_ raw:WorkFile,_ url:URL)throws->AcquisitionAttempt{
        AcquisitionAttempt(id:UUID(),date:Date(),targetSHA256:job.targetSHA256,printJobID:job.id,mode:"M1",priorReadingsSHA256:nil,rawSHA256:try OpenWork.stream(url).digest,
                           outcome:.complete,observations:24,expected:24,spectralBands:2,exitStatus:0,message:"",rawFile:raw.id)
    }
    var recorded=cuts
    for i in recorded.indices{
        var w=recorded[i].work;let j=job(names[i],bundle.targets[names[i]]!)
        w.record.printJobs=[j];w.record.acquisitionAttempts=[try attempt(j,recorded[i].raw,raws[i])]
        recorded[i] = .init(name:names[i],work:w,target:cuts[i].target,raw:cuts[i].raw)
    }
    var (joinedWork,joinedFile)=try JoinedCuts.assemble(recorded,bundle:bundle,mode:"M1",evidence:"Job",folder:path("recorded-jobs"))
    do {
        let url=path("Damaged cut.ti3")
        try PatchPlan.writeSubset(raws[1],rows:Set(0..<24).subtracting([2]),to:url)
        let table=try WorkTable.read(url)[0],chart=try WorkTable.read(tables[1])[0]
        let input=WorkFile(id:UUID(),path:url.lastPathComponent,digest:table.sourceDigest)
        var w=recorded[1].work
        w.record.files.append(input);w.urls[input.id]=url
        w.record.targets[input.id.uuidString]=cuts[1].target.id.uuidString
        let print=w.record.printJobs![0]
        let attempt=AcquisitionAttempt(id:UUID(),date:Date(),targetSHA256:print.targetSHA256,printJobID:print.id,mode:"M1",priorReadingsSHA256:nil,
            rawSHA256:input.digest,outcome:.partial,observations:23,expected:24,spectralBands:2,exitStatus:0,message:"",rawFile:input.id)
        w.record.acquisitionAttempts=[attempt]
        var damaged=recorded
        damaged[1] = .init(name:names[1],work:w,target:cuts[1].target,raw:input)
        try check((try? JoinedCuts.assemble(damaged,bundle:bundle,mode:nil,evidence:"",folder:path("unapproved")))==nil,"an unread patch was silently accepted")
        guard let subset=MeasuredSubset(reading:input,table:table,target:cuts[1].target,chart:chart) else{
            throw WorkError("Couldn’t identify the missing patch in the second cut.")
        }
        damaged[1].subset=subset
        var wrong=damaged;wrong[0].subset=subset
        try check((try? JoinedCuts.assemble(wrong,bundle:bundle,mode:nil,evidence:"",folder:path("wrong-cut")))==nil,"the second cut’s approval was accepted on the first")
        let (partial,file)=try JoinedCuts.assemble(damaged,bundle:bundle,mode:nil,evidence:"",folder:path("measured-only"))
        let package=path("Measured only.lightpresswork")
        try partial.keep(to:package,staging:path("keeping-measured"),progress:Progress())
        let opened=try OpenWork.package(package),joined=try WorkTable.read(opened.url(file))
        let plan=try opened.patchPlan(file,table:joined[0])
        let members=opened.record.joinedCuts?[file.id.uuidString]?.members
        try check(members?.first?.subset==nil && members?.last?.subset==subset && subset.missing==["A3"] && plan.subsets==[subset],"the saved build lost the exclusion or moved it to the other cut")
        let locations=joined[0].rows.map{$0[1]}
        try check(locations.count==47 && locations.contains("target-full-A3") && !locations.contains("target-final-A3") && joined.last?.kind=="CAL","a shared patch location was excluded on both cuts or calibration changed")
        try check(plan.fitCount==41 && plan.holdoutCount==5 && plan.controlCount==1 && opened.record.acquisition(for:input)?.outcome == .partial,"the exclusion changed holdouts, controls or scan history")
        let part=try w.patchPlan(input,table:table,target:cuts[1].target,subset:subset)
        guard let i=part.roles.firstIndex(of:.fit) else{throw WorkError("No fitting patch on the second cut.")}
        var choice=try ProfilePatchSelection(part)
        choice.omitted=[i];choice.finished=true
        damaged[1].selection=choice
        let (work,raw)=try JoinedCuts.assemble(damaged,bundle:bundle,mode:nil,evidence:"",folder:path("omitted-on-second-cut"))
        let filtered=try work.patchPlan(raw,table:WorkTable.read(work.url(raw))[0])
        try check(filtered.targetCount==48 && filtered.fitCount==40 && filtered.omittedRows==[24+i] && filtered.subsets==[subset],"a manual omission moved to the other cut or changed the original target count")
        let expanded=try filtered.includingAllForRevision()
        let roles=work.record.joinedCuts?[raw.id.uuidString]?.roles(for:input.id,digest:subset.rawSHA256,in:expanded.roles)
        try check(roles?.count==23 && roles?[i] == .omitted && roles?.filter{$0 == .fit}.count==22,"the effective second-cut roles were lost on refit")
    }
    do {
        var w=recorded[0].work
        let otherURL=path("Second occurrence.ti3")
        try fm.copyItem(at:raws[0],to:otherURL)
        let hash=try OpenWork.stream(otherURL).digest
        let original=WorkFile(id:cuts[0].raw.id,path:cuts[0].raw.path,digest:hash)
        let other=WorkFile(id:UUID(),path:original.path,digest:hash)
        w.record.files.append(other);w.urls[other.id]=otherURL
        w.record.targets[other.id.uuidString]=cuts[0].target.id.uuidString
        let print=job("Second print",bundle.targets[names[0]]!)
        w.record.printJobs?.append(print)
        w.record.acquisitionAttempts?.append(try attempt(print,other,otherURL))
        let choices=try [ProjectMeasurements.Input(original,raws[0]),ProjectMeasurements.Input(other,otherURL)]
        guard let index=JoinedCuts.selectedIndex(choices,selection:choices[1]),index==1 else{throw WorkError("Equal TI3 bytes selected the wrong cut scan.")}
        let cut=JoinedCuts.Cut(name:names[0],work:w,target:cuts[0].target,raw:choices[index].file)
        let (duplicate,input)=try JoinedCuts.assemble([cut,recorded[1]],bundle:bundle,mode:nil,evidence:"",folder:path("same-data"))
        let member=duplicate.record.joinedCuts?[input.id.uuidString]?.members.first
        try check(member?.raw==other.id && member?.printJobID==print.id,"a second occurrence inherited the first print receipt")
    }
    var identified=cuts
    for i in cuts.indices {
        var w=cuts[i].work
        let job=recorded[i].work.record.printJobs![0]
        w.record.fileSources=[cuts[i].raw.id.uuidString:ProjectFileSource(print:job,mode:"M1")]
        identified[i] = .init(name:names[i],work:w,target:cuts[i].target,raw:cuts[i].raw)
    }
    for pair in [identified,[identified[0],recorded[1]]]{
        let (work,file)=try JoinedCuts.assemble(pair,bundle:bundle,mode:nil,evidence:"",folder:path(UUID().uuidString))
        let original=recorded.map{$0.work.record.printJobs![0].id}
        try check(work.record.joinedCuts?[file.id.uuidString]?.members.compactMap(\.printJobID)==original && work.record.printJobs?.map(\.id)==original,"identified print IDs missing from joined receipt")
        try check(work.record.fileSources?[cuts[0].raw.id.uuidString]?.print?.id==original[0],"identified print source missing from joined work")
    }
    do {
        var dated=identified,w=identified[1].work
        w.record.fileSources?[cuts[1].raw.id.uuidString]?.print?.condition["printerCalibration"]="Checked Dec 20"
        dated[1] = .init(name:names[1],work:w,target:cuts[1].target,raw:cuts[1].raw)
        _=try JoinedCuts.assemble(dated,bundle:bundle,mode:"M1",evidence:"Job",folder:path("calibration-dates"))
    }
    for key in ["paperName","printerMake","inkSet"] {
        var conflicting=identified,w=identified[1].work
        w.record.fileSources?[cuts[1].raw.id.uuidString]?.print?.condition[key]="Other"
        conflicting[1] = .init(name:names[1],work:w,target:cuts[1].target,raw:cuts[1].raw)
        var issue=""
        do{_=try JoinedCuts.assemble(conflicting,bundle:bundle,mode:"M1",evidence:"Job",folder:path(UUID().uuidString))}catch{issue=error.localizedDescription}
        try check(issue.contains("differs"),"a job reference hid an identified print conflict in "+key)
    }
    try check(joinedWork.record.joinedCuts?[joinedFile.id.uuidString]?.physicalConditionID != nil,"cuts printed under recorded jobs share a physical condition ID")
    let checkURL=path("check.ti3")
    try write(try String(contentsOf:raws[0],encoding:.utf8).replacingOccurrences(of:"1 A1 0 0 0 30 ",with:"1 A1 0 0 0 31 "),checkURL)
    let checkFile=joinedWork.add(checkURL),checkJob=job("Check print",bundle.targets[names[0]]!)
    joinedWork.record.targets[checkFile.id.uuidString]=cuts[0].target.id.uuidString
    joinedWork.record.printJobs=(joinedWork.record.printJobs ?? [])+[checkJob]
    joinedWork.record.acquisitionAttempts=(joinedWork.record.acquisitionAttempts ?? [])+[try attempt(checkJob,checkFile,checkURL)]
    let joinedEntry=joinedWork.record.joinedCuts![joinedFile.id.uuidString]!,joinedICC=joinedWork.add(profile)
    var differentStock=joinedWork
    differentStock.record.printJobs=differentStock.record.printJobs?.map{job in
        var value=job
        if value.id==checkJob.id {value.condition["paperManufacturer"]="Different maker"}
        return value
    }
    let jobs=differentStock.refinementPrintJobs(for:[(joinedFile,nil),(checkFile,differentStock.record.acquisition(for:checkFile))])
    try check(jobs.map(\.id)==joinedEntry.members.compactMap(\.printJobID)+[checkJob.id],"refinement recovers the joined baseline's physical print jobs")
    var manufacturerError=""
    do {try CompatibleRound.checkConditions(jobs.map(\.condition))} catch {manufacturerError=error.localizedDescription}
    try check(manufacturerError.contains("paper manufacturer"),"refinement refuses conflicting paper manufacturers recorded only on the physical print jobs")
    joinedWork.record.candidateFits=[joinedICC.id.uuidString:CandidateFitRecord(source:joinedFile.id,actual:joinedFile.id,chartSHA256:joinedEntry.inventorySHA256,
        manifestSHA256:joinedEntry.manifestSHA256,conditionSHA256:nil,precision:joinedEntry.precision,fitCount:42,holdoutCount:5,controlCount:1,chart:nil,manifest:joinedEntry.manifest)]
    let checkTable=try WorkTable.read(checkURL)[0]
    func source()throws->PatchOrigin.Kind?{
        try joinedWork.patchEvidence(profile:joinedICC,icc:WorkICC(profile),evidence:checkFile,table:checkTable,index:0,mapping:ColumnMap.standard(checkTable)!).origin?.kind
    }
    let undeclared=try source()
    try check(undeclared == nil,"distinct print IDs alone cannot prove an independent print run")
    for kind in [PatchOrigin.Kind.separate,.sameRun,.reread,.mismatch]{
        joinedWork.record.evidenceOrigins=[joinedICC.id.uuidString+"/"+checkFile.id.uuidString+"/0":PatchOrigin(kind:kind,reference:"Operator")]
        let kept=try source()
        try check(kept==kind,"a check declared \(kind.rawValue) keeps that source with a joined baseline, not \(String(describing:kept))")
    }
    joinedWork.record.evidenceOrigins=nil
    var otherInk=checkJob;otherInk.condition["inkSet"]="Fixture other ink set"
    joinedWork.record.printJobs=joinedWork.record.printJobs?.map{$0.id==checkJob.id ? otherInk:$0}
    let inkChecked=try source()
    try check(inkChecked == .mismatch,"a check printed with another recorded ink set reads Different print condition against the joined cuts, not \(String(describing:inkChecked))")
    var inks=recorded,inkWork=recorded[1].work
    inkWork.record.printJobs=inkWork.record.printJobs?.map{var j=$0;j.condition["inkSet"]="Fixture other ink set";return j}
    inks[1] = .init(name:names[1],work:inkWork,target:cuts[1].target,raw:cuts[1].raw)
    try check((try? JoinedCuts.assemble(inks,bundle:bundle,mode:"M1",evidence:"Job",folder:path("different-ink")))==nil,"cuts printed with different recorded ink sets are refused")
    var different=cuts
    var other=cuts[1].work
    let incompatible=path("different-calibration.ti3")
    let old=try String(contentsOf:raws[1],encoding:.utf8)
    try check((try? JoinedCuts.assemble(Array(cuts.reversed()),bundle:bundle,mode:"M1",evidence:"Job",folder:path("wrong order")))==nil,"reversed cut order was accepted")
    for i in cuts.indices {
        var changed=cuts,w=cuts[i].work
        let d65=path("different-white-\(i).ti3")
        let original=try String(contentsOf:raws[i],encoding:.utf8)
        try write(original.replacingOccurrences(of:"DEVICE_CLASS OUTPUT",with:"DEVICE_CLASS OUTPUT\nILLUMINANT_WHITE_POINT_XYZ \"0.95047 1.0 1.08883\""),d65)
        let whiteFile=w.add(d65)
        changed[i] = .init(name:names[i],work:w,target:cuts[i].target,raw:whiteFile)
        var issue=""
        do{_=try JoinedCuts.assemble(changed,bundle:bundle,mode:"M1",evidence:"Job",folder:path(UUID().uuidString))}catch{issue=error.localizedDescription}
        try check(issue.contains("reference white"),"D65 on cut \(i+1) must hit the reference-white guard. Found "+issue)
    }
    for (key,value) in [("TARGET_INSTRUMENT","Other"),("DEVCALSTD","GMDI"),("INSTRUMENT_FILTER","UVCUT"),("MEASUREMENT_SOURCE","MEASURED"),("SPECTRAL_START_NM","390")] {
        var changed=cuts,w=cuts[1].work
        let url=path("different-"+key+".ti3"),lines=old.components(separatedBy:"\n").filter{!$0.hasPrefix(key+" ")}
        try write(([lines[0],key+" "+value]+lines.dropFirst()).joined(separator:"\n"),url)
        let file=w.add(url)
        changed[1] = .init(name:names[1],work:w,target:cuts[1].target,raw:file)
        var issue=""
        do{_=try JoinedCuts.assemble(changed,bundle:bundle,mode:"M1",evidence:"Job",folder:path(UUID().uuidString))}catch{issue=error.localizedDescription}
        try check(issue.contains("differ between cuts"),"cuts read with a different \(key) were joined. Found "+issue)
    }
    try write(old.replacingOccurrences(of:"0\n1\nEND_DATA",with:"0\n0.8\nEND_DATA"),incompatible)
    let unverified=other.add(incompatible);different[1] = .init(name:cuts[1].name,work:other,target:cuts[1].target,raw:unverified)
    try check((try? JoinedCuts.assemble(different,bundle:bundle,mode:"M1",evidence:"Job",folder:path("different")))==nil,"different calibration refused")
    print("Verified two characterization cuts with overlapping IDs, 42 fitted rows, five held out, a cross-cut control, intact spectra and calibration, and reopened candidate ancestry.")
}
