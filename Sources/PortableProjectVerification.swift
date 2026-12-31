import Foundation

func verifyPortableProject(in root:URL)throws {
    let fm=FileManager.default,fixture=root.appendingPathComponent(UUID().uuidString)
    let originals=fixture.appendingPathComponent("Originals"),source=fixture.appendingPathComponent("Working")
    let exports=fixture.appendingPathComponent("Exports"),library=fixture.appendingPathComponent("Restored")
    for dir in [originals,source,exports,library] {try fm.createDirectory(at:dir,withIntermediateDirectories:true)}
    defer{try? fm.removeItem(at:fixture)}
    func check(_ condition:Bool,_ message:String)throws {if !condition {throw WorkError("Portable project · "+message)}}
    var project=ProfileProject(id:UUID(),name:"Baryta")
    func link(_ name:String,_ text:String,in folder:URL)throws->WorkFile {
        let url=originals.appendingPathComponent(name)
        if !fm.fileExists(atPath:url.path) {try Data(text.utf8).write(to:url)}
        let digest=try OpenWork.stream(url).digest,file=WorkFile(id:UUID(),path:name,digest:digest)
        try LinkedAsset.install(url,id:file.id,digest:digest,at:OpenWork.ownedMember(file,folder))
        return file
    }
    let owner=UUID(),packageID=UUID()
    let other=fixture.appendingPathComponent(UUID().uuidString+".lightpresswork")
    let package=source.appendingPathComponent("Validation/"+packageID.uuidString+".lightpresswork")
    let page=try link("Trial.tif","printable page",in:other)
    let roles=try link("patch-roles.csv","sample_id,role,chart\n1,build,Trial\n",in:other)
    var chart=try link("Trial.ti2","CTI2\nNUMBER_OF_FIELDS 5\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 A1 0 0 0\nEND_DATA\n",in:other)
    chart.dependencies=[roles.id,page.id]
    let unrelated=try link("Other paper.txt","Do not export",in:other)
    var material=WorkRecord(name:"Metallic",files:[chart,page,roles,unrelated],project:owner)
    material.requiredRoleTargets=[chart.id]
    try JSONEncoder().encode(material).write(to:other.appendingPathComponent("work.json"))
    let data="CTI3\nDEVICE_CLASS OUTPUT\nNUMBER_OF_FIELDS 8\nBEGIN_DATA_FORMAT\nSAMPLE_ID SAMPLE_LOC RGB_R RGB_G RGB_B LAB_L LAB_A LAB_B\nEND_DATA_FORMAT\nNUMBER_OF_SETS 1\nBEGIN_DATA\n1 A1 0 0 0 12 1 0\nEND_DATA\n"
    let first=try link("Scan.ti3",data,in:source)
    let second=try link("Scan.ti3",data,in:package)
    let profile=try link("Trial.icc","recorded profile bytes",in:package)
    let revision=ProjectRevision(id:UUID(),name:profile.name,added:Date(),keptWork:packageID,occurrence:profile.id,importedSHA256:profile.digest)
    let generated=source.appendingPathComponent("Targets/Saved")
    try fm.createDirectory(at:generated,withIntermediateDirectories:true)
    for file in [page,chart,roles] {
        try fm.copyItem(at:originals.appendingPathComponent(file.name),to:generated.appendingPathComponent(file.name))
    }
    let hashes=[page,chart,roles].map{$0.digest!+"  "+$0.name}.joined(separator:"\n")
    try Data(hashes.utf8).write(to:generated.appendingPathComponent("SHA256SUMS"))
    try Data("Excluded".utf8).write(to:generated.appendingPathComponent("Removed.ti3"))
    project.targets=[generated]
    try project.appendProfile(revision,to:nil,named:"Standard")
    project.setCurrentProfile(revision.id);project.extraReadings=[first]
    project.useInputs(chart:chart.digest,readings:second.id.uuidString,for:6)
    var record=WorkRecord(name:"Saved check",files:[second,profile],project:project.id)
    record.targets[second.id.uuidString]=chart.id.uuidString
    record.buildInputs[profile.id.uuidString]=second.id
    record.checked=Date()
    record.checks=[SavedCheck(profile:profile.id,readings:second.id,table:0,relationship:"Build fit",mapping:ColumnMap(device:[2,3,4],measured:[5,6,7],xyz:false,maximum:100),count:1,median:1,percentile95:1,worstRow:0,maximum:1,transform:"D50")]
    try JSONEncoder().encode(record).write(to:package.appendingPathComponent("work.json"))
    try JSONEncoder().encode(project).write(to:source.appendingPathComponent("project.json"))
    let removed=source.appendingPathComponent("Measurements/"+UUID().uuidString+".lightpresswork")
    try fm.createDirectory(at:removed,withIntermediateDirectories:true)
    try JSONEncoder().encode(WorkRecord(name:"Removed",project:project.id)).write(to:removed.appendingPathComponent("work.json"))
    for dir in [removed,source.appendingPathComponent("Files"),source.appendingPathComponent("Targets/Old")] {
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        try Data("Excluded".utf8).write(to:dir.appendingPathComponent("Removed.ti3"))
    }
    let export=ProjectFolderExport(source:source,name:project.title,imports:[(package,record)],targets:project.targets,
        revisions:[(revision,originals.appendingPathComponent(profile.name))],availableImports:[(other,material)]){targets,_ in
            var record=project;record.targets=targets;return try JSONEncoder().encode(record)
        }
    _=try export.preview()
    let cancellation=Progress();cancellation.cancel()
    do {
        _=try export.write(in:exports,progress:cancellation)
        throw WorkError("Canceled export published a folder.")
    }catch is FileOperationCancelled {}
    try check(try fm.contentsOfDirectory(atPath:exports.path).isEmpty,"Canceled export left a private stage to retry.")
    let midCopy=Progress()
    let observer=midCopy.observe(\.completedUnitCount,options:.new){step,_ in
        if step.completedUnitCount==1 {step.requestFileCancellation()}
    }
    do {_=try export.write(in:exports,progress:midCopy);throw WorkError("An interrupted export published a folder.")}
    catch is FileOperationCancelled {}
    observer.invalidate()
    try check(midCopy.completedUnitCount==1 && (try fm.contentsOfDirectory(atPath:exports.path)).isEmpty,
              "Canceling after the first verified file left a partial export.")
    let pending=Progress()
    pending.requestFileCancellation()
    try check((try? pending.beginPublication())==nil,"A canceled task entered publication.")
    let progress=Progress(),exportLog=TaskJournal("Export")
    let portable=try export.write(in:exports,progress:progress,journal:exportLog)
    progress.requestFileCancellation()
    let event=exportLog.view()
    try check(event.tail.contains("Checking the current project files") && event.tail.contains("Copying file 1 of \(progress.totalUnitCount)") &&
              event.tail.contains("Verifying copy 1 of \(progress.totalUnitCount)") && event.phase=="Finishing export" && event.active,
              "Export did not report the checked snapshot, copy, verification and publication separately.")
    try check(!progress.isCancellable && !progress.isCancelled && progress.totalUnitCount==progress.completedUnitCount && progress.completedUnitCount>0,
              "An export accepted cancellation after finalization or reported the wrong count.")
    try check(LinkedAsset.id(at:OpenWork.ownedMember(first,source))==first.id,"Export changed a working link.")
    let members=try BundlePublication.manifest(portable)
    for file in [first,profile,chart,page,roles] {
        try check(members.values.filter{$0==file.digest}.count==1,"Expected one copy of "+file.name+".")
    }
    try check(!members.values.contains(unrelated.digest!) && !members.keys.contains{$0.contains(".lightpress-") || $0.contains("Removed.ti3")},"Export included unrelated files or local authorizations.")
    try fm.removeItem(at:originals)
    try check((try? export.write(in:exports))==nil && (try fm.contentsOfDirectory(atPath:exports.path)).count==1,"Missing originals left an incomplete export.")
    try fm.removeItem(at:other);try fm.removeItem(at:source)
    let restored=library.appendingPathComponent("Baryta")
    let importLog=TaskJournal("Import")
    _=try ProjectImportPlan(portable).copy(to:restored,filingAs:nil,recoverIncompleteChecks:false,journal:importLog)
    let imported=importLog.view()
    try check(imported.active && imported.tail.contains(restored.path) && imported.tail.contains("Restoring file 1 of ") &&
              imported.tail.contains("Checking profile 1 of 1") && imported.phase=="Verifying the saved project",
              "The portable import lost its destination or finished before verifying the saved project.")
    let saved=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:restored.appendingPathComponent("project.json")))
    guard let local=ProjectFolders.package(in:restored,id:packageID) else{throw WorkError("The saved comparison is missing.")}
    let readProgress=Progress(totalUnitCount:0),readLog=TaskJournal("Opening",cancellation:readProgress)
    let recovered=try OpenWork.open([local],journal:readLog)
    try check(readProgress.totalUnitCount==Int64(recovered.record.files.count) && readProgress.completedUnitCount==readProgress.totalUnitCount &&
              readLog.view().tail.contains("Checking saved file 1 of "),"Opening a package did not report the number of members checked.")
    let discovery=TaskJournal("Discovering")
    let looseWork=try OpenWork.open(saved.targets,journal:discovery)
    try check(discovery.view().tail.contains("Files found · \(looseWork.record.files.count)\n"),"Folder discovery did not report the actual number of files.")
    readProgress.requestFileCancellation()
    do {_=try OpenWork.open([local],journal:readLog);throw WorkError("Opening a canceled package continued into verification.")}
    catch is FileOperationCancelled {}
    var expected=project
    expected.targets=[restored.appendingPathComponent("Targets/Saved")]
    try check(saved.targets.map(\.path)==expected.targets.map(\.path),"The restored chart still points to its old folder.")
    expected.targets=saved.targets
    try check(saved==expected && recovered.linkSlots.isEmpty && recovered.record.checks?.first?.median==1,"The restored check or selection changed.")
    try check(try OpenWork.stream(saved.targets[0].appendingPathComponent(page.name)).digest==page.digest,"The generated target lost its shared page.")
    try check(try OpenWork.stream(OpenWork.ownedMember(first,restored)).digest==second.digest && first.id != second.id,"Two observations became one.")
    let design=ImportedTargetDesign(file:chart,folder:local,members:recovered.record.files)
    let graph=ProjectRelationships(saved,folder:restored,designs:[design],packages:[(local,recovered.record)],projects:[saved])
    let reading=ProjectRelationships.readingID(second.id),target=ProjectRelationships.chartID(chart)
    try check(graph.item(target)?.links.contains{$0.1==reading}==true && graph.item(reading)?.links.contains{$0.1==target}==true,"The restored chart lost a measurement link.")
    let duplicate=library.appendingPathComponent("Duplicate")
    let loose=ProjectRevision(id:UUID(),name:"Loose.icc",added:Date())
    let looseFile=restored.appendingPathComponent("Revisions/"+loose.id.uuidString+"/"+loose.name)
    try fm.createDirectory(at:looseFile.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data("Loose revision".utf8).write(to:looseFile)
    var expanded=saved
    try expanded.appendProfile(loose,to:nil,named:"Measured white")
    var copy=ProfileProject(id:UUID(),name:"Duplicate")
    copy.revisions=expanded.revisions;copy.extraReadings=expanded.extraReadings;copy.toolInputs=expanded.toolInputs;copy.targets=expanded.targets
    copy.profileHistory=expanded.profileHistory
    try ProjectDuplicate.write(copy,original:expanded,source:restored,folder:duplicate,imports:[(local,recovered.record)])
    let linked=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:duplicate.appendingPathComponent("project.json")))
    guard linked.profileHistory==expanded.profileHistory,linked.currentProfile?.id==revision.id,
          let packageCopy=linked.revisions.first?.keptWork,packageCopy != packageID,
          let recordCopy=ProjectFolders.package(in:duplicate,id:packageCopy),
          let looseID=linked.revisions.last?.keptWork,let looseCopy=ProjectFolders.package(in:duplicate,id:looseID) else{
        throw WorkError("The duplicate lost a profile.")
    }
    let comparison=try OpenWork.package(recordCopy),direct=try OpenWork.package(looseCopy)
    try check(comparison.record.project==copy.id && comparison.linkSlots.count==recovered.record.files.count && linked.toolInputs==saved.toolInputs,"Duplicate lost links, profile ownership or tool choices.")
    try check(linked.targets==saved.targets && !fm.fileExists(atPath:duplicate.appendingPathComponent("Targets/Saved").path),"Duplicate copied a generated target.")
    let before=Explorer.loadDesigns(for:saved,folder:restored,packages:[]),after=Explorer.loadDesigns(for:linked,folder:duplicate,packages:[])
    try check(!before.isEmpty && before.map(\.file.id)==after.map(\.file.id),"Duplication detached the generated chart from its original scans.")
    func shared(_ actual:URL?,_ expected:URL)throws {
        guard let actual,let stamp=LinkedAsset.Stamp(expected),LinkedAsset.Stamp(actual)==stamp else{
            throw WorkError("Duplicate uses "+(actual?.path ?? "no file")+" instead of "+expected.path+".")
        }
    }
    try shared(comparison.url(second),recovered.url(second))
    try shared(OpenWork.member(first,duplicate),OpenWork.member(first,restored))
    try shared(direct.urls[loose.id],looseFile)
    try check((try? ProjectFolderExport.restore(portable,in:library,projectDirectory:restored))==nil,"Restore replaced the working project.")
    let damaged=library.appendingPathComponent("Damaged")
    let pagePath=members.first{$0.value==page.digest}!.key
    try Data("replacement".utf8).write(to:portable.appendingPathComponent(pagePath),options:.atomic)
    try check((try? ProjectFolderExport.restore(portable,in:library,projectDirectory:damaged))==nil && !fm.fileExists(atPath:damaged.path),"Restore accepted a changed target page.")
    try verifyIncomingRecords(in:fixture.appendingPathComponent("Incoming records"))
    try verifyExportedFiles(in:fixture.appendingPathComponent("Exported files"))
    print("Verified portable project checksums, shared files, distinct readings, saved results, two-way chart links and restore without originals.")
}

