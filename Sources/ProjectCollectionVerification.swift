import Foundation

func verifyProjectFiles(in root:URL)throws {
    try verifyStorageSafety(in:root.appendingPathComponent("Project safety"))
    try verifyCollectionRollback(in:root.appendingPathComponent("Rollback"))
    try verifyCollectionInventory(in:root.appendingPathComponent("Unresolved records"))
    try verifyInternalLinksOnTransfer(in:root.appendingPathComponent("Transfer"))
    let root=root.resolvingSymlinksInPath().standardizedFileURL
    let fm=FileManager.default,first=root.appendingPathComponent("Studio"),second=root.appendingPathComponent("Another studio")
    let locations=WorkspaceLocations(legacy:root.appendingPathComponent("Legacy"),defaults:appPreferences)
    for folder in [first,second] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    try locations.choose(first)
    var p=ProfileProject(id:UUID(),name:"Baryta")
    try locations.prepare(p)
    let folder=locations.directory(p.id),source=root.appendingPathComponent("Chart")
    try fm.createDirectory(at:source,withIntermediateDirectories:true)
    try Data("printable".utf8).write(to:source.appendingPathComponent("Sheet.tif"))
    let input=root.appendingPathComponent("Printer.cal")
    try Data("calibration".utf8).write(to:input)
    var recipes=PatchRecipes()
    recipes.values["C"]=input.path;recipes.fileIdentities=["C":try ExternalInputIdentity.capture(input)]
    p.recipes=recipes;p.targets=[source]
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let metadata=folder.appendingPathComponent("project.json")
    try JSONEncoder().encode(p).write(to:metadata)
    locations.remember(folder,for:p.id)
    try locations.choose(second)
    let current=ProfileProject(id:UUID(),unfiled:true)
    try locations.prepare(current)
    guard locations.directory(p.id).standardizedFileURL.path==folder.standardizedFileURL.path,folder.lastPathComponent.contains("Baryta") else{
        throw WorkError("Changing the working folder moved the existing project to "+locations.directory(p.id).path+".")
    }
    let proposed=locations.directory(current.id)
    guard proposed.deletingLastPathComponent().standardizedFileURL.path==second.standardizedFileURL.path,
          proposed.lastPathComponent.hasPrefix("Current Work") else{throw WorkError("Current Work uses "+proposed.path+" instead of "+second.path+".")}
    let plan=try ProjectCollection(p,folder:folder,legacy:root.appendingPathComponent("Kept"))
    guard plan.count==2 else{throw WorkError("Collection missed a chart or a design input.")}
    let cancel=Progress();cancel.cancel()
    do {try plan.commit(progress:cancel);throw WorkError("Collection ignored cancellation.")}
    catch is FileOperationCancelled {}
    guard try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:metadata))==p else{throw WorkError("A canceled collection changed the project.")}
    try plan.commit(progress:Progress())
    let after=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:metadata))
    guard after.targets[0].path.hasPrefix(folder.path+"/Targets/"),
          try BundlePublication.manifest(after.targets[0])==BundlePublication.manifest(source),
          let path=after.recipes?.values["C"],path.hasPrefix(folder.path+"/Referenced files/"),
          fm.contentsEqual(atPath:path,andPath:input.path),try ProjectCollection(after,folder:folder,legacy:root.appendingPathComponent("Kept")).count==0 else{
        throw WorkError("Collecting project files lost an input or left a duplicate.")
    }
    let external=root.appendingPathComponent("New chart"),moved=root.appendingPathComponent("Renamed chart")
    try fm.createDirectory(at:external,withIntermediateDirectories:true)
    let page="New sheet.tif"
    try Data("one printable page".utf8).write(to:external.appendingPathComponent(page))
    let hash=try OpenWork.stream(external.appendingPathComponent(page)).digest
    try Data((hash+"  "+page+"\n").utf8).write(to:external.appendingPathComponent("SHA256SUMS"))
    try Data("other work".utf8).write(to:external.appendingPathComponent("Unrelated.tif"))
    var mixed=after
    mixed.targets.append(external)
    LinkedTargetFolders.remember(mixed)
    try fm.moveItem(at:external,to:moved)
    let package=folder.appendingPathComponent("Validation/"+UUID().uuidString+".lightpresswork")
    let legacyID=UUID(),legacy=root.appendingPathComponent("Kept/"+legacyID.uuidString+".lightpresswork")
    func link(_ input:URL,in package:URL)throws->WorkFile {
        let file=WorkFile(id:UUID(),path:input.lastPathComponent,digest:try OpenWork.stream(input).digest)
        try LinkedAsset.install(input,id:file.id,digest:file.digest,at:OpenWork.ownedMember(file,package))
        return file
    }
    let own=try link(after.targets[0].appendingPathComponent("Sheet.tif"),in:package)
    let shared=try link(moved.appendingPathComponent(page),in:package)
    try JSONEncoder().encode(WorkRecord(name:"Project",files:[own,shared],project:p.id)).write(to:package.appendingPathComponent("work.json"))
    let other=try link(moved.appendingPathComponent(page),in:legacy)
    var profile=WorkFile(id:UUID(),path:"Old.icc")
    let prior=OpenWork.ownedMember(profile,legacy)
    try fm.createDirectory(at:prior.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data("saved profile".utf8).write(to:prior)
    profile.digest=try OpenWork.stream(prior).digest
    let old=WorkRecord(name:"Saved work",files:[profile,other],project:p.id)
    let manifest=legacy.appendingPathComponent("work.json"),saved=try JSONEncoder().encode(old)
    try saved.write(to:manifest)
    mixed.revisions=[ProjectRevision(id:UUID(),name:profile.name,added:Date(),keptWork:legacyID,occurrence:profile.id,importedSHA256:profile.digest)]
    try JSONEncoder().encode(mixed).write(to:metadata)
    let gather=try ProjectCollection(mixed,folder:folder,legacy:legacy.deletingLastPathComponent())
    try (saved+Data("\n".utf8)).write(to:manifest,options:.atomic)
    guard (try? gather.commit(progress:Progress()))==nil,ProjectFolders.package(in:folder,id:legacyID)==nil,
          LinkedAsset.id(at:OpenWork.ownedMember(shared,package))==shared.id else{throw WorkError("A changed import left a partial collection.")}
    try saved.write(to:manifest,options:.atomic)
    let progress=Progress(),journal=TaskJournal("Collect")
    try gather.commit(progress:progress,journal:journal)
    let event=journal.view()
    guard progress.totalUnitCount>Int64(gather.count),progress.totalUnitCount==progress.completedUnitCount,!progress.isCancellable,
          event.tail.contains("Verifying file "),event.tail.contains("Replacing link "),event.tail.contains("Updating import "),
          event.active,event.phase=="Saving the project record" else{throw WorkError("Collection reported unique paths instead of actual files or lost a publication phase.")}
    let result=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:metadata))
    let target=result.targets[1],collected=target.appendingPathComponent(page)
    try fm.removeItem(at:moved)
    guard let restored=ProjectFolders.package(in:folder,id:legacyID),
          try OpenWork.package(legacy).record.files.isEmpty,try OpenWork.stream(prior).digest==profile.digest,
          try OpenWork.stream(OpenWork.ownedMember(profile,restored)).digest==profile.digest,
          !fm.fileExists(atPath:target.appendingPathComponent("Unrelated.tif").path),
          let stamp=LinkedAsset.Stamp(collected),stamp==LinkedAsset.Stamp(OpenWork.ownedMember(shared,package)),
          stamp==LinkedAsset.Stamp(OpenWork.ownedMember(other,restored)),
          LinkedAsset.id(at:OpenWork.ownedMember(own,package))==own.id,
          try ProjectCollection(result,folder:folder,legacy:legacy.deletingLastPathComponent()).count==0 else{
        throw WorkError("Repeated collection lost or copied a shared file.")
    }
    try fm.removeItem(at:collected)
    guard (try? ProjectCollection(result,folder:folder,legacy:legacy.deletingLastPathComponent()))==nil else{throw WorkError("Collection missed a missing target page.")}
    print("Verified working folders, Current Work, cancellation, moved targets, legacy imports, rollback, shared pages and repeated collection.")
}

