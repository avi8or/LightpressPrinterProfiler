import AppKit

@discardableResult
func preflightWorkPatchFixtures(installation:ArgyllInstallation = .current(),spectrum:String?=verificationSpectrum)throws->URL {
    let colprof=try installation.executable("colprof")
    _=try installation.executable("profcheck")
    let fallback=colprof.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ref/F8.sp")
    let f8=spectrum.map{URL(fileURLWithPath:$0)} ?? fallback
    guard (try? f8.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true,FileManager.default.isReadableFile(atPath:f8.path) else{
        throw WorkError("Work verification requires ArgyllCMS F8.sp. Set LIGHTPRESS_TEST_F8 to the spectrum file. Couldn’t read "+f8.path+".")
    }
    return f8
}

func verifyCandidateRegistration(at root:URL)throws {
    let fm=FileManager.default,stage=root.appendingPathComponent("Candidate staging"),url=root.appendingPathComponent("Candidate.lightpresswork")
    let project=root.appendingPathComponent("Project"),record=project.appendingPathComponent("project.json")
    let source=root.appendingPathComponent("fit.txt"),bytes=Data("Original fitting evidence".utf8)
    try bytes.write(to:source)
    let work=try OpenWork.open([source]),package=try PublishedCandidatePackage(staging:stage,destination:url,files:work.record.files)
    try work.keep(to:url,staging:stage,progress:Progress(totalUnitCount:1))
    let manifest=try Data(contentsOf:url.appendingPathComponent("work.json"))
    let workJSON=url.appendingPathComponent("work.json")
    try Data("incomplete".utf8).write(to:workJSON)
    guard (try? package.withPublishedPackage(OpenWork.package))==nil,!fm.fileExists(atPath:stage.path) else{
        throw WorkError("The failed reopen should preserve the published package, without staging a second copy.")
    }
    try manifest.write(to:workJSON)
    let canceled=Progress(totalUnitCount:-1),abort=TaskJournal("Build")
    canceled.requestFileCancellation()
    do{
        _=try package.withPublishedPackage{try OpenWork.package($0,journal:abort,progress:canceled)}
        throw WorkError("A canceled registration reopened the profile.")
    }catch let error as FileOperationCancelled {
        CandidateBuildRun(journal:abort).finish(.failure(error))
    }
    guard abort.view().state == .canceled else{throw WorkError("Canceled package verification was reported as a failed build.")}
    let journal=TaskJournal("Build"),progress=Progress(totalUnitCount:-1)
    let verified=try package.withPublishedPackage{try OpenWork.package($0,journal:journal,progress:progress)}
    guard verified.record.files.first?.id==work.record.files.first?.id,
          journal.view().active,journal.view().phase=="Checking saved file 1 of 1",progress.isFinished else{
        throw WorkError("Retry didn’t verify the original package or finished before registration.")
    }
    try Data().write(to:project)
    func register()throws{
        try package.withPublishedPackage{_ in try Data("registered".utf8).write(to:record,options:.atomic)}
    }
    let failure=Result{try register()}
    CandidateBuildRun(journal:journal).finish(failure)
    guard journal.view().state == .failed,fm.fileExists(atPath:url.path),!fm.fileExists(atPath:stage.path) else{
        throw WorkError("A failed registration lost the published candidate or recreated its staging copy.")
    }
    try fm.removeItem(at:project);try fm.createDirectory(at:project,withIntermediateDirectories:false)
    try fm.removeItem(at:source)
    try register()
    let restored=try OpenWork.package(url)
    guard restored.record.files.first?.id==work.record.files.first?.id,
          try Data(contentsOf:url.appendingPathComponent("work.json"))==manifest,
          try Data(contentsOf:record)==Data("registered".utf8) else{throw WorkError("Retry did not register the original candidate.")}

    let held=root.appendingPathComponent("Moved candidate")
    try fm.moveItem(at:url,to:held);try fm.createDirectory(at:url,withIntermediateDirectories:false)
    let other=url.appendingPathComponent("Unrelated.txt");try bytes.write(to:other)
    var ran=false
    guard (try? package.withPublishedPackage{_ in ran=true})==nil,!ran else{throw WorkError("Retry registered a replacement directory.")}
    try package.discard()
    guard try Data(contentsOf:other)==bytes else{throw WorkError("Discard removed an unrelated replacement.")}
    try fm.removeItem(at:url);try fm.moveItem(at:held,to:url)
    try bytes.write(to:other)
    guard (try? package.discard())==nil,try Data(contentsOf:other)==bytes else{throw WorkError("Discard removed a file added after publication.")}
    try fm.removeItem(at:other)
    try package.discard()
    guard !fm.fileExists(atPath:url.path),fm.fileExists(atPath:record.path) else{throw WorkError("Discard did not remove only its candidate package.")}
}

func verifyPatchHandling(at folder:URL)throws {
    try verifyReadingBases(in:folder)
    try verifyPatchInputs(at:folder)
}

func verifyPatchInputs(at folder:URL)throws {
    let interrupted=CandidateBuildRun(),delayed=Process()
    delayed.executableURL=URL(fileURLWithPath:"/bin/sleep");delayed.arguments=["20"]
    try interrupted.start(delayed);interrupted.cancel()
    guard (try? interrupted.wait(delayed))==nil,!delayed.isRunning else{throw WorkError("Cancel Build left its child running.")}
    let next=Process();next.executableURL=URL(fileURLWithPath:"/usr/bin/true")
    guard (try? interrupted.start(next))==nil else{throw WorkError("A canceled build launched its next stage.")}
    let root=folder.appendingPathComponent("Patch handling "+UUID().uuidString)
    let fm=FileManager.default
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    try verifyCandidateRegistration(at:root)
    func assert(_ ok:Bool,_ message:String)throws{if !ok{throw WorkError("Patch verification · "+message)}}
    func save(_ text:String,_ name:String)throws->URL{
        let url=root.appendingPathComponent(name);try Data(text.utf8).write(to:url);return url
    }
    let fields=["SAMPLE_ID","SAMPLE_LOC"]+rgbFields+labFields+["SPEC_400","SPEC_410"]
    var rows=[[String]]()
    for i in 0..<48 {
        let id=String(i+1),red=String(Double(i)/2),lightness=String(12+i)
        rows.append([id,"A"+id,red,"15","80",lightness,"4","6","18.000","16.750"])
    }
    rows[47].replaceSubrange(2..<5,with:rows[0][2..<5]);rows[47][5]="14.5"
    let rawText=["CTI3","DEVICE_CLASS OUTPUT","SPECTRAL_BANDS 2","KEYWORD \"kept intact\"","NUMBER_OF_FIELDS \(fields.count)","BEGIN_DATA_FORMAT",fields.joined(separator:" "),"END_DATA_FORMAT","NUMBER_OF_SETS 48","BEGIN_DATA",rows.map{$0.joined(separator:" ")}.joined(separator:"\n"),"END_DATA",""].joined(separator:"\n")
    let suffix="\nCAL\nNUMBER_OF_FIELDS 1\nBEGIN_DATA_FORMAT\nRGB_I\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n0\nEND_DATA\n"
    let input=try save(rawText+suffix,"raw.ti3"),initial=try OpenWork.stream(input).digest
    let raw=try WorkTable.read(input)[0]
    let converted=root.appendingPathComponent("converted.ti3")
    let outputs=try ["conversion-a.ti3","conversion-b.ti3"].map{try save(rawText,$0)}
    let lock=NSLock();var errors=[String]()
    DispatchQueue.concurrentPerform(iterations:outputs.count){i in
        do {try raw.publishConversion(outputs[i],to:converted)} catch {lock.lock();errors.append(error.localizedDescription);lock.unlock()}
    }
    let published=try WorkTable.read(converted).first
    try assert(errors.isEmpty && published?.rows==raw.rows,"two completed conversions must publish and read the same rows")
    var chart=raw;chart.kind="CTI2";chart.sourceDigest="ti2-test-identity"
    try assert(CandidateBuild.spectral(raw),"readings with SPECTRAL_BANDS and SPEC_ fields should be spectral")
    var noColumns=raw;noColumns.fields=raw.fields.map{$0.hasPrefix("SPEC_") ? "X"+$0:$0}
    try assert(!CandidateBuild.spectral(noColumns),"readings without SPEC_ fields should not be spectral")
    var noHeader=raw;noHeader.metadata["SPECTRAL_BANDS"]=nil
    try assert(!CandidateBuild.spectral(noHeader),"readings without SPECTRAL_BANDS should not be spectral")
    let recordedCondition=Dictionary(uniqueKeysWithValues:PrintJobSnapshot.fields.map{($0.0,"Recorded "+$0.1)})
    var inkA=recordedCondition,inkB=recordedCondition;inkA["inkSet"]="LUCIA PRO II";inkB["inkSet"]="LUCIA PRO"
    try assert(!PrintJobSnapshot.conflict(recordedCondition,recordedCondition),"equal 11-setting conditions should not conflict")
    try assert(PrintJobSnapshot.conflict(inkA,inkB),"conditions whose recorded Ink set differs should conflict")
    var blank=recordedCondition;blank["inkSet"]=""
    try assert(!PrintJobSnapshot.conflict(inkA,blank),"an Ink set left blank on one side should not conflict")
    var spaced=inkA;spaced["inkSet"]="  LUCIA PRO II "
    try assert(!PrintJobSnapshot.conflict(inkA,spaced),"Ink set values differing only in surrounding spaces should not conflict")
    let header="sample_id,role,chart\n"
    let roles=rows.indices.map{i in "\(i+1),\(i<42 ? "build":i<47 ? "validation":"repeat of 1"),target"}.joined(separator:"\n")
    let other="1,validation,target-final\n"
    let manifest=try save(header+roles+"\n"+other,"patch-roles.csv")
    let plan=try PatchPlan.resolve(readings:raw,target:chart,chartName:"target",manifest:manifest)
    try assert(plan.fitCount==42 && plan.holdoutCount==5 && plan.controlCount==1,"42 fitting, five held out, one QC control")
    try assert(try PatchPlan.resolve(readings:raw,target:chart,chartName:"target",manifest:nil).fitCount==48,"new and legacy unmarked charts fit all observations")
    let fitURL=root.appendingPathComponent("derived-fit.ti3")
    try PatchPlan.writeSubset(input,rows:Set(plan.roles.indices.filter{plan.roles[$0] == .fit}),to:fitURL)
    let fitted=try WorkTable.read(fitURL),fit=fitted[0]
    try assert(fit.rows==Array(rows.prefix(42)) && fit.fields==raw.fields && fit.metadata["SPECTRAL_BANDS"]=="2" && fitted.count==2,"spectral observations, row order and calibration table")
    let fitBytes=try String(contentsOf:fitURL,encoding:.utf8)
    try assert(fitBytes.hasSuffix(suffix) && fitBytes.contains("KEYWORD \"kept intact\"") && (try OpenWork.stream(input).digest)==initial,"raw TI3 and instrument metadata")
    let origin=PatchOrigin(kind:.separate,reference:"fixture print run B")
    let map=ColumnMap.standard(raw)!
    func classify(_ t:WorkTable,roles:[ChartPatchRole]?=nil,origin o:PatchOrigin?=origin,existing f:WorkTable?=fit,precision:PatchPrecision=PatchPrecision())throws->PatchEvidence {
        let grouping=PatchPlan(roles:roles ?? Array(repeating:.fit,count:t.rows.count),precision:precision)
        return try PatchEvidence.classify(table:t,mapping:map,plan:grouping,fit:f,fitPlan:PatchPlan(roles:[],precision:precision),raw:raw,rawPlan:plan,origin:o,entireFit:false)
    }
    let same=try classify(raw,roles:plan.roles,origin:nil)
    try assert(same.populations.filter{$0 == .fit}.count==42 && same.populations.filter{$0 == .holdout}.count==5 && same.populations.last == .control,"actual mixed chart evidence")
    var equal=raw
    equal.sourceDigest="identical repeated measurements"
    equal.rows=["1","2","3","4"].map{id in var row=rows[0];row[0]=id;return row}
    var kept=equal;kept.rows=[equal.rows[0],equal.rows[3]];kept.sourceDigest="fitted repeats"
    var mean=kept;mean.rows=[kept.rows[0]];mean.sourceDigest="mean"
    let exactRoles=PatchPlan(roles:[.fit,.holdout,.control,.fit])
    func repeated(_ evidence:WorkTable,_ fitted:WorkTable,_ contributors:WorkTable?=nil)throws->[PatchPopulation] {
        try PatchEvidence.classify(table:evidence,mapping:map,plan:exactRoles,fit:fitted,fitPlan:nil,raw:equal,rawPlan:exactRoles,
                                   origin:nil,entireFit:false,contributors:contributors).populations
    }
    for direct in [try repeated(equal,kept),try repeated(equal,mean,kept)] {
        try assert(direct==[.fit,.familiarHoldout,.control,.fit],"equal-valued control or holdout was mistaken for its fitted neighbor")
    }
    let masked=PatchPlan(roles:[.omitted,.holdout,.control,.fit])
    var single=kept;single.rows=[equal.rows[3]]
    let omitted=try PatchEvidence.classify(table:equal,mapping:map,plan:exactRoles,fit:single,fitPlan:nil,raw:equal,rawPlan:masked,origin:nil,entireFit:false)
    try assert(omitted.populations==[.omitted,.familiarHoldout,.control,.fit],"an omitted observation inherited its identical neighbor’s fit role")
    let short=PatchPlan(roles:[.fit])
    try assert((try? PatchEvidence.classify(table:equal,mapping:map,plan:exactRoles,fit:single,fitPlan:nil,raw:equal,rawPlan:short,origin:nil,entireFit:false))==nil,"truncated selections must not classify unmatched evidence")
    var unrelated=equal;unrelated.sourceDigest="copy"
    try assert(try repeated(unrelated,kept).allSatisfy{$0 == .fit} && repeated(equal,equal).allSatisfy{$0 == .fit},"a new split or loose file rewrote exact training membership")
    var reordered=raw;reordered.sourceDigest="renamed and reordered";reordered.rows=Array(raw.rows.prefix(20).reversed());reordered.rows[0][0]="renamed sample"
    try assert(try classify(reordered).populations.allSatisfy{$0 == .fit},"renamed/reordered training subset resists relabeling")
    var check=raw;check.sourceDigest="fresh fixture";check.rows=Array(rows.prefix(15))
    for i in check.rows.indices{check.rows[i][0]=String(80+i);check.rows[i][2]=i<12 ? String(62+i):rows[i-12][2];check.rows[i][5]=String(80+i)}
    let mixed=try classify(check,roles:Array(repeating:.holdout,count:12)+Array(repeating:.control,count:3))
    try assert(mixed.populations.filter{$0 == .fresh}.count==12 && mixed.populations.filter{$0 == .control}.count==3 && mixed.controlVariation.count==3 && mixed.independentControls==Set(12..<15),"12 unseen recipes with three cross-run controls")
    let seen=try classify(check)
    try assert(seen.detail(for:0)=="Independent check · unseen printer values" && seen.detail(for:12)=="Independent check · printer values used in the build","each independent check states once whether the printer values were used")
    try assert(seen.populations.suffix(3).allSatisfy{$0 == .familiar},"ordinary familiar recipes remain separate from printed controls")
    try assert(try classify(check,origin:nil).populations.allSatisfy{$0 == .unknown},"unattested file provenance")
    try assert(try classify(check,origin:PatchOrigin(kind:.mismatch,reference:"other condition")).populations.allSatisfy{$0 == .mismatch},"mismatched print condition")
    try assert(try classify(check,origin:PatchOrigin(kind:.reread,reference:"same spots")).populations.allSatisfy{$0 == .reread},"same-spot reread")
    let noOriginal=try classify(check,existing:nil)
    try assert(noOriginal.populations.allSatisfy{$0 == .unknownFit} && noOriginal.relationship=="Separate print · fit ancestry unknown","preserve the stored relationship for a legacy ICC without original readings")
    try assert(noOriginal.detail(for:0)=="Separate print · original readings unknown" && PatchPopulation.relationshipLabel(noOriginal.relationship)==noOriginal.detail(for:0),"a saved check uses the same wording as the open comparison")
    let uncertainStrip=try classify(check,roles:Array(repeating:.diagnostic,count:12)+Array(repeating:.control,count:3),existing:nil)
    try assert(!uncertainStrip.populations.contains(where:\.isIndependentLocalEvidence) && uncertainStrip.independentControls.isEmpty,"unknown model ancestry stays visible on a diagnostic strip")
    var close=raw;close.sourceDigest="new";close.rows=[rows[1]];close.rows[0][2]="0.507";close.rows[0][5]="93"
    try assert(try classify(close,precision:PatchPrecision(rasterBits:8)).populations==[.familiar],"duplicate delivered 8-bit recipe")
    try assert(try classify(close,precision:PatchPrecision(rasterBits:16)).populations==[.fresh],"16-bit RGB distinctions")
    let unknown=PatchPlan(roles:[.holdout]),quantized=PatchPlan(roles:[],precision:PatchPrecision(rasterBits:8))
    var copied=close;copied.rows[0]=rows[1];copied.rows[0][0]="new identity"
    let copyResult=try PatchEvidence.classify(table:copied,mapping:map,plan:unknown,fit:fit,fitPlan:quantized,raw:nil,rawPlan:nil,origin:origin,entireFit:false)
    try assert(copyResult.populations==[.fit],"unmarked copied nominal coordinates from a quantized target")
    let uncertain=try PatchEvidence.classify(table:close,mapping:map,plan:unknown,fit:fit,fitPlan:quantized,raw:nil,rawPlan:nil,origin:origin,entireFit:false)
    try assert(uncertain.populations==[.familiar],"uncertain raster precision cannot turn a delivered duplicate into a novel recipe")
    let raster=PatchPlan(roles:[.fit],precision:PatchPrecision(rasterBits:16))
    let embedded=try PatchEvidence.classify(table:copied,mapping:map,plan:raster,fit:fit,fitPlan:nil,raw:nil,rawPlan:nil,origin:nil,entireFit:false,embeddedOnly:true)
    try assert(embedded.populations==[.unknown] && embedded.recipeSeen==[true],"a 16-bit chart matches nominal ICC recipes without confirming the readings’ origin")
    var reprinted=copied;reprinted.rows[0][5]="93"
    let knownDepth=try PatchEvidence.classify(table:reprinted,mapping:map,plan:raster,fit:fit,fitPlan:quantized,raw:nil,rawPlan:nil,origin:origin,entireFit:false)
    try assert(knownDepth.populations==[.fresh] && knownDepth.recipeSeen==[false],"different known print depths keep distinct printer values")
    let bad=try save(header+roles.replacingOccurrences(of:"42,build,target\n",with:"")+"\n","incomplete.csv")
    try assert((try? PatchPlan.resolve(readings:raw,target:chart,chartName:"target",manifest:bad))==nil,"missing role blocks fitting")
    let duplicates=try save(header+roles+"\n1,build,target\n","duplicate.csv")
    try assert((try? PatchPlan.resolve(readings:raw,target:chart,chartName:"target",manifest:duplicates))==nil,"duplicate chart role blocks fitting")
    let oldFit=try classify(raw,roles:plan.roles,existing:raw)
    try assert(oldFit.populations.allSatisfy{$0 == .fit},"later split cannot validate an old all-data revision")
    let refit=try plan.includingAllForRevision()
    try assert(refit.fitCount==48 && plan.fitCount==42 && refit.refitFrom?["holdout"]==5,"all-row revision preserves original memberships")
    var selected=try ProfilePatchSelection(plan)
    selected.omitted=[2,7,42,47]
    let edited=try plan.applying(selected),expanded=try edited.includingAllForRevision()
    try assert(edited.fitCount==40 && edited.holdoutCount==4 && edited.controlCount==0 && edited.targetCount==48,"operator omissions must remain separate from held-out and control patches")
    try assert(expanded.fitCount==44 && expanded.omittedRows==[2,7,42,47] && plan.fitCount==42,"refitting restored omitted readings or changed the original plan")
    let receipt=CandidateFitRecord(source:UUID(),actual:UUID(),chartSHA256:expanded.chartSHA256,manifestSHA256:expanded.manifestSHA256,
        conditionSHA256:nil,precision:expanded.precision,fitCount:expanded.fitCount,holdoutCount:0,controlCount:0,chart:nil,manifest:nil,omittedRows:expanded.omittedRows)
    try assert(try receipt.restoringOmissions(in:plan).roles==expanded.roles,"reopening a refit lost omissions or restored reserved roles")
    var differentPlan=plan
    differentPlan.readingsSHA256="different"
    try assert((try? differentPlan.applying(selected))==nil,"omissions followed a different reading")
    differentPlan=plan;differentPlan.manifestSHA256=nil
    try assert((try? receipt.restoringOmissions(in:differentPlan))==nil,"the saved fit accepted a different role manifest")
    try assert((try? differentPlan.applying(selected))==nil,"omissions followed a different set of chart roles")
    selected.omitted.insert(48)
    try assert((try? plan.applying(selected))==nil,"an out-of-range omission was silently ignored")
    var copiedCheck=raw;copiedCheck.sourceDigest="reimported rows";copiedCheck.rows=[rows[42],rows[47]]
    var rawPlan=plan;rawPlan.precision=PatchPrecision(rasterBits:8)
    let copiedRoles=try PatchEvidence.classify(table:copiedCheck,mapping:map,plan:PatchPlan(roles:[.holdout,.holdout]),fit:fit,fitPlan:quantized,raw:raw,rawPlan:rawPlan,origin:origin,entireFit:false)
    try assert(copiedRoles.populations==[.holdout,.control] && copiedRoles.independentControls.isEmpty,"copied reserved rows preserve original observation sources")
    try assert(PatchPopulation.holdout.label.hasPrefix("Characterization-chart holdout"),"held-out unseen patches should be shown as Characterization-chart holdout, found “\(PatchPopulation.holdout.label)”")
    try assert(PatchPopulation.familiarHoldout.label.hasPrefix("Characterization-chart holdout"),"held-out fitted-recipe patches should be shown as Characterization-chart holdout, found “\(PatchPopulation.familiarHoldout.label)”")
    try assert(PatchPopulation.holdout.rawValue=="Same-sheet holdout · unseen recipe","the stored holdout key should stay “Same-sheet holdout · unseen recipe”, found “\(PatchPopulation.holdout.rawValue)”")
    try assert(PatchPopulation.familiarHoldout.rawValue=="Same-sheet holdout · fitted recipe","the stored fitted holdout key should stay “Same-sheet holdout · fitted recipe”, found “\(PatchPopulation.familiarHoldout.rawValue)”")
    try assert(PatchPopulation.relationshipLabel("Characterization-chart holdout · fitted recipe")==PatchPopulation.familiarHoldout.label
               && PatchPopulation.relationshipLabel("Independent check · unseen recipe")==PatchPopulation.fresh.label,"older saved checks display the current patch wording")
    let legacy=try JSONDecoder().decode(WorkRecord.self,from:JSONEncoder().encode(WorkRecord(name:"Legacy")))
    try assert(legacy.candidateFits==nil && legacy.evidenceOrigins==nil,"older records without optional evidence fields")
    try assert(ProfileBasis.standard.label=="D50 · 2°","the standard basis should read “D50 · 2°”, found “\(ProfileBasis.standard.label)”")
    let d65Wide=ProfileBasis(illuminant:"D65",observer:"1964_10")
    try assert(d65Wide.label=="D65 · 10°","D65 with the 1964 observer should read “D65 · 10°”, found “\(d65Wide.label)”")
    let measuredLight=ProfileBasis(illuminant:"booth.sp",observer:"1931_2",light:Data("380 0.5\n".utf8))
    let decodedLight=try JSONDecoder().decode(ProfileBasis.self,from:JSONEncoder().encode(measuredLight))
    try assert(decodedLight==measuredLight,"a basis holding a measured light should survive JSON encoding, found \(decodedLight)")
    try assert(measuredLight.label=="booth.sp · 2°","a measured light should read by its file name, found “\(measuredLight.label)”")
    var basisWork=OpenWork(record:WorkRecord(name:"Recorded bases"))
    let unrecorded=WorkFile(id:UUID(),path:"Unrecorded.icc",digest:"unrecorded"),recorded=WorkFile(id:UUID(),path:"Recorded.icc",digest:"recorded")
    basisWork.record.candidateFits=[recorded.id.uuidString:CandidateFitRecord(source:UUID(),actual:UUID(),chartSHA256:nil,manifestSHA256:nil,conditionSHA256:nil,precision:PatchPrecision(),fitCount:1,holdoutCount:0,controlCount:0,chart:nil,manifest:nil,basis:d65Wide)]
    try assert(basisWork.basis(of:unrecorded) == .standard,"a profile with no fit record should be read as D50 · 2°, found \(basisWork.basis(of:unrecorded).label)")
    try assert(basisWork.basis(of:recorded)==d65Wide,"a profile's recorded basis should be returned, found \(basisWork.basis(of:recorded).label)")
    var designs=[URL]()
    for name in ["Characterization","Verification"] {
        let directory=root.appendingPathComponent(name)
        try fm.createDirectory(at:directory,withIntermediateDirectories:true)
        let target=directory.appendingPathComponent("target.ti2"),csv=directory.appendingPathComponent("patch-roles.csv")
        try rawText.replacingOccurrences(of:"CTI3",with:"CTI2").write(to:target,atomically:true,encoding:.utf8)
        let contents=name=="Characterization" ? roles:rows.indices.map{"\($0+1),validation,target"}.joined(separator:"\n")
        try (header+contents).write(to:csv,atomically:true,encoding:.utf8)
        let checksums=try [target,csv].map{try OpenWork.stream($0).digest+"  "+$0.lastPathComponent}.joined(separator:"\n")
        try checksums.write(to:directory.appendingPathComponent("SHA256SUMS"),atomically:true,encoding:.utf8)
        designs.append(target)
    }
    let loose=root.appendingPathComponent("Loose chart")
    try fm.createDirectory(at:loose,withIntermediateDirectories:true)
    let looseTarget=loose.appendingPathComponent("target.ti2")
    try fm.copyItem(at:designs[0],to:looseTarget)
    try fm.copyItem(at:designs[0].deletingLastPathComponent().appendingPathComponent("patch-roles.csv"),to:loose.appendingPathComponent("patch-roles.csv"))
    try fm.createSymbolicLink(at:loose.appendingPathComponent("SHA256SUMS"),withDestinationURL:manifest)
    try fm.createSymbolicLink(at:loose.appendingPathComponent("calibration.cal"),withDestinationURL:input)
    let looseWork=try OpenWork.open([looseTarget])
    let looseArchive=root.appendingPathComponent("Loose.lightpresswork")
    try looseWork.keep(to:looseArchive,staging:root.appendingPathComponent(".loose-stage"),progress:Progress())
    try fm.moveItem(at:loose,to:root.appendingPathComponent("Moved loose sources"))
    let looseCopy=try OpenWork.package(looseArchive)
    try assert(Set(looseCopy.record.files.map(\.name))==["target.ti2","patch-roles.csv"] && looseCopy.record.files.first{$0.name=="patch-roles.csv"}?.digest==(try OpenWork.stream(designs[0].deletingLastPathComponent().appendingPathComponent("patch-roles.csv")).digest),"loose chart retains its own regular members after its source moves")
    var work=try OpenWork.open(designs+[input])
    let targets=work.record.files.filter{$0.ext=="ti2"},measured=work.record.files.first{$0.ext=="ti3"}!
    var unassigned=work
    unassigned.record.targets[measured.id.uuidString]="none"
    let independent=root.appendingPathComponent("Unassigned readings")
    try fm.createDirectory(at:independent,withIntermediateDirectories:true)
    let separate=independent.appendingPathComponent(input.lastPathComponent)
    try fm.copyItem(at:input,to:separate);unassigned.urls[measured.id]=separate
    try assert(unassigned.requiredRoles(for:measured,table:raw) == .review,"conflicting matching charts require a role review")
    do {
        _=try unassigned.patchPlan(measured,table:raw)
        throw WorkError("Unassigning two matching charts with conflicting roles released held-out patches.")
    }catch let error as WorkError where error.message==PatchRoleSource.problem {}
    var standalone=OpenWork(record:WorkRecord(name:"Readings without a chart"))
    let looseReading=standalone.add(separate)
    standalone.record.targets[looseReading.id.uuidString]="none"
    let loosePlan=try standalone.patchPlan(looseReading,table:raw)
    try assert(loosePlan.readingsSHA256==initial && loosePlan.chartSHA256==nil && loosePlan.manifestSHA256==nil &&
               loosePlan.roles==Array(repeating:.fit,count:48),"independent readings keep their identity and all 48 fit rows")
    try fm.copyItem(at:manifest,to:independent.appendingPathComponent("patch-roles.csv"))
    do {
        _=try standalone.patchPlan(looseReading,table:raw)
        throw WorkError("A manifest beside unassigned readings must require an explicit chart before fitting.")
    }catch let error as WorkError where error.message=="Choose the TI2 that matches patch-roles.csv. Use “Associate target…” for “raw.ti3”." {}
    work.record.targets[measured.id.uuidString]=targets[0].id.uuidString
    try assert(try work.patchPlan(measured,table:raw).fitCount==42,"same-named chart uses its bound role manifest")
    work.record.targets[measured.id.uuidString]=targets[1].id.uuidString
    try assert(try work.patchPlan(measured,table:raw).holdoutCount==48,"second independent chart keeps its own roles")
    var dated=work
    dated.record.checked=Date()
    let subset=dated.selection([measured.id],includeComparison:false),archive=root.appendingPathComponent("Isolated.lightpresswork")
    try subset.keep(to:archive,staging:root.appendingPathComponent("staging"),progress:Progress())
    let reopened=try OpenWork.package(archive)
    try assert(reopened.record.checked==nil && reopened.record.files.filter{$0.name=="patch-roles.csv"}.count==1 && (try reopened.patchPlan(measured,table:raw).holdoutCount)==48,"readings selected without a saved comparison retain their role binding as ordinary files")
    let srgb=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"),icc=try WorkICC(srgb)
    func refusal(_ body:()throws->Void)->String{do{try body();return ""}catch{return error.localizedDescription}}
    try assert(refusal{_=try ProfileCheck(icc,table:raw,mapping:map)}=="","readings without ILLUMINANT_WHITE_POINT_XYZ count as D50 and are checked")
    let d65Value="0.950471 1.000000 1.088828"
    // Removing SPECTRAL_BANDS disables conversion even with SPEC_ columns
    var d65=raw;d65.metadata["ILLUMINANT_WHITE_POINT_XYZ"]=d65Value;d65.metadata["SPECTRAL_BANDS"]=nil
    let d65Check=refusal{_=try ProfileCheck(icc,table:d65,mapping:map)}
    try assert(d65Check.contains(d65Value),"ProfileCheck on readings declaring a D65 white should refuse naming \(d65Value), found: \(d65Check)")
    let iccFile=work.add(srgb)
    let d65Evidence=refusal{_=try work.patchEvidence(profile:iccFile,icc:icc,evidence:measured,table:d65,index:0,mapping:map)}
    try assert(d65Evidence==d65Check,"patchEvidence on D65 readings should refuse with ProfileCheck's message, found: \(d65Evidence)")
    var d50=raw;d50.metadata["ILLUMINANT_WHITE_POINT_XYZ"]="0.964212 1.000000 0.825188"
    try assert(refusal{_=try ProfileCheck(icc,table:d50,mapping:map)}=="","readings declaring the D50 white should be checked")
    var d65Work=OpenWork(record:WorkRecord(name:"Declared D65 readings"))
    let d65File=d65Work.add(try save(rawText.replacingOccurrences(of:"SPECTRAL_BANDS 2",with:"ILLUMINANT_WHITE_POINT_XYZ \"\(d65Value)\"")+suffix,"d65.ti3"))
    let rejected=root.appendingPathComponent("Rejected D65 build")
    let buildRefusal=refusal{_=try CandidateBuild(d65Work.url(d65File),reference:srgb,matte:true,name:"D65",folder:rejected)}
    try assert(buildRefusal.contains(d65Value) && !fm.fileExists(atPath:rejected.path),"Build identifies the declared white before creating a revision")
    d65Work.record.a=d65Work.add(srgb).id;d65Work.record.evidence=d65File.id
    let d65Archive=root.appendingPathComponent("Declared D65.lightpresswork")
    try d65Work.keep(to:d65Archive,staging:root.appendingPathComponent("d65-staging"),progress:Progress())
    let d65Kept=try OpenWork.package(d65Archive).record.checks
    try assert(d65Kept?.isEmpty != false,"keeping D65 readings should save no check, found \(d65Kept?.count ?? 0)")
    let rawBytes=try Data(contentsOf:input)
    let basisCache=root.appendingPathComponent("Unneeded conversion")
    let d65Under=refusal{_=try d65.under(.standard,bytes:rawBytes,cacheFolder:basisCache)}
    try assert(d65Under==d65Check,"D65 readings without spectra should be refused under D50 · 2° with the white-point sentence, found: \(d65Under)")
    try assert(!fm.fileExists(atPath:basisCache.path),"refusing readings without spectra should launch no spec2cie, found "+basisCache.path)
    let rawUnder=try raw.under(.standard,bytes:rawBytes,cacheFolder:basisCache)
    try assert(rawUnder.basis==nil,"readings already D50 · 2° should come back as recorded, found basis \(rawUnder.basis?.label ?? "")")
    try assert(rawUnder.rows==raw.rows,"readings already D50 · 2° should keep their rows")
    try assert(rawUnder.fields==raw.fields,"readings already D50 · 2° should keep their columns")
    try assert(rawUnder.metadata==raw.metadata,"readings already D50 · 2° should keep their header")
    try assert(!fm.fileExists(atPath:basisCache.path),"readings already D50 · 2° should launch no spec2cie, found "+basisCache.path)
    var standardWork=OpenWork(record:WorkRecord(name:"Standard readings"))
    let standardFile=standardWork.add(input)
    standardWork.record.a=standardWork.add(srgb).id;standardWork.record.evidence=standardFile.id
    let standardArchive=root.appendingPathComponent("Standard readings.lightpresswork")
    try standardWork.keep(to:standardArchive,staging:root.appendingPathComponent("standard-staging"),progress:Progress())
    let standardTransform=try OpenWork.package(standardArchive).record.checks?.first?.transform ?? ""
    try assert(standardTransform.contains("D50 · 2°"),"a check kept from D50 readings should name “D50 · 2°” in its transform, found “\(standardTransform)”")
    var oldPackage=OpenWork(record:WorkRecord(name:"Old flat Library package"))
    let oldTarget=oldPackage.add(designs[0]),oldRaw=oldPackage.add(input)
    for name in ["patch-roles.csv","SHA256SUMS"]{_=oldPackage.add(designs[0].deletingLastPathComponent().appendingPathComponent(name))}
    oldPackage.record.targets[oldRaw.id.uuidString]=oldTarget.id.uuidString
    let oldURL=root.appendingPathComponent("Legacy.lightpresswork")
    try oldPackage.keep(to:oldURL,staging:root.appendingPathComponent("legacy-stage"),progress:Progress())
    let migrated=try OpenWork.package(oldURL)
    try assert(try migrated.patchPlan(oldRaw,table:raw).fitCount==42 && migrated.selection([oldRaw.id],includeComparison:false).record.files.contains{$0.name=="patch-roles.csv"},"older flat packages recover roles before selecting fit inputs")
    let checkRoles=designs[1].deletingLastPathComponent().appendingPathComponent("patch-roles.csv")
    try (header+roles+"\n").write(to:checkRoles,atomically:true,encoding:.utf8)
    try assert((try? work.patchPlan(measured,table:raw))==nil,"original generated manifest checksum mismatch blocks fitting")
    try fm.removeItem(at:checkRoles)
    let missing=try OpenWork.open([designs[1],input])
    let missingRaw=missing.record.files.first{$0.ext=="ti3"}!
    try assert((try? missing.patchPlan(missingRaw,table:raw))==nil,"missing roles declared in generated checksums block fitting")
    // Checksum lists made outside Lightpress use other valid spellings
    let handmade=root.appendingPathComponent("Handmade")
    try fm.copyItem(at:designs[0].deletingLastPathComponent(),to:handmade)
    let handmadeChart=handmade.appendingPathComponent(designs[0].lastPathComponent),handmadeSums=handmade.appendingPathComponent("SHA256SUMS")
    let sums=try ChartAssets.manifestHashes(handmadeSums)
    func patchPlan(_ list:String)throws->PatchPlan {
        try Data(list.utf8).write(to:handmadeSums)
        let opened=try OpenWork.open([handmadeChart,input])
        return try opened.patchPlan(opened.record.files.first{$0.ext=="ti3"}!,table:raw)
    }
    try assert(try patchPlan(sums.map{$0.value.uppercased()+" ./"+$0.key}.joined(separator:"\n")).fitCount==42,"an intact handmade checksum list blocked fitting")
    do{_=try patchPlan(sums[handmadeChart.lastPathComponent]!+"  "+handmadeChart.lastPathComponent);throw WorkError("Patch verification · unlisted patch roles were accepted")}
    catch let error as WorkError {try assert(error.message=="“patch-roles.csv” is not listed in SHA256SUMS. Restore the original checksum list for this target.",error.message)}
    print("Verified 48 full-fit observations, 42/5/1 mixed roles, 12 novel recipes plus 3 controls, RGB precision, immutable spectral TI3 and copied training subsets.")
}

func verifyReadingBases(in folder:URL)throws {
    let fm=FileManager.default,root=folder.appendingPathComponent("Reading bases "+UUID().uuidString)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    let wavelengths=Array(stride(from:380,through:730,by:10))
    // The D50 Lab values come from spec2cie for two reflectors at the same device code
    let data="""
    CTI3
    DEVICE_CLASS "OUTPUT"
    COLOR_REP "RGB_LAB"
    SPECTRAL_BANDS 36
    SPECTRAL_START_NM 380
    SPECTRAL_END_NM 730
    BEGIN_DATA_FORMAT
    SAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B \(wavelengths.map{"SPEC_"+String($0)}.joined(separator:" "))
    END_DATA_FORMAT
    BEGIN_DATA
    1 50.0 50.0 50.0 76.06926 0.00543343 -0.0140164 \(wavelengths.map{_ in "50.0"}.joined(separator:" "))
    2 50.0 50.0 50.0 69.89306 15.59662 -34.62266 \(wavelengths.map{$0<=460 ? "95.0":"40.0"}.joined(separator:" "))
    END_DATA
    """
    let raw=root.appendingPathComponent("Repeats.ti3")
    try Data(data.utf8).write(to:raw)
    let iccURL=URL(fileURLWithPath:"/System/Library/ColorSync/Profiles/sRGB Profile.icc"),icc=try WorkICC(iccURL)
    let table=try WorkTable.read(raw)[0],d65=ProfileBasis(illuminant:"D65",observer:"1931_2")
    var work=OpenWork(record:WorkRecord(name:"Repeat spread"))
    let a=work.add(iccURL),b=work.add(iccURL),file=work.add(raw)
    work.record.profileBases=[b.id.uuidString:d65]
    work.record.candidateFits=[a.id.uuidString:CandidateFitRecord(source:file.id,actual:file.id,chartSHA256:nil,manifestSHA256:nil,conditionSHA256:nil,
        precision:PatchPrecision(rasterBits:8),fitCount:2,holdoutCount:0,controlCount:0,chart:nil,manifest:nil)]
    for files in [[a,b],[b,a]] {
        let basis=files.map{work.basis(of:$0)}
        guard let check=try WorkInspector.readingsCheck(work,files:files,profiles:[icc,icc],readings:(file,table,0),association:nil) else{throw WorkError("Missing comparison.")}
        for i in files.indices {
            let field=(i==0 ? "A":"B")+" · Within-file repeat ΔE00 · "+basis[i].label
            let expected=basis[i]==d65 ? 10.052:21.612
            guard let column=check.fields.firstIndex(of:field),check.rows.count==2,
                  check.rows.allSatisfy({Double($0[column]).map{abs($0-expected)<0.003}==true}) else{
                throw WorkError("Expected \(field) to show \(expected) for both repeated patches.")
            }
            let side=i==0 ? "A":"B",quantized=files[i].id==a.id
            let values=side+" · "+(quantized ? "Delivered":"Recorded")+" printer values (0–1)"
            guard let j=check.fields.firstIndex(of:values),check.rows.allSatisfy({$0[j].hasPrefix(quantized ? "0.5019608":"0.5000000")}) else{
                throw WorkError("The device values under "+side+" do not match that revision’s precision.")
            }
        }

        work.record.a=files[0].id;work.record.b=files[1].id;work.record.evidence=file.id
        let inspector=try WorkInspector(work:work,library:root,projects:{[]},didKeep:{_,_,_ in})
        let archive=root.appendingPathComponent(files[0].id.uuidString+".lightpresswork")
        let snapshot=try inspector.checkPackage()
        try snapshot.keep(to:archive,staging:root.appendingPathComponent(UUID().uuidString),progress:Progress())
        let copy=try OpenWork.package(archive)
        let reader=try WorkInspector(work:copy,library:root,projects:{[]},didKeep:{_,_,_ in})
        guard let profileA=reader.file(copy.record.a),let profileB=reader.file(copy.record.b),
              [profileA.id,profileB.id]==files.map(\.id),let saved=copy.record.checks,saved.map(\.profile)==files.map(\.id),
              let readings=try reader.chosenReadings(),
              let loaded=try WorkInspector.readingsCheck(copy,files:[profileA,profileB],profiles:[profileA,profileB].map{try WorkICC(copy.url($0))},
                                                        readings:readings,association:reader.match(readings.file,readings.table)),
              loaded.fields==check.fields,loaded.rows==check.rows,loaded.lines.map({$0.map(\.text)})==check.lines.map({$0.map(\.text)}) else{
            throw WorkError("Reopening a comparison changed its subjects, repeat spreads, device values or per-profile results.")
        }
        for (i,result) in saved.enumerated() {
            let heading=(i==0 ? "A":"B")+" · ΔE00"
            guard result.transform.contains(basis[i].label),let column=check.fields.firstIndex(of:heading),
                  let displayed=check.rows.compactMap({Double($0[column])}).max(),
                  let maximum=result.maximum,abs(maximum-displayed)<0.00051 else{
                throw WorkError("The saved "+heading+" result disagrees with the comparison or its illuminant.")
            }
        }
    }
    let white=["ILLUMINANT_WHITE_POINT_XYZ":"0.950471 1.000000 1.088828","DEVICE_CLASS":"OUTPUT"]
    func observation(_ fields:[String],_ values:[String])throws->Lab {
        let t=WorkTable(sourceDigest:"same",kind:"CTI3",metadata:white,fields:rgbFields+fields,rows:[["100","100","100"]+values])
        let pane=MeasurementDifferencesView(readings:t,target:nil,requested:.swatches)
        guard let table=descendants(pane,WorkGrid.self).first?.table,
              !table.tableColumns.contains(where:{$0.title.contains("ΔE00")}),
              table.tableColumns.contains(where:{!$0.isHidden && $0.headerToolTip?.contains("shown as sRGB")==true}),
              let columns=PatchColorColumns(t) else{throw WorkError("The RGB swatch should appear without an accuracy score.")}
        let pair=MeasurementDifferencesView(readings:t,target:nil,earlier:("New","Earlier",t,(nil,nil)),distinctOccurrences:true)
        guard pair.comparison?.pairs.first?.difference==0 else{throw WorkError("A separate equal-content occurrence could not be compared.")}
        var remeasured=t;remeasured.sourceDigest="other"
        let repeated=MeasurementDifferencesView(readings:t,target:nil,earlier:("New","Earlier",remeasured,(nil,nil)),distinctOccurrences:true)
        guard [pair,repeated].map({view in descendants(view,NSTextField.self).contains{$0.stringValue.contains("identical data, so this is not a repeat measurement")}})==[true,false] else{
            throw WorkError("A copy of the same readings was not distinguished from a repeat measurement.")
        }
        return columns.comparisonLab(values.compactMap(Double.init))
    }
    let xyz=try observation(xyzFields,["95.04707","100","108.8828"]),lab=try observation(labFields,["100","-2.385025","-19.38913"])
    guard workDE00(xyz,lab)<0.002 else{throw WorkError("Equivalent spec2cie D65 columns produced different measured colors.")}
    print("Verified D50/D65 repeat spreads for both A/B orders, equivalent XYZ/Lab readings and visual RGB swatches.")
}


@discardableResult func verifyMixedPatchBuild(at folder:URL,readings:URL,reference:URL)throws->CandidateBuild {
    let fm=FileManager.default,dir=folder.appendingPathComponent("Mixed build "+UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    let table=try WorkTable.read(readings)[0],rawSHA=try OpenWork.stream(readings).digest
    guard let map=ColumnMap.standard(table),table.rows.count>=300 else{throw WorkError("Mixed-build fixture needs at least 300 measured RGB recipes.")}
    let samples=try map.samples(table)
    var indices=Set(stride(from:0,to:table.rows.count,by:max(1,table.rows.count/320)))
    for i in samples.indices where Set(samples[i].rgb).count==1{indices.insert(i)}
    let path=dir.appendingPathComponent("sampled-raw.ti3")
    try PatchPlan.writeSubset(readings,rows:indices,to:path)
    let raw=try WorkTable.read(path)[0];var roles=Array(repeating:ChartPatchRole.fit,count:raw.rows.count)
    let selected=try map.samples(raw),counts=Dictionary(grouping:selected,by:\.rgb).mapValues(\.count)
    let colors=selected.indices.filter{counts[selected[$0].rgb]==1 && Set(selected[$0].rgb).count>1}
    guard colors.count>=12 else{throw WorkError("Mixed-build fixture needs twelve distinct non-neutral holdout colors.")}
    let reserved=(0..<12).map{colors[$0*colors.count/12]};for i in reserved{roles[i] = .holdout}
    let repeatIndex=selected.indices.first{(counts[selected[$0].rgb] ?? 0)>1}!
    roles[repeatIndex] = .control
    let part=PatchPlan(roles:roles)
    let b=try CandidateBuild(path,reference:reference,matte:true,name:"Disposable mixed-chart verification",folder:dir.appendingPathComponent("Build"),patches:part)
    func receipt(_ build:CandidateBuild)throws->[String:Any] {
        guard let receipt=try JSONSerialization.jsonObject(with:Data(contentsOf:build.settings)) as? [String:Any] else{throw WorkError("Unable to read the build receipt "+build.settings.path)}
        return receipt
    }
    func arguments(_ build:CandidateBuild)throws->[String] {
        guard let list=try receipt(build)["arguments"] as? [String] else{throw WorkError("Unable to read the colprof arguments in "+build.settings.path)}
        return list
    }
    let spectralFlags=try arguments(b).joined(separator:" ")
    guard spectralFlags.contains("-i D50 -o 1931_2") else{throw WorkError("A spectral build should pass -i D50 -o 1931_2 to colprof, found: "+spectralFlags)}
    guard try receipt(b)["viewingLight"] as? String=="D50" else{throw WorkError("A standard spectral build's receipt should record viewingLight D50, found \(String(describing:try receipt(b)["viewingLight"])).")}
    guard try receipt(b)["viewingLightSHA256"]==nil else{throw WorkError("A build under a named light should record no viewingLightSHA256.")}
    let f8=try preflightWorkPatchFixtures()
    let litBasis=ProfileBasis(illuminant:"F8.sp",observer:"1964_10",light:try Data(contentsOf:f8))
    let lit=try CandidateBuild(path,reference:reference,matte:true,name:"Disposable viewing-light verification",folder:dir.appendingPathComponent("Lit build"),patches:part,basis:litBasis)
    let litFlags=try arguments(lit).joined(separator:" ")
    guard litFlags.contains("-i viewing-light.sp -o 1964_10") else{throw WorkError("A build under a measured light and the 1964 observer should pass -i viewing-light.sp -o 1964_10 to colprof, found: "+litFlags)}
    let f8Digest=try OpenWork.stream(f8).digest
    guard try receipt(lit)["viewingLightSHA256"] as? String==f8Digest else{throw WorkError("The receipt's viewingLightSHA256 should be F8.sp's digest \(f8Digest), found \(String(describing:try receipt(lit)["viewingLightSHA256"])).")}
    guard try receipt(lit)["viewingLight"] as? String=="F8.sp" else{throw WorkError("The receipt's viewingLight should name F8.sp, found \(String(describing:try receipt(lit)["viewingLight"])).")}
    let trained=try WorkTable.read(b.fittedReadings)[0],held=try WorkTable.read(b.heldOut!)[0],control=try WorkTable.read(b.controls!)[0]
    let expected=roles.indices.filter{roles[$0] == .fit}.map{raw.rows[$0]}
    guard trained.rows==expected,held.rows==reserved.sorted().map({raw.rows[$0]}),control.rows==[raw.rows[repeatIndex]],
          (try OpenWork.stream(readings).digest)==rawSHA else{throw WorkError("The actual colprof input includes the wrong measured rows.")}
    let profile=try WorkICC(b.profile)
    guard let embedded=profile.training,let inner=try WorkTable.read(embedded).first,inner.rows==trained.rows else{throw WorkError("Embedded candidate training rows differ from its fitted input.")}
    let independent=try ProfileCheck(profile,table:held,mapping:ColumnMap.standard(held)!)
    let comparisons=try ColumnMap.standard(held)!.samples(held)
    let avgFolder=dir.appendingPathComponent("Averaged characterization")
    try fm.createDirectory(at:avgFolder,withIntermediateDirectories:true)
    let contributors=avgFolder.appendingPathComponent("contributors.ti3"),averageURL=avgFolder.appendingPathComponent("average-fit.ti3")
    try fm.copyItem(at:b.fittedReadings,to:contributors)
    let averaging=try FitAverage(contributors:contributors,precision:part.precision,output:averageURL)
    let averaged=try WorkTable.read(averageURL)[0],averagedValues=try map.samples(averaged)
    let originalValues=try map.samples(trained),byRecipe=Dictionary(grouping:originalValues.indices){originalValues[$0].rgb}
    guard averaging.count==byRecipe.count,averaging.count<trained.rows.count,
          let repeatRecipe=byRecipe.first(where:{$0.value.count>1}),let avgIndex=averagedValues.firstIndex(where:{$0.rgb==repeatRecipe.key}),
          let band=trained.fields.firstIndex(where:{$0.hasPrefix("SPEC_")}),let avgBand=averaged.fields.firstIndex(of:trained.fields[band]) else{throw WorkError("Unable to verify repeated spectral averages.")}
    let mean=repeatRecipe.value.map{Double(trained.rows[$0][band])!}.reduce(0,+)/Double(repeatRecipe.value.count)
    guard abs(Double(averaged.rows[avgIndex][avgBand])!-mean)<0.005 else{throw WorkError("Averaged spectral readings differ from the eligible observations.")}
    let ancestral=try PatchEvidence.classify(table:raw,mapping:map,plan:part,fit:averaged,fitPlan:part,raw:raw,rawPlan:part,origin:nil,entireFit:false,contributors:trained)
    guard ancestral.populations.filter({$0 == .fit}).count==trained.rows.count,ancestral.populations.filter({$0 == .control}).count==1 else{throw WorkError("An averaged contributor was misclassified.")}
    print("Verified optional Argyll averaging · \(trained.rows.count) original fitting observations into \(averaging.count) recipes · raw spectra and contributor ancestry retained.")
    let eight=PatchPrecision(rasterBits:8)
    let check8=try ProfileCheck(profile,table:held,mapping:ColumnMap.standard(held)!,precision:eight)
    let expectedLabs=try profile.predict(comparisons.flatMap{$0.rgb.map{Float(eight.delivered($0))}},absolute:true)
    guard check8.rows.allSatisfy({row in workDE00(row.predicted,expectedLabs[row.index])<1e-8}) else{throw WorkError("The forward check used a nominal recipe instead of the delivered 8-bit RGB.")}
    // Matching measured D50 Lab isolates the two CMMs’ profile predictions
    let cgats=dir.appendingPathComponent("heldout-d50-lab.ti3")
    var lines=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP RGB_LAB","NUMBER_OF_FIELDS 7","BEGIN_DATA_FORMAT","SAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B","END_DATA_FORMAT","NUMBER_OF_SETS \(comparisons.count)","BEGIN_DATA"]
    for (i,s) in comparisons.enumerated(){
        let numbers=s.rgb.map{$0*100}+[s.lab.l,s.lab.a,s.lab.b]
        lines.append(String(i+1)+" "+numbers.map{String(format:"%.10f",$0)}.joined(separator:" "))
    }
    lines.append("END_DATA");try (lines.joined(separator:"\n")+"\n").write(to:cgats,atomically:true,encoding:.utf8)
    let labOnly=dir.appendingPathComponent("sampled-lab.ti3")
    var labLines=["CTI3","DEVICE_CLASS OUTPUT","COLOR_REP RGB_LAB","NUMBER_OF_FIELDS 7","BEGIN_DATA_FORMAT","SAMPLE_ID RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B","END_DATA_FORMAT","NUMBER_OF_SETS \(selected.count)","BEGIN_DATA"]
    for (i,s) in selected.enumerated(){labLines.append(String(i+1)+" "+(s.rgb.map{$0*100}+[s.lab.l,s.lab.a,s.lab.b]).map{String(format:"%.10f",$0)}.joined(separator:" "))}
    labLines.append("END_DATA");try (labLines.joined(separator:"\n")+"\n").write(to:labOnly,atomically:true,encoding:.utf8)
    let labBuild=try CandidateBuild(labOnly,reference:reference,matte:true,name:"Disposable Lab-only verification",folder:dir.appendingPathComponent("Lab-only build"))
    let labFlags=try arguments(labBuild)
    guard !labFlags.contains("-i") else{throw WorkError("A Lab-only build should not pass -i to colprof, found: "+labFlags.joined(separator:" "))}
    guard !labFlags.contains("-o") else{throw WorkError("A Lab-only build should not pass -o to colprof, found: "+labFlags.joined(separator:" "))}
    var labUnderD65=""
    do{_=try CandidateBuild(labOnly,reference:reference,matte:true,name:"Disposable Lab-only D65 verification",folder:dir.appendingPathComponent("Lab-only D65 build"),basis:ProfileBasis(illuminant:"D65",observer:"1931_2"))}catch{labUnderD65=error.localizedDescription}
    guard labUnderD65=="These readings have no spectral data. Use the recorded values to build the profile." else{throw WorkError("A Lab-only build under D65 · 2° should be refused for lack of spectra, found: “\(labUnderD65)”")}
    let whites=Set(selected.indices.filter{selected[$0].rgb.allSatisfy{$0==1}})
    guard !whites.isEmpty else{throw WorkError("The mixed-build fixture should hold a 100/100/100 patch to remove for the no-white build.")}
    let noWhite=dir.appendingPathComponent("sampled-no-white.ti3"),noWhiteFolder=dir.appendingPathComponent("No-white build")
    try PatchPlan.writeSubset(path,rows:Set(selected.indices).subtracting(whites),to:noWhite)
    let noWhiteLog=noWhiteFolder.appendingPathComponent("colprof.log")
    var failure=""
    do{_=try CandidateBuild(noWhite,reference:reference,matte:true,name:"Disposable no-white verification",folder:noWhiteFolder)}catch{failure=error.localizedDescription}
    guard failure.contains("measured paper white"),!fm.fileExists(atPath:noWhiteLog.path) else{throw WorkError("Missing paper white should stop the build before colprof. Found "+failure)}
    let broken=ProfileBasis(illuminant:"broken.sp",observer:"1931_2",light:Data("invalid spectrum".utf8))
    let badFolder=dir.appendingPathComponent("Unreadable light"),badLog=badFolder.appendingPathComponent("colprof.log")
    failure=""
    do{_=try CandidateBuild(path,reference:reference,matte:true,name:"Disposable process failure",folder:badFolder,patches:part,basis:broken)}catch{failure=error.localizedDescription}
    guard let line=try String(contentsOf:badLog,encoding:.utf8).components(separatedBy:.newlines).first(where:{$0.contains("Error") || $0.contains("Diagnostic:")}) else{throw WorkError("Missing colprof diagnostic in "+badLog.path)}
    guard failure.contains(line) else{throw WorkError("A failed build should show colprof's Error line \""+line+"\", found: "+failure)}
    guard failure.contains(badLog.path) else{throw WorkError("A failed build should name its log "+badLog.path+", found: "+failure)}
    let task=Process(),pipe=Pipe();task.executableURL=try argyllTool("profcheck")
    task.arguments=["-v2","-k","-Ia",cgats.path,b.profile.path];task.standardOutput=pipe;task.standardError=pipe
    try task.run();let output=pipe.fileHandleForReading.readDataToEndOfFile();task.waitUntilExit()
    try output.write(to:dir.appendingPathComponent("profcheck.log"))
    let sorted=independent.rows.sorted{$0.index<$1.index}
    guard task.terminationStatus==0 else{throw WorkError("profcheck failed. See "+dir.appendingPathComponent("profcheck.log").path)}
    let labFile=try WorkTable.read(cgats)[0]
    let values=try profcheckRows(String(decoding:output,as:UTF8.self),matching:labFile,channels:3).map(\.delta)
    guard values.count==sorted.count else{throw WorkError("Unable to compare ColorSync and profcheck rows. See "+dir.path)}
    let differences=zip(values,sorted).map{abs($0-$1.error)}.sorted()
    let median=(differences[(differences.count-1)/2]+differences[differences.count/2])/2
    print("Verified colprof input and ICC training tag · \(trained.rows.count) fit, \(held.rows.count) held out, \(control.rows.count) QC. ArgyllCMS / ColorSync absolute D50 ΔE00 difference on the \(values.count) holdouts · median \(String(format:"%.4f",median)) · max \(String(format:"%.4f",differences.last!)).")
    // Regression bound for the PuraSmooth project-build holdouts, not an accuracy tolerance: twice the 0.1658 observed on
    // 2026-12-02, ArgyllCMS 3.5.0, macOS 27.2.1. Two CMMs predict here, so a ColorSync update can move it.
    let holdoutBound=0.332
    guard differences.last!<=holdoutBound else{throw WorkError(String(format:"The maximum ArgyllCMS / ColorSync ΔE00 difference on the holdouts is %.4f, past its %.4f regression bound.",differences.last!,holdoutBound))}
    let cache=dir.appendingPathComponent("F8 conversion")
    let heldBytes=try Data(contentsOf:b.heldOut!),litHeld=try held.under(lit.basis,bytes:heldBytes,cacheFolder:cache)
    guard litHeld.basis==lit.basis else{throw WorkError("Holdouts computed under F8.sp · 10° should carry that basis, found \(litHeld.basis?.label ?? "none").")}
    guard litHeld.metadata["ILLUMINANT_WHITE_POINT_XYZ"] != nil else{throw WorkError("Holdouts computed under F8.sp · 10° should declare ILLUMINANT_WHITE_POINT_XYZ.")}
    guard litHeld.rows.count==held.rows.count else{throw WorkError("Holdouts computed under F8.sp · 10° should keep their \(held.rows.count) rows, found \(litHeld.rows.count).")}
    guard litHeld.sourceDigest==held.sourceDigest else{throw WorkError("Holdouts computed under F8.sp · 10° should keep the recorded file's digest \(held.sourceDigest ?? ""), found \(litHeld.sourceDigest ?? "none").")}
    let files=try fm.contentsOfDirectory(at:cache,includingPropertiesForKeys:nil).filter{$0.pathExtension=="ti3" && $0.deletingPathExtension().lastPathComponent != held.sourceDigest}
    guard files.count==1,let basisCache=files.first else{throw WorkError("Expected one completed F8 conversion in "+cache.path+".")}
    func cacheDate()throws->Date? {try fm.attributesOfItem(atPath:basisCache.path)[.modificationDate] as? Date}
    guard let cachedAt=try cacheDate() else{throw WorkError("Holdouts computed under F8.sp · 10° should be cached at "+basisCache.path+".")}
    var replaced=heldBytes;replaced.append(contentsOf:"\n# Changed source\n".utf8)
    guard (try? held.under(lit.basis,bytes:replaced,cacheFolder:cache))==nil else{throw WorkError("A stale table accepted changed source bytes when reading a cached conversion.")}
    _=try held.under(lit.basis,bytes:heldBytes,cacheFolder:cache)
    guard try cacheDate()==cachedAt else{throw WorkError("A second computation under F8.sp · 10° should read the cache, but "+basisCache.path+" was rewritten.")}
    let litProfile=try WorkICC(lit.profile)
    var asRecorded=""
    do{_=try ProfileCheck(litProfile,table:held,mapping:ColumnMap.standard(held)!,basis:lit.basis)}catch{asRecorded=error.localizedDescription}
    guard !asRecorded.isEmpty else{throw WorkError("ProfileCheck should refuse holdouts as recorded for a profile built under F8.sp · 10°.")}
    guard let litMap=ColumnMap.standard(litHeld),let heldID=litHeld.fields.firstIndex(of:"SAMPLE_ID") else{throw WorkError("Holdouts computed under F8.sp · 10° should have Lab and SAMPLE_ID columns.")}
    let litCheck=try ProfileCheck(litProfile,table:litHeld,mapping:litMap,basis:lit.basis)
    let litTask=Process(),litPipe=Pipe();litTask.executableURL=try argyllTool("profcheck")
    litTask.arguments=["-v2","-k","-Ia","-i",f8.path,"-o","1964_10",b.heldOut!.path,lit.profile.path];litTask.standardOutput=litPipe;litTask.standardError=litPipe
    try litTask.run();let litOutput=litPipe.fileHandleForReading.readDataToEndOfFile();litTask.waitUntilExit()
    try litOutput.write(to:dir.appendingPathComponent("profcheck-F8-1964_10.log"))
    guard litTask.terminationStatus==0 else{throw WorkError("profcheck under F8.sp · 10° failed. See "+dir.appendingPathComponent("profcheck-F8-1964_10.log").path)}
    let litReported=try profcheckRows(String(decoding:litOutput,as:UTF8.self),matching:litHeld,channels:litMap.device.count)
    let litGaps=try litCheck.rows.map{row->Double in
        let id=litHeld.rows[row.index][heldID]
        let result=litReported[row.index]
        let measuredGap=workDE00(result.measured,row.measured)
        guard measuredGap<=0.001 else{throw WorkError(String(format:"Holdout %@'s measured Lab under F8.sp · 10° differs from profcheck's by %.5f ΔE00, past 0.001.",id,measuredGap))}
        return abs(row.error-result.delta)
    }.sorted()
    guard litGaps.count==held.rows.count else{throw WorkError("The F8.sp · 10° comparison should cover all \(held.rows.count) holdouts, found \(litGaps.count).")}
    let litMedian=(litGaps[(litGaps.count-1)/2]+litGaps[litGaps.count/2])/2
    print(String(format:"Compared the profile built under F8.sp · 10° with profcheck -i F8.sp -o 1964_10 on %d holdouts · median |ΔE00(ColorSync) − ΔE00(Argyll)| %.4f · max %.4f, beside median %.4f at D50 · 2°.",litGaps.count,litMedian,litGaps.last!,median))
    // Regression bound, not an accuracy tolerance: twice the 0.1045 median observed on 2026-12-02, ArgyllCMS 3.5.0,
    // macOS 27.2.1. The two CMMs part further under F8.sp · 10° than at D50 · 2° (median 0.0486); measured Lab agrees above.
    let litBound=0.209
    guard litMedian<=litBound else{throw WorkError(String(format:"Under F8.sp · 10° the median ArgyllCMS / ColorSync ΔE00 difference is %.4f, past its %.4f regression bound.",litMedian,litBound))}
    var labOnlyUnder=""
    do{_=try WorkTable.read(cgats)[0].under(lit.basis,bytes:Data(contentsOf:cgats))}catch{labOnlyUnder=error.localizedDescription}
    let noSpectra="To calculate ΔE00 for F8.sp · 10°, choose readings with spectral data. These readings have none."
    guard labOnlyUnder==noSpectra else{throw WorkError("Lab-only holdouts under F8.sp · 10° should be refused with “\(noSpectra)”, found “\(labOnlyUnder)”.")}
    return b
}
