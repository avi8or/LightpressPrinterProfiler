import Foundation
import CoreGraphics

private func verifyCopiedProofOwnership(in root:URL)throws {
    let fm=FileManager.default
    let source=root.appendingPathComponent("Original"),copy=root.appendingPathComponent("Duplicate")
    let to=root.appendingPathComponent("Existing"),exports=root.appendingPathComponent("Backups")
    let library=root.appendingPathComponent("Restores"),restored=library.appendingPathComponent("Restored")
    for directory in [source,to,exports,library] {try fm.createDirectory(at:directory,withIntermediateDirectories:true)}
    var original=ProfileProject(id:UUID(),name:"Source"),duplicate=ProfileProject(id:UUID(),name:"Copy")
    let external=UUID(),existing=ProfileProject(id:UUID(),name:"Existing"),packageID=UUID()
    let package=source.appendingPathComponent("Profiles/"+packageID.uuidString+".lightpresswork")
    guard let rgb=CGColorSpace(name:CGColorSpace.sRGB)?.copyICCData() else{throw WorkError("Missing RGB fixture.")}
    var bytes=rgb as Data
    bytes.replaceSubrange(12..<16,with:"prtr".utf8)
    var file=WorkFile(id:UUID(),path:"Printer.icc"),art=WorkFile(id:UUID(),path:"Image.tif")
    let printer=OpenWork.ownedMember(file,package),image=OpenWork.ownedMember(art,package)
    for url in [printer,image] {try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)}
    try bytes.write(to:printer);try writeProofFixture(image)
    let icc=try WorkICC(printer),picture=try OriginalProofImage(image),digest=try OpenWork.stream(image).digest
    file.digest=icc.digest;art.digest=digest
    let revision=ProjectRevision(id:UUID(),name:file.name,added:Date(),keptWork:packageID,occurrence:file.id,importedSHA256:icc.digest)
    original.revisions=[revision];duplicate.revisions=[revision]
    let side=ProofSide(file:file.id,digest:icc.digest,intent:.relative,printID:"A1")
    var pair=ProofPair(image:art.id,imageDigest:digest,sourceTag:picture.sourceName,sourceProfileDigest:picture.profileDigest,
                       crop:picture.full,a:side,b:side,compensation:false,simulatePaper:false)
    pair.b.intent = .perceptual;pair.b.printID="B1"
    let direct=pair.convertedPrint(.direct,side:0,destination:"Printer"),tiff=pair.convertedPrint(.controlled,side:1,destination:"Device B.tif")
    var history=ProofPair.OutputHistory()
    history.remember([0:direct,1:tiff],for:[.occurrence(original.id,file.id),.occurrence(external,file.id)])
    pair.recordPrinting(direct,tiff,note:"Mixed methods",preserved:false)
    let work=WorkRecord(name:"Saved proof",files:[file,art],project:original.id,proofPair:pair)
    try JSONEncoder().encode(work).write(to:package.appendingPathComponent("work.json"))
    try original.nativeRecord(in:source).write(to:source.appendingPathComponent("project.json"))
    let pictureState=ProofScopeArchive.Source(asset:.init(image,digest),crop:picture.full,pins:[],marks:[],selectedPin:nil,selectedMark:nil,assignedSRGB:false,framing:nil,outputs:history)
    let a=ProofScopeArchive.Side(asset:.init(printer,icc.digest),intent:.relative,bpc:false,paper:false,occurrence:file.id,projectID:original.id)
    var b=a;b.projectID=external
    var archive=ProofScopeArchive(version:1,source:pictureState,artwork:nil,ramps:nil,sides:[a,b],presentation:.init(),view:0,tool:"pan",overlay:nil)
    try archive.write(source,owner:original.id)
    func metadata(_ folder:URL)throws->Data {try Data(contentsOf:ProofScopeArchive.folder(folder).appendingPathComponent("Workspace.json"))}
    let before=try metadata(source)
    func check(_ folder:URL,_ project:ProfileProject)throws {
        guard let stored=try ProofScopeArchive.open(folder),let asset=stored.sides[0].asset,
              let id=project.revisions.first?.keptWork,let kept=ProjectFolders.package(in:folder,id:id),
              let recorded=try OpenWork.package(kept).record.proofPair,recorded.a.printID=="A1",recorded.b.printID=="B1",
              recorded.recordedPrint(forSide:0)==direct,recorded.recordedPrint(forSide:1)==tiff,
              stored.source.outputs?.choices(for:recorded,side:0,revision:.occurrence(project.id,file.id))==[direct],
              stored.source.outputs?.choices(for:recorded,side:0,revision:.occurrence(original.id,file.id))==[],
              stored.source.outputs?.choices(for:recorded,side:1,revision:.occurrence(external,file.id))==[tiff]
        else{throw WorkError("A proof copy lost its confirmed print IDs or pending output receipts.")}
        let saved=try stored.sides[0].verifiedCopy(asset,in:ProofScopeArchive.folder(folder))
        let other=try stored.sides[1].verifiedCopy(asset,in:ProofScopeArchive.folder(folder))
        let rows=[original.id,project.id,external].compactMap{id->CatalogProfile? in
            var row=ProfileCatalog.entry(printer,source:.project,origin:"Test",occurrence:file.id)
            row?.projectID=id;return row
        }
        let match=rows.filter(saved.matchesProof)
        guard match.count==1,match[0].revision(in:[original,project],location:{_,_ in printer})?.project.id==project.id,
              rows.filter(other.matchesProof).map(\.projectID)==[external] else{
            throw WorkError(folder.lastPathComponent+" matched the wrong project for a copied or external ICC occurrence.")
        }
    }
    try ProjectDuplicate.write(duplicate,original:original,source:source,folder:copy,imports:[(package,work)])
    let copied=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:copy.appendingPathComponent("project.json")))
    try check(copy,copied)
    guard let id=copied.revisions[0].keptWork,let item=ProjectFolders.package(in:copy,id:id) else{throw WorkError("Missing duplicate ICC package.")}
    let portable=try ProjectFolderExport(source:copy,name:copied.title,imports:[(item,try OpenWork.package(item).record)],targets:[],revisions:[(copied.revisions[0],printer)]){_,_ in
        try JSONEncoder().encode(copied)
    }.write(in:exports)
    _=try ProjectFolderExport.restore(portable,in:library,projectDirectory:restored)
    try check(restored,copied)
    guard try metadata(restored)==metadata(copy) else{throw WorkError("Backup changed the copied proof workspace.")}
    let prior=try existing.nativeRecord(in:to)
    try prior.write(to:to.appendingPathComponent("project.json"))
    let blank=ProofScopeArchive.Side(asset:nil,intent:.relative,bpc:false,paper:false)
    archive.sides=[blank,blank]
    archive.source = .init(asset:nil,crop:nil,pins:[],marks:[],selectedPin:nil,selectedMark:nil,assignedSRGB:false,framing:nil)
    try archive.write(to,owner:existing.id)
    let pristine=try metadata(to)
    let plan=ProjectAddition(work:original,existing:existing,from:source,to:to,stage:root.appendingPathComponent("Stage"),
                             keptRoot:root,before:prior,packages:[(package,work)],keepDestinationProof:false)
    let merged=try plan.publish()
    try check(to,merged.after)
    try merged.files.restore {}
    guard try metadata(to)==pristine,try metadata(source)==before,try Data(contentsOf:to.appendingPathComponent("project.json"))==prior else{
        throw WorkError("Undo changed the source or failed to restore the old destination proof.")
    }
}