private func verifyCollectionInventory(in root:URL)throws {
    let fm=FileManager.default,folder=root.appendingPathComponent("Studio"),legacy=root.appendingPathComponent("Kept")
    var project=ProfileProject(id:UUID(),name:"Ink")
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let metadata=folder.appendingPathComponent("project.json")
    try project.nativeRecord(in:folder).write(to:metadata)
    func inventory()throws->ProjectCollection {try ProjectCollection(project,folder:folder,legacy:legacy)}
    guard try inventory().count==0 else{throw WorkError("An empty inventory requires no copies.")}
    let id=UUID(),name=id.uuidString+".lightpresswork"
    for base in [legacy,folder.appendingPathComponent("Readings")] {
        let package=base.appendingPathComponent(name),manifest=package.appendingPathComponent("work.json")
        try fm.createDirectory(at:package,withIntermediateDirectories:true)
        try Data("incomplete".utf8).write(to:manifest)
        do {_=try inventory();throw WorkError("The inventory concealed a damaged package.")}
        catch let error as WorkError where error.message.contains(manifest.path) {}
        try fm.removeItem(at:package)
    }
    let saved=folder.appendingPathComponent("Targets/"+UUID().uuidString+".lightpresswork")
    var files=[WorkFile]()
    for (file,text) in [("Study.ti2","reference"),("patch-roles.csv","sample_id,role,chart\n1,validation,Study\n")] {
        var member=WorkFile(id:UUID(),path:file)
        let url=OpenWork.ownedMember(member,saved)
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(text.utf8).write(to:url)
        member.digest=try OpenWork.stream(url).digest;files.append(member)
    }
    let recovered=WorkRecord(name:"Saved",files:files,project:project.id)
    let manifest=saved.appendingPathComponent("work.json"),bytes=try JSONEncoder().encode(recovered)
    var damaged=try JSONSerialization.jsonObject(with:bytes) as! [String:Any]
    var entries=damaged["files"] as! [[String:Any]]
    entries[1]["id"]=nil;damaged["files"]=entries
    let incomplete=try JSONSerialization.data(withJSONObject:damaged)
    try incomplete.write(to:manifest)
    let checks:[()throws->Void]=[{_=try OpenWork.package(saved)},{_=try inventory()}]
    for action in checks {
        do {try action();throw WorkError("An import with a missing file ID was accepted.")}
        catch let error as WorkError where error.message.contains(manifest.path) && error.message.contains("files[1].id") {}
    }
    guard try Data(contentsOf:manifest)==incomplete else{throw WorkError("Reviewing a damaged import changed its record.")}
    var mismatch=recovered
    mismatch.files[0].digest=String(repeating:"0",count:64)
    try JSONEncoder().encode(mismatch).write(to:manifest)
    do {_=try OpenWork.package(saved);throw WorkError("An altered target was accepted.")}
    catch let error as WorkError where error.message.contains(saved.path) && error.message.contains("Study.ti2") && error.message.contains("Restore") {}
    try bytes.write(to:manifest)
    print("Verified import and collection errors name the failed record, nested field or changed file, and preserve the original.")
    guard try OpenWork.package(saved).record.files.first?.dependencies?.contains(files[1].id)==true,
          try inventory().count==0 else{throw WorkError("Inferred legacy role links were mistaken for a changed inventory.")}
    project.revisions=[ProjectRevision(id:UUID(),name:"Paper.icc",added:Date(),keptWork:id)]
    try project.nativeRecord(in:folder).write(to:metadata)
    do {_=try inventory();throw WorkError("An absent ICC revision produced a complete inventory.")}
    catch let error as WorkError where error.message.contains(name) && error.message.contains("Paper.icc") && error.message.contains("Profiles") {}
    let local=folder.appendingPathComponent("Profiles/"+name)
    try fm.createDirectory(at:local,withIntermediateDirectories:true)
    try JSONEncoder().encode(WorkRecord(name:"Empty",project:project.id)).write(to:local.appendingPathComponent("work.json"))
    do {_=try inventory();throw WorkError("An empty ICC revision produced a complete inventory.")}
    catch let error as WorkError where error.message.contains(local.path) && !error.message.contains(legacy.path) {}
    project.revisions=[ProjectRevision(id:id,name:"Loose.icc",added:Date())]
    try project.nativeRecord(in:folder).write(to:metadata)
    let loose=folder.appendingPathComponent("Revisions/"+id.uuidString+"/Loose.icc")
    do {_=try inventory();throw WorkError("A missing loose ICC revision produced a complete inventory.")}
    catch let error as WorkError where error.message.contains(loose.path) {}
    print("Verified empty, damaged legacy and local inventories and exact paths for missing and unreadable ICC revisions.")
}