private func savePackage(_ id:UUID,in folder:URL,project:UUID?,files:[(WorkFile,String)])throws->URL {
    let package=folder.appendingPathComponent(id.uuidString+".lightpresswork")
    try FileManager.default.createDirectory(at:package,withIntermediateDirectories:true)
    var record=WorkRecord(name:"Planted readings",project:project)
    for (file,text) in files {
        let url=OpenWork.ownedMember(file,package)
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(text.utf8).write(to:url)
        var saved=file;saved.digest=try OpenWork.stream(url).digest
        record.files.append(saved)
    }
    try JSONEncoder().encode(record).write(to:package.appendingPathComponent("work.json"))
    return package
}

private func verifyIncomingRecords(in root:URL)throws {
    let fm=FileManager.default,library=root.appendingPathComponent("Library"),incoming=root.appendingPathComponent("Incoming")
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Incoming project · "+reason)}}
    for folder in [library,incoming] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    let owner=ProfileProject(id:UUID(),name:"Baryta"),sender=ProfileProject(id:UUID(),name:"Cotton")
    let packageID=UUID(),scan=WorkFile(id:UUID(),path:"Scan.ti3")
    let own=try savePackage(packageID,in:library.appendingPathComponent("Baryta/Measurements"),project:owner.id,files:[(scan,"original")])
    try sender.nativeRecord(in:incoming).write(to:incoming.appendingPathComponent("project.json"))
    let refused="“Planted readings” in “Cotton” belongs to another project. Ask the sender to remove it from this project or send a new copy."
    let destination=library.appendingPathComponent("Cotton")
    func rejects(_ work:()throws->UUID)->Bool {
        do{_=try work();return false}
        catch let error as WorkError {return error.message==refused && !fm.fileExists(atPath:destination.path)}
        catch{return false}
    }
    for folder in ["Measurements","Targets","Validation"] {
        for id in [packageID,UUID()] {
            let planted=try savePackage(id,in:incoming.appendingPathComponent(folder),project:owner.id,files:[(scan,"changed")])
            try check(rejects{try ProjectFolderExport.restoreNative(incoming,to:destination)},"readings were planted in another project through "+folder)
            try fm.removeItem(at:planted)
        }
    }
    // A package with no owner is allowed, but it can’t hide the owner’s package of the same name
    for project in [nil,sender.id] {
        let shadow=try savePackage(packageID,in:incoming.appendingPathComponent("Measurements"),project:project,files:[(scan,"changed")])
        _=try ProjectFolderExport.restoreNative(incoming,to:destination)
        let roots=[destination.appendingPathComponent("Measurements"),own.deletingLastPathComponent()]
        for order in [roots,roots.reversed()] {
            let entries=Explorer.keptEntries(in:order).filter{$0.1.project==owner.id}
            try check(entries.count==1 && entries[0].0.isSameLocation(as:own),"a package with the same name replaced the owner’s readings")
        }
        try fm.removeItem(at:destination);try fm.removeItem(at:shadow)
    }

    // Exports made before the file list recorded members
    let older=root.appendingPathComponent("Older export")
    try fm.createDirectory(at:older,withIntermediateDirectories:true)
    try JSONEncoder().encode(sender).write(to:older.appendingPathComponent("project.json"))
    try Data(#"{"imports":[],"revisions":[]}"#.utf8).write(to:older.appendingPathComponent("Project files.json"))
    func restore()throws->UUID {try ProjectFolderExport.restore(older,in:library,projectDirectory:destination)}
    let foreign=try savePackage(packageID,in:older.appendingPathComponent("Targets"),project:owner.id,files:[(scan,"changed")])
    try check(rejects(restore),"an older export planted readings in another project")
    try fm.removeItem(at:foreign)
    let unowned=try savePackage(packageID,in:older.appendingPathComponent("Targets"),project:nil,files:[(scan,"one")])
    _=try restore()
    try fm.removeItem(at:destination);try fm.removeItem(at:unowned)
    let repeated=try savePackage(packageID,in:older.appendingPathComponent("Targets"),project:sender.id,files:[(scan,"one"),(scan,"one")])
    try check((try? restore())==nil && !fm.fileExists(atPath:destination.path),"an older export kept a package that repeats a file")
    try fm.removeItem(at:repeated)
    _=try savePackage(packageID,in:older.appendingPathComponent("Targets"),project:sender.id,files:[(scan,"one")])
    try check(try restore()==sender.id,"an older export with its own package was refused")

    let outside=root.appendingPathComponent("Private folder"),inside=incoming.appendingPathComponent("Targets/Study"),curve=root.appendingPathComponent("Curve.cal")
    for folder in [outside,inside] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    try Data("curve".utf8).write(to:curve)
    var naming=sender
    naming.targets=[outside,inside,root.appendingPathComponent("Absent folder")]
    naming.recipes=PatchRecipes(values:["C":curve.path])
    try naming.nativeRecord(in:incoming).write(to:incoming.appendingPathComponent("project.json"))
    try check(try ProjectImportPlan(incoming).externalInputs==[curve.path,outside.path],"the import review did not name every outside item")
    try check(try ProjectImportPlan(older).externalInputs.isEmpty,"a portable import named outside items")
    print("Verified refusal of readings owned by another project, older exports and the list of outside items.")
}

private func verifyExportedFiles(in root:URL)throws {
    let fm=FileManager.default,source=root.appendingPathComponent("Working"),exports=root.appendingPathComponent("Exports"),library=root.appendingPathComponent("Library")
    func check(_ result:Bool,_ reason:String)throws {if !result{throw WorkError("Exported files · "+reason)}}
    for folder in [source,exports,library] {try fm.createDirectory(at:folder,withIntermediateDirectories:true)}
    var project=ProfileProject(id:UUID(),name:"Cotton")
    func export(_ project:ProfileProject,from source:URL,imports:[(URL,WorkRecord)]=[])throws->URL {
        try JSONEncoder().encode(project).write(to:source.appendingPathComponent("project.json"))
        return try ProjectFolderExport(source:source,name:project.title,imports:imports,targets:[],revisions:[]){_,_ in try JSONEncoder().encode(project)}.write(in:exports)
    }
    func removeExports()throws {for name in try fm.contentsOfDirectory(atPath:exports.path) {try fm.removeItem(at:exports.appendingPathComponent(name))}}

    let locked=root.appendingPathComponent("Locked.ti3")
    try Data("locked".utf8).write(to:locked)
    let scan=WorkFile(id:UUID(),path:"Locked.ti3",digest:try OpenWork.stream(locked).digest)
    try LinkedAsset.install(locked,id:scan.id,digest:scan.digest,at:OpenWork.ownedMember(scan,source))
    project.extraReadings=[scan]
    let recorded=Date(timeIntervalSince1970:1000)
    try fm.setAttributes([.modificationDate:recorded],ofItemAtPath:locked.path)
    try fm.setAttributes([.immutable:true],ofItemAtPath:locked.path)
    defer{try? fm.setAttributes([.immutable:false],ofItemAtPath:locked.path)}
    func isLocked(_ url:URL)throws->Bool {try fm.attributesOfItem(atPath:url.path)[.immutable] as? Bool==true}
    let copied=root.appendingPathComponent("Copy.ti3")
    try ProjectFolderExport.copyTree(locked,to:copied)
    try check(!isLocked(copied) && isLocked(locked) && fm.attributesOfItem(atPath:copied.path)[.modificationDate] as? Date==recorded,
              "a copy stayed locked, lost its date or unlocked the original")
    let first=try export(project,from:source)
    try check(try fm.contentsOfDirectory(atPath:exports.path)==[first.lastPathComponent] && BundlePublication.manifest(first).values.contains(scan.digest!),
              "a locked reading blocked the export or left a partial one")
    try removeExports()

    let names=["Chart.txt","chart.txt"].map{WorkFile(id:UUID(),path:$0)}
    let package=try savePackage(UUID(),in:source.appendingPathComponent("Measurements"),project:project.id,files:[(names[0],"upper"),(names[1],"lower")])
    let record=try OpenWork.package(package).record
    let portable=try export(project,from:source,imports:[(package,record)])
    let restored=library.appendingPathComponent("Case")
    _=try ProjectFolderExport.restore(portable,in:library,projectDirectory:restored)
    guard let id=UUID(uuidString:package.deletingPathExtension().lastPathComponent),let local=ProjectFolders.package(in:restored,id:id) else{throw WorkError("Exported files · the import is missing")}
    try check(try names.map{try String(contentsOf:OpenWork.ownedMember($0,local),encoding:.utf8)}==["upper","lower"],"names that differ only by case exchanged contents")
    try removeExports()

    let spots=source.appendingPathComponent("Spot checks"),spot=spots.appendingPathComponent("a.csv")
    try fm.createDirectory(at:spots,withIntermediateDirectories:true)
    try Data("spot".utf8).write(to:spot)
    let digest=try OpenWork.stream(spot).digest
    project.spotChecks=[SpotCheck(id:UUID(),date:Date(),file:"a.csv",condition:"M1",patches:1,mean:1,largest:1,largestPatch:"A1",fileSHA256:digest)]
    let backup=try export(project,from:source,imports:[(package,record)])
    let payload=try BundlePublication.manifest(backup).first{$0.value==digest}!.key
    try fm.removeItem(at:backup.appendingPathComponent(payload))
    let recovered=library.appendingPathComponent("Recovered")
    _=try ProjectFolderExport.restore(backup,in:library,recoverIncompleteChecks:true,projectDirectory:recovered)
    try removeExports()
    var saved=try JSONDecoder().decode(ProfileProject.self,from:Data(contentsOf:recovered.appendingPathComponent("project.json")))
    try check(saved.spotChecks?.map(\.restoredWithoutFile)==[true] && saved.spotChecks?[0].mean==1,"the restored project lost its spot check or the reason its file is absent")
    let kept=ProjectFolders.package(in:recovered,id:id)!,imports=[(kept,try OpenWork.package(kept).record)]
    let partial=try export(saved,from:recovered,imports:imports)
    try check(!BundlePublication.manifest(partial).values.contains(digest),"an absent spot check was exported")
    do{_=try ProjectFolderExport.restore(partial,in:library,projectDirectory:library.appendingPathComponent("Again"));throw WorkError("Exported files · an incomplete export was restored without a warning")}
    catch let error as ProjectFolderExport.IncompleteChecks {try check(error.files==["a.csv"],"the next import named different spot checks")}
    try removeExports()
    let original=root.appendingPathComponent("a.csv")
    try Data("spot".utf8).write(to:original)
    let located=try saved.spotChecks![0].restored(from:original,in:recovered)
    saved.spotChecks=[located]
    try check(saved.spotChecks?[0].restoredWithoutFile==nil && BundlePublication.manifest(export(saved,from:recovered,imports:imports)).values.contains(digest),"a located spot check was left out of the export")
    try removeExports()
    try fm.removeItem(at:recovered.appendingPathComponent("Spot checks/a.csv"))
    try check((try? export(saved,from:recovered,imports:imports))==nil,"an export ignored a spot check that went missing later")
    print("Verified export of locked files, names that differ by case and projects restored without a spot check.")
}