private func verifyAdditionWorker(in root:URL)throws {
    let fm=FileManager.default,from=root.appendingPathComponent("Current"),to=root.appendingPathComponent("Existing")
    let record=to.appendingPathComponent("project.json"),stage=root.appendingPathComponent("Staging")
    var work=ProfileProject(id:UUID()),file=WorkFile(id:UUID(),path:"Dry sheet.ti3")
    let saved=ProfileProject(id:UUID(),name:"Proof stock")
    let original=OpenWork.ownedMember(file,from),copied=OpenWork.ownedMember(file,to)
    try fm.createDirectory(at:original.deletingLastPathComponent(),withIntermediateDirectories:true)
    try fm.createDirectory(at:to,withIntermediateDirectories:true)
    let data=Data("CTI3\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 10 20 30\nEND_DATA\n".utf8)
    try data.write(to:original)
    file.digest=try OpenWork.stream(original).digest
    work.extraReadings=[file];work.unfiled=true
    try work.nativeRecord(in:from).write(to:from.appendingPathComponent("project.json"))
    let before=try saved.nativeRecord(in:to)
    try before.write(to:record)
    let plan=ProjectAddition(work:work,existing:saved,from:from,to:to,stage:stage,keptRoot:root,before:before,packages:[],keepDestinationProof:false)
    let journal=TaskJournal("Adding Current Work")
    let result=try plan.publish(journal:journal)
    guard result.after.extraReadings==[file],result.files.verified==1,try Data(contentsOf:copied)==data,
          journal.view().tail.contains("Verified 1 of 1 file staged"),journal.view().active else{
        throw WorkError("Adding a reading completed before its copy was verified.")
    }
    enum Failure:Error {case registration}
    do{try plan.rollback(result.files,after:Failure.registration,journal:journal)}catch Failure.registration{}
    guard try Data(contentsOf:record)==before,try Data(contentsOf:original)==data,!fm.fileExists(atPath:copied.path),
          journal.view().tail.contains("Rolling back Add"),!fm.fileExists(atPath:stage.path) else{
        throw WorkError("A failed registration did not restore the destination and keep Current Work.")
    }
    let later=before+Data("\n".utf8)
    try later.write(to:record,options:.atomic)
    do{_=try plan.publish();throw WorkError("An outdated Add request replaced a newer project record.")}catch is ProjectMergeFiles.Conflict{}
    guard try Data(contentsOf:record)==later,!fm.fileExists(atPath:copied.path) else{throw WorkError("A stale request published partial files.")}
}