private func verifyCollectionRollback(in root:URL)throws {
    let fm=FileManager.default,folder=root.appendingPathComponent("Project")
    let project=ProfileProject(id:UUID(),name:"Paper")
    let metadata=folder.appendingPathComponent("project.json")
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    try project.nativeRecord(in:folder).write(to:metadata)
    var originals=[String:Data]()
    for index in 1...2 {
        let package=root.appendingPathComponent("Kept/"+UUID().uuidString+".lightpresswork")
        let data=Data("input \(index)".utf8)
        var file=WorkFile(id:UUID(),path:"Notes.txt")
        let source=OpenWork.ownedMember(file,package)
        try fm.createDirectory(at:source.deletingLastPathComponent(),withIntermediateDirectories:true)
        try data.write(to:source)
        file.digest=try OpenWork.stream(source).digest
        let record=WorkRecord(name:"Import \(index)",files:[file],project:project.id)
        let bytes=try JSONEncoder().encode(record),manifest=package.appendingPathComponent("work.json")
        try bytes.write(to:manifest)
        originals[manifest.resolvingSymlinksInPath().path]=bytes
    }
    let gather=try ProjectCollection(project,folder:folder,legacy:root.appendingPathComponent("Kept"))
    var failed:String?,attempts=[String]()
    do {
        try gather.commit(progress:Progress()){data,url in
            if url.lastPathComponent=="project.json" {throw WorkError("project write failed")}
            if data==originals[url.path] {
                attempts.append(url.path)
                if failed==nil {failed=url.path;throw WorkError("rollback write failed")}
            }
            try data.write(to:url,options:.atomic)
        }
        throw WorkError("The failed project write was reported as a successful collection.")
    }catch {
        guard let failed,attempts.count==2,error.localizedDescription.contains("project write failed"),
              error.localizedDescription.contains(failed),error.localizedDescription.contains("rollback write failed") else{throw error}
        for (path,data) in originals {
            let file=URL(fileURLWithPath:path)
            let id=UUID(uuidString:file.deletingLastPathComponent().deletingPathExtension().lastPathComponent)!
            if path==failed {
                guard let copy=ProjectFolders.package(in:folder,id:id),error.localizedDescription.contains(copy.path),
                      try Data(contentsOf:copy.appendingPathComponent("work.json"))==data else{throw WorkError("Collection discarded the last working import record.")}
                _=try OpenWork.package(copy)
            }else{
                guard try Data(contentsOf:file)==data,ProjectFolders.package(in:folder,id:id)==nil else{throw WorkError("A second failure prevented an independent restoration.")}
            }
        }
    }
}

