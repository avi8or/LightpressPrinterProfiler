import Foundation
import ColorSync

private func requireVariant(_ ok:@autoclosure ()throws->Bool,_ reason:String)throws {
    if try !ok(){throw WorkError("Profile revisions · "+reason)}
}

func verifyVariantSafety(in folder:URL)throws {
    let root=folder.appendingPathComponent("Variant checks")
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    try verifyIntentComparison(in:root)
    try verifyVariantSources(in:root)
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
    try requireVariant(try ProjectFolderExport.input(original,in:trial)==input,"an intact project link failed to resolve")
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