private func verifyMergedGenerators(in root:URL)throws {
    let fm=FileManager.default
    let from=root.appendingPathComponent("Current"),to=root.appendingPathComponent("Existing")
    let profiles=root.appendingPathComponent("Inputs"),prior=to.appendingPathComponent("Referenced files/Existing.mpp")
    let workRecord=from.appendingPathComponent("project.json"),destination=to.appendingPathComponent("project.json")
    try fm.createDirectory(at:prior.deletingLastPathComponent(),withIntermediateDirectories:true)
    let saved=ProfileProject(id:UUID(),name:"Destination")
    let before=try saved.nativeRecord(in:to)
    try before.write(to:destination)
    var work=ProfileProject(id:UUID(),unfiled:true)
    defer{LinkedTargetFolders.forget(work.id);LinkedTargetFolders.forget(saved.id)}
    func inventory(_ target:URL)throws {
        let items=try BundlePublication.manifest(target).filter{$0.key != "SHA256SUMS"}
        try Data(items.map{$0.value+"  "+$0.key}.joined(separator:"\n").utf8).write(to:target.appendingPathComponent("SHA256SUMS"))
    }
    for index in 0..<3 {
        let target=from.appendingPathComponent("Targets/Chart "+String(index))
        let model=profiles.appendingPathComponent(String(index%2)+"/Paper.mpp")
        try fm.createDirectory(at:target,withIntermediateDirectories:true)
        try fm.createDirectory(at:model.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("Model \(index%2)".utf8).write(to:model)
        if index==0 {try fm.copyItem(at:model,to:prior)}
        var recipe=PatchRecipes(values:["c":model.path])
        recipe.fileIdentities=["c":try ExternalInputIdentity.capture(model)]
        let preset=TargetPreset(fields:["width":"914.4"],menus:[:],rulerSpan:515,manualSpan:260,calibration:nil,
                                plannerTotal:48,validation:0,repeats:0,boundary:12,recipes:recipe)
        try JSONEncoder().encode(preset).write(to:target.appendingPathComponent("preset.json"))
        try Data("Shared layout".utf8).write(to:target.appendingPathComponent("Study.ti2"))
        try Data("Page \(index)".utf8).write(to:target.appendingPathComponent("Study.tif"))
        try inventory(target)
        work.targets.append(target)
    }
    work.activeTarget=try OpenWork.stream(work.targets[1].appendingPathComponent("Study.ti2")).digest
    work.activeGeneratedReference = .init(folderIndex:1,filename:"Study.ti2")
    try work.nativeRecord(in:from).write(to:workRecord)
    let shared=root.appendingPathComponent("Kept")
    let gather=try ProjectCollection(work,folder:from,legacy:shared)
    guard gather.count==2 else{throw WorkError("Collect missed or duplicated a generator recorded only in a target preset.")}
    try gather.commit(progress:Progress())
    try fm.moveItem(at:profiles,to:root.appendingPathComponent("Offline inputs"))
    guard try ProjectCollection(work,folder:from,legacy:shared).count==0 else{throw WorkError("Collect missed its retained generators.")}
    var duplicate=ProfileProject(id:UUID(),name:"Duplicate")
    defer{LinkedTargetFolders.forget(duplicate.id)}
    duplicate.targets=work.targets
    let copy=root.appendingPathComponent("Duplicate")
    try ProjectDuplicate.write(duplicate,original:work,source:from,folder:copy,imports:[])
    let restored=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:copy.appendingPathComponent("project.json")))
    guard restored.targets==work.targets,try TargetPreset.missingGeneratorInputs(for:restored.targets,in:copy).isEmpty else{
        throw WorkError("The duplicate linked its target but lost its generator after the original model went offline.")
    }
    let retained=try restored.targets.flatMap{try TargetPreset.generatorFiles(for:$0,in:copy).map{$0.0}}
    guard retained.count==3,Set(retained).count==2,retained.allSatisfy({ProjectFolderExport.regularMember($0,in:copy)}) else{
        throw WorkError("The duplicate kept another project's generator paths or duplicated a model.")
    }
    let plan=ProjectAddition(work:work,existing:saved,from:from,to:to,stage:root.appendingPathComponent("Stage"),
                             keptRoot:shared,before:before,packages:[],keepDestinationProof:false)
    let result=try plan.publish()
    let merged=try Data(contentsOf:destination)
    let offline=root.appendingPathComponent("Offline work")
    try fm.moveItem(at:from,to:offline)
    let models=try result.after.targets.flatMap{try TargetPreset.generatorFiles(for:$0,in:to).map{$0.0}}
    guard models.count==3,Set(models).count==2,models[0].isSameLocation(as:prior),models[0]==models[2],
          try Data(contentsOf:models[1])==Data("Model 1".utf8),result.after.activeGeneratedReference?.folderIndex==1 else{
        throw WorkError("Adding Current Work lost the selected print, picked a same-named profile or duplicated an existing copy.")
    }
    let selected=result.after.targets[1],page=selected.appendingPathComponent("Study.tif")
    let sums=selected.appendingPathComponent("SHA256SUMS"),original=try Data(contentsOf:sums)
    var candidate=result.after
    try candidate.locateNativeInputs(from:merged,in:to)
    try Data("Different page".utf8).write(to:page)
    try inventory(selected)
    guard (try? candidate.locateNativeInputs(from:merged,in:to))==nil else{throw WorkError("Add omitted the selected target’s original page inventory.")}
    try Data("Page 1".utf8).write(to:page)
    try original.write(to:sums)
    let later=models[1].deletingLastPathComponent().appendingPathComponent("Other.txt")
    try Data("Keep".utf8).write(to:later)
    try result.files.restore{try fm.moveItem(at:offline,to:from)}
    guard try Data(contentsOf:destination)==before,!fm.fileExists(atPath:models[1].path),try Data(contentsOf:later)==Data("Keep".utf8),
          try Data(contentsOf:prior)==Data("Model 0".utf8),try TargetPreset.missingGeneratorInputs(for:work.targets,in:from).isEmpty else{
        throw WorkError("Undo Add removed existing inputs or left a copied generator behind.")
    }
    print("Verified Collect and Add with shared generator inputs, same-name profiles, disconnected sources, changed page inventory and Undo.")
}