private func verifyInternalLinksOnTransfer(in root:URL)throws {
    let fm=FileManager.default,p=ProfileProject(id:UUID(),name:"Satin")
    let old=root.appendingPathComponent("Old"),destination=root.appendingPathComponent("Transferred")
    let local=old.appendingPathComponent("Measurements/Scan.txt"),external=root.appendingPathComponent("External.txt")
    try fm.createDirectory(at:local.deletingLastPathComponent(),withIntermediateDirectories:true)
    try JSONEncoder().encode(p).write(to:old.appendingPathComponent("project.json"))
    try Data("scan".utf8).write(to:local);try Data("external".utf8).write(to:external)
    let package=old.appendingPathComponent("Validation/"+UUID().uuidString+".lightpresswork")
    var check=try OpenWork.open([local,external]);check.record.project=p.id
    try check.keep(to:package,staging:package.deletingLastPathComponent().appendingPathComponent(".stage"),progress:Progress(),ownership:.link)
    _=try WorkspaceLocations.copyForTransfer(p,from:old,to:destination,packages:[package])
    try fm.moveItem(at:old,to:root.appendingPathComponent("Disconnected"))
    let copy=try OpenWork.package(destination.appendingPathComponent("Validation/"+package.lastPathComponent))
    guard copy.linkSlots.count==1,copy.problems.isEmpty,
          let input=copy.record.files.first(where:{$0.name==local.lastPathComponent}),
          let retained=LinkedAsset.Stamp(try copy.url(input)),
          retained==LinkedAsset.Stamp(destination.appendingPathComponent("Measurements/Scan.txt")) else{
        throw WorkError("The transferred check lost its scan, duplicated it or stopped linking the external input.")
    }
    print("Verified internal scan references and external links after transferring a project.")
}