/// A fixed mix keeps its patches, so its preconditioning profile is useful but not required
private func verifyFixedMixGenerators(in root:URL)throws {
    let fm=FileManager.default,exports=root.appendingPathComponent("Exports")
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Fixed patch mix · "+reason)}}
    try fm.createDirectory(at:exports,withIntermediateDirectories:true)
    func add(fixed:Bool,available:Bool)throws->(ProfileProject,URL) {
        let base=root.appendingPathComponent("\(fixed) \(available)")
        let from=base.appendingPathComponent("Current"),to=base.appendingPathComponent("Existing"),target=from.appendingPathComponent("Targets/Chart")
        let model=from.appendingPathComponent("Referenced files/Kept/Paper.icc")
        for folder in [target,to,model.deletingLastPathComponent()] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
        try Data("model".utf8).write(to:model)
        var recipe=PatchRecipes(values:["c":model.path])
        recipe.fileIdentities=["c":try ExternalInputIdentity.capture(model)]
        if fixed {recipe.sources=PatchSources(items:[],generated:[PatchSourceRow(rgb:[0,0,0])],generatedCounts:[1])}
        let preset=TargetPreset(fields:[:],menus:[:],rulerSpan:0,manualSpan:0,calibration:nil,plannerTotal:1,validation:0,repeats:0,boundary:0,recipes:recipe)
        try JSONEncoder().encode(preset).write(to:target.appendingPathComponent("preset.json"))
        try Data("chart".utf8).write(to:target.appendingPathComponent("Study.ti2"));try Data("page".utf8).write(to:target.appendingPathComponent("Study.tif"))
        let sums=try BundlePublication.manifest(target).map{$0.value+"  "+$0.key}.joined(separator:"\n")
        try Data(sums.utf8).write(to:target.appendingPathComponent("SHA256SUMS"))
        var work=ProfileProject(id:UUID(),unfiled:true)
        work.targets=[target]
        try work.nativeRecord(in:from).write(to:from.appendingPathComponent("project.json"))
        let saved=ProfileProject(id:UUID(),name:"Destination"),before=try saved.nativeRecord(in:to)
        try before.write(to:to.appendingPathComponent("project.json"))
        if !available {try fm.removeItem(at:model)}
        let result=try ProjectAddition(work:work,existing:saved,from:from,to:to,stage:base.appendingPathComponent("Stage"),
                                       keptRoot:base.appendingPathComponent("Kept"),before:before,packages:[],keepDestinationProof:false).publish()
        try fm.moveItem(at:from,to:base.appendingPathComponent("Trash"))
        LinkedTargetFolders.forget(work.id)
        return (result.after,to)
    }
    for available in [true,false] {
        let (project,folder)=try add(fixed:true,available:available)
        defer{LinkedTargetFolders.forget(project.id)}
        let files=try TargetPreset.generatorFiles(for:project.targets[0],in:folder).map{$0.0}
        try check(files.count==(available ? 1:0) && files.allSatisfy{ProjectFolderExport.regularMember($0,in:folder)},"Add kept the wrong profiles")
        try check(try TargetPreset.missingGeneratorInputs(for:project.targets,in:folder).isEmpty,"an optional profile was reported missing")
        let portable=try ProjectFolderExport(source:folder,name:"\(available)",imports:[],targets:project.targets,revisions:[]){targets,_ in
            var copy=project;copy.targets=targets;return try JSONEncoder().encode(copy)
        }.write(in:exports)
        try check(try BundlePublication.manifest(portable).keys.contains{$0.hasSuffix("/Paper.icc")}==available,"the export has the wrong profiles")
        let restored=root.appendingPathComponent("Restored \(available)")
        _=try ProjectImportPlan(portable).copy(to:restored,filingAs:nil,recoverIncompleteChecks:false)
    }
    try check((try? add(fixed:false,available:false))==nil,"a recipe that still needs its profile was added without it")
    print("Verified Add and export of a fixed patch mix with and without its preconditioning profile.")
}

/// Moving a library to another drive can leave symbolic links on the paths the app has saved
private func verifyLinkedAddition(in root:URL)throws {
    let fm=FileManager.default,drive=root.appendingPathComponent("Drive"),alias=root.appendingPathComponent("Library")
    let from=root.appendingPathComponent("Current"),to=alias.appendingPathComponent("Existing"),keptID=UUID()
    let shared=drive.appendingPathComponent("Kept"),package=shared.appendingPathComponent(keptID.uuidString+".lightpresswork")
    try fm.createDirectory(at:drive.appendingPathComponent("Existing"),withIntermediateDirectories:true)
    try fm.createSymbolicLink(at:alias,withDestinationURL:drive)
    let text=Data("CTI3\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nSAMPLE_ID RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 10 20 30\nEND_DATA\n".utf8)
    var file=WorkFile(id:UUID(),path:"Dry sheet.ti3",verificationOnly:true),archived=WorkFile(id:UUID(),path:"Earlier.ti3")
    for url in [OpenWork.ownedMember(file,from),OpenWork.ownedMember(archived,package)] {
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true);try text.write(to:url)
    }
    file.digest=try OpenWork.stream(OpenWork.ownedMember(file,from)).digest;archived.digest=file.digest
    let both=UUID().uuidString
    var work=ProfileProject(id:UUID(),unfiled:true),saved=ProfileProject(id:UUID(),name:"Proof stock")
    work.extraReadings=[file];work.verificationFitApprovals=[file.id.uuidString:file.digest!,both:"work"]
    saved.verificationFitApprovals=[both:"saved"]
    try work.nativeRecord(in:from).write(to:from.appendingPathComponent("project.json"))
    let record=to.appendingPathComponent("project.json"),before=try saved.nativeRecord(in:to)
    try before.write(to:record)
    let manifest=package.appendingPathComponent("work.json"),kept=WorkRecord(name:"Earlier",files:[archived],project:work.id)
    let original=try JSONEncoder().encode(kept)
    try original.write(to:manifest)
    let plan=ProjectAddition(work:work,existing:saved,from:from,to:to,stage:root.appendingPathComponent("Stage"),
                             keptRoot:alias.appendingPathComponent("Kept"),before:before,packages:[(package,kept)],keepDestinationProof:false)
    let result=try plan.publish()
    guard try Data(contentsOf:OpenWork.ownedMember(file,to))==text else{throw WorkError("Add couldn’t reach a project through a linked folder.")}
    guard try OpenWork.package(package).record.project==saved.id else{throw WorkError("Add left an older shared import with Current Work.")}
    guard result.after.verificationFitApprovals==[file.id.uuidString:file.digest!,both:"saved"] else{
        throw WorkError("Add lost Allow in Build or replaced the project’s own choice.")
    }
    enum Failure:Error {case registration}
    do{try plan.rollback(result.files,after:Failure.registration,journal:nil)}catch Failure.registration{}
    guard try Data(contentsOf:record)==before,try Data(contentsOf:manifest)==original,try Data(contentsOf:OpenWork.ownedMember(file,from))==text,
          try fm.contentsOfDirectory(atPath:to.path)==["project.json"] else{
        throw WorkError("Undo through a linked folder changed an original or left empty folders.")
    }
    let outside=root.appendingPathComponent("Outside"),staged=root.appendingPathComponent("Staged.ti3")
    try fm.createDirectory(at:outside.appendingPathComponent("Nested"),withIntermediateDirectories:true)
    try fm.createSymbolicLink(at:to.appendingPathComponent("Readings"),withDestinationURL:outside)
    try text.write(to:staged)
    var changes=ProjectMergeFiles(folder:to)
    for path in ["Readings/Scan.ti3","Readings/Nested/Scan.ti3","Readings/New/Scan.ti3"] {
        guard (try? changes.publish(staged,at:to.appendingPathComponent(path)))==nil,try Data(contentsOf:staged)==text,
              try fm.subpathsOfDirectory(atPath:outside.path)==["Nested"] else{throw WorkError("Add followed a link out of the project at "+path+".")}
    }
}

func verifyProjectMergeSafety(in root:URL)throws {
    try verifyLinkedAddition(in:root.appendingPathComponent("Linked library"))
    try verifyCopiedProofOwnership(in:root.appendingPathComponent("Proof ownership"))
    try verifyMergedGenerators(in:root.appendingPathComponent("Target generators"))
    try verifyFixedMixGenerators(in:root.appendingPathComponent("Fixed mixes"))
    try verifyAdditionWorker(in:root.appendingPathComponent("Worker"))
    let ids=["4BCF5A3B-9000-4000-8000-000000000001","4BCF5A3B-A000-4000-8000-000000000001"]
    let date=Date(timeIntervalSince1970:10)
    let twins=ids.map{ProfileProject(id:UUID(uuidString:$0)!,name:"Fine art",modified:date)}
    for inList in [true,false] {
        let titles=twins.map{$0.choiceTitle(among:twins,inList:inList){_ in "Matte"}}
        guard titles[0].hasSuffix("4BCF5A3B-9"),titles[1].hasSuffix("4BCF5A3B-A") else{
            throw WorkError("Same-name projects with the same time and settings need distinct names.")
        }
    }
    guard twins[0].choiceTitle(among:twins,detail:{$0==twins[0].id ? "Matte":"Gloss"})=="Fine art · Matte",
          twins[0].choiceTitle(among:[twins[0]],detail:{_ in nil})=="Fine art" else{
        throw WorkError("The project title lost its distinguishing setting or gained an unnecessary ID.")
    }
    let fm=FileManager.default
    let project=root.appendingPathComponent("Project"),record=project.appendingPathComponent("project.json")
    try fm.createDirectory(at:project,withIntermediateDirectories:true)
    let saved=Data("before".utf8),merged=Data("merged".utf8),later=Data("later".utf8)
    let package=root.appendingPathComponent("work.json")
    for file in [record,package] {try saved.write(to:file)}
    var changes=ProjectMergeFiles(folder:project)
    try changes.replace(package,expected:saved,with:merged)
    try changes.replace(record,expected:saved,with:merged)
    for file in [record,package] {
        try later.write(to:file)
        do{
            try changes.restore{}
            throw WorkError("Undo overwrote a later edit to "+file.lastPathComponent)
        }catch is ProjectMergeFiles.Conflict{}
        let other=file==record ? package:record
        guard try Data(contentsOf:file)==later,try Data(contentsOf:other)==merged else{throw WorkError("Undo partially restored a conflicting merge.")}
        try merged.write(to:file)
    }
    enum Failure:Error {case unavailable}
    do{
        try changes.restore{throw Failure.unavailable}
        throw WorkError("Undo ignored a failed folder restore.")
    }catch Failure.unavailable{}
    guard try Data(contentsOf:record)==merged,try Data(contentsOf:package)==merged else{throw WorkError("Undo left mixed project versions.")}
    let staging=root.appendingPathComponent("Staging"),parent=project.appendingPathComponent("Spot checks")
    try fm.createDirectory(at:staging,withIntermediateDirectories:true)
    try saved.write(to:staging.appendingPathComponent("added.csv"))
    try changes.publish(staging.appendingPathComponent("added.csv"),at:parent.appendingPathComponent("added.csv"))
    try later.write(to:parent.appendingPathComponent("later.csv"))
    var viewed=twins[0]
    viewed.modified=Date();viewed.resumeTool=workflowTools[5]
    viewed.rememberInputs(ProjectMeasurements(target:nil),for:5)
    guard viewed.toolInputs?[5] != nil,viewed.retainsMergeUndo(from:twins[0]) else{
        throw WorkError("Opening Build expired Undo Add to Project.")
    }
    let reading=UUID().uuidString,job=PrintJobSnapshot(id:UUID(),printed:date,targetSHA256:"chart",name:"Matte",condition:[:],pages:[],inspection:"")
    var assigned=viewed,confirmed=viewed,printed=viewed,completed=viewed
    assigned.readingTargets=[reading:"chart"];confirmed.confirmedPrints=[reading:job.id]
    printed.printJobs=[job];completed.completed=true
    guard [assigned,confirmed,printed,completed].allSatisfy({!$0.retainsMergeUndo(from:twins[0])}) else{
        throw WorkError("Undo Add to Project would overwrite changes after navigation.")
    }
    let navigation=try JSONEncoder().encode(viewed)
    try navigation.write(to:record,options:.atomic)
    changes.acceptNavigationSave(record,data:navigation)
    try changes.restore{}
    guard try Data(contentsOf:record)==saved,try Data(contentsOf:package)==saved,
          try fm.contentsOfDirectory(atPath:parent.path)==["later.csv"],
          try Data(contentsOf:parent.appendingPathComponent("later.csv"))==later else{throw WorkError("Undo lost a later file or left an added one.")}
    func rejectEditedManifest(_ manifest:URL,asset:URL,in journal:ProjectMergeFiles)throws {
        let original=try Data(contentsOf:manifest),payload=try Data(contentsOf:asset)
        let revision=original+Data("\n".utf8)
        try revision.write(to:manifest,options:.atomic)
        var moved=false
        let result=Result{try journal.restore{moved=true}}
        guard case .failure(_ as ProjectMergeFiles.Conflict)=result,!moved,
              try Data(contentsOf:manifest)==revision,try Data(contentsOf:asset)==payload else{
            throw WorkError("Undo detached files from a newer "+manifest.lastPathComponent+".")
        }
        try original.write(to:manifest,options:.atomic)
    }
    let importUnit=staging.appendingPathComponent("Reading.lightpresswork"),retained=project.appendingPathComponent("Reading.lightpresswork")
    try fm.createDirectory(at:importUnit,withIntermediateDirectories:true)
    try saved.write(to:importUnit.appendingPathComponent("capture.ti3"))
    try merged.write(to:importUnit.appendingPathComponent("work.json"))
    var readings=ProjectMergeFiles(folder:project)
    let log=TaskJournal("Add to Project")
    try readings.publish(importUnit,at:retained,journal:log)
    guard readings.verified==2,log.view().tail.contains("Staged 2 files"),log.view().tail.contains("Verified 2 of 2 files") else{
        throw WorkError("Staging and checking an added reading must count files, excluding directories.")
    }
    try readings.replace(record,expected:saved,with:merged)
    try rejectEditedManifest(retained.appendingPathComponent("work.json"),asset:retained.appendingPathComponent("capture.ti3"),in:readings)
    guard try Data(contentsOf:record)==merged else{throw WorkError("A changed reading package partially restored the project.")}
    try readings.restore(journal:log){}
    guard log.view().tail.contains("Removed 2 of 2 files") else{throw WorkError("Undo did not report the number of verified additions it removed.")}
    let work=root.appendingPathComponent("Current Work")
    let point=ProofPoint(x:7,y:11)
    let source=ProofScopeArchive.Source(asset:nil,crop:nil,pins:[point],marks:[],selectedPin:0,selectedMark:nil,assignedSRGB:false,framing:nil)
    let side=ProofScopeArchive.Side(asset:nil,intent:.relative,bpc:true,paper:false)
    var archive=ProofScopeArchive(version:1,source:source,artwork:nil,ramps:nil,sides:[side,side],presentation:.init(),view:0,tool:"pan",overlay:nil)
    try archive.write(work)
    let attachments=ProofScopeArchive.folder(work).appendingPathComponent("Assets")
    try fm.createDirectory(at:attachments,withIntermediateDirectories:true)
    try saved.write(to:attachments.appendingPathComponent("image notes.txt"))
    guard let first=try ProjectMergeFiles.stageProof(from:work,to:project,staging:staging,keepDestination:false) else{throw WorkError("Missing staged proof.")}
    var proofFiles=ProjectMergeFiles(folder:project)
    try proofFiles.publishProof(first)
    try rejectEditedManifest(ProofScopeArchive.folder(project).appendingPathComponent("Workspace.json"),
                             asset:ProofScopeArchive.folder(project).appendingPathComponent("Assets/image notes.txt"),in:proofFiles)
    guard try ProofScopeArchive.open(project)?.source.pins==[point],ProjectMergeFiles.proofConflict(from:work,to:project) else{throw WorkError("The proof lost its pin.")}
    let refused=Result{try ProjectMergeFiles.stageProof(from:work,to:project,staging:staging,keepDestination:false)}
    guard case .failure=refused,try ProjectMergeFiles.stageProof(from:work,to:project,staging:staging,keepDestination:true)==nil else{throw WorkError("A proof was replaced without approval.")}
    try proofFiles.restore{}
    guard try ProofScopeArchive.open(project)==nil,try ProofScopeArchive.open(work)?.source.pins==[point] else{throw WorkError("Restoring proof work did not restore the source.")}
    let blank=ProofScopeArchive.Source(asset:nil,crop:nil,pins:[],marks:[],selectedPin:nil,selectedMark:nil,assignedSRGB:false,framing:nil)
    var pristine=ProofScopeArchive(version:1,source:blank,artwork:nil,ramps:nil,sides:[side,side],presentation:.init(),view:0,tool:"pan",overlay:nil)
    try pristine.write(project)
    let proofFolder=ProofScopeArchive.folder(project),workspace=proofFolder.appendingPathComponent("Workspace.json")
    let before=try Data(contentsOf:workspace)
    guard !ProjectMergeFiles.proofConflict(from:project,to:work),
          try ProjectMergeFiles.stageProof(from:project,to:work,staging:staging,keepDestination:false)==nil,
          !ProjectMergeFiles.proofConflict(from:work,to:project),
          let replacement=try ProjectMergeFiles.stageProof(from:work,to:project,staging:staging,keepDestination:false)
    else{throw WorkError("A pristine proof workspace was treated as an existing proof.")}
    var transfer=ProjectMergeFiles(folder:project)
    let edited=before+Data("\n".utf8)
    try edited.write(to:workspace)
    let changedDefaults=Result{try transfer.publishProof(replacement)}
    guard case .failure=changedDefaults,try Data(contentsOf:workspace)==edited else{
        throw WorkError("Proof publication replaced viewing preferences changed after confirmation.")
    }
    try later.write(to:workspace)
    let changed=Result{try transfer.publishProof(replacement)}
    guard case .failure=changed,ProjectMergeFiles.proofConflict(from:work,to:project),try Data(contentsOf:workspace)==later else{
        throw WorkError("A changed or unreadable workspace was overwritten.")
    }
    try before.write(to:workspace)
    try transfer.publishProof(replacement)
    guard transfer.changedProof,try ProofScopeArchive.open(project)?.source.pins==[point],
          try Data(contentsOf:proofFolder.appendingPathComponent("Assets/image notes.txt"))==saved else{
        throw WorkError("The proof or its files did not replace the untouched defaults.")
    }
    try transfer.restore{}
    guard try Data(contentsOf:workspace)==before,try fm.contentsOfDirectory(atPath:proofFolder.path)==["Workspace.json"] else{
        throw WorkError("Undo did not restore the original proof settings and folder.")
    }
    // Finder adds .DS_Store to folders the user has opened
    let finder=Data("Finder".utf8),view=proofFolder.appendingPathComponent(".DS_Store")
    try saved.write(to:ProofScopeArchive.folder(work).appendingPathComponent(".DS_Store"))
    try finder.write(to:view)
    for settings in [["Workspace.json"],[]] {
        if settings.isEmpty {try fm.removeItem(at:workspace)}
        guard !ProjectMergeFiles.proofConflict(from:work,to:project),
              let next=try ProjectMergeFiles.stageProof(from:work,to:project,staging:root.appendingPathComponent("Finder \(settings.count)"),keepDestination:false) else{
            throw WorkError("Finder’s .DS_Store counted as a saved proof.")
        }
        var added=ProjectMergeFiles(folder:project)
        try added.publishProof(next)
        guard try ProofScopeArchive.open(project)?.source.pins==[point],try Data(contentsOf:view)==finder else{throw WorkError("Adding a proof beside .DS_Store lost the proof.")}
        try added.restore{}
        guard try Set(fm.contentsOfDirectory(atPath:proofFolder.path))==Set(settings+[".DS_Store"]) else{throw WorkError("Undo left part of a proof beside .DS_Store.")}
    }
    try before.write(to:workspace)
    try later.write(to:proofFolder.appendingPathComponent("operator notes.txt"))
    guard ProjectMergeFiles.proofConflict(from:work,to:project) else{throw WorkError("A proof folder containing other files was treated as empty.")}
    let places=WorkspaceLocations(legacy:root,defaults:appPreferences)
    let sample=ProfileProject(id:UUID(),name:"Draft"),rename=TaskJournal("Renaming Draft")
    let prior=root.appendingPathComponent("Draft")
    try fm.createDirectory(at:prior,withIntermediateDirectories:true)
    try sample.nativeRecord(in:prior).write(to:prior.appendingPathComponent("project.json"))
    places.remember(prior,for:sample.id)
    defer{places.forget(sample.id)}
    let renamed=try places.rename(sample.id,to:"Cotton",journal:rename)
    guard renamed.name=="Cotton",try places.workingProject(sample.id)==renamed,
          rename.view().tail.contains("Renaming the folder"),rename.view().phase.contains("Saving “Cotton”") else{
        throw WorkError("A project rename did not report its folder and saved record together.")
    }
    let parentID=UUID(),childID=UUID()
    places.remember(project,for:parentID)
    places.remember(project.appendingPathComponent("Offline"),for:childID)
    defer{places.mark(childID,trashed:false);places.forget(childID);places.forget(parentID)}
    places.mark(childID,trashed:true)
    guard places.nestedProjects(in:project,excluding:parentID).count==1,
          places.nestedProjects(in:root.appendingPathComponent("Pro"),excluding:nil).isEmpty else{throw WorkError("An offline nested project was not protected.")}
    print("Verified nested projects, proof merge and conflicts, interrupted restoration and later files.")
}
